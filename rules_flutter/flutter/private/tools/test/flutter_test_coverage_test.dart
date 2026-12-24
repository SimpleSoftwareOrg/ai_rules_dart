import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../flutter_test_coverage.dart';

Map<String, dynamic> _report({
  required List<String> scripts,
  required List<Map<String, dynamic>> ranges,
}) => {
  'scripts': [
    for (var i = 0; i < scripts.length; i++)
      {'id': 'script-$i', 'uri': scripts[i]},
  ],
  'ranges': ranges,
};

void main() {
  group('parseIgnoredLines', () {
    test('parses inline and standalone ignore-line directives', () {
      final List<IgnoredLineRange>? ranges = parseIgnoredLines('a.dart', const [
        'int f(int n) {',
        '  if (n < 0) {',
        '    return -1; // coverage:ignore-line',
        '  }',
        '  // coverage:ignore-line',
        '  return n; //coverage:ignore-line reason',
        '}',
      ]);
      expect(ranges, [
        (start: 3, end: 3),
        (start: 5, end: 5),
        (start: 6, end: 6),
      ]);
    });

    test('handles CRLF line endings cleanly', () {
      final List<IgnoredLineRange>? ranges = parseIgnoredLines('crlf.dart', [
        'int f(int n) {\r',
        '  // coverage:ignore-start\r',
        '  return -1;\r',
        '  // coverage:ignore-end\r',
        '  return n; // coverage:ignore-line\r',
        '}\r',
      ]);
      expect(ranges, [(start: 2, end: 4), (start: 5, end: 5)]);
    });

    test('parses inclusive ignore-start/ignore-end blocks', () {
      final List<IgnoredLineRange>? ranges = parseIgnoredLines('a.dart', const [
        'int f(int n) {',
        '  // coverage:ignore-start',
        '  if (n < 0) {',
        '    return -1;',
        '  }',
        '  // coverage:ignore-end',
        '  return n;',
        '  // coverage:ignore-start',
        '  return 0;',
        '  // coverage:ignore-end',
        '}',
      ]);
      expect(ranges, [
        (start: 2, end: 6),
        (start: 8, end: 10),
      ]);
    });

    test('returns null when coverage:ignore-file appears anywhere', () {
      expect(
        parseIgnoredLines('a.freezed.dart', const [
          '// GENERATED CODE - DO NOT MODIFY BY HAND',
          '// coverage:ignore-file',
          'class Model {}',
        ]),
        isNull,
      );
      // Matches package:coverage: ignore-file wins even with unbalanced blocks.
      expect(
        parseIgnoredLines('b.dart', const [
          '// coverage:ignore-start',
          '// coverage:ignore-file',
        ]),
        isNull,
      );
    });

    test('throws FormatException on unbalanced ignore-end', () {
      expect(
        () => parseIgnoredLines('bad.dart', const [
          'int a() => 1;',
          '// coverage:ignore-end',
        ]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('coverage:ignore-end'), contains('bad.dart:2')),
          ),
        ),
      );
    });

    test('throws FormatException on nested ignore-start', () {
      expect(
        () => parseIgnoredLines('nested.dart', const [
          '// coverage:ignore-start',
          '// coverage:ignore-start',
          '// coverage:ignore-end',
        ]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('coverage:ignore-start'), contains('nested.dart:2')),
          ),
        ),
      );
    });

    test('throws FormatException on unclosed ignore-start', () {
      expect(
        () => parseIgnoredLines('unclosed.dart', const [
          '// coverage:ignore-start',
          'int f() => 1;',
        ]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('coverage:ignore-start'),
              contains('unclosed.dart:1'),
            ),
          ),
        ),
      );
    });
  });

  group('isLineIgnored', () {
    test('checks sorted inclusive ranges via binary search', () {
      const List<IgnoredLineRange> ranges = [
        (start: 3, end: 3),
        (start: 3, end: 5),
        (start: 10, end: 12),
      ];
      expect(isLineIgnored(const [], 1), isFalse);
      expect(isLineIgnored(ranges, 2), isFalse);
      expect(isLineIgnored(ranges, 3), isTrue);
      expect(isLineIgnored(ranges, 4), isTrue);
      expect(isLineIgnored(ranges, 5), isTrue);
      expect(isLineIgnored(ranges, 6), isFalse);
      expect(isLineIgnored(ranges, 9), isFalse);
      expect(isLineIgnored(ranges, 10), isTrue);
      expect(isLineIgnored(ranges, 11), isTrue);
      expect(isLineIgnored(ranges, 12), isTrue);
      expect(isLineIgnored(ranges, 13), isFalse);
    });
  });

  group('formatSourceReportLcov', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('flutter_cov_unit_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    test('drops ignore-line, ignore-start/end, and ignore-file including generated files', () {
      final logicFile = File('${tmpDir.path}/logic.dart')
        ..writeAsStringSync('''
int compute(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-line
  }
  // coverage:ignore-start
  if (n > 100) {
    return 100;
  }
  // coverage:ignore-end
  return n == 0 ? 0 : 1;
}
''');
      final ignoredFile = File('${tmpDir.path}/ignored_file.dart')
        ..writeAsStringSync('''
// coverage:ignore-file
int alwaysIgnored() => 42;
''');
      final generatedFile = File('${tmpDir.path}/model.freezed.dart')
        ..writeAsStringSync('''
// GENERATED CODE - DO NOT MODIFY BY HAND
// coverage:ignore-file

int generatedHelper() => 99;
''');
      final testFile = File('${tmpDir.path}/logic_test.dart')
        ..writeAsStringSync('''
void main() {
  // coverage:ignore-line
  compute(1);
}
''');

      const logicUri = 'package:app/logic.dart';
      const ignoredUri = 'package:app/ignored_file.dart';
      const generatedUri = 'package:app/model.freezed.dart';
      const testUri = 'org-dartlang-app:///test/logic_test.dart';

      final Map<String, dynamic> report = _report(
        scripts: [logicUri, ignoredUri, generatedUri, testUri],
        ranges: [
          {
            'scriptIndex': 0,
            'coverage': {
              'hits': [1, 2, 10],
              'misses': [3, 6, 7],
            },
          },
          {
            'scriptIndex': 1,
            'coverage': {
              'hits': [2],
              'misses': const <int>[],
            },
          },
          {
            'scriptIndex': 2,
            'coverage': {
              'hits': const <int>[],
              'misses': [4],
            },
          },
          {
            'scriptIndex': 3,
            'coverage': {
              'hits': [1, 2, 3],
              'misses': const <int>[],
            },
          },
        ],
      );

      final CoverageResult result = formatSourceReportLcov(
        report,
        resolveSource: (uri) => switch (uri) {
          logicUri => logicFile.path,
          ignoredUri => ignoredFile.path,
          generatedUri => generatedFile.path,
          testUri => testFile.path,
          _ => null,
        },
      );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:$testUri\n'
        'DA:1,1\n'
        'DA:3,1\n'
        'LF:2\n'
        'LH:2\n'
        'end_of_record\n'
        'SF:$logicUri\n'
        'DA:1,1\n'
        'DA:2,1\n'
        'DA:10,1\n'
        'LF:3\n'
        'LH:3\n'
        'end_of_record',
      );
    });

    test('reads CRLF source files cleanly through File.readAsLinesSync', () {
      final crlfFile = File('${tmpDir.path}/crlf_logic.dart')
        ..writeAsStringSync(
          'int f(int n) {\r\n'
          '  if (n < 0) return -1; // coverage:ignore-line\r\n'
          '  // coverage:ignore-start\r\n'
          '  if (n > 10) return 10;\r\n'
          '  // coverage:ignore-end\r\n'
          '  return n;\r\n'
          '}\r\n',
        );
      const uri = 'package:app/crlf_logic.dart';
      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: [uri],
          ranges: [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [1, 6],
                'misses': [2, 4],
              },
            },
          ],
        ),
        resolveSource: (_) => crlfFile.path,
      );
      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:$uri\nDA:1,1\nDA:6,1\nLF:2\nLH:2\nend_of_record',
      );
    });

    test(
      'marks hadRecords true and emits empty LCOV when all files are ignored',
      () {
        final ignoredFile = File('${tmpDir.path}/only.freezed.dart')
          ..writeAsStringSync('// coverage:ignore-file\nint f() => 1;\n');
        const uri = 'package:app/only.freezed.dart';

        final CoverageResult result = formatSourceReportLcov(
          _report(
            scripts: [uri],
            ranges: [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [2],
                  'misses': const <int>[],
                },
              },
            ],
          ),
          resolveSource: (_) => ignoredFile.path,
        );

        expect(result.hadRecords, isTrue);
        expect(result.lcov, isEmpty);
      },
    );

    test('marks hadRecords false when ranges contain no positive lines', () {
      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: ['package:app/empty.dart'],
          ranges: [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [-1, 0],
                'misses': const <int>[],
              },
            },
          ],
        ),
      );

      expect(result.hadRecords, isFalse);
      expect(result.lcov, isEmpty);
    });

    test('falls back to keeping all hits when source file cannot be read', () {
      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: ['package:app/missing.dart'],
          ranges: [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [5],
                'misses': [7],
              },
            },
          ],
        ),
        resolveSource: (_) => '${tmpDir.path}/does_not_exist.dart',
      );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:package:app/missing.dart\n'
        'DA:5,1\n'
        'DA:7,0\n'
        'LF:2\n'
        'LH:1\n'
        'end_of_record',
      );
    });

    test('throws FormatException on unbalanced ignore-start', () {
      final badFile = File('${tmpDir.path}/bad.dart')
        ..writeAsStringSync('// coverage:ignore-start\nint f() => 1;\n');
      const uri = 'package:app/bad.dart';

      expect(
        () => formatSourceReportLcov(
          _report(
            scripts: [uri],
            ranges: [
              {
                'scriptIndex': 0,
                'coverage': {
                  'hits': [2],
                  'misses': const <int>[],
                },
              },
            ],
          ),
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

    test('the lines flutter_test found count as the source would', () {
      const exec = 'pkg/lib/a.dart';
      final source = File('${tmpDir.path}/_main/$exec')
        ..parent.createSync(recursive: true);
      final ignores = File('${tmpDir.path}/ignores.json');

      Object? render({SourceFileResolver? resolve, IgnoreComments? found}) {
        try {
          return formatSourceReportLcov(
            _report(
              scripts: ['package:pkg/a.dart'],
              ranges: [
                {
                  'scriptIndex': 0,
                  'coverage': {
                    'hits': [1, 3],
                    'misses': [4],
                  },
                },
              ],
            ),
            uriMap: {'package:pkg/a.dart': exec},
            resolveSource: resolve,
            ignores: found,
          );
        } on FormatException catch (e) {
          return e.message;
        }
      }

      const line = '// coverage:ignore-line';
      const start = '// coverage:ignore-start';
      const end = '// coverage:ignore-end';
      for (final lines in [
        ['', '', '', ''],
        ['', '', '', 'f(); $line'],
        ['', '', start, '', end],
        ['', '// coverage:ignore-file'],
        [start, '', '// coverage:ignore-file'],
        [start, '', ''],
        ['', '', end],
        [start, '', start, end],
      ]) {
        source.writeAsStringSync(lines.join('\n'));
        final Object? read = render(resolve: (_) => source.path);
        final Map<String, String> found = {
          for (final (i, text) in lines.indexed)
            if (text.contains('coverage:ignore-')) '${i + 1}': text,
        };
        ignores.writeAsStringSync(
          json.encode({if (found.isNotEmpty) exec: found}),
        );
        final Object? built = render(
          found: readIgnoreComments(
            ignores.path,
            (path) => runfilePath(
              path,
              '_main',
              '_main/map.json',
              '${tmpDir.path}/_main/map.json',
            ),
          ),
        );
        expect(built, read, reason: '$lines');
        if (read is String) expect(read, contains('${source.path}:'));
      }

      // A source the build did not read is read, or fails the report.
      source.writeAsStringSync('// coverage:ignore-file\n');
      ignores.writeAsStringSync(json.encode({exec: null}));
      final IgnoreComments unread = readIgnoreComments(
        ignores.path,
        (path) => path,
      );
      expect(
        render(resolve: (_) => source.path, found: unread),
        render(resolve: (_) => source.path),
      );
      for (final Object? missing in [
        render(resolve: (_) => null, found: unread),
        render(found: unread),
      ]) {
        expect(missing, contains('the test ran $exec from a program'));
      }

      for (final broken in ['[]', '{"a": 1}', '{"a": {"1": 2}}', 'x']) {
        ignores.writeAsStringSync(broken);
        expect(
          () => readIgnoreComments(ignores.path, (path) => path),
          throwsFormatException,
        );
      }
    });

    test('keeps ignored lines and files when checkIgnoredLines is false', () {
      final file = File('${tmpDir.path}/a.dart')
        ..writeAsStringSync('// coverage:ignore-file\nint f() => 1;\n');
      const uri = 'package:app/a.dart';

      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: [uri],
          ranges: [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [2],
                'misses': const <int>[],
              },
            },
          ],
        ),
        checkIgnoredLines: false,
        resolveSource: (_) => file.path,
      );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:package:app/a.dart\n'
        'DA:2,1\n'
        'LF:1\n'
        'LH:1\n'
        'end_of_record',
      );
    });

    test('resolves file: URIs directly when resolveSource is null and formats SF as path', () {
      final file = File('${tmpDir.path}/direct.dart')
        ..writeAsStringSync('''
int f() {
  // coverage:ignore-line
  return 1;
}
''');
      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: [file.uri.toString()],
          ranges: [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [1, 2, 3],
                'misses': const <int>[],
              },
            },
          ],
        ),
      );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:${file.path}\n'
        'DA:1,1\n'
        'DA:3,1\n'
        'LF:2\n'
        'LH:2\n'
        'end_of_record',
      );
    });

    test('reuses ignoredLinesCache across reports including ignore-file null entries', () {
      final file = File('${tmpDir.path}/cached.dart')
        ..writeAsStringSync('// coverage:ignore-file\nint f() => 1;\n');
      const uri = 'package:app/cached.dart';
      final cache = <String, List<IgnoredLineRange>?>{};
      var resolverCalls = 0;

      final Map<String, dynamic> report = _report(
        scripts: [uri],
        ranges: [
          {
            'scriptIndex': 0,
            'coverage': {
              'hits': [2],
              'misses': const <int>[],
            },
          },
        ],
      );

      final CoverageResult first = formatSourceReportLcov(
        report,
        ignoredLinesCache: cache,
        resolveSource: (_) {
          resolverCalls++;
          return file.path;
        },
      );
      final CoverageResult second = formatSourceReportLcov(
        report,
        ignoredLinesCache: cache,
        resolveSource: (_) {
          resolverCalls++;
          return file.path;
        },
      );

      expect(first.hadRecords, isTrue);
      expect(first.lcov, isEmpty);
      expect(second.hadRecords, isTrue);
      expect(second.lcov, isEmpty);
      expect(resolverCalls, 1);
    });

    test('renders branch records with totals from branchCoverage', () {
      final CoverageResult result = formatSourceReportLcov(
        _report(
          scripts: const ['package:app/a.dart'],
          ranges: const [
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
        ),
        checkIgnoredLines: false,
      );

      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:package:app/a.dart\n'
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
    });
  });

  group('resolveSourcePath', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('flutter_cov_resolve_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) {
        tmpDir.deleteSync(recursive: true);
      }
    });

    File createRunfile(String key) {
      final file = File('${tmpDir.path}/$key')..createSync(recursive: true);
      return file;
    }

    test(
      'resolves org-dartlang-app and package URIs through runfiles keys',
      () {
        final File mainTest = createRunfile('_main/test/widget_test.dart');
        final File extTest = createRunfile('other_repo+/test/ext_test.dart');
        final File rootPkg = createRunfile('_main/lib/root.dart');
        final File subPkg = createRunfile('_main/pkgs/sub/lib/sub.dart');
        final File extPkg = createRunfile('ext_repo+/sub/lib/ext.dart');
        final File genPkg = createRunfile('_main/lib/model.freezed.dart');

        final runfiles = <String, String>{
          '_main/test/widget_test.dart': mainTest.path,
          'other_repo+/test/ext_test.dart': extTest.path,
          '_main/lib/root.dart': rootPkg.path,
          '_main/pkgs/sub/lib/sub.dart': subPkg.path,
          'ext_repo+/sub/lib/ext.dart': extPkg.path,
          '_main/lib/model.freezed.dart': genPkg.path,
        };
        const packageRoots = <String, String>{
          'app': '',
          'sub': 'pkgs/sub',
          'ext': '../ext_repo+/sub',
        };

        String? locate(String key) => runfiles[key];

        expect(
          resolveSourcePath(
            'org-dartlang-app:///test/widget_test.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          mainTest.path,
        );
        expect(
          resolveSourcePath(
            'org-dartlang-app:///external/other_repo+/test/ext_test.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          extTest.path,
        );
        expect(
          resolveSourcePath(
            'package:app/root.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          rootPkg.path,
        );
        expect(
          resolveSourcePath(
            'package:sub/sub.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          subPkg.path,
        );
        expect(
          resolveSourcePath(
            'package:ext/ext.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          extPkg.path,
        );
        expect(
          resolveSourcePath(
            'package:app/model.freezed.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          genPkg.path,
        );
        expect(
          resolveSourcePath(
            'package:unknown/a.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: locate,
          ),
          isNull,
        );
        expect(
          resolveSourcePath(
            mainTest.uri.toString(),
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: (_) => null,
          ),
          mainTest.path,
        );
        expect(
          resolveSourcePath(
            'package:app/missing_on_disk.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: (_) => '${tmpDir.path}/does_not_exist.dart',
          ),
          isNull,
        );
        expect(
          resolveSourcePath(
            'org-dartlang-app:///test/missing_test.dart',
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: (_) => '${tmpDir.path}/does_not_exist.dart',
          ),
          isNull,
        );
        expect(
          resolveSourcePath(
            Uri.file('${tmpDir.path}/does_not_exist.dart').toString(),
            workspace: '_main',
            packageRoots: packageRoots,
            tryLocate: (_) => null,
          ),
          isNull,
        );
      },
    );
  });

  group('coverage map helpers', () {
    test('execPath and parseManifest normalize paths', () {
      expect(execPath(r'./pkg\lib\a.dart'), 'pkg/lib/a.dart');
      expect(
        execPath('../other_repo/lib/x.dart'),
        'external/other_repo/lib/x.dart',
      );
      expect(
        parseManifest(const ['', '  ./pkg/lib/a.dart  ', '../ext/lib/b.dart']),
        {'pkg/lib/a.dart', 'external/ext/lib/b.dart'},
      );
    });

    test('execPathToRunfilesKey strips bazel-out prefix and maps external', () {
      expect(
        execPathToRunfilesKey('pkg/lib/a.dart', '_main'),
        '_main/pkg/lib/a.dart',
      );
      expect(
        execPathToRunfilesKey(
          'bazel-out/k8-fastbuild/bin/pkg/lib/a.g.dart',
          '_main',
        ),
        '_main/pkg/lib/a.g.dart',
      );
      expect(
        execPathToRunfilesKey(
          'bazel-out/darwin-opt/genfiles/external/repo+/lib/x.g.dart',
          '_main',
        ),
        'repo+/lib/x.g.dart',
      );
      expect(execPathToRunfilesKey('pkg/lib/a.dart', null), isNull);
    });

    test('readUriMap loads valid JSON and rejects invalid payloads', () {
      final Directory tmp = Directory.systemTemp.createTempSync(
        'uri_map_test_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final valid = File('${tmp.path}/map.json')
        ..writeAsStringSync(
          json.encode(<String, String>{
            'package:app/a.dart': 'app/lib/a.dart',
            'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
          }),
        );
      expect(readUriMap(valid.path), {
        'package:app/a.dart': 'app/lib/a.dart',
        'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
      });

      final notObj = File('${tmp.path}/list.json')..writeAsStringSync('[]');
      expect(() => readUriMap(notObj.path), throwsFormatException);

      final badVal = File('${tmp.path}/badval.json')
        ..writeAsStringSync('{"a": 1}');
      expect(() => readUriMap(badVal.path), throwsFormatException);

      expect(
        () => readUriMap('${tmp.path}/missing.json'),
        throwsFormatException,
      );
    });

    test(
      'ExecPaths resolves direct URIs and longest matching file: suffix',
      () {
        final paths = ExecPaths({
          'package:app/a.dart': './app/lib/a.dart',
          'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
          'bazel-out/k8/bin/app/staged/lib/s.dart': 'app/lib/s.dart',
        });
        expect(paths.mapped, {
          'app/lib/a.dart',
          'app/test/a_test.dart',
          'app/lib/s.dart',
        });
        expect(paths.resolve('package:app/a.dart'), 'app/lib/a.dart');
        expect(
          paths.resolve('org-dartlang-app:///app/test/a_test.dart'),
          'app/test/a_test.dart',
        );
        expect(
          paths.resolve('file:///sandbox/execroot/_main/app/lib/a.dart'),
          'app/lib/a.dart',
        );
        expect(
          paths.resolve(
            'file:///sandbox/execroot/_main/bazel-out/k8/bin/app/staged/lib/s.dart',
          ),
          'app/lib/s.dart',
        );
        expect(paths.resolve('package:flutter/material.dart'), isNull);
      },
    );

    test('collectionScopeFromMap computes minimal libraryFilters', () {
      final map = <String, String>{
        'package:app/a.dart': 'app/lib/a.dart',
        'package:app/b.dart': 'app/lib/b.dart',
        'org-dartlang-app:///app/lib/a.dart': 'app/lib/a.dart',
        'org-dartlang-app:///app/test/a_test.dart': 'app/test/a_test.dart',
        'package:dep/d.dart': 'dep/lib/d.dart',
      };
      expect(collectionScopeFromMap(map, {'app/lib/a.dart'}), ['package:app/']);
      expect(
        collectionScopeFromMap(map, {
          'app/lib/a.dart',
          'app/test/a_test.dart',
          'dep/lib/d.dart',
        }),
        [
          'org-dartlang-app:///app/test/a_test.dart',
          'package:app/',
          'package:dep/',
        ],
      );
      expect(collectionScopeFromMap(map, {'other/lib/z.dart'}), isEmpty);
      expect(
        collectionScopeFromMap(
          {'staged/lib/s.dart': 'pkg/lib/s.dart'},
          {
            'pkg/lib/s.dart',
          },
        ),
        isEmpty,
      );
      expect(hasEmptyCoverageScope(map, {'app/lib/a.dart'}), isFalse);
      expect(hasEmptyCoverageScope(map, {'other/lib/z.dart'}), isTrue);
      expect(hasEmptyCoverageScope(map, {'app/assets/data.txt'}), isTrue);
      expect(hasEmptyCoverageScope(const {}, null), isTrue);
      expect(
        hasEmptyCoverageScope(
          {'staged/lib/s.dart': 'pkg/lib/s.dart'},
          {'pkg/lib/s.dart'},
        ),
        isFalse,
      );
      expect(
        hasEmptyCoverageScope(
          {'staged/lib/s.dart': 'pkg/lib/s.dart'},
          {'other/lib/z.dart'},
        ),
        isTrue,
      );
    });
  });

  group('formatSourceReportLcov with uriMap', () {
    test(
      'maps URIs to workspace paths, drops Flutter framework, and obeys manifest',
      () {
        final Map<String, dynamic> report = _report(
          scripts: const [
            'package:flutter/material.dart',
            'org-dartlang-app:///app/test/app_test_bootstrap.dart',
            'package:app/logic.dart',
            'org-dartlang-app:///app/test/app_test.dart',
            'package:app/uninstrumented.dart',
            'package:app/gen.g.dart',
          ],
          ranges: const [
            {
              'scriptIndex': 0,
              'coverage': {
                'hits': [10],
                'misses': <int>[],
              },
            },
            {
              'scriptIndex': 1,
              'coverage': {
                'hits': [5],
                'misses': <int>[],
              },
            },
            {
              'scriptIndex': 2,
              'coverage': {
                'hits': [12],
                'misses': [14],
              },
            },
            {
              'scriptIndex': 3,
              'coverage': {
                'hits': [20],
                'misses': <int>[],
              },
            },
            {
              'scriptIndex': 4,
              'coverage': {
                'hits': [3],
                'misses': <int>[],
              },
            },
            {
              'scriptIndex': 5,
              'coverage': {
                'hits': [7],
                'misses': <int>[],
              },
            },
          ],
        );
        final uriMap = <String, String>{
          'package:app/logic.dart': 'app/lib/logic.dart',
          'org-dartlang-app:///app/test/app_test.dart':
              'app/test/app_test.dart',
          'package:app/uninstrumented.dart': 'app/lib/uninstrumented.dart',
          'package:app/gen.g.dart':
              'bazel-out/k8-fastbuild/bin/app/lib/gen.g.dart',
        };
        final CoverageResult result = formatSourceReportLcov(
          report,
          checkIgnoredLines: false,
          uriMap: uriMap,
          manifest: const {
            'app/lib/logic.dart',
            'bazel-out/k8-fastbuild/bin/app/lib/gen.g.dart',
          },
        );
        expect(result.hadRecords, isTrue);
        expect(
          result.lcov,
          'SF:app/lib/logic.dart\n'
          'DA:12,1\n'
          'DA:14,0\n'
          'LF:2\n'
          'LH:1\n'
          'end_of_record\n'
          'SF:bazel-out/k8-fastbuild/bin/app/lib/gen.g.dart\n'
          'DA:7,1\n'
          'LF:1\n'
          'LH:1\n'
          'end_of_record',
        );
      },
    );

    test('merges duplicate URIs resolving to the same exec path and checks ignores', () {
      final Directory tmpDir = Directory.systemTemp.createTempSync(
        'mapped_ignore_test_',
      );
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final src = File('${tmpDir.path}/logic.dart')
        ..writeAsStringSync(
          'int f(int n) {\n'
          '  if (n < 0) return -1; // coverage:ignore-line\n'
          '  return n;\n'
          '}\n',
        );
      final Map<String, dynamic> report = _report(
        scripts: const [
          'package:app/logic.dart',
          'org-dartlang-app:///app/lib/logic.dart',
        ],
        ranges: const [
          {
            'scriptIndex': 0,
            'coverage': {
              'hits': [3],
              'misses': [2],
            },
          },
          {
            'scriptIndex': 1,
            'coverage': {
              'hits': [3],
              'misses': <int>[],
            },
          },
        ],
      );
      final CoverageResult result = formatSourceReportLcov(
        report,
        uriMap: const {
          'package:app/logic.dart': 'app/lib/logic.dart',
          'org-dartlang-app:///app/lib/logic.dart': 'app/lib/logic.dart',
        },
        manifest: const {'app/lib/logic.dart'},
        resolveSource: (String exec) =>
            exec == 'app/lib/logic.dart' ? src.path : null,
      );
      expect(result.hadRecords, isTrue);
      expect(
        result.lcov,
        'SF:app/lib/logic.dart\n'
        'DA:3,2\n'
        'LF:1\n'
        'LH:1\n'
        'end_of_record',
      );
    });

    test('handles empty Dart manifest cleanly without failing', () {
      final CoverageResult result = formatSourceReportLcov(
        _report(scripts: const [], ranges: const []),
        uriMap: const {'org-dartlang-app:///test/t.dart': 'test/t.dart'},
        manifest: const {'app/assets/data.txt'},
      );
      expect(result.hadRecords, isTrue);
      expect(result.lcov, isEmpty);
    });

    test(
      'short-circuits collectCoverageResult when Dart manifest matches zero uriMap entries',
      () async {
        final CoverageResult result = await collectCoverageResult(
          Uri.parse('http://127.0.0.1:1/ws'),
          const [],
          uriMap: const {'package:app/a.dart': 'app/lib/a.dart'},
          manifest: const {'other/lib/z.dart'},
        );
        expect(result.hadRecords, isTrue);
        expect(result.lcov, isEmpty);
      },
    );
  });
}
