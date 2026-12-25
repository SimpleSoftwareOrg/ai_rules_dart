// Tagged `runfiles`: the tool under test imports `package:runfiles`, which
// Bazel supplies via the `@rules_dart//dart/runfiles` dep its `dart_test`
// declares. A bare `dart test` resolves only this package's pubspec, where that
// import does not exist, so the file fails to load rather than failing a test.
// Coverage comes from //flutter/private/tools:flutter_test_runner_test.
@Tags(['runfiles'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

// Imported under a prefix rather than plainly: this script is a `main`, and so
// is the test. Each public member of the runner is public because it is
// reachable from here and nowhere else — see their docstrings.
import '../bazel_test_protocol.dart' show TestSelection, splitCoreSnapshot;
import '../flutter_test_coverage.dart' as coverage;
import '../flutter_test_runner.dart' as runner;
import '../test_support.dart' as support;

/// A VM service that answers exactly the three RPCs coverage collection makes.
///
/// Real enough to be worth having: it speaks JSON-RPC over a real WebSocket on
/// a real loopback port, so the transport, the framing, and the id/response
/// pairing in `_VmServiceRpc` are all under test rather than mocked away. Each
/// RPC can be told to answer with a JSON-RPC `error` or with a structurally
/// wrong `result`, which is how the tests below reach both failure classes.
class _FakeVmService {
  _FakeVmService._(this._server) {
    _server.listen((request) async {
      final WebSocket socket = await WebSocketTransformer.upgrade(request);
      _sockets.add(socket);
      // `collectCoverage` closes the socket from its `finally`, including
      // while unwinding a failure, so a mid-conversation close is expected
      // rather than an error.
      socket.listen(
        (raw) async {
          final message = json.decode(raw as String) as Map<String, dynamic>;
          final method = message['method'] as String;
          final dynamic id = message['id'];
          onRequest?.call(
            method,
            (message['params'] as Map?)?.cast<String, dynamic>() ?? {},
          );
          if (closeOnRequest?.call(method) == true) {
            await socket.close();
            return;
          }
          final Future<Map<String, dynamic>> Function()? asyncHandler =
              asyncHandlers[method];
          final Map<String, dynamic> Function()? handler = handlers[method];
          final Map<String, dynamic> Function(Map<String, dynamic>)?
          paramsHandler = handlersWithParams[method];
          if (asyncHandler == null &&
              handler == null &&
              paramsHandler == null) {
            if (socket.readyState == WebSocket.open) {
              socket.add(
                json.encode({
                  'jsonrpc': '2.0',
                  'id': id,
                  'error': {
                    'code': -32601,
                    'message': 'unexpected RPC: $method',
                  },
                }),
              );
            }
            return;
          }
          final Map<String, dynamic> reply = asyncHandler != null
              ? await asyncHandler()
              : paramsHandler != null
              ? paramsHandler(
                  (message['params'] as Map?)?.cast<String, dynamic>() ?? {},
                )
              : handler!();
          if (socket.readyState == WebSocket.open) {
            socket.add(json.encode({'jsonrpc': '2.0', 'id': id, ...reply}));
          }
        },
        onDone: () {
          _sockets.remove(socket);
          if (_sockets.isEmpty) {
            final Completer<void>? c = _allSocketsClosed;
            if (c != null && !c.isCompleted) c.complete();
          }
        },
        cancelOnError: true,
      );
    });
  }

  final HttpServer _server;
  final _sockets = <WebSocket>{};
  Completer<void>? _allSocketsClosed;

  /// Number of currently open client WebSockets on this fake VM service.
  int get openSockets => _sockets.length;

  /// Completes once all currently open client WebSockets have closed (or
  /// immediately if none are open).
  Future<void> waitForAllSocketsClosed() {
    if (_sockets.isEmpty) return Future<void>.value();
    if (_allSocketsClosed == null || _allSocketsClosed!.isCompleted) {
      _allSocketsClosed = Completer<void>();
    }
    return _allSocketsClosed!.future;
  }

  /// Closes all currently open client WebSockets on the server side.
  Future<void> closeAllSockets() async {
    for (final WebSocket socket in _sockets.toList()) {
      await socket.close();
    }
  }

  /// Called with each request's method and params before it is answered.
  void Function(String method, Map<String, dynamic> params)? onRequest;

  /// Optional predicate to abruptly close the server socket on a request.
  bool Function(String method)? closeOnRequest;

  /// Keyed by RPC method; each returns the `result`/`error` half of a reply.
  final handlers = <String, Map<String, dynamic> Function()>{};

  /// Like [handlers], for a reply that depends on the RPC parameters.
  final handlersWithParams =
      <String, Map<String, dynamic> Function(Map<String, dynamic>)>{};

  /// Async alternative to [handlers] for tests that stall or sequence an RPC.
  final asyncHandlers = <String, Future<Map<String, dynamic>> Function()>{};

  Uri get httpUri => Uri.parse('http://127.0.0.1:${_server.port}/');

  static Future<_FakeVmService> start() async =>
      _FakeVmService._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  Future<void> stop() async {
    await closeAllSockets();
    await _server.close(force: true);
  }
}

/// One isolate, one script, one hit on line 5 and one miss on line 7.
Map<String, dynamic> _oneScriptReport() => {
  'result': {
    'scripts': [
      {'id': 'script-1', 'uri': 'file:///pkg/a.dart'},
    ],
    'ranges': [
      {
        'scriptIndex': 0,
        'coverage': {
          'hits': [5],
          'misses': [7],
        },
      },
    ],
  },
};

void main() {
  late _FakeVmService vm;
  final sourceReportParams = <Map<String, dynamic>>[];
  final calledMethods = <String>[];

  setUp(() async {
    vm = await _FakeVmService.start();
    vm.handlers['getVM'] = () => {
      'result': {
        'isolates': [
          {'id': 'iso-1'},
        ],
      },
    };
    sourceReportParams.clear();
    calledMethods.clear();
    vm.handlers['getSourceReport'] = _oneScriptReport;
    vm.handlers['getObject'] = () => {
      'result': {
        'type': 'Script',
        'id': 'script-1',
        'uri': 'file:///pkg/a.dart',
      },
    };
    vm.onRequest = (method, params) {
      calledMethods.add(method);
      if (method == 'getSourceReport') sourceReportParams.add(params);
    };
  });

  tearDown(() => vm.stop());

  group('collectCoverage', () {
    test(
      'renders hits and misses as LCOV records with function totals',
      () async {
        expect(
          await coverage.collectCoverage(vm.httpUri, const []),
          'SF:/pkg/a.dart\n'
          'FNF:0\n'
          'FNH:0\n'
          'DA:5,1\n'
          'DA:7,0\n'
          'LF:2\n'
          'LH:1\n'
          'end_of_record',
        );
        expect(calledMethods, ['getVM', 'getSourceReport', 'getObject']);
        expect(sourceReportParams.single['reportLines'], isTrue);
      },
    );

    test(
      'merges hits and misses across multiple ranges for the same script',
      () async {
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-1', 'uri': 'file:///pkg/a.dart'},
            ],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [5, 5],
                  'misses': [7, 9],
                },
              },
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [5, 7],
                  'misses': [5, 11],
                },
              },
            ],
          },
        };

        expect(
          await coverage.collectCoverage(vm.httpUri, const []),
          'SF:/pkg/a.dart\n'
          'FNF:0\n'
          'FNH:0\n'
          'DA:5,3\n'
          'DA:7,1\n'
          'DA:9,0\n'
          'DA:11,0\n'
          'LF:4\n'
          'LH:2\n'
          'end_of_record',
        );
      },
    );

    test(
      'handles missing hits/misses, dart: scripts, and non-positive lines',
      () async {
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-0', 'uri': 'dart:core'},
              {'id': 'script-1', 'uri': 'package:pkg/a.dart'},
              {'id': 'script-2', 'uri': 'package:pkg/empty.dart'},
            ],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [1],
                  'misses': [2],
                },
              },
              {
                'scriptIndex': 1,
                'coverage': {
                  'hits': [-1, 0, 12],
                },
              },
              {
                'scriptIndex': 1,
                'coverage': {
                  'misses': [14],
                },
              },
              {'scriptIndex': 1},
              {
                'scriptIndex': 2,
                'coverage': {
                  'hits': [-3],
                  'misses': [0],
                },
              },
            ],
          },
        };

        expect(
          await coverage.collectCoverage(vm.httpUri, const []),
          'SF:package:pkg/a.dart\n'
          'FNF:0\n'
          'FNH:0\n'
          'DA:12,1\n'
          'DA:14,0\n'
          'LF:2\n'
          'LH:1\n'
          'end_of_record',
        );
      },
    );

    test(
      'collects function names with FNDA:0 and branch records when branch coverage is on',
      () async {
        const scriptUri = 'package:app/a.dart';
        final Map<String, dynamic> scriptRef = {
          'id': 'script-1',
          'uri': scriptUri,
        };
        final Map<String, dynamic> scriptObject = {
          'type': 'Script',
          'id': 'script-1',
          'uri': scriptUri,
          'library': {'type': '@Library', 'id': 'lib-1'},
          'tokenPosTable': [
            [2, 10, 1],
            [5, 50, 1],
            [7, 70, 1],
          ],
        };
        final Map<String, dynamic> libraryObject = {
          'type': 'Library',
          'id': 'lib-1',
          'functions': [
            {
              'type': '@Function',
              'id': 'fn-main',
              'name': 'main',
              'owner': {'type': '@Library', 'id': 'lib-1'},
              'location': {'script': scriptRef, 'tokenPos': 10},
            },
            {
              'type': '@Function',
              'id': 'fn-unused',
              'name': 'unused',
              'owner': {'type': '@Library', 'id': 'lib-1'},
              'location': {'script': scriptRef, 'line': 5, 'tokenPos': 50},
            },
          ],
          'classes': [
            {'type': '@Class', 'id': 'class-1', 'name': 'Foo'},
          ],
        };
        final Map<String, dynamic> classObject = {
          'type': 'Class',
          'id': 'class-1',
          'name': 'Foo',
          'functions': [
            {
              'type': '@Function',
              'id': 'fn-ctor',
              'name': 'Foo',
              'owner': {'type': '@Class', 'id': 'class-1'},
              'location': {'script': scriptRef, 'line': 7, 'tokenPos': 70},
            },
          ],
        };
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [scriptRef],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [2],
                  'misses': [5],
                },
                'branchCoverage': {
                  'hits': [2],
                  'misses': [4],
                },
              },
            ],
          },
        };
        vm.handlersWithParams['getObject'] = (params) {
          return switch (params['objectId']) {
            'script-1' => {'result': scriptObject},
            'lib-1' => {'result': libraryObject},
            'class-1' => {'result': classObject},
            _ => throw StateError('unexpected object ${params['objectId']}'),
          };
        };

        final String lcov = await coverage.collectCoverage(
          vm.httpUri,
          const [],
          branchCoverage: true,
        );

        expect(sourceReportParams.single['reports'], [
          'Coverage',
          'BranchCoverage',
        ]);
        expect(
          lcov,
          'SF:package:app/a.dart\n'
          'FN:2,main\n'
          'FN:5,unused\n'
          'FN:7,Foo.Foo\n'
          'FNDA:1,main\n'
          'FNDA:0,unused\n'
          'FNDA:0,Foo.Foo\n'
          'FNF:3\n'
          'FNH:1\n'
          'DA:2,1\n'
          'DA:5,0\n'
          'LF:2\n'
          'LH:1\n'
          'BRDA:2,0,0,1\n'
          'BRDA:4,0,0,0\n'
          'BRF:2\n'
          'BRH:1\n'
          'end_of_record',
        );
      },
    );

    test(
      'does not request or write branch records unless branch coverage is on',
      () async {
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-1', 'uri': 'package:app/a.dart'},
            ],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [2],
                  'misses': [5],
                },
                'branchCoverage': {
                  'hits': [2],
                  'misses': [4],
                },
              },
            ],
          },
        };

        final String lcov = await coverage.collectCoverage(
          vm.httpUri,
          const [],
        );

        expect(sourceReportParams.single['reports'], ['Coverage']);
        expect(lcov, isNot(contains('BRDA:')));
        expect(lcov, isNot(contains('BRF:')));
        expect(lcov, isNot(contains('BRH:')));
      },
    );

    // These must raise rather than report: an LCOV file missing an isolate,
    // or missing a file inside one, is indistinguishable downstream from a
    // complete one, so the run reads as green with a coverage number that was
    // never measured. The empty-report check only catches losing everything.

    test(
      'raises when an isolate refuses to report, rather than omitting it',
      () async {
        vm.handlers['getSourceReport'] = () => {
          'error': {'code': 112, 'message': 'isolate must be runnable'},
        };

        await expectLater(
          coverage.collectCoverage(vm.httpUri, const []),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(contains('getSourceReport'), contains('must be runnable')),
            ),
          ),
        );
      },
    );

    test('raises on malformed or non-int line entries', () async {
      for (final Map<String, dynamic> badCoverage in [
        {
          'hits': ['5'],
        },
        {
          'misses': [null],
        },
        {'hits': 'not-a-list'},
      ]) {
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-1', 'uri': 'file:///pkg/a.dart'},
            ],
            'ranges': [
              {'scriptIndex': 0, 'coverage': badCoverage},
            ],
          },
        };

        await expectLater(
          coverage.collectCoverage(vm.httpUri, const []),
          throwsA(isA<TypeError>()),
          reason: '$badCoverage',
        );
      }
    });

    test(
      'raises on a malformed report instead of reading it as empty coverage',
      () async {
        // A cast failure inside the LCOV formatter, not an RPC error.
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-1', 'uri': 42},
            ],
            'ranges': const <Object>[],
          },
        };

        await expectLater(
          coverage.collectCoverage(vm.httpUri, const []),
          throwsA(isA<TypeError>()),
        );
      },
    );
  });

  group('coverageLibraries', () {
    test('are sent as libraryFilters, exactly as given', () async {
      const scope = ['package:pkg/', 'org-dartlang-app:///test/a_test.dart'];
      await coverage.collectCoverage(vm.httpUri, scope);

      expect(sourceReportParams, hasLength(1));
      expect(sourceReportParams.single['libraryFilters'], scope);
    });

    test('an empty list sends no libraryFilters key', () async {
      await coverage.collectCoverage(vm.httpUri, const []);

      expect(sourceReportParams, hasLength(1));
      expect(sourceReportParams.single.containsKey('libraryFilters'), isFalse);
    });

    test(
      'short-circuits VM RPCs when Dart manifest matches zero uriMap entries',
      () async {
        final methods = <String>[];
        vm.onRequest = (method, _) => methods.add(method);

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(
              vm.httpUri,
              const [],
              uriMap: const {'package:app/a.dart': 'app/lib/a.dart'},
              manifest: const {'other/lib/z.dart'},
            );

        expect(result.hadRecords, isTrue);
        expect(result.lcov, isEmpty);
        expect(methods, isEmpty);
      },
    );

    test(
      'keeps unfiltered VM query for schemelessUnpackaged legacy fallback',
      () async {
        const uriMap = {'staged/lib/s.dart': 'pkg/lib/s.dart'};
        const manifest = {'pkg/lib/s.dart'};
        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {
                'id': 'script-1',
                'uri': 'file:///sandbox/execroot/_main/staged/lib/s.dart',
              },
            ],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [1],
                  'misses': const <int>[],
                },
              },
            ],
          },
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(
              vm.httpUri,
              coverage.collectionScopeFromMap(uriMap, manifest),
              checkIgnoredLines: false,
              uriMap: uriMap,
              manifest: manifest,
            );

        expect(sourceReportParams, hasLength(1));
        expect(
          sourceReportParams.single.containsKey('libraryFilters'),
          isFalse,
        );
        expect(result.hadRecords, isTrue);
        expect(
          result.lcov,
          'SF:pkg/lib/s.dart\n'
          'FNF:0\n'
          'FNH:0\n'
          'DA:1,1\n'
          'LF:1\n'
          'LH:1\n'
          'end_of_record',
        );
      },
    );
  });

  group('collectCoverageResult ignore comments', () {
    test('filters ignored lines and ignore-file via resolveSource across WebSocket', () async {
      final Directory tmpDir = Directory.systemTemp.createTempSync(
        'flutter_runner_cov_',
      );
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });

      final logicFile = File('${tmpDir.path}/logic.dart')
        ..writeAsStringSync('''
int f(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-line
  }
  return n;
}
''');
      final ignoredFile = File('${tmpDir.path}/ignored.freezed.dart')
        ..writeAsStringSync('// coverage:ignore-file\nint g() => 1;\n');

      vm.handlers['getSourceReport'] = () => {
        'result': {
          'scripts': [
            {'id': 'script-0', 'uri': 'package:app/logic.dart'},
            {'id': 'script-1', 'uri': 'package:app/ignored.freezed.dart'},
          ],
          'ranges': [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [1, 2, 5],
                'misses': [3],
              },
            },
            {
              'scriptIndex': 1,
              'coverage': {
                'hits': [2],
                'misses': const <int>[],
              },
            },
          ],
        },
      };

      final coverage.CoverageResult result = await coverage
          .collectCoverageResult(
            vm.httpUri,
            const [],
            resolveSource: (uri) => switch (uri) {
              'package:app/logic.dart' => logicFile.path,
              'package:app/ignored.freezed.dart' => ignoredFile.path,
              _ => null,
            },
          );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:package:app/logic.dart\n'
        'FNF:0\n'
        'FNH:0\n'
        'DA:1,1\n'
        'DA:2,1\n'
        'DA:5,1\n'
        'LF:3\n'
        'LH:3\n'
        'end_of_record',
      );
    });

    test(
      'returns hadRecords true with empty lcov when all files are ignore-file',
      () async {
        final Directory tmpDir = Directory.systemTemp.createTempSync(
          'flutter_runner_all_ignored_',
        );
        addTearDown(() {
          if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
        });
        final ignoredFile = File('${tmpDir.path}/only.dart')
          ..writeAsStringSync('// coverage:ignore-file\nint g() => 1;\n');

        vm.handlers['getSourceReport'] = () => {
          'result': {
            'scripts': [
              {'id': 'script-0', 'uri': 'package:app/only.dart'},
            ],
            'ranges': [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [2],
                  'misses': const <int>[],
                },
              },
            ],
          },
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(
              vm.httpUri,
              const [],
              resolveSource: (_) => ignoredFile.path,
            );

        expect(result.hadRecords, isTrue);
        expect(result.hadMatchingLibrary, isTrue);
        expect(result.lcov, isEmpty);
        expect(calledMethods, isNot(contains('getIsolate')));
      },
    );

    test('throws FormatException on unbalanced ignore-start', () async {
      final Directory tmpDir = Directory.systemTemp.createTempSync(
        'flutter_runner_bad_ignore_',
      );
      addTearDown(() {
        if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
      });
      final badFile = File('${tmpDir.path}/bad.dart')
        ..writeAsStringSync('// coverage:ignore-start\nint g() => 1;\n');

      vm.handlers['getSourceReport'] = () => {
        'result': {
          'scripts': [
            {'id': 'script-0', 'uri': 'package:app/bad.dart'},
          ],
          'ranges': [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [2],
                'misses': const <int>[],
              },
            },
          ],
        },
      };

      await expectLater(
        coverage.collectCoverageResult(
          vm.httpUri,
          const [],
          resolveSource: (_) => badFile.path,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('coverage:ignore-start'),
          ),
        ),
      );
    });
  });

  group('collectCoverageResult empty report', () {
    Map<String, dynamic> emptyReport() => {
      'result': {'scripts': const <Object>[], 'ranges': const <Object>[]},
    };

    test(
      'returns hadMatchingLibrary false when no loaded library matches',
      () async {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'result': {
            'id': 'iso-1',
            'libraries': [
              {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
              {
                'type': '@Library',
                'id': 'l-1',
                'uri': 'package:flutter/material.dart',
              },
              {
                'type': '@Library',
                'id': 'l-2',
                'uri': 'org-dartlang-app:///test/golden_test.dart',
              },
            ],
          },
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(vm.httpUri, const ['package:app/']);

        expect(result.hadRecords, isFalse);
        expect(result.hadMatchingLibrary, isFalse);
        expect(result.lcov, isEmpty);
        expect(calledMethods, ['getVM', 'getSourceReport', 'getIsolate']);
      },
    );

    test(
      'returns hadMatchingLibrary false when loaded library is outside manifest',
      () async {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'result': {
            'id': 'iso-1',
            'libraries': [
              {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
              {'type': '@Library', 'id': 'l-1', 'uri': 'package:app/user.dart'},
            ],
          },
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(
              vm.httpUri,
              const ['package:app/'],
              uriMap: const {
                'package:app/user.dart': 'lib/user.dart',
                'package:app/other.dart': 'lib/other.dart',
              },
              manifest: const {'lib/other.dart'},
            );

        expect(result.hadRecords, isFalse);
        expect(result.hadMatchingLibrary, isFalse);
        expect(result.lcov, isEmpty);
      },
    );

    test(
      'returns hadMatchingLibrary true when a loaded library matches the scope',
      () async {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'result': {
            'id': 'iso-1',
            'libraries': [
              {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
              {'type': '@Library', 'id': 'l-1', 'uri': 'package:app/a.dart'},
            ],
          },
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(
              vm.httpUri,
              const ['package:app/'],
              uriMap: const {'package:app/a.dart': 'app/lib/a.dart'},
              manifest: const {'app/lib/a.dart'},
            );

        expect(result.hadRecords, isFalse);
        expect(result.hadMatchingLibrary, isTrue);
        expect(result.lcov, isEmpty);
      },
    );

    test(
      'ignores libraries prefix filter when uriMap is set for package, org-dartlang-app, and file URIs',
      () async {
        const uriMap = {
          'package:app/a.dart': 'app/lib/a.dart',
          'package:app/other.dart': 'app/lib/other.dart',
          'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
        };
        const manifest = {'app/lib/a.dart', 'app/lib/manifest_only.dart'};
        vm.handlers['getSourceReport'] = emptyReport;

        for (final uri in [
          'package:app/a.dart',
          'org-dartlang-app:///app/lib/a.dart',
          'file:///sandbox/execroot/_main/app/lib/a.dart',
          'org-dartlang-app:///app/lib/manifest_only.dart',
          'file:///sandbox/execroot/_main/app/lib/manifest_only.dart',
        ]) {
          vm.handlers['getIsolate'] = () => {
            'result': {
              'id': 'iso-1',
              'libraries': [
                {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
                {'type': '@Library', 'id': 'l-1', 'uri': uri},
              ],
            },
          };

          final coverage.CoverageResult result = await coverage
              .collectCoverageResult(
                vm.httpUri,
                const ['package:wrong/'],
                uriMap: uriMap,
                manifest: manifest,
              );

          expect(result.hadRecords, isFalse, reason: uri);
          expect(result.hadMatchingLibrary, isTrue, reason: uri);
          expect(result.lcov, isEmpty, reason: uri);
        }
      },
    );

    test(
      'keeps test file and files outside manifest false under org-dartlang-app and file URIs',
      () async {
        const uriMap = {
          'package:app/a.dart': 'app/lib/a.dart',
          'package:app/other.dart': 'app/lib/other.dart',
          'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
        };
        const manifest = {'app/lib/a.dart'};
        vm.handlers['getSourceReport'] = emptyReport;

        for (final uri in [
          'org-dartlang-app:///app/test/a_test.dart',
          'file:///sandbox/execroot/_main/app/test/a_test.dart',
          'org-dartlang-app:///app/lib/other.dart',
          'file:///sandbox/execroot/_main/app/lib/other.dart',
          'org-dartlang-app:///app/lib/unmapped.dart',
          'file:///sandbox/execroot/_main/app/lib/unmapped.dart',
        ]) {
          vm.handlers['getIsolate'] = () => {
            'result': {
              'id': 'iso-1',
              'libraries': [
                {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
                {'type': '@Library', 'id': 'l-1', 'uri': uri},
              ],
            },
          };

          final coverage.CoverageResult result = await coverage
              .collectCoverageResult(
                vm.httpUri,
                const ['package:app/'],
                uriMap: uriMap,
                manifest: manifest,
              );

          expect(result.hadRecords, isFalse, reason: uri);
          expect(result.hadMatchingLibrary, isFalse, reason: uri);
          expect(result.lcov, isEmpty, reason: uri);
        }
      },
    );

    test(
      'returns hadMatchingLibrary true when a later isolate loads a matching library',
      () async {
        vm.handlers['getVM'] = () => {
          'result': {
            'isolates': [
              {'id': 'iso-1'},
              {'id': 'iso-2'},
            ],
          },
        };
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlersWithParams['getIsolate'] = (params) =>
            switch (params['isolateId']) {
              'iso-1' => {
                'result': {
                  'id': 'iso-1',
                  'libraries': [
                    {'type': '@Library', 'id': 'l-0', 'uri': 'dart:core'},
                  ],
                },
              },
              'iso-2' => {
                'result': {
                  'id': 'iso-2',
                  'libraries': [
                    {
                      'type': '@Library',
                      'id': 'l-1',
                      'uri': 'package:app/a.dart',
                    },
                  ],
                },
              },
              _ => throw StateError(
                'unexpected isolate ${params['isolateId']}',
              ),
            };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(vm.httpUri, const ['package:app/']);

        expect(result.hadRecords, isFalse);
        expect(result.hadMatchingLibrary, isTrue);
      },
    );

    group('of a loaded library in scope', () {
      Map<String, dynamic> function(
        String name,
        int start,
        int? end, {
        bool implicit = false,
        bool abstract = false,
        bool isStatic = false,
        String uri = 'package:app/a.dart',
      }) => {
        'type': '@Function',
        'id': 'f-$name',
        'name': name,
        'static': isStatic,
        'implicit': implicit,
        'abstract': abstract,
        'location': {
          'script': {'type': '@Script', 'id': 's-$uri', 'uri': uri},
          'tokenPos': start,
          'endTokenPos': ?end,
        },
      };

      /// What the check says of a library with [functions] and one class of
      /// [classFunctions], where the VM reports no records.
      Future<coverage.CoverageResult> collect({
        List<Map<String, dynamic>> functions = const [],
        List<Map<String, dynamic>> classFunctions = const [],
        Map<String, dynamic>? superClass,
        Map<String, dynamic>? library,
      }) {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'result': {
            'id': 'iso-1',
            'libraries': [
              {'type': '@Library', 'id': 'l-1', 'uri': 'package:app/a.dart'},
            ],
          },
        };
        vm.handlersWithParams['getObject'] = (params) => {
          'result': switch (params['objectId']) {
            'l-1' =>
              library ??
                  {
                    'type': 'Library',
                    'id': 'l-1',
                    'functions': functions,
                    'classes': [
                      {'type': '@Class', 'id': 'c-1', 'name': 'C'},
                    ],
                  },
            _ => {
              'type': 'Class',
              'id': 'c-1',
              'name': 'C',
              'super': ?superClass,
              'functions': classFunctions,
            },
          },
        };
        return coverage.collectCoverageResult(
          vm.httpUri,
          const ['package:app/'],
          uriMap: const {
            'package:app/a.dart': 'app/lib/a.dart',
            'package:app/a.g.dart': 'app/lib/a.g.dart',
          },
          manifest: const {'app/lib/a.dart'},
        );
      }

      const Map<String, Object> enumClass = {
        'type': '@Class',
        'id': 'classes/192',
        'name': '_Enum',
        'library': {'type': '@Library', 'id': 'core', 'uri': 'dart:core'},
      };

      test('hadFunctions is false for what the VM never counts', () async {
        for (final (String what, Future<coverage.CoverageResult> Function() run)
            in [
              ('constants', collect),
              (
                'the getter of a static constant, a default constructor',
                () => collect(
                  classFunctions: [
                    function('a', 42, 47, implicit: true, isStatic: true),
                    function('C', -1, null),
                  ],
                ),
              ),
              (
                'abstract members',
                () => collect(
                  classFunctions: [function('f', 19, 26, abstract: true)],
                ),
              ),
              (
                'members that forward to noSuchMethod',
                () => collect(classFunctions: [function('f', 26, 26)]),
              ),
              (
                'an enum with a constructor',
                () => collect(
                  superClass: enumClass,
                  classFunctions: [
                    function('C', 21, 36),
                    function('C.named', 40, 60),
                    function('_enumToString', -1, 5),
                  ],
                ),
              ),
              (
                'a function in a part that coverage does not count',
                () => collect(
                  functions: [function('f', 3, 9, uri: 'package:app/a.g.dart')],
                ),
              ),
            ]) {
          final coverage.CoverageResult result = await run();
          expect(result.hadRecords, isFalse, reason: what);
          expect(result.hadMatchingLibrary, isTrue, reason: what);
          expect(result.hadFunctions, isFalse, reason: what);
        }
      });

      test('hadFunctions is true for what the VM counts', () async {
        for (final (String what, Future<coverage.CoverageResult> Function() run)
            in [
              ('a function', () => collect(functions: [function('f', 0, 12)])),
              (
                'a method',
                () => collect(classFunctions: [function('f', 10, 25)]),
              ),
              (
                'a constructor of its own',
                () => collect(classFunctions: [function('C', 10, 25)]),
              ),
              (
                'a method of an enum',
                () => collect(
                  superClass: enumClass,
                  classFunctions: [function('f', 12, 24)],
                ),
              ),
              (
                'a factory of an enum',
                () => collect(
                  superClass: enumClass,
                  classFunctions: [function('C.of', 12, 38, isStatic: true)],
                ),
              ),
            ]) {
          final coverage.CoverageResult result = await run();
          expect(result.hadRecords, isFalse, reason: what);
          expect(result.hadFunctions, isTrue, reason: what);
        }
      });

      test('hadFunctions is true when the VM does not say', () async {
        for (final library in <Map<String, dynamic>>[
          {'type': 'Sentinel', 'kind': 'Expired'},
          {'type': 'Library', 'id': 'l-1'},
          {
            'type': 'Library',
            'id': 'l-1',
            'classes': <Object>[],
            'functions': [
              {'type': '@Function', 'id': 'f-1', 'name': 'f'},
            ],
          },
        ]) {
          final coverage.CoverageResult result = await collect(
            library: library,
          );
          expect(result.hadFunctions, isTrue, reason: '$library');
        }
      });
    });

    test('returns hadMatchingLibrary true when VM lists no isolates', () async {
      vm.handlers['getVM'] = () => {
        'result': {'isolates': const <Object>[]},
      };

      final coverage.CoverageResult result = await coverage
          .collectCoverageResult(vm.httpUri, const ['package:app/']);

      expect(result.hadRecords, isFalse);
      expect(result.hadMatchingLibrary, isTrue);
      expect(calledMethods, ['getVM']);
    });

    test(
      'returns hadMatchingLibrary true when getIsolate omits libraries',
      () async {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'result': {'id': 'iso-1'},
        };

        final coverage.CoverageResult result = await coverage
            .collectCoverageResult(vm.httpUri, const ['package:app/']);

        expect(result.hadRecords, isFalse);
        expect(result.hadMatchingLibrary, isTrue);
      },
    );

    test(
      'raises when getIsolate refuses or returns malformed entries',
      () async {
        vm.handlers['getSourceReport'] = emptyReport;
        vm.handlers['getIsolate'] = () => {
          'error': {'code': 112, 'message': 'isolate exited'},
        };

        await expectLater(
          coverage.collectCoverageResult(vm.httpUri, const ['package:app/']),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              allOf(contains('getIsolate'), contains('isolate exited')),
            ),
          ),
        );

        vm.handlers['getIsolate'] = () => {
          'result': {
            'id': 'iso-1',
            'libraries': [
              {'type': '@Library', 'id': 'l-0', 'uri': 42},
            ],
          },
        };

        await expectLater(
          coverage.collectCoverageResult(vm.httpUri, const ['package:app/']),
          throwsA(isA<TypeError>()),
        );
      },
    );
  });

  group('emptyCoverageNotice', () {
    test('reports one line when no loaded library is in scope', () {
      final String? line = runner.emptyCoverageNotice((
        lcov: '',
        hadRecords: false,
        hadMatchingLibrary: false,
        hadFunctions: false,
      ));
      expect(line, runner.emptyCoverageScopeMessage);
      expect(line, isNot(contains('\n')));
      expect(line, startsWith('flutter_test: '));
    });

    test('says so when the libraries in scope have no functions', () {
      final String? line = runner.emptyCoverageNotice((
        lcov: '',
        hadRecords: false,
        hadMatchingLibrary: true,
        hadFunctions: false,
      ));
      expect(line, runner.noFunctionsToCoverMessage);
      expect(line, isNot(contains('\n')));
      expect(line, startsWith('flutter_test: '));
    });

    test('prints nothing for records, all-ignored, or error cases', () {
      expect(
        runner.emptyCoverageNotice((
          lcov: 'SF:app/lib/a.dart\nDA:1,1\nLF:1\nLH:1\nend_of_record',
          hadRecords: true,
          hadMatchingLibrary: true,
          hadFunctions: true,
        )),
        isNull,
      );
      expect(
        runner.emptyCoverageNotice((
          lcov: '',
          hadRecords: true,
          hadMatchingLibrary: true,
          hadFunctions: true,
        )),
        isNull,
      );
      expect(
        runner.emptyCoverageNotice((
          lcov: '',
          hadRecords: false,
          hadMatchingLibrary: true,
          hadFunctions: true,
        )),
        isNull,
      );
    });
  });

  group('CoverageConnection', () {
    test(
      'connects and warms up with one getVM early, then re-issues getVM on collectCoverage',
      () async {
        final warmUpSeen = Completer<void>();
        vm.onRequest = (method, params) {
          calledMethods.add(method);
          if (method == 'getSourceReport') sourceReportParams.add(params);
          if (method == 'getVM' && !warmUpSeen.isCompleted) {
            warmUpSeen.complete();
          }
        };

        final conn = coverage.CoverageConnection.open(vm.httpUri);
        try {
          await warmUpSeen.future;
          // Early connect issues only one getVM and subscribes to no streams.
          expect(calledMethods, ['getVM']);
          expect(vm.openSockets, 1);

          // Change the isolate list after warm-up so collectCoverage proves it
          // never relies on the stale early getVM response.
          vm.handlers['getVM'] = () => {
            'result': {
              'isolates': [
                {'id': 'iso-fresh'},
              ],
            },
          };

          final String lcov = await coverage.collectCoverage(
            vm.httpUri,
            const [],
            connection: conn,
          );
          expect(
            lcov,
            'SF:/pkg/a.dart\n'
            'FNF:0\n'
            'FNH:0\n'
            'DA:5,1\n'
            'DA:7,0\n'
            'LF:2\n'
            'LH:1\n'
            'end_of_record',
          );
          expect(calledMethods, [
            'getVM',
            'getVM',
            'getSourceReport',
            'getObject',
          ]);
          expect(sourceReportParams.single['isolateId'], 'iso-fresh');
          await vm.waitForAllSocketsClosed();
          expect(vm.openSockets, 0);
        } finally {
          await conn.close();
        }
      },
    );

    test(
      'collectCoverage awaits an in-flight warm-up getVM before issuing fresh getVM',
      () async {
        final warmUpStarted = Completer<void>();
        final releaseWarmUp = Completer<void>();
        var vmCalls = 0;
        vm.asyncHandlers['getVM'] = () async {
          vmCalls++;
          if (vmCalls == 1) {
            warmUpStarted.complete();
            await releaseWarmUp.future;
            return {
              'result': {
                'isolates': [
                  {'id': 'iso-stale'},
                ],
              },
            };
          }
          return {
            'result': {
              'isolates': [
                {'id': 'iso-current'},
              ],
            },
          };
        };

        final conn = coverage.CoverageConnection.open(vm.httpUri);
        try {
          await warmUpStarted.future;
          final Future<String> collection = coverage.collectCoverage(
            vm.httpUri,
            const [],
            connection: conn,
          );
          // Yield a few turns: the second getVM must not run until warm-up finishes.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(calledMethods, ['getVM']);

          releaseWarmUp.complete();
          final String lcov = await collection;
          expect(lcov, contains('SF:/pkg/a.dart'));
          expect(calledMethods, [
            'getVM',
            'getVM',
            'getSourceReport',
            'getObject',
          ]);
          expect(sourceReportParams.single['isolateId'], 'iso-current');
        } finally {
          await conn.close();
        }
      },
    );

    test(
      'early connect failure propagates on collectCoverage and causes no unhandled error if unreached',
      () async {
        // Bind and close an ephemeral port so WebSocket.connect fails fast.
        final HttpServer dead = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final Uri deadUri = Uri.parse('http://127.0.0.1:${dead.port}/');
        await dead.close(force: true);

        final uncaught = <Object>[];
        await runZonedGuarded(
          () async {
            final conn1 = coverage.CoverageConnection.open(deadUri);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            expect(uncaught, isEmpty);

            await expectLater(
              coverage.collectCoverage(deadUri, const [], connection: conn1),
              throwsA(isA<IOException>()),
            );

            // Second connection whose collectCoverage is never reached.
            final conn2 = coverage.CoverageConnection.open(deadUri);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await conn2.close();
          },
          (error, _) => uncaught.add(error),
        );
        expect(uncaught, isEmpty);
      },
    );

    test(
      'warm-up getVM error propagates on collectCoverage, closes socket, and never crashes if unreached',
      () async {
        final warmUpSeen = Completer<void>();
        vm.handlers['getVM'] = () => {
          'error': {'code': 100, 'message': 'warm-up failed'},
        };
        vm.onRequest = (method, params) {
          calledMethods.add(method);
          if (method == 'getVM' && !warmUpSeen.isCompleted) {
            warmUpSeen.complete();
          }
        };

        final uncaught = <Object>[];
        await runZonedGuarded(
          () async {
            final conn1 = coverage.CoverageConnection.open(vm.httpUri);
            await warmUpSeen.future;
            await vm.waitForAllSocketsClosed();
            expect(vm.openSockets, 0);
            await Future<void>.delayed(const Duration(milliseconds: 20));
            expect(uncaught, isEmpty);

            await expectLater(
              coverage.collectCoverage(vm.httpUri, const [], connection: conn1),
              throwsA(
                isA<StateError>().having(
                  (e) => e.message,
                  'message',
                  allOf(contains('getVM'), contains('warm-up failed')),
                ),
              ),
            );
            expect(calledMethods, ['getVM']);

            // Second warm-up failure where collectCoverage is never reached.
            final secondSeen = Completer<void>();
            vm.onRequest = (method, params) {
              if (method == 'getVM' && !secondSeen.isCompleted) {
                secondSeen.complete();
              }
            };
            final conn2 = coverage.CoverageConnection.open(vm.httpUri);
            await secondSeen.future;
            await vm.waitForAllSocketsClosed();
            expect(vm.openSockets, 0);
            await conn2.close();
          },
          (error, _) => uncaught.add(error),
        );
        expect(uncaught, isEmpty);
      },
    );

    test(
      'close cleans up socket cleanly on early exit after warm-up and mid-warm-up',
      () async {
        // Case 1: warm-up completed, then close() called without collectCoverage.
        final warmUpDone = Completer<void>();
        vm.onRequest = (method, params) {
          calledMethods.add(method);
          if (method == 'getVM' && !warmUpDone.isCompleted) {
            warmUpDone.complete();
          }
        };
        final conn1 = coverage.CoverageConnection.open(vm.httpUri);
        await warmUpDone.future;
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(vm.openSockets, 1);
        await conn1.close();
        // Idempotent second close.
        await conn1.close();
        await vm.waitForAllSocketsClosed();
        expect(vm.openSockets, 0);

        // Case 2: warm-up getVM is still in flight when close() is called.
        final inFlightStarted = Completer<void>();
        final neverAnswered = Completer<Map<String, dynamic>>();
        vm.asyncHandlers['getVM'] = () {
          if (!inFlightStarted.isCompleted) inFlightStarted.complete();
          return neverAnswered.future;
        };
        final uncaught = <Object>[];
        await runZonedGuarded(
          () async {
            final conn2 = coverage.CoverageConnection.open(vm.httpUri);
            await inFlightStarted.future;
            expect(vm.openSockets, 1);
            await conn2.close();
            await vm.waitForAllSocketsClosed();
            expect(vm.openSockets, 0);
          },
          (error, _) => uncaught.add(error),
        );
        expect(uncaught, isEmpty);
      },
    );

    test(
      'collectCoverage fails promptly if VM service closes after warm-up',
      () async {
        final warmUpDone = Completer<void>();
        vm.onRequest = (method, params) {
          calledMethods.add(method);
          if (method == 'getVM' && !warmUpDone.isCompleted) {
            warmUpDone.complete();
          }
        };
        final conn = coverage.CoverageConnection.open(vm.httpUri);
        try {
          await warmUpDone.future;
          // Give the warm-up response a moment to arrive before the peer dies.
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await vm.closeAllSockets();
          await vm.waitForAllSocketsClosed();

          await expectLater(
            coverage
                .collectCoverage(vm.httpUri, const [], connection: conn)
                .timeout(const Duration(seconds: 2)),
            throwsA(isA<IOException>()),
          );
        } finally {
          await conn.close();
        }
      },
    );

    test(
      'collectCoverage fails promptly if VM service closes mid-warm-up',
      () async {
        final warmUpSeen = Completer<void>();
        vm.onRequest = (method, params) {
          if (method == 'getVM' && !warmUpSeen.isCompleted) {
            warmUpSeen.complete();
          }
        };
        vm.closeOnRequest = (method) => method == 'getVM';
        final uncaught = <Object>[];
        await runZonedGuarded(
          () async {
            final conn = coverage.CoverageConnection.open(vm.httpUri);
            await warmUpSeen.future;
            await vm.waitForAllSocketsClosed();
            await expectLater(
              coverage
                  .collectCoverage(vm.httpUri, const [], connection: conn)
                  .timeout(const Duration(seconds: 2)),
              throwsA(isA<IOException>()),
            );
          },
          (error, _) => uncaught.add(error),
        );
        expect(uncaught, isEmpty);
      },
    );
  });

  group('--test-randomize-ordering-seed', () {
    Map<String, dynamic> tree() => {
      'type': 'group',
      'setUpAll': {'name': 'setUpAll'},
      'tearDownAll': {'name': 'tearDownAll'},
      'entries': [
        for (var i = 0; i < 12; i++) {'type': 'test', 'name': 't$i'},
        {
          'type': 'group',
          'setUpAll': {'name': 'inner setUpAll'},
          'entries': [
            for (var i = 0; i < 12; i++) {'type': 'test', 'name': 'n$i'},
          ],
        },
      ],
    };

    List<String> names(Map<String, dynamic> group) => [
      for (final e in (group['entries'] as List).cast<Map<String, dynamic>>())
        if (e['type'] == 'group') ...names(e) else e['name'] as String,
    ];

    test('no flag leaves the argument list and the seed untouched', () {
      final runner.SeedArgs r = runner.extractSeed(['--update-goldens']);
      expect(r.seed, isNull);
      expect(r.rest, ['--update-goldens']);
    });

    test('an integer seed is removed and combines with --update-goldens', () {
      final runner.SeedArgs r = runner.extractSeed([
        '--test-randomize-ordering-seed=42',
        '--update-goldens',
      ]);
      expect(r.seed, 42);
      expect(r.rest, ['--update-goldens']);
      expect(
        runner.extractSeed([
          '--test-randomize-ordering-seed=0',
        ]).seed,
        0,
      );
    });

    test('random resolves once to an integer', () {
      var calls = 0;
      final runner.SeedArgs r = runner.extractSeed([
        '--test-randomize-ordering-seed=random',
      ], randomSeed: () => ++calls + 6);
      expect(r.seed, 7);
      expect(calls, 1);
      final runner.SeedArgs real = runner.extractSeed([
        '--test-randomize-ordering-seed=random',
      ]);
      expect(real.seed, isNotNull);
      expect(real.seed, greaterThanOrEqualTo(0));
    });

    test('a bad value names the argument', () {
      for (final bad in [
        '--test-randomize-ordering-seed=-1',
        '--test-randomize-ordering-seed=',
        '--test-randomize-ordering-seed=abc',
        '--test-randomize-ordering-seed=1.5',
        '--test-randomize-ordering-seed=99999999999999999999999',
        '--test-randomize-ordering-seed',
      ]) {
        expect(
          () => runner.extractSeed([bad]),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              allOf(contains(bad), contains('--test-randomize-ordering-seed')),
            ),
          ),
          reason: bad,
        );
      }
    });

    test('an unknown argument still reaches the existing rejection', () {
      final runner.SeedArgs r = runner.extractSeed(['--bogus']);
      expect(
        () => runner.parseUpdateGoldens(r.rest, '/ws'),
        throwsA(isA<FormatException>()),
      );
    });

    test('the same seed gives the same order, every case exactly once', () {
      final List<String> base = names(tree());
      final List<String> a = names(runner.shuffleSuite(tree(), 42));
      final List<String> b = names(runner.shuffleSuite(tree(), 42));
      expect(a, b);
      expect(a.toList()..sort(), base.toList()..sort());
      expect(a, isNot(base));
      expect(
        names(runner.shuffleSuite(tree(), 43)),
        isNot(a),
      );
    });

    test('groups keep their fixtures and nesting', () {
      final Map<String, dynamic> s = runner.shuffleSuite(tree(), 7);
      expect((s['setUpAll'] as Map<String, dynamic>)['name'], 'setUpAll');
      expect(
        (s['tearDownAll'] as Map<String, dynamic>)['name'],
        'tearDownAll',
      );
      final List<Map<String, dynamic>> inner = (s['entries'] as List)
          .cast<Map<String, dynamic>>()
          .where((e) => e['type'] == 'group')
          .toList();
      expect(inner, hasLength(1));
      expect(
        (inner.single['setUpAll'] as Map<String, dynamic>)['name'],
        'inner setUpAll',
      );
      expect(names(inner.single), hasLength(12));
    });

    test('a single case is unaffected', () {
      final Map<String, dynamic> one = {
        'type': 'group',
        'entries': [
          {'type': 'test', 'name': 'only'},
        ],
      };
      expect(names(runner.shuffleSuite(one, 5)), ['only']);
    });

    test('the resolved seed is announced on one line a user can copy', () {
      final String line = runner.seedAnnouncement(1234);
      expect(line, isNot(contains('\n')));
      expect(line, contains('--test-randomize-ordering-seed=1234'));
    });
  });

  group('parseUpdateGoldens', () {
    // The refusal is the reason this is a function rather than three lines in
    // `main`: `bazel test` cannot be made to pass and fail the same target, so
    // the only place the rejected case is reachable as a *passing* assertion
    // is here.

    test('is off with no arguments, whether or not a workspace is set', () {
      expect(runner.parseUpdateGoldens([], null), isFalse);
      expect(runner.parseUpdateGoldens([], '/ws'), isFalse);
    });

    test('is on under `bazel run`, which sets BUILD_WORKSPACE_DIRECTORY', () {
      expect(runner.parseUpdateGoldens(['--update-goldens'], '/ws'), isTrue);
    });

    test('refuses under `bazel test`, where there is no source tree to write '
        'to — a golden regenerated into the sandbox would report success and '
        'change nothing', () {
      expect(
        () => runner.parseUpdateGoldens(['--update-goldens'], null),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('bazel run'), contains('--update-goldens')),
          ),
        ),
      );
      expect(
        () => runner.parseUpdateGoldens(['--update-goldens'], ''),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects an unrecognised argument rather than ignoring it, so a '
        'mistyped flag cannot report a green run that regenerated nothing', () {
      expect(
        () => runner.parseUpdateGoldens(['--update-golden'], '/ws'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('--update-golden'),
          ),
        ),
      );
    });

    test('accepts --update-goldens with --debug', () {
      expect(
        runner.parseUpdateGoldens(['--update-goldens', '--debug'], '/ws'),
        isTrue,
      );
      expect(runner.parseDebug(['--update-goldens', '--debug'], '/ws'), isTrue);
    });
  });

  group('parseDebug', () {
    test('is off with no arguments, whether or not a workspace is set', () {
      expect(runner.parseDebug([], null), isFalse);
      expect(runner.parseDebug([], '/ws'), isFalse);
    });

    test('is on under `bazel run`, which sets BUILD_WORKSPACE_DIRECTORY', () {
      expect(runner.parseDebug(['--debug'], '/ws'), isTrue);
    });

    test('refuses under `bazel test`, where no person can attach', () {
      for (final String? workspace in [null, '']) {
        expect(
          () => runner.parseDebug(['--debug'], workspace),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('--debug waits for a person; use bazel run'),
            ),
          ),
        );
      }
    });

    test('rejects an unrecognised argument', () {
      expect(
        () => runner.parseDebug(['--bogus'], '/ws'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('--bogus'),
          ),
        ),
      );
    });
  });

  group('debug support', () {
    test('the printed VM service line is the one IDEs read', () {
      expect(
        support.vmServiceListeningLine(
          Uri.parse('http://127.0.0.1:52345/AbC=/'),
        ),
        'The Dart VM service is listening on http://127.0.0.1:52345/AbC=/',
      );
    });

    test('the initial message can switch off every timeout', () {
      final Map<String, Object?> message = runner.buildInitialMessage(
        testPath: 'test/widget_test.dart',
        metadata: support.defaultSuiteMetadata('none', const {}),
        platform: const {},
        noRetry: false,
        ignoreTimeouts: true,
      );
      expect(message['ignoreTimeouts'], isTrue);
      expect(
        runner.buildInitialMessage(
          testPath: 'test/widget_test.dart',
          metadata: support.defaultSuiteMetadata('none', const {}),
          platform: const {},
          noRetry: false,
        )['ignoreTimeouts'],
        isFalse,
      );
    });

    test('a debug run ignores sharding so every case runs', () {
      const env = {'TEST_TOTAL_SHARDS': '4', 'TEST_SHARD_INDEX': '2'};
      final all = TestSelection.fromEnvironment(env, allShards: true);
      expect(all.totalShards, 1);
      expect(all.shardIndex, 0);
      final sharded = TestSelection.fromEnvironment(env);
      expect(sharded.totalShards, 4);
      expect(sharded.shardIndex, 2);
    });
  });

  group('copyCustomComparatorFailures', () {
    test(
      'copies failures beside the test file into TEST_UNDECLARED_OUTPUTS_DIR '
      'where Bazel archives them',
      () {
        final Directory root = Directory.systemTemp.createTempSync(
          'custom_golden_failures_',
        );
        try {
          final runfilesTestDir = Directory(
            '${root.path}/runfiles/test',
          )..createSync(recursive: true);
          final testFile = File('${runfilesTestDir.path}/golden_test.dart');
          final sourceFailures = Directory(
            '${runfilesTestDir.path}/failures',
          )..createSync(recursive: true);
          File(
            '${sourceFailures.path}/golden_masterImage.png',
          ).writeAsBytesSync(<int>[1, 2, 3]);
          final outputs = Directory('${root.path}/outputs')
            ..createSync(recursive: true);

          runner.copyCustomComparatorFailures(testFile.path, outputs.path);

          expect(
            File(
              '${outputs.path}/failures/golden_masterImage.png',
            ).readAsBytesSync(),
            <int>[1, 2, 3],
          );
        } finally {
          root.deleteSync(recursive: true);
        }
      },
    );

    test('leaves outputs alone when no failures directory was written', () {
      final Directory root = Directory.systemTemp.createTempSync(
        'custom_golden_no_failures_',
      );
      try {
        final outputs = Directory('${root.path}/outputs')
          ..createSync(recursive: true);
        final testFile = File('${root.path}/test/golden_test.dart');

        runner.copyCustomComparatorFailures(testFile.path, outputs.path);

        expect(Directory('${outputs.path}/failures').existsSync(), isFalse);
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('does nothing without TEST_UNDECLARED_OUTPUTS_DIR', () {
      final Directory root = Directory.systemTemp.createTempSync(
        'custom_golden_no_outputs_',
      );
      try {
        final sourceFailures = Directory(
          '${root.path}/test/failures',
        )..createSync(recursive: true);
        File(
          '${sourceFailures.path}/golden_masterImage.png',
        ).writeAsBytesSync(<int>[1]);
        final testFile = File('${root.path}/test/golden_test.dart');

        runner.copyCustomComparatorFailures(testFile.path, null);
        runner.copyCustomComparatorFailures(testFile.path, '');

        expect(sourceFailures.existsSync(), isTrue);
      } finally {
        root.deleteSync(recursive: true);
      }
    });
  });

  group('suiteTimeout', () {
    test('is Bazel\'s TEST_TIMEOUT, not package:test\'s 30 seconds', () {
      expect(support.suiteTimeout('300'), {
        'duration': const Duration(seconds: 300).inMicroseconds,
        'scaleFactor': null,
      });
    });

    test('is never none under Bazel, so a test\'s own timeout still fires', () {
      // `Timeout.merge` lets `none` on either side win.
      expect(support.suiteTimeout('60'), isNot('none'));
    });

    test('is none outside bazel test, where there is no limit to state', () {
      expect(support.suiteTimeout(null), 'none');
      expect(support.suiteTimeout(''), 'none');
    });
  });

  group('testCeiling', () {
    test("derives the wedged-test backstop from Bazel's TEST_TIMEOUT, so a "
        'test given --test_timeout=1200 runs its full length', () {
      expect(support.testCeiling('1200').inSeconds, greaterThan(600));
    });

    test('stays inside the Bazel budget, so a wedged test is reported here '
        'rather than killed from outside with no diagnostic', () {
      expect(support.testCeiling('1200').inSeconds, lessThan(1200));
      expect(support.testCeiling('60').inSeconds, lessThan(60));
    });

    test('falls back to five minutes with no TEST_TIMEOUT — a direct run '
        'outside `bazel test` has no budget to derive one from', () {
      expect(support.testCeiling(null), const Duration(minutes: 5));
      expect(support.testCeiling(''), const Duration(minutes: 5));
      expect(support.testCeiling('not-a-number'), const Duration(minutes: 5));
      expect(support.testCeiling('0'), const Duration(minutes: 5));
    });
  });

  group('coverageBound', () {
    Duration bound(String? t, int elapsedSeconds) =>
        support.coverageBound(t, Duration(seconds: elapsedSeconds));

    test('is the whole ceiling at zero elapsed', () {
      expect(bound('1200', 0), support.testCeiling('1200'));
      expect(bound('1200', 0).inSeconds, 1140);
    });

    test('is the ceiling minus the elapsed time', () {
      expect(bound('1200', 1100), const Duration(seconds: 40));
      expect(bound('1200', 600), const Duration(seconds: 540));
      expect(bound('1200', 600), lessThan(support.testCeiling('1200')));
    });

    test('is one second once the budget is used up', () {
      const one = Duration(seconds: 1);
      expect(bound('1200', 1140), one);
      expect(bound('1200', 5000), one);
    });

    test('falls back to five minutes without a usable TEST_TIMEOUT', () {
      for (final String? t in [null, '', 'not-a-number', '0']) {
        expect(bound(t, 0), const Duration(minutes: 5), reason: '$t');
      }
    });

    test('subtracts the elapsed time exactly', () {
      expect(
        bound('1200', 200) - bound('1200', 300),
        const Duration(seconds: 100),
      );
    });
  });

  group('cleanupQuietly', () {
    test('runs the action and swallows a filesystem race', () {
      var ran = false;
      support.cleanupQuietly(() {
        ran = true;
        throw const FileSystemException('gone', '/tmp/flutter_test_x.dill');
      });
      expect(ran, isTrue);
    });

    test('lets a bug in the cleanup itself propagate', () {
      expect(
        () => support.cleanupQuietly(() => throw StateError('bug')),
        throwsStateError,
      );
    });

    test('deletes a real temp file', () {
      final Directory tmpDir = Directory.systemTemp.createTempSync(
        'cleanup_test_',
      );
      try {
        final file = File('${tmpDir.path}/x.dill')..writeAsStringSync('dill');
        support.cleanupQuietly(file.deleteSync);
        expect(file.existsSync(), isFalse);
      } finally {
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      }
    });
  });

  group('teardownQuietly', () {
    test('swallows a peer-gone I/O race and an already-closed race', () async {
      final ran = <String>[];
      await expectLater(
        support.teardownQuietly(() async {
          ran.add('io');
          throw const FileSystemException('connection reset');
        }),
        completes,
      );
      await expectLater(
        support.teardownQuietly(
          () => Future<void>.sync(() {
            ran.add('state');
            throw StateError('closed');
          }),
        ),
        completes,
      );
      // Each step really ran and threw; the race was swallowed, not skipped.
      expect(ran, ['io', 'state']);
    });

    test('lets an unexpected teardown error propagate', () async {
      await expectLater(
        support.teardownQuietly(() async => throw ArgumentError('bug')),
        throwsArgumentError,
      );
    });
  });

  group('combineDillFiles', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('combine_dill_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    File writeBytes(String name, List<int> bytes) {
      return File('${tmpDir.path}/$name')..writeAsBytesSync(bytes);
    }

    test(
      'concatenates delta then base byte-for-byte including non-UTF8 bytes',
      () {
        const deltaBytes = <int>[
          0x00,
          0xFF,
          0x80,
          0xFE,
          0x90,
          0xAB,
          0x0D,
          0x0A,
        ];
        const baseBytes = <int>[0xC3, 0x28, 0xFF, 0x00, 0x7F, 0x81, 0xEF];
        final File deltaFile = writeBytes('delta.dill', deltaBytes);
        final File baseFile = writeBytes('base.dill', baseBytes);
        final outFile = File('${tmpDir.path}/combined.dill');

        runner.combineDillFiles([deltaFile.path, baseFile.path], outFile);

        expect(outFile.readAsBytesSync(), [...deltaBytes, ...baseBytes]);
      },
    );

    test('concatenates entry, part, and base in order', () {
      final File entryFile = writeBytes('entry.dill', const [1, 2]);
      final File partFile = writeBytes('shared.part', const [3, 4, 5]);
      final File baseFile = writeBytes('base.dill', const [6, 7]);
      final outFile = File('${tmpDir.path}/three.dill');

      runner.combineDillFiles([
        entryFile.path,
        partFile.path,
        baseFile.path,
      ], outFile);

      expect(outFile.readAsBytesSync(), const [1, 2, 3, 4, 5, 6, 7]);
    });

    test('streams multi-chunk files preserving every byte in order', () {
      final deltaBytes = Uint8List(320 * 1024 + 17);
      for (var i = 0; i < deltaBytes.length; i++) {
        deltaBytes[i] = (i * 31 + (i >> 8)) & 0xFF;
      }
      final baseBytes = Uint8List(400 * 1024 + 29);
      for (var i = 0; i < baseBytes.length; i++) {
        baseBytes[i] = ((i * 17) ^ (i >> 7) ^ 0xA5) & 0xFF;
      }
      final File deltaFile = writeBytes('large_delta.dill', deltaBytes);
      final File baseFile = writeBytes('large_base.dill', baseBytes);
      final outFile = File('${tmpDir.path}/large_combined.dill');

      runner.combineDillFiles([deltaFile.path, baseFile.path], outFile);

      final Uint8List actual = outFile.readAsBytesSync();
      expect(actual.length, deltaBytes.length + baseBytes.length);
      expect(actual.sublist(0, deltaBytes.length), deltaBytes);
      expect(actual.sublist(deltaBytes.length), baseBytes);
    });

    test('handles empty delta and empty base edge cases', () {
      final File emptyFile = writeBytes('empty.dill', const []);
      final File nonEmptyFile = writeBytes('non_empty.dill', const [
        1,
        2,
        3,
        4,
      ]);

      final outEmptyDelta = File('${tmpDir.path}/empty_delta.dill');
      runner.combineDillFiles([
        emptyFile.path,
        nonEmptyFile.path,
      ], outEmptyDelta);
      expect(outEmptyDelta.readAsBytesSync(), const [1, 2, 3, 4]);

      final outEmptyBase = File('${tmpDir.path}/empty_base.dill');
      runner.combineDillFiles([
        nonEmptyFile.path,
        emptyFile.path,
      ], outEmptyBase);
      expect(outEmptyBase.readAsBytesSync(), const [1, 2, 3, 4]);

      final outBothEmpty = File('${tmpDir.path}/both_empty.dill');
      runner.combineDillFiles([emptyFile.path, emptyFile.path], outBothEmpty);
      expect(outBothEmpty.existsSync(), isTrue);
      expect(outBothEmpty.readAsBytesSync(), isEmpty);
    });

    test('throws on missing delta without leaving a partial output file', () {
      final File baseFile = writeBytes('base.dill', const [1, 2, 3]);
      final outFile = File('${tmpDir.path}/out_missing_delta.dill');

      expect(
        () => runner.combineDillFiles([
          '${tmpDir.path}/missing_delta.dill',
          baseFile.path,
        ], outFile),
        throwsA(isA<FileSystemException>()),
      );
      expect(outFile.existsSync(), isFalse);
    });

    test('throws on missing part without leaving partial entry bytes', () {
      final File entryFile = writeBytes('entry.dill', const [1, 2, 3]);
      final File baseFile = writeBytes('base.dill', const [4, 5, 6]);
      final outFile = File('${tmpDir.path}/out_missing_part.dill');

      expect(
        () => runner.combineDillFiles([
          entryFile.path,
          '${tmpDir.path}/missing.part',
          baseFile.path,
        ], outFile),
        throwsA(isA<FileSystemException>()),
      );
      expect(outFile.existsSync(), isFalse);
    });

    test(
      'throws on missing base without leaving partial delta bytes behind',
      () {
        final deltaBytes = Uint8List(128 * 1024)
          ..fillRange(0, 128 * 1024, 0x5A);
        final File deltaFile = writeBytes('delta.dill', deltaBytes);
        final outFile = File('${tmpDir.path}/out_missing_base.dill');

        expect(
          () => runner.combineDillFiles([
            deltaFile.path,
            '${tmpDir.path}/missing_base.dill',
          ], outFile),
          throwsA(isA<FileSystemException>()),
        );
        expect(outFile.existsSync(), isFalse);
      },
    );
  });

  group('resolveDillInputs', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('resolve_dill_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    File writeBytes(String name, List<int> bytes) {
      return File('${tmpDir.path}/$name')..writeAsBytesSync(bytes);
    }

    runner.FlutterTestRun makeRun({
      required String dill,
      String? part,
      String? baseDill,
      String? snapshotDir,
    }) => runner.FlutterTestRun(
      tester: '/tester',
      icu: '/icu',
      dill: dill,
      part: part,
      baseDill: baseDill,
      snapshotDir: snapshotDir,
      assetsDir: '/assets',
      testPath: 'test/a_test.dart',
      testFile: '/test/a_test.dart',
      workingDirectory: '/work',
      coverageOutput: null,
      coverageLibraries: const [],
      updateGoldens: false,
      seed: null,
      selection: TestSelection(),
      libraryTags: const {},
      xmlOutput: null,
      impeller: false,
    );

    test('snapshot mode still joins a non-empty part after entry', () {
      final File entry = writeBytes('entry.dill', const [1]);
      final File part = writeBytes('shared.part', const [2]);
      final File base = writeBytes('base.dill', const [3]);

      expect(
        runner.resolveDillInputs(
          makeRun(
            dill: entry.path,
            part: part.path,
            baseDill: base.path,
            snapshotDir: '/snap',
          ),
        ),
        [entry.path, part.path],
      );
    });

    test('snapshot mode skips an empty part', () {
      final File entry = writeBytes('entry.dill', const [1]);
      final File part = writeBytes('empty.part', const []);

      expect(
        runner.resolveDillInputs(
          makeRun(dill: entry.path, part: part.path, snapshotDir: '/snap'),
        ),
        [entry.path],
      );
    });

    test('no snapshot mode joins entry, non-empty part, then base', () {
      final File entry = writeBytes('entry.dill', const [1]);
      final File part = writeBytes('shared.part', const [2]);
      final File base = writeBytes('base.dill', const [3]);

      expect(
        runner.resolveDillInputs(
          makeRun(dill: entry.path, part: part.path, baseDill: base.path),
        ),
        [entry.path, part.path, base.path],
      );
    });
  });

  group('layOutTestFiles', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('layout_test_files_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('leaves out FLUTTER_TEST_PART and FLUTTER_TEST_BASE_DILL', () {
      final keepFile = File('${tmpDir.path}/keep.txt')
        ..writeAsStringSync('keep');
      final partFile = File('${tmpDir.path}/shared.part')
        ..writeAsStringSync('part');
      final baseFile = File('${tmpDir.path}/base.dill')
        ..writeAsStringSync('base');
      final manifest = File('${tmpDir.path}/MANIFEST')
        ..writeAsStringSync(
          '_main/keep.txt ${keepFile.path}\n'
          '_main/shared.part ${partFile.path}\n'
          '_main/base.dill ${baseFile.path}\n',
        );
      final outTmp = Directory('${tmpDir.path}/tmp')..createSync();

      final Directory? laidOut = runner.layOutTestFiles({
        'RUNFILES_MANIFEST_FILE': manifest.path,
        'TEST_WORKSPACE': '_main',
        'TEST_TMPDIR': outTmp.path,
        'FLUTTER_TEST_PART': '_main/shared.part',
        'FLUTTER_TEST_BASE_DILL': '_main/base.dill',
      });
      expect(laidOut, isNotNull);
      addTearDown(() {
        if (laidOut!.existsSync()) laidOut.deleteSync(recursive: true);
      });

      expect(File('${laidOut!.path}/keep.txt').existsSync(), isTrue);
      expect(File('${laidOut.path}/shared.part').existsSync(), isFalse);
      expect(File('${laidOut.path}/base.dill').existsSync(), isFalse);
    });
  });

  group('runOnce', () {
    late Directory tmpDir;
    late Directory runTmpDir;
    late File entryFile;
    late File partFile;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('run_once_test_');
      runTmpDir = Directory('${tmpDir.path}/tmp')..createSync();
      entryFile = File('${tmpDir.path}/entry.dill')
        ..writeAsBytesSync(const [1, 2]);
      partFile = File('${tmpDir.path}/shared.part')
        ..writeAsBytesSync(const [3, 4]);
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    runner.FlutterTestRun makeRun({
      String? part,
      bool debug = false,
    }) => runner.FlutterTestRun(
      tester: '/tester',
      icu: '/icu',
      dill: entryFile.path,
      part: part,
      snapshotDir: '/snap',
      assetsDir: '/assets',
      testPath: 'test/a_test.dart',
      testFile: '${tmpDir.path}/test/a_test.dart',
      workingDirectory: tmpDir.path,
      coverageOutput: null,
      coverageLibraries: const [],
      updateGoldens: false,
      debug: debug,
      seed: null,
      selection: TestSelection(),
      libraryTags: const {},
      xmlOutput: null,
      impeller: false,
    );

    test(
      'deletes the joined temp dill when binding the harness fails',
      () async {
        await expectLater(
          runner.runOnce(
            makeRun(part: partFile.path),
            environment: {'TEST_TMPDIR': runTmpDir.path},
            bindHarness: () => throw const SocketException('bind failed'),
            isWindows: false,
          ),
          throwsA(isA<SocketException>()),
        );
        expect(runTmpDir.listSync(), isEmpty);
      },
    );

    test('deletes the joined temp dill when watching signals fails', () async {
      await expectLater(
        runner.runOnce(
          makeRun(part: partFile.path, debug: true),
          environment: {'TEST_TMPDIR': runTmpDir.path},
          bindHarness: () async {},
          watchSignal: (_) => throw const SignalException('watch failed'),
          isWindows: false,
        ),
        throwsA(isA<SignalException>()),
      );
      expect(runTmpDir.listSync(), isEmpty);
    });

    test(
      'kills the tester, deletes the joined dill, and exits 130 on SIGINT in debug',
      () async {
        final sigint = StreamController<ProcessSignal>();
        final sigterm = StreamController<ProcessSignal>();
        final done = Completer<int>();
        final runStarted = Completer<String>();
        final exitCodes = <int>[];
        var killed = false;
        String? activeDill;
        bool? killedAtExit;
        bool? dillExistsAtExit;
        addTearDown(() async {
          await sigint.close();
          await sigterm.close();
        });

        final Future<int> runFuture = runner.runOnce(
          makeRun(part: partFile.path, debug: true),
          environment: {'TEST_TMPDIR': runTmpDir.path},
          bindHarness: () async {},
          runHarness: (effectiveDill) {
            activeDill = effectiveDill;
            runStarted.complete(effectiveDill);
            return done.future;
          },
          watchSignal: (signal) =>
              signal == ProcessSignal.sigint ? sigint.stream : sigterm.stream,
          killTester: () => killed = true,
          exitProcess: (code) {
            killedAtExit = killed;
            dillExistsAtExit = File(activeDill!).existsSync();
            exitCodes.add(code);
            if (!done.isCompleted) done.complete(code);
          },
          isWindows: false,
        );

        final String effectiveDill = await runStarted.future;
        expect(File(effectiveDill).existsSync(), isTrue);

        sigint.add(ProcessSignal.sigint);
        await runFuture;

        expect(killed, isTrue);
        expect(killedAtExit, isTrue);
        expect(dillExistsAtExit, isFalse);
        expect(exitCodes, [130]);
        expect(File(effectiveDill).existsSync(), isFalse);
        expect(runTmpDir.listSync(), isEmpty);
      },
    );

    test(
      'kills the tester, deletes the joined dill, and exits 143 on SIGTERM in debug',
      () async {
        final sigterm = StreamController<ProcessSignal>();
        final done = Completer<int>();
        final runStarted = Completer<String>();
        final watched = <ProcessSignal>[];
        final exitCodes = <int>[];
        var killed = false;
        String? activeDill;
        bool? killedAtExit;
        bool? dillExistsAtExit;
        addTearDown(sigterm.close);

        final Future<int> runFuture = runner.runOnce(
          makeRun(part: partFile.path, debug: true),
          environment: {'TEST_TMPDIR': runTmpDir.path},
          bindHarness: () async {},
          runHarness: (effectiveDill) {
            activeDill = effectiveDill;
            runStarted.complete(effectiveDill);
            return done.future;
          },
          watchSignal: (signal) {
            watched.add(signal);
            return signal == ProcessSignal.sigterm
                ? sigterm.stream
                : const Stream<ProcessSignal>.empty();
          },
          killTester: () => killed = true,
          exitProcess: (code) {
            killedAtExit = killed;
            dillExistsAtExit = File(activeDill!).existsSync();
            exitCodes.add(code);
            if (!done.isCompleted) done.complete(code);
          },
          isWindows: false,
        );

        final String effectiveDill = await runStarted.future;
        expect(File(effectiveDill).existsSync(), isTrue);
        expect(watched, [ProcessSignal.sigint, ProcessSignal.sigterm]);

        sigterm.add(ProcessSignal.sigterm);
        await runFuture;

        expect(killed, isTrue);
        expect(killedAtExit, isTrue);
        expect(dillExistsAtExit, isFalse);
        expect(exitCodes, [143]);
        expect(File(effectiveDill).existsSync(), isFalse);
        expect(runTmpDir.listSync(), isEmpty);
      },
    );

    test('does not watch SIGTERM on Windows', () async {
      final watched = <ProcessSignal>[];

      final int code = await runner.runOnce(
        makeRun(part: partFile.path, debug: true),
        environment: {'TEST_TMPDIR': runTmpDir.path},
        bindHarness: () async {},
        runHarness: (_) async => 0,
        watchSignal: (signal) {
          watched.add(signal);
          return const Stream<ProcessSignal>.empty();
        },
        isWindows: true,
      );

      expect(code, 0);
      expect(watched, [ProcessSignal.sigint]);
      expect(runTmpDir.listSync(), isEmpty);
    });

    test(
      'does not watch signals on a normal run with a joined dill',
      () async {
        final watched = <ProcessSignal>[];

        final int code = await runner.runOnce(
          makeRun(part: partFile.path),
          environment: {'TEST_TMPDIR': runTmpDir.path},
          bindHarness: () async {},
          runHarness: (_) async => 0,
          watchSignal: (signal) {
            watched.add(signal);
            return const Stream<ProcessSignal>.empty();
          },
          isWindows: false,
        );

        expect(code, 0);
        expect(watched, isEmpty);
      },
    );
  });

  group('testRunFailed', () {
    test(
      'passes on executed or skipped tests and empty narrowing selection, '
      'fails on failures, suite errors, or zero discovered tests',
      () {
        expect(
          runner.testRunFailed(
            passed: 2,
            failed: 0,
            skipped: 0,
            suiteError: false,
          ),
          isFalse,
        );
        expect(
          runner.testRunFailed(
            passed: 0,
            failed: 0,
            skipped: 1,
            suiteError: false,
          ),
          isFalse,
        );
        expect(
          runner.testRunFailed(
            passed: 0,
            failed: 0,
            skipped: 0,
            suiteError: false,
            emptySelection: true,
          ),
          isFalse,
        );
        expect(
          runner.testRunFailed(
            passed: 0,
            failed: 0,
            skipped: 0,
            suiteError: false,
          ),
          isTrue,
        );
        expect(
          runner.testRunFailed(
            passed: 2,
            failed: 1,
            skipped: 0,
            suiteError: false,
          ),
          isTrue,
        );
        expect(
          runner.testRunFailed(
            passed: 2,
            failed: 0,
            skipped: 0,
            suiteError: true,
          ),
          isTrue,
        );
      },
    );
  });

  group('buildTesterCommand', () {
    test('omits snapshot flags when snapshotDir is null', () {
      final List<String> cmd = runner.buildTesterCommand(
        tester: '/path/to/flutter_tester',
        icu: '/path/to/icudtl.dat',
        assetsDir: '/path/to/flutter_assets',
        dill: '/path/to/test.dill',
        enableVmService: false,
        impeller: false,
      );
      expect(cmd.first, '/path/to/flutter_tester');
      expect(cmd.last, '/path/to/test.dill');
      expect(cmd, contains('--disable-vm-service'));
      expect(cmd, contains('--enable-software-rendering'));
      expect(cmd, contains('--skia-deterministic-rendering'));
      expect(cmd, contains('--flutter-assets-dir=/path/to/flutter_assets'));
      expect(
        cmd.where((a) => a.startsWith('--snapshot-asset-path=')),
        isEmpty,
      );
      expect(cmd.where((a) => a.startsWith('--vm-snapshot-')), isEmpty);
      expect(cmd.where((a) => a.startsWith('--isolate-snapshot-')), isEmpty);
    });

    test('passes the core snapshot for both VM and isolate flags', () {
      final List<String> cmd = runner.buildTesterCommand(
        tester: '/path/to/flutter_tester',
        icu: '/path/to/icudtl.dat',
        assetsDir: null,
        dill: '/path/to/test.dill',
        snapshotDir: '/path/to/snapshot_dir',
        enableVmService: true,
        impeller: true,
      );
      expect(cmd.first, '/path/to/flutter_tester');
      expect(cmd.last, '/path/to/test.dill');
      expect(
        cmd,
        containsAllInOrder([
          '--snapshot-asset-path=/path/to/snapshot_dir',
          '--vm-snapshot-data=vm_snapshot_data.bin',
          '--vm-snapshot-instr=vm_snapshot_instructions.bin',
          '--isolate-snapshot-data=vm_snapshot_data.bin',
          '--isolate-snapshot-instr=vm_snapshot_instructions.bin',
          '--vm-service-port=0',
        ]),
      );
      expect(cmd, contains('--enable-impeller'));
      expect(cmd.where((a) => a.startsWith('--flutter-assets-dir=')), isEmpty);
    });

    test('passes no Dart VM flag for branch coverage', () {
      final List<String> cmd = runner.buildTesterCommand(
        tester: '/path/to/flutter_tester',
        icu: '/path/to/icudtl.dat',
        assetsDir: null,
        dill: '/path/to/test.dill',
        enableVmService: true,
        impeller: false,
      );
      expect(
        cmd.where(
          (a) => a.startsWith('--dart-flags') || a.contains('branch-coverage'),
        ),
        isEmpty,
      );
    });

    test('debug starts the VM service paused, and off keeps the old flags', () {
      List<String> command({required bool debug}) => runner.buildTesterCommand(
        tester: '/path/to/flutter_tester',
        icu: '/path/to/icudtl.dat',
        assetsDir: null,
        dill: '/path/to/test.dill',
        enableVmService: debug,
        impeller: false,
        debug: debug,
      );
      final List<String> normal = command(debug: false);
      expect(normal, contains('--disable-vm-service'));
      expect(normal, isNot(contains('--start-paused')));
      final List<String> debug = command(debug: true);
      expect(debug, contains('--vm-service-port=0'));
      expect(debug, contains('--start-paused'));
      expect(debug, isNot(contains('--disable-vm-service')));
    });

    test('samples the CPU only when the VM service is on', () {
      List<String> command({required bool service, required bool debug}) =>
          runner.buildTesterCommand(
            tester: '/path/to/flutter_tester',
            icu: '/path/to/icudtl.dat',
            assetsDir: null,
            dill: '/path/to/test.dill',
            enableVmService: service,
            impeller: false,
            debug: debug,
          );
      const flag = '--enable-dart-profiling';
      final List<String> plain = command(service: false, debug: false);
      expect(plain, isNot(contains(flag)));
      final List<String> coverage = command(service: true, debug: false);
      expect(coverage, contains(flag));
      final List<String> debug = command(service: true, debug: true);
      expect(debug, contains(flag));
    });

    test(
      'debug also pauses a coverage run that already starts the service',
      () {
        final List<String> cmd = runner.buildTesterCommand(
          tester: '/path/to/flutter_tester',
          icu: '/path/to/icudtl.dat',
          assetsDir: null,
          dill: '/path/to/test.dill',
          enableVmService: true,
          impeller: false,
          debug: true,
        );
        expect(cmd, contains('--vm-service-port=0'));
        expect(cmd, contains('--start-paused'));
        expect(cmd.where((a) => a == '--vm-service-port=0'), hasLength(1));
      },
    );

    test('passes isolate files of their own (Flutter 3.44)', () {
      final List<String> cmd = runner.buildTesterCommand(
        tester: '/path/to/flutter_tester',
        icu: '/path/to/icudtl.dat',
        assetsDir: null,
        dill: '/path/to/test.dill',
        snapshotDir: '/path/to/snapshot_dir',
        snapshotFiles: splitCoreSnapshot,
        enableVmService: false,
        impeller: false,
      );
      expect(
        cmd.sublist(1, 6),
        [
          '--snapshot-asset-path=/path/to/snapshot_dir',
          '--vm-snapshot-data=vm_snapshot_data.bin',
          '--vm-snapshot-instr=vm_snapshot_instructions.bin',
          '--isolate-snapshot-data=isolate_snapshot_data.bin',
          '--isolate-snapshot-instr=isolate_snapshot_instructions.bin',
        ],
      );
    });
  });

  group('RetryAttempts', () {
    support.TestFailureSummary failure(String message) =>
        support.TestFailureSummary(
          message: message,
          type: 'TestFailure',
          stackChain: '',
        );

    test('a case failing once with retry: 2 passes on its second attempt', () {
      final lines = <String>[];
      final attempts = runner.RetryAttempts(
        reportName: 'flaky case',
        retry: 2,
        log: lines.add,
      );
      attempts.onStateChange('running', 'success');
      attempts.noteFailure(failure('first attempt failed'));
      attempts.onStateChange('complete', 'failure');
      attempts.onStateChange('running', 'success');
      attempts.onStateChange('complete', 'success');

      expect(attempts.attempts, 2);
      expect(lines, ['flutter_test: flaky case: attempt 2 of 3']);
      expect(attempts.failure, isNull);
    });

    test(
      'a case that always fails runs three times and keeps only the last '
      'failure',
      () {
        final lines = <String>[];
        final attempts = runner.RetryAttempts(
          reportName: 'always fails',
          retry: 2,
          log: lines.add,
        );
        for (var i = 1; i <= 3; i++) {
          attempts.onStateChange('running', 'success');
          attempts.noteFailure(failure('attempt $i failed'));
          attempts.onStateChange('complete', 'failure');
        }

        expect(attempts.attempts, 3);
        expect(lines, [
          'flutter_test: always fails: attempt 2 of 3',
          'flutter_test: always fails: attempt 3 of 3',
        ]);
        expect(attempts.failure?.message, 'attempt 3 failed');
      },
    );

    test('noRetry is carried in the initial handshake', () {
      final Map<String, Object?> metadata = support.defaultSuiteMetadata(
        'none',
        const {},
      );
      expect(
        runner.buildInitialMessage(
          testPath: 'test/widget_test.dart',
          metadata: metadata,
          platform: const {},
          noRetry: false,
        )['noRetry'],
        isFalse,
      );
      expect(
        runner.buildInitialMessage(
          testPath: 'test/widget_test.dart',
          metadata: metadata,
          platform: const {},
          noRetry: true,
        )['noRetry'],
        isTrue,
      );
    });
  });
}
