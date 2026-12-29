import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:coverage/coverage.dart' as pkg_coverage;
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

import 'test_runner_coverage.dart';
import 'test_runner_coverage_vm.dart';

/// One source's entry in `package:coverage`'s collected JSON.
Map<String, dynamic> _entry(
  String source, {
  List<Object>? funcHits = const [3, 1],
  List<Object>? funcNames = const [3, 'main'],
}) => {
  'source': source,
  'script': {'type': '@Script', 'fixedId': true, 'id': 'x', 'uri': source},
  'hits': [3, 1, 4, 0, 5, 2],
  'funcHits': ?funcHits,
  'funcNames': ?funcNames,
  'branchHits': [4, 0, 5, 1],
};

Map<String, dynamic> _report(List<String> sources) => {
  'type': 'CodeCoverage',
  'coverage': [for (final s in sources) _entry(s)],
};

Map<String, dynamic> _entries(List<Map<String, dynamic>> entries) => {
  'type': 'CodeCoverage',
  'coverage': entries,
};

const _uriMap = {
  'package:pkg/a.dart': 'pkg/lib/a.dart',
  'file:///abs/pkg/lib/a.dart': 'pkg/lib/a.dart',
  'org-dartlang-root:///pkg/lib/b.dart': 'pkg/lib/b.dart',
};

/// The VM service flags a quiet VM needs when the test starts a VM itself.
/// They are harmless on SDKs that have the experimental service snapshot.
const _legacyServiceFlags = <String>[
  '--ignore-unrecognized-flags',
  '--disable-experimental-vm-service',
  '--no-dds',
];

void main() {
  group('lcovFromCoverage records', () {
    final LcovResult result = lcovFromCoverage(
      coverageJson: _report(['package:pkg/a.dart']),
      uriMap: _uriMap,
    );

    test('succeeds', () {
      expect(result.exitCode, 0);
      expect(result.error, isNull);
    });

    test('writes DA records and totals', () {
      expect(result.lcov, contains('DA:3,1\nDA:4,0\nDA:5,2\n'));
      expect(result.lcov, contains('LF:3\nLH:2\n'));
    });

    test('writes FN and FNDA records', () {
      expect(result.lcov, contains('FN:3,main\n'));
      expect(result.lcov, contains('FNDA:1,main\n'));
      expect(result.lcov, contains('FNF:1\nFNH:1\n'));
    });

    test('writes BRDA records', () {
      expect(result.lcov, contains('BRDA:4,0,0,0\n'));
      expect(result.lcov, contains('BRDA:5,0,0,1\n'));
    });

    test('ends the record', () {
      expect(result.lcov, endsWith('end_of_record\n'));
    });
  });

  group('lcovFromCoverage function records', () {
    const a = 'package:pkg/a.dart';
    const abs = 'file:///abs/pkg/lib/a.dart';

    test('writes FNDA:0 for an uncalled function', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([
          _entry(
            a,
            funcNames: [3, 'main', 10, 'unusedHelper'],
            funcHits: [3, 2, 10, 0],
          ),
        ]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('FN:3,main\nFN:10,unusedHelper\n'));
      expect(result.lcov, contains('FNDA:2,main\nFNDA:0,unusedHelper\n'));
      expect(result.lcov, contains('FNF:2\nFNH:1\n'));
    });

    test('merging two zero-hit URIs keeps the function uncounted', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([
          _entry(a, funcNames: [10, 'f'], funcHits: [10, 0]),
          _entry(abs, funcNames: [10, 'f'], funcHits: [10, 0]),
        ]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('FNDA:0,f\n'));
      expect(result.lcov, contains('FNF:1\nFNH:0\n'));
    });

    test('merging a zero-hit and a hit URI sums and counts it', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([
          _entry(a, funcNames: [10, 'f'], funcHits: [10, 0]),
          _entry(abs, funcNames: [10, 'f'], funcHits: [10, 4]),
        ]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('FNDA:4,f\n'));
      expect(result.lcov, contains('FNF:1\nFNH:1\n'));
    });

    test('a name missing from funcHits is FNDA:0, never dropped', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([
          _entry(a, funcNames: [3, 'main', 10, 'gone'], funcHits: [3, 1]),
        ]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('FNDA:0,gone\n'));
      expect(result.lcov, isNot(contains('null')));
      expect(result.lcov, contains('FNF:2\nFNH:1\n'));
    });

    test('without function coverage writes only line records', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([_entry(a, funcNames: null, funcHits: null)]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('DA:3,1\n'));
      expect(result.lcov, contains('LF:3\nLH:2\n'));
      for (final tag in ['FN:', 'FNDA:', 'FNF:', 'FNH:']) {
        expect(result.lcov, isNot(contains(tag)));
      }
    });
  });

  group('lcovFromCoverage URI mapping', () {
    test('writes a workspace-relative SF for each URI form', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report([
          'package:pkg/a.dart',
          'org-dartlang-root:///pkg/lib/b.dart',
        ]),
        uriMap: _uriMap,
      );
      expect(result.lcov, contains('SF:pkg/lib/a.dart\n'));
      expect(result.lcov, contains('SF:pkg/lib/b.dart\n'));
      expect(result.lcov, isNot(contains('org-dartlang-root')));
      expect(result.lcov, isNot(contains('/abs/')));
    });

    test('merges two URIs of one file into one record', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report([
          'package:pkg/a.dart',
          'file:///abs/pkg/lib/a.dart',
        ]),
        uriMap: _uriMap,
      );
      expect('SF:pkg/lib/a.dart'.allMatches(result.lcov), hasLength(1));
      expect(result.lcov, contains('DA:5,4\n'));
    });

    test('leaves out a source the map does not name', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.dart', 'dart:core']),
        uriMap: _uriMap,
      );
      expect(result.lcov, isNot(contains('core')));
      expect('SF:'.allMatches(result.lcov), hasLength(1));
    });
  });

  group('lcovFromCoverage manifest', () {
    test('drops the SF records the manifest does not list', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report([
          'package:pkg/a.dart',
          'org-dartlang-root:///pkg/lib/b.dart',
        ]),
        uriMap: _uriMap,
        manifest: parseManifest(['pkg/lib/b.dart', '']),
      );
      expect(result.lcov, contains('SF:pkg/lib/b.dart\n'));
      expect(result.lcov, isNot(contains('pkg/lib/a.dart')));
    });

    test('spells an external repository either way', () {
      expect(
        parseManifest(['external/repo/x.dart', '../repo/y.dart', './z.dart']),
        {'external/repo/x.dart', 'external/repo/y.dart', 'z.dart'},
      );
    });
  });

  group('lcovFromCoverage failures', () {
    test('a partial collection is non-zero with no report', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.dart']),
        uriMap: _uriMap,
        partial: ['ERROR: An isolate exited without pausing'],
      );
      expect(result.exitCode, isNot(0));
      expect(result.lcov, isEmpty);
      expect(result.error, contains('partial'));
      expect(result.error, contains('exited without pausing'));
    });

    test('a scoped collection that loaded nothing is non-zero', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: {'coverage': <Object>[]},
        uriMap: _uriMap,
        scoped: true,
      );
      expect(result.exitCode, isNot(0));
      expect(result.lcov, isEmpty);
      expect(result.error, contains('pkg/lib/a.dart'));
      expect(result.error, contains('pkg/lib/b.dart'));
    });

    test('a scoped collection with nothing mapped is empty with no map', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: {'coverage': <Object>[]},
        uriMap: const {},
        scoped: true,
      );
      expect(result.exitCode, 0);
      expect(result.lcov, isEmpty);
    });

    test('a collection with nothing in it is non-zero', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: {'coverage': <Object>[]},
        uriMap: _uriMap,
      );
      expect(result.exitCode, isNot(0));
      expect(result.error, contains('no coverage'));
    });
  });

  group('what the VM counts when it reports no line', () {
    Future<(ServiceCoverage, _FakeVmWebSocket)> collect({
      required int classCount,
      String? scope,
    }) async {
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: classCount,
        funcsPerClass: 1,
        reportNoLines: true,
      );
      addTearDown(fakeVm.close);
      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);
      final ServiceCoverage result = await collectCoverageFromService(
        service,
        includeScript: (String uri) => uri == (scope ?? 'package:pkg/a.dart'),
      );
      return (result, fakeVm);
    }

    LcovResult report(ServiceCoverage collected) => lcovFromHitMaps(
      hits: collected.hitMaps,
      uriMap: const {'package:pkg/a.dart': 'pkg/lib/a.dart'},
      isolatesCollected: collected.isolatesCollected,
      nothingToCount: collected.nothingToCount,
    );

    test('a loaded library without functions is an empty report', () async {
      final (ServiceCoverage collected, _) = await collect(classCount: 0);
      expect(collected.nothingToCount, isTrue);
      final LcovResult result = report(collected);
      expect(result.exitCode, 0);
      expect(result.lcov, isEmpty);
    });

    test('a loaded library with a function has lost its lines', () async {
      final (ServiceCoverage collected, _) = await collect(classCount: 1);
      expect(collected.nothingToCount, isFalse);
      final LcovResult result = report(collected);
      expect(result.exitCode, isNot(0));
      expect(result.error, contains('pkg/lib/a.dart'));
    });

    test('a library that was not loaded is not asked, and fails', () async {
      final (ServiceCoverage collected, _FakeVmWebSocket fakeVm) =
          await collect(classCount: 0, scope: 'package:pkg/other.dart');
      expect(collected.nothingToCount, isFalse);
      expect(fakeVm.objectIds, isEmpty);
      expect(report(collected).exitCode, isNot(0));
    });
  });

  group('lcovFromCoverage exec paths', () {
    const generated = 'bazel-out/k8-fastbuild/bin/pkg/lib/a.g.dart';
    const external = 'external/repo+/lib/x.dart';
    const map = {
      'package:pkg/a.dart': 'pkg/lib/a.dart',
      'package:pkg/a.g.dart': generated,
      'package:repo/x.dart': external,
    };

    test('parseManifest keeps a generated and an external exec path', () {
      expect(
        parseManifest([
          generated,
          '../repo+/lib/x.dart',
          r'.\pkg\lib\a.dart',
          'external/repo+/lib/x.dart',
        ]),
        {generated, external, 'pkg/lib/a.dart'},
      );
    });

    test('a generated source is kept and written under its exec path', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.g.dart']),
        uriMap: map,
        manifest: parseManifest([generated]),
      );
      expect(result.exitCode, 0);
      expect(result.lcov, contains('SF:$generated\n'));
    });

    test('an external source is written under external/', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:repo/x.dart']),
        uriMap: {'package:repo/x.dart': '../repo+/lib/x.dart'},
        manifest: parseManifest(['../repo+/lib/x.dart']),
      );
      expect(result.exitCode, 0);
      expect(result.lcov, contains('SF:$external\n'));
      expect(result.lcov, isNot(contains('SF:../')));
    });

    test('a file: URI under any execroot resolves by exec path suffix', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report([
          'file:///sandbox/execroot/_main/pkg/lib/a.dart',
          'file:///sandbox/execroot/_main/$generated',
          'file:///sandbox/execroot/_main/$external',
        ]),
        uriMap: map,
      );
      expect(result.exitCode, 0);
      expect(result.lcov, contains('SF:pkg/lib/a.dart\n'));
      expect(result.lcov, contains('SF:$generated\n'));
      expect(result.lcov, contains('SF:$external\n'));
      expect(result.lcov, isNot(contains('sandbox')));
      expect(map.keys.any((k) => k.contains('sandbox')), isFalse);
    });

    test('the longest exec path wins and merges with the package: URI', () {
      const both = {
        'package:pkg/a.dart': 'pkg/lib/a.dart',
        'package:other/a.dart': 'bazel-out/k8-fastbuild/bin/pkg/lib/a.dart',
      };
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report([
          'file:///root/bazel-out/k8-fastbuild/bin/pkg/lib/a.dart',
          'file:///root/pkg/lib/a.dart',
          'package:pkg/a.dart',
        ]),
        uriMap: both,
      );
      expect('SF:pkg/lib/a.dart\n'.allMatches(result.lcov), hasLength(1));
      expect(
        result.lcov,
        contains('SF:bazel-out/k8-fastbuild/bin/pkg/lib/a.dart\n'),
      );
      expect(result.lcov, contains('DA:3,2\n'));
    });

    test('a staged file resolves through its path key to its origin', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['file:///r/bazel-out/k8/bin/p/set/lib/s.dart']),
        uriMap: const {
          'bazel-out/k8/bin/p/set/lib/s.dart': 'p/lib/s.dart',
          'package:p/s.dart': 'p/lib/s.dart',
        },
      );
      expect(result.lcov, contains('SF:p/lib/s.dart\n'));
    });

    test('a manifest that lists Dart files none of which map is non-zero', () {
      for (final scoped in [false, true]) {
        final LcovResult result = lcovFromCoverage(
          coverageJson: _report(['dart:core']),
          uriMap: map,
          manifest: parseManifest(['z/b.dart', 'a/b.dart', 'notes.txt']),
          scoped: scoped,
        );
        expect(result.exitCode, 1);
        expect(result.lcov, isEmpty);
        expect(result.error, contains('a/b.dart, z/b.dart'));
        expect(result.error, isNot(contains('notes.txt')));
      }
    });

    test('a manifest with a sibling that maps still succeeds', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.dart']),
        uriMap: map,
        manifest: parseManifest(['pkg/lib/a.dart', 'pkg/lib/unused.dart']),
      );
      expect(result.exitCode, 0);
    });

    test('a manifest that lists no Dart file is an empty report', () {
      for (final lines in [
        <String>[],
        ['notes.txt', 'data.json'],
      ]) {
        final LcovResult result = lcovFromCoverage(
          coverageJson: _report(['package:pkg/a.dart']),
          uriMap: map,
          manifest: parseManifest(lines),
        );
        expect(result.exitCode, 0);
        expect(result.lcov, isEmpty);
        expect(result.error, isNull);
      }
    });
  });

  group('packagesToCollect', () {
    test('names the packages of every mapped package: URI', () {
      expect(packagesToCollect(_uriMap, null), {'pkg'});
    });

    test('keeps only the packages a manifest lists', () {
      const map = {
        'package:a/a.dart': 'a/lib/a.dart',
        'package:b/b.dart': 'b/lib/b.dart',
        'org-dartlang-root:///t/test.dart': 't/test.dart',
      };
      expect(packagesToCollect(map, parseManifest(['b/lib/b.dart'])), {'b'});
      expect(packagesToCollect(map, parseManifest([])), isEmpty);
    });
  });

  group('needsEveryLibrary', () {
    test('a file outside a package needs the unfiltered collection', () {
      expect(needsEveryLibrary(_uriMap, null), isTrue);
      expect(
        needsEveryLibrary(_uriMap, parseManifest(['pkg/lib/b.dart'])),
        isTrue,
      );
    });

    test('a map of package files stays scoped', () {
      const packaged = {
        'package:pkg/a.dart': 'pkg/lib/a.dart',
        'file:///abs/pkg/lib/a.dart': 'pkg/lib/a.dart',
        'org-dartlang-root:///pkg/lib/a.dart': 'pkg/lib/a.dart',
      };
      expect(needsEveryLibrary(packaged, null), isFalse);
      expect(
        needsEveryLibrary(packaged, parseManifest(['pkg/lib/a.dart'])),
        isFalse,
      );
    });

    test('the manifest decides which files count', () {
      const mixed = {
        'package:pkg/a.dart': 'pkg/lib/a.dart',
        'org-dartlang-root:///t/test.dart': 't/test.dart',
      };
      expect(
        needsEveryLibrary(mixed, parseManifest(['pkg/lib/a.dart'])),
        isFalse,
      );
      expect(needsEveryLibrary(mixed, parseManifest(['t/test.dart'])), isTrue);
    });
  });

  group('CoverageConfig.fromEnvironment', () {
    test('returns null when COVERAGE_OUTPUT_FILE is unset or empty', () {
      expect(
        CoverageConfig.fromEnvironment(
          const {},
          locate: (key) => '/runfiles/$key',
        ),
        isNull,
      );
      expect(
        CoverageConfig.fromEnvironment(const {
          'COVERAGE_OUTPUT_FILE': '',
        }, locate: (key) => '/runfiles/$key'),
        isNull,
      );
    });

    test('locates the list of generated sources the test names', () {
      final CoverageConfig? config = CoverageConfig.fromEnvironment({
        'COVERAGE_OUTPUT_FILE': '/out.dat',
        'RULES_DART_COVERAGE_MAP': 'ws/t.coverage_map.json',
        'RULES_DART_COVERAGE_GENERATED': 'ws/t.coverage_generated',
      }, locate: (key) => '/runfiles/$key');
      expect(config!.generatedPath, '/runfiles/ws/t.coverage_generated');
    });

    test('has no list of generated sources when the test names none', () {
      final CoverageConfig? config = CoverageConfig.fromEnvironment({
        'COVERAGE_OUTPUT_FILE': '/out.dat',
        'RULES_DART_COVERAGE_MAP': 'ws/t.coverage_map.json',
      }, locate: (key) => '/runfiles/$key');
      expect(config!.generatedPath, isNull);
    });

    test(
      'resolves source, generated, and external exec paths via tryLocate',
      () {
        final Directory tmp = Directory.systemTemp.createTempSync('cov_cfg_');
        addTearDown(() => tmp.deleteSync(recursive: true));

        File('${tmp.path}/_main/pkg/lib/a.dart')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('void a() {}\n');
        File('${tmp.path}/_main/pkg/lib/a.g.dart')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('// coverage:ignore-file\n');
        File('${tmp.path}/repo+/lib/x.dart')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('void x() {}\n');
        File('${tmp.path}/repo+/lib/x.g.dart')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('// coverage:ignore-file\n');

        final CoverageConfig? config = CoverageConfig.fromEnvironment(
          {
            'COVERAGE_OUTPUT_FILE': '/out.dat',
            'TEST_WORKSPACE': '_main',
            'RULES_DART_COVERAGE_MAP': '_main/t.coverage_map.json',
          },
          locate: (key) => '${tmp.path}/$key',
          tryLocate: (key) => '${tmp.path}/$key',
        );
        expect(
          config!.resolveSource!('pkg/lib/a.dart'),
          '${tmp.path}/_main/pkg/lib/a.dart',
        );
        expect(
          config.resolveSource!('bazel-out/k8-fastbuild/bin/pkg/lib/a.g.dart'),
          '${tmp.path}/_main/pkg/lib/a.g.dart',
        );
        expect(
          config.resolveSource!('external/repo+/lib/x.dart'),
          '${tmp.path}/repo+/lib/x.dart',
        );
        expect(
          config.resolveSource!(
            'bazel-out/k8-fastbuild/bin/external/repo+/lib/x.g.dart',
          ),
          '${tmp.path}/repo+/lib/x.g.dart',
        );
        expect(config.resolveSource!('pkg/lib/missing.dart'), isNull);
      },
    );
  });

  group('CoverageConfig.vmFlags', () {
    test('includes headless VM service flags that need no SDK snapshots', () {
      final config = CoverageConfig(
        output: '/out.dat',
        uriMapPath: '/map.json',
        manifestPath: null,
        generatedPath: null,
        serviceInfoPath: '/tmp/service_info.json',
      );
      expect(
        config.vmFlags,
        containsAllInOrder([
          '--ignore-unrecognized-flags',
          '--pause-isolates-on-exit',
          '--enable-vm-service=0',
          '--branch-coverage',
          '--disable-experimental-vm-service',
          '--no-dds',
          '--write-service-info=/tmp/service_info.json',
        ]),
      );
    });
  });

  group('ignore comments', () {
    test('excludes ignore-line, ignore-start/end, and ignore-file via resolveSource', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_unit_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final mainFile = File('${tmp.path}/a.dart')
        ..writeAsStringSync('''
int f(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-line
  }
  // coverage:ignore-start
  if (n > 10) {
    return 10;
  }
  // coverage:ignore-end
  return n;
}
int ignoredFn() => 1; // coverage:ignore-line
''');
      final genFile = File('${tmp.path}/a.g.dart')
        ..writeAsStringSync('// coverage:ignore-file\nint g() => 2;\n');

      const mainExec = 'pkg/lib/a.dart';
      const genExec = 'bazel-out/k8-fastbuild/bin/pkg/lib/a.g.dart';
      const uriMap = {
        'package:pkg/a.dart': mainExec,
        'package:pkg/a.g.dart': genExec,
      };
      final LcovResult result = lcovFromCoverage(
        coverageJson: _entries([
          {
            'source': 'package:pkg/a.dart',
            'script': {
              'type': '@Script',
              'fixedId': true,
              'id': 'x',
              'uri': 'package:pkg/a.dart',
            },
            'hits': [1, 1, 2, 1, 3, 0, 6, 0, 7, 0, 10, 1, 12, 0],
            'funcNames': [1, 'f', 12, 'ignoredFn'],
            'funcHits': [1, 1, 12, 0],
            'branchHits': [2, 1, 3, 0, 6, 0, 12, 0],
          },
          {
            'source': 'package:pkg/a.g.dart',
            'script': {
              'type': '@Script',
              'fixedId': true,
              'id': 'y',
              'uri': 'package:pkg/a.g.dart',
            },
            'hits': [2, 0],
            'funcNames': [2, 'g'],
            'funcHits': [2, 0],
            'branchHits': [2, 0],
          },
        ]),
        uriMap: uriMap,
        resolveSource: (String exec) => switch (exec) {
          mainExec => mainFile.path,
          genExec => genFile.path,
          _ => null,
        },
      );
      expect(result.exitCode, 0);
      expect(result.error, isNull);
      expect(result.lcov, contains('SF:$mainExec\n'));
      expect(result.lcov, isNot(contains(genExec)));
      expect(result.lcov, contains('FN:1,f\nFNDA:1,f\nFNF:1\nFNH:1\n'));
      expect(result.lcov, isNot(contains('ignoredFn')));
      expect(result.lcov, contains('DA:1,1\nDA:2,1\nDA:10,1\nLF:3\nLH:3\n'));
      expect(result.lcov, isNot(contains('DA:3,')));
      expect(result.lcov, isNot(contains('DA:6,')));
      expect(result.lcov, isNot(contains('DA:7,')));
      expect(result.lcov, isNot(contains('DA:12,')));
      expect(result.lcov, contains('BRDA:2,0,0,1\n'));
      expect(result.lcov, isNot(contains('BRDA:3,')));
      expect(result.lcov, isNot(contains('BRDA:6,')));
      expect(result.lcov, isNot(contains('BRDA:12,')));
    });

    test('returns an empty passing report when every file has coverage:ignore-file', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_all_ign_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final genFile = File('${tmp.path}/only.g.dart')
        ..writeAsStringSync('// coverage:ignore-file\nint g() => 1;\n');
      const genExec = 'bazel-out/k8-fastbuild/bin/pkg/lib/only.g.dart';
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/only.g.dart']),
        uriMap: {'package:pkg/only.g.dart': genExec},
        manifest: parseManifest([genExec]),
        resolveSource: (String exec) => exec == genExec ? genFile.path : null,
      );
      expect(result.exitCode, 0);
      expect(result.error, isNull);
      expect(result.lcov, isEmpty);
    });

    test('falls back safely when the source file cannot be read', () {
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/missing.dart']),
        uriMap: {'package:pkg/missing.dart': 'pkg/lib/missing_on_disk.dart'},
        resolveSource: (_) => '/nonexistent/path/missing.dart',
      );
      expect(result.exitCode, 0);
      expect(result.error, isNull);
      expect(result.lcov, contains('SF:pkg/lib/missing_on_disk.dart\n'));
      expect(result.lcov, contains('DA:4,0\n'));
    });

    test('fails with a clear error on unbalanced coverage:ignore-start', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_bad_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final badFile = File('${tmp.path}/bad.dart')
        ..writeAsStringSync('// coverage:ignore-start\nint f() => 1;\n');
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/bad.dart']),
        uriMap: {'package:pkg/bad.dart': 'pkg/lib/bad.dart'},
        resolveSource: (_) => badFile.path,
      );
      expect(result.exitCode, 1);
      expect(result.lcov, isEmpty);
      expect(result.error, contains('coverage:ignore-start'));
    });

    test('the lines dart_test found count as the source would', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_lines_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      // Both name the same path in a message, on Windows too.
      final String dir = tmp.path.replaceAll(r'\', '/');
      const exec = 'pkg/lib/a.dart';
      const key = '_main/pkg/t.coverage_map.json';

      LcovResult report(List<String> source, {required bool fromBuild}) {
        final root = '$dir/_main';
        File('$root/$exec')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync(source.join('\n'));
        File('$dir/$key').writeAsStringSync('{}');
        final Map<String, String> lines = {
          for (final (i, line) in source.indexed)
            if (line.contains('coverage:ignore-')) '${i + 1}': line,
        };
        File('$root/ignores.json')
            .writeAsStringSync(jsonEncode({if (lines.isNotEmpty) exec: lines}));
        final CoverageConfig config = CoverageConfig.fromEnvironment(
          {
            'COVERAGE_OUTPUT_FILE': '/out.dat',
            'TEST_WORKSPACE': '_main',
            'RULES_DART_COVERAGE_MAP': key,
            if (fromBuild) 'RULES_DART_COVERAGE_IGNORES': '_main/ignores.json',
          },
          locate: (key) => '$dir/$key',
          tryLocate: (key) => '$dir/$key',
        )!;
        if (fromBuild) File('$root/$exec').deleteSync();
        return lcovFromCoverage(
          coverageJson: _report(['package:pkg/a.dart']),
          uriMap: {'package:pkg/a.dart': exec},
          resolveSource: config.resolveSource,
          ignores: config.ignores,
        );
      }

      const line = '// coverage:ignore-line';
      const start = '// coverage:ignore-start';
      const end = '// coverage:ignore-end';
      for (final source in [
        ['', '', '', ''],
        ['', '', '', 'f(); $line'],
        ['', '', start, '', end],
        ['$line  ', '', '', '$line too', '//coverage:ignore-line'],
        ['', '// coverage:ignore-file'],
        [start, '', '// coverage:ignore-file'],
        [start, '', ''],
        ['', '', end],
        [start, '', start, end],
        ['', '// coverage:ignore-lines, not a directive.', ''],
      ]) {
        final LcovResult read = report(source, fromBuild: false);
        final LcovResult built = report(source, fromBuild: true);
        expect(built, read, reason: '$source');
        if (read.error != null) {
          expect(read.error, contains('$dir/_main/$exec:'));
        }
      }
    });

    test('a source the build did not read is read, or fails the report', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_unread_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      const exec = 'pkg/lib/a.dart';
      final source = File('${tmp.path}/a.dart')
        ..writeAsStringSync('// coverage:ignore-file\n');
      final file = File('${tmp.path}/ignores.json')
        ..writeAsStringSync(jsonEncode({exec: null, 'pkg/lib/b.dart': null}));
      final ignores = IgnoreComments.read(file.path, (path) => path);

      LcovResult report(String? Function(String)? resolve) => lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.dart']),
        uriMap: {'package:pkg/a.dart': exec},
        resolveSource: resolve,
        ignores: ignores,
      );

      final LcovResult read = report((_) => source.path);
      expect(read.error, isNull);
      expect(read.lcov, isEmpty);
      for (final LcovResult missing in [report((_) => null), report(null)]) {
        expect(missing.exitCode, 1);
        expect(missing.lcov, isEmpty);
        expect(missing.error, unreadSource(exec));
      }
    });

    test('a broken file of ignored lines fails, naming it', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_broken_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/ignores.json').writeAsStringSync('[]');
      expect(
        () => CoverageConfig.fromEnvironment({
          'COVERAGE_OUTPUT_FILE': '/out.dat',
          'RULES_DART_COVERAGE_MAP': '_main/map.json',
          'RULES_DART_COVERAGE_IGNORES': 'ignores.json',
        }, locate: (key) => '${tmp.path}/$key'),
        throwsA(
          isA<CoverageFailure>().having(
            (e) => e.message,
            'message',
            contains('${tmp.path}/ignores.json is not a JSON object'),
          ),
        ),
      );
    });

    test('a message names the exec root where the runfiles are a manifest', () {
      final work = Platform.isWindows ? 'C:/work' : '/work';
      expect(
        runfilePath(
          'pkg/lib/a.dart',
          '_main',
          '_main/pkg/t.json',
          '$work/_main/bazel-out/k8-fastbuild/bin/pkg/t.json',
        ),
        '$work/_main/pkg/lib/a.dart',
      );
    });

    test('honours checkIgnoredLines: false when explicitly disabled', () {
      final Directory tmp = Directory.systemTemp.createTempSync('cov_off_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final file = File('${tmp.path}/a.dart')
        ..writeAsStringSync(
          'int a() {\n  return 1;\n  // coverage:ignore-line\n}\n',
        );
      final LcovResult result = lcovFromCoverage(
        coverageJson: _report(['package:pkg/a.dart']),
        uriMap: {'package:pkg/a.dart': 'pkg/lib/a.dart'},
        checkIgnoredLines: false,
        resolveSource: (_) => file.path,
      );
      expect(result.exitCode, 0);
      expect(result.lcov, contains('DA:3,1\n'));
      expect(result.lcov, contains('DA:4,0\n'));
    });
  });

  group('CoverageSession RPC count', () {
    test('collects a library with many functions without per-function RPCs', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('cov_rpc_');
      addTearDown(() => tmp.deleteSync(recursive: true));

      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 2,
        funcsPerClass: 20,
      );
      addTearDown(fakeVm.close);

      // Tiny VM-like child process that exits once we close its stdin.
      final waiterScript = File('${tmp.path}/wait.dart')
        ..writeAsStringSync(
          "import 'dart:io';\nFuture<void> main() async { await stdin.drain<void>(); }\n",
        );
      final Process proc = await Process.start(Platform.resolvedExecutable, [
        waiterScript.path,
      ]);
      addTearDown(() {
        unawaited(proc.stdin.close().catchError((_) {}));
        proc.kill();
      });

      final uriMapFile = File('${tmp.path}/map.json')
        ..writeAsStringSync(
          jsonEncode({'package:pkg/a.dart': 'pkg/lib/a.dart'}),
        );
      final manifestFile = File('${tmp.path}/manifest')
        ..writeAsStringSync('pkg/lib/a.dart\n');
      final serviceInfo = File('${tmp.path}/service.json')
        ..writeAsStringSync(jsonEncode({'uri': fakeVm.httpUri.toString()}));
      final lcovFile = File('${tmp.path}/out.dat');

      final config = CoverageConfig(
        output: lcovFile.path,
        uriMapPath: uriMapFile.path,
        manifestPath: manifestFile.path,
        generatedPath: null,
        serviceInfoPath: serviceInfo.path,
      );

      final session = CoverageSession.attach(config, proc);
      await fakeVm.resumed.future.timeout(const Duration(seconds: 10));
      await proc.stdin.close();
      final int exitCode = await proc.exitCode;
      expect(await session.finish(exitCode), 0);
      expect(lcovFile.readAsStringSync(), contains('FNF:40\nFNH:2\n'));

      // 1 script + 1 library + 2 classes = 4 getObject calls (no per-function
      // Func or duplicate Class RPCs).
      expect(
        fakeVm.getObjectCalls,
        lessThanOrEqualTo(4),
        reason:
            'saw ${fakeVm.getObjectCalls} getObject RPCs: ${fakeVm.objectIds}',
      );
    });

    test('skips uninstrumented scripts before fetching objects', () async {
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 5,
        extraIgnoredScriptUri: 'package:test_core/ignored.dart',
      );
      addTearDown(fakeVm.close);

      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);

      final ServiceCoverage result = await collectCoverageFromService(
        service,
        includeScript: (String uri) => uri == 'package:pkg/a.dart',
      );
      expect(result.problems, isEmpty);
      expect(result.hitMaps.keys, ['package:pkg/a.dart']);
      expect(fakeVm.objectIds, isNot(contains('scripts/ignored')));
      expect(fakeVm.objectIds, isNot(contains('libraries/ignored')));
      expect(fakeVm.objectIds, isNot(contains('classes/ignored')));
    });

    test(
      'falls back safely for missing location, line, and owner name',
      () async {
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          classCount: 1,
          funcsPerClass: 2,
          omitLocationOnFirstFuncRef: true,
          omitLineOnSecondFuncRef: true,
          omitOwnerNameOnFuncRef: true,
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final ServiceCoverage result = await collectCoverageFromService(
          service,
        );
        expect(result.problems, isEmpty);
        final pkg_coverage.HitMap? map = result.hitMaps['package:pkg/a.dart'];
        expect(map, isNotNull);
        expect(map!.funcNames, {10: 'C0.m0', 11: 'C0.m1'});
        // Only the 1 FuncRef missing location triggered a Func getObject fallback.
        expect(fakeVm.objectIds.where((id) => id.startsWith('funcs/')), [
          'funcs/0_0',
        ]);
      },
    );

    test(
      'records partial failure if an isolate exits without pausing',
      () async {
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          classCount: 1,
          funcsPerClass: 1,
          exitWithoutPausing: true,
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final ServiceCoverage result = await collectCoverageFromService(
          service,
        );
        expect(result.problems, contains(contains('exited without pausing')));
      },
    );

    test('collects once per isolate group and merges across groups', () async {
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 1,
        multiIsolateGroups: true,
      );
      addTearDown(fakeVm.close);

      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);

      final ServiceCoverage result = await collectCoverageFromService(service);
      expect(result.problems, isEmpty);
      // 2 groups (group 1 has 2 isolates -> collected once; group 2 has 1 ->
      // collected once), so line 10 hit count is 2, not 3.
      expect(result.isolatesCollected, 2);
      expect(result.hitMaps['package:pkg/a.dart']!.lineHits[10], 2);
      expect(result.hitMaps['package:pkg/a.dart']!.funcHits![10], 2);
    });

    test(
      'resolves function script URI when location.script omits uri',
      () async {
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          classCount: 1,
          funcsPerClass: 1,
          omitScriptUriOnFuncRef: true,
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final ServiceCoverage result = await collectCoverageFromService(
          service,
        );
        expect(result.problems, isEmpty);
        final pkg_coverage.HitMap? map = result.hitMaps['package:pkg/a.dart'];
        expect(map, isNotNull);
        expect(map!.funcNames, {10: 'C0.m0'});
      },
    );

    test('records partial failure when getObject returns a Sentinel for an exiting isolate', () async {
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 1,
        multiIsolateGroups: true,
        sentinelIsolateId: 'isolates/3',
      );
      addTearDown(fakeVm.close);

      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);

      final ServiceCoverage result = await collectCoverageFromService(service)
          .timeout(const Duration(seconds: 5));
      expect(result.isolatesCollected, 1);
      expect(
        result.problems,
        contains(
          contains('Isolate isolates/3 exited before coverage was collected.'),
        ),
      );
      expect(result.hitMaps['package:pkg/a.dart']!.lineHits[10], 1);
    });

    test('skips runner isolate group when runnerIsRoot is true and collects both when false', () async {
      final _FakeVmWebSocket fakeVmTrue = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 1,
        multiIsolateGroups: true,
      );
      addTearDown(fakeVmTrue.close);

      final WebSocket wsTrue = await WebSocket.connect(
        fakeVmTrue.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final serviceTrue = VmService(
        wsTrue,
        wsTrue.add,
        disposeHandler: wsTrue.close,
      );
      addTearDown(serviceTrue.dispose);

      final ServiceCoverage skipped = await collectCoverageFromService(
        serviceTrue,
        runnerIsRoot: true,
      );
      expect(skipped.problems, isEmpty);
      expect(skipped.isolatesCollected, 1);
      expect(skipped.hitMaps['package:pkg/a.dart']!.lineHits[10], 1);
      expect(fakeVmTrue.sourceReportIsolateIds, ['isolates/3']);
      expect(fakeVmTrue.objectIsolateIds.toSet(), {'isolates/3'});
      expect(fakeVmTrue.resumed.isCompleted, isTrue);

      final _FakeVmWebSocket fakeVmFalse = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 1,
        multiIsolateGroups: true,
      );
      addTearDown(fakeVmFalse.close);

      final WebSocket wsFalse = await WebSocket.connect(
        fakeVmFalse.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final serviceFalse = VmService(
        wsFalse,
        wsFalse.add,
        disposeHandler: wsFalse.close,
      );
      addTearDown(serviceFalse.dispose);

      final ServiceCoverage collectedAll = await collectCoverageFromService(
        serviceFalse,
      );
      expect(collectedAll.problems, isEmpty);
      expect(collectedAll.isolatesCollected, 2);
      expect(collectedAll.hitMaps['package:pkg/a.dart']!.lineHits[10], 2);
      expect(fakeVmFalse.sourceReportIsolateIds, containsAll(['isolates/3']));
      expect(
        fakeVmFalse.sourceReportIsolateIds.any(
          (String id) => id == 'isolates/1' || id == 'isolates/2',
        ),
        isTrue,
      );
    });

    test('resumes main without hanging when runnerIsRoot is true and no suite group ran', () async {
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        classCount: 1,
        funcsPerClass: 1,
      );
      addTearDown(fakeVm.close);

      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);

      final ServiceCoverage result = await collectCoverageFromService(
        service,
        runnerIsRoot: true,
      ).timeout(const Duration(seconds: 5));
      expect(result.problems, isEmpty);
      expect(result.isolatesCollected, 0);
      expect(result.hitMaps, isEmpty);
      expect(fakeVm.sourceReportIsolateIds, isEmpty);
      expect(fakeVm.objectIsolateIds, isEmpty);
      expect(fakeVm.resumed.isCompleted, isTrue);
    });

    test(
      'skips runner group when suite starts dynamically via onIsolateEvent',
      () async {
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          classCount: 1,
          funcsPerClass: 1,
          emitStreamedSuiteAfterGetVm: true,
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final ServiceCoverage result = await collectCoverageFromService(
          service,
          runnerIsRoot: true,
        ).timeout(const Duration(seconds: 5));
        expect(result.problems, isEmpty);
        expect(result.isolatesCollected, 1);
        expect(fakeVm.sourceReportIsolateIds, ['isolates/suite']);
        expect(fakeVm.objectIsolateIds.toSet(), {'isolates/suite'});
        expect(fakeVm.resumed.isCompleted, isTrue);
      },
    );
    test('pipelines script -> library -> class getObject calls without turn-by-turn barriers', () async {
      final gate0 = Completer<void>();
      final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
        scriptUri: 'package:pkg/a.dart',
        scriptCount: 20,
        classCount: 1,
        funcsPerClass: 1,
        objectGates: {'scripts/0': gate0},
      );
      addTearDown(fakeVm.close);

      final WebSocket ws = await WebSocket.connect(
        fakeVm.httpUri
            .replace(scheme: 'ws', pathSegments: const ['ws'])
            .toString(),
      );
      final service = VmService(ws, ws.add, disposeHandler: ws.close);
      addTearDown(service.dispose);

      final Future<ServiceCoverage> collectFuture = collectCoverageFromService(
        service,
      );

      // Even while scripts/0 has not responded (and across >16 scripts), all
      // remaining scripts and their downstream libraries and classes must be
      // requested without waiting turn-by-turn.
      await Future.wait([
        for (var i = 0; i < 20; i++) fakeVm.waitForObjectRequest('scripts/$i'),
        for (var i = 1; i < 20; i++)
          fakeVm.waitForObjectRequest('libraries/$i'),
        for (var i = 1; i < 20; i++)
          fakeVm.waitForObjectRequest('classes/${i}_0'),
      ]).timeout(const Duration(seconds: 5));

      gate0.complete();
      final ServiceCoverage result = await collectFuture.timeout(
        const Duration(seconds: 5),
      );
      expect(result.problems, isEmpty);
      expect(result.hitMaps, hasLength(20));
      expect(result.hitMaps['package:pkg/s0.dart']!.funcNames, {10: 'C0.m0'});
      expect(result.hitMaps['package:pkg/s19.dart']!.funcNames, {10: 'C0.m0'});
    });

    test(
      'deduplicates shared libraries, scripts, and class refs during prefetch',
      () async {
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          scriptCount: 3,
          sharedLibrary: true,
          duplicateRangePerScript: true,
          duplicateClassRefInLibrary: true,
          classCount: 2,
          funcsPerClass: 1,
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final ServiceCoverage result = await collectCoverageFromService(
          service,
        );
        expect(result.problems, isEmpty);
        expect(result.hitMaps, hasLength(3));
        for (final id in [
          'scripts/0',
          'scripts/1',
          'scripts/2',
          'libraries/0',
          'classes/0_0',
          'classes/0_1',
        ]) {
          expect(
            fakeVm.objectIds.where((seen) => seen == id),
            hasLength(1),
            reason:
                'expected single getObject for $id, saw ${fakeVm.objectIds}',
          );
        }
      },
    );

    test('handles speculative Sentinel and late RPCError without unhandled zone errors', () async {
      final zoneErrors = <Object>[];
      await runZonedGuarded(() async {
        // 1. Downstream Sentinel on libraries/0 arrives while scripts/1 is
        // still gated; later libraries/1 returns RPCError after collection
        // has already aborted on SentinelException.
        final gate1 = Completer<void>();
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          scriptCount: 2,
          classCount: 1,
          funcsPerClass: 1,
          objectGates: {'scripts/1': gate1},
          sentinelObjectIds: {'libraries/0'},
          errorObjectIds: {'libraries/1': 'late rpc error'},
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final Future<ServiceCoverage> collectFuture =
            collectCoverageFromService(service);
        await fakeVm
            .waitForObjectRequest('libraries/0')
            .timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        gate1.complete();

        final ServiceCoverage result = await collectFuture.timeout(
          const Duration(seconds: 5),
        );
        expect(
          result.problems,
          contains(
            contains(
              'Isolate isolates/1 exited before coverage was collected.',
            ),
          ),
        );
        await fakeVm
            .waitForObjectRequest('libraries/1')
            .timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }, (Object error, StackTrace _) => zoneErrors.add(error));
      expect(zoneErrors, isEmpty);
    });

    test('propagates speculative RPCError when awaited without unhandled zone errors', () async {
      final zoneErrors = <Object>[];
      await runZonedGuarded(() async {
        final gate0 = Completer<void>();
        final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
          scriptUri: 'package:pkg/a.dart',
          scriptCount: 2,
          classCount: 1,
          funcsPerClass: 1,
          objectGates: {'scripts/0': gate0},
          errorObjectIds: {'classes/1_0': 'class lookup failed'},
        );
        addTearDown(fakeVm.close);

        final WebSocket ws = await WebSocket.connect(
          fakeVm.httpUri
              .replace(scheme: 'ws', pathSegments: const ['ws'])
              .toString(),
        );
        final service = VmService(ws, ws.add, disposeHandler: ws.close);
        addTearDown(service.dispose);

        final Future<ServiceCoverage> collectFuture =
            collectCoverageFromService(service);
        // Attach an expectation before awaiting so Dart does not flag the
        // future as unhandled if it rejects while we pause.
        final Future<void> expectedError = expectLater(
          collectFuture,
          throwsA(isA<RPCError>()),
        );
        await fakeVm
            .waitForObjectRequest('classes/1_0')
            .timeout(const Duration(seconds: 5));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        gate0.complete();
        await expectedError.timeout(const Duration(seconds: 5));
      }, (Object error, StackTrace _) => zoneErrors.add(error));
      expect(zoneErrors, isEmpty);
    });

    test(
      'handles scripts missing library and libraries missing classes cleanly',
      () async {
        for (final (omitLib, omitClasses) in const [
          (true, false),
          (false, true),
        ]) {
          final _FakeVmWebSocket fakeVm = await _FakeVmWebSocket.start(
            scriptUri: 'package:pkg/a.dart',
            classCount: 1,
            funcsPerClass: 1,
            omitLibraryOnScript: omitLib,
            omitClassesOnLibrary: omitClasses,
          );
          addTearDown(fakeVm.close);

          final WebSocket ws = await WebSocket.connect(
            fakeVm.httpUri
                .replace(scheme: 'ws', pathSegments: const ['ws'])
                .toString(),
          );
          final service = VmService(ws, ws.add, disposeHandler: ws.close);
          addTearDown(service.dispose);

          final ServiceCoverage result = await collectCoverageFromService(
            service,
          );
          expect(result.problems, isEmpty);
          expect(result.hitMaps['package:pkg/a.dart']!.lineHits[10], 1);
        }
      },
    );

    test('ignores synchronous RPCError when service is disposed before prefetch continuation runs', () async {
      final zoneErrors = <Object>[];
      await runZonedGuarded(() async {
        final inController = StreamController<String>(sync: true);
        addTearDown(inController.close);

        late final VmService service;
        Object? script0ReqId;
        Object? script1ReqId;

        const isoMain = <String, Object>{
          'type': '@Isolate',
          'fixedId': true,
          'id': 'isolates/1',
          'name': 'main',
          'number': '1',
          'isolateGroupId': 'isolateGroups/1',
        };

        service = VmService(inController.stream, (String raw) {
          final msg = jsonDecode(raw) as Map<String, dynamic>;
          final Object? id = msg['id'];
          final method = msg['method'] as String;
          final Map<String, dynamic> params =
              (msg['params'] as Map?)?.cast<String, dynamic>() ?? const {};
          if (method == 'getObject') {
            final objectId = params['objectId'] as String;
            if (objectId == 'scripts/0') script0ReqId = id;
            if (objectId == 'scripts/1') script1ReqId = id;
            if (script0ReqId != null && script1ReqId != null) {
              // Complete scripts/1 with Sentinel and scripts/0 with Script,
              // then synchronously dispose service before scripts/0's .then
              // microtask runs so prefetch('libraries/0') hits _disposed.
              scheduleMicrotask(() {
                inController.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': script1ReqId,
                    'result': {
                      'type': 'Sentinel',
                      'kind': 'Collected',
                      'valueAsString': '<collected>',
                    },
                  }),
                );
                inController.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': script0ReqId,
                    'result': {
                      'type': 'Script',
                      'fixedId': true,
                      'id': 'scripts/0',
                      'uri': 'package:pkg/s0.dart',
                      'library': {
                        'type': '@Library',
                        'fixedId': true,
                        'id': 'libraries/0',
                        'name': 'pkg',
                        'uri': 'package:pkg/s0.dart',
                      },
                      'tokenPosTable': const <Object>[],
                    },
                  }),
                );
                unawaited(service.dispose());
              });
            }
            return;
          }
          final Map<String, Object> result = switch (method) {
            'streamListen' || 'resume' => {'type': 'Success'},
            'getVM' => {
              'type': 'VM',
              'name': 'vm',
              'isolates': [isoMain],
            },
            'getIsolate' => {
              'type': 'Isolate',
              'id': 'isolates/1',
              'name': 'main',
              'number': '1',
              'isolateGroupId': 'isolateGroups/1',
              'pauseEvent': {
                'type': 'Event',
                'kind': 'PauseExit',
                'isolate': isoMain,
              },
              'libraries': const <Object>[],
            },
            'getSourceReport' => {
              'type': 'SourceReport',
              'scripts': [
                {
                  'type': '@Script',
                  'fixedId': true,
                  'id': 'scripts/0',
                  'uri': 'package:pkg/s0.dart',
                },
                {
                  'type': '@Script',
                  'fixedId': true,
                  'id': 'scripts/1',
                  'uri': 'package:pkg/s1.dart',
                },
              ],
              'ranges': [
                {
                  'scriptIndex': 0,
                  'startPos': 0,
                  'endPos': 10,
                  'compiled': true,
                },
                {
                  'scriptIndex': 1,
                  'startPos': 0,
                  'endPos': 10,
                  'compiled': true,
                },
              ],
            },
            _ => throw StateError('unexpected method: $method'),
          };
          scheduleMicrotask(() {
            if (!inController.isClosed) {
              inController.add(
                jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}),
              );
            }
          });
        }, disposeHandler: inController.close);

        final ServiceCoverage result = await collectCoverageFromService(service)
            .timeout(const Duration(seconds: 5));
        expect(
          result.problems,
          contains(
            contains(
              'Isolate isolates/1 exited before coverage was collected.',
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
      }, (Object error, StackTrace _) => zoneErrors.add(error));
      expect(zoneErrors, isEmpty);
    });
  });

  group('Real VM without a line to count', () {
    Future<int> finish(Directory tmp, String library) async {
      final counted = File('${tmp.path}/counted.dart')
        ..writeAsStringSync(library);
      final main = File('${tmp.path}/main.dart')
        ..writeAsStringSync('''
import 'counted.dart';

void main() {
  if (used == 0) throw StateError('unreachable');
}
''');
      final map = File('${tmp.path}/map.json')
        ..writeAsStringSync(
          jsonEncode({counted.uri.toString(): 'pkg/lib/counted.dart'}),
        );
      final config = CoverageConfig(
        output: '${tmp.path}/out.dat',
        uriMapPath: map.path,
        manifestPath: null,
        generatedPath: null,
        serviceInfoPath: '${tmp.path}/service.json',
      );
      final Process vm = await Process.start(Platform.resolvedExecutable, [
        ...config.vmFlags,
        main.path,
      ]);
      addTearDown(vm.kill);
      final session = CoverageSession.attach(config, vm);
      return await session.finish(await vm.exitCode);
    }

    test('passes with an empty file for each kind of constant', () async {
      for (final MapEntry<String, String> entry in {
        'a constant': 'const used = 1;',
        'a static constant': '''
const used = C.a;
abstract final class C { static const a = 1; }
''',
        'a class with a default constructor': '''
const used = 1;
class C {}
''',
        'abstract members': '''
const used = 1;
abstract interface class C { int f(); int get g; }
''',
        'an enum with a constructor': '''
const used = 1;
enum E { a(1), b.twice(2); const E(this.n); const E.twice(this.n); final int n; }
''',
        'types': '''
const used = 1;
typedef F = int Function(int);
sealed class S {}
final class T extends S {}
''',
      }.entries) {
        final Directory tmp = await Directory.systemTemp.createTemp('cov_no_');
        addTearDown(() => tmp.deleteSync(recursive: true));
        expect(await finish(tmp, entry.value), 0, reason: entry.key);
        expect(
          File('${tmp.path}/out.dat').readAsStringSync(),
          isEmpty,
          reason: entry.key,
        );
      }
    });

    test('a function beside the constants is counted', () async {
      final Directory tmp = await Directory.systemTemp.createTemp('cov_no_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      expect(await finish(tmp, 'const used = 1;\nint f() => 2;\n'), 0);
      expect(
        File('${tmp.path}/out.dat').readAsStringSync(),
        contains('FNDA:0,f\n'),
      );
    });
  });

  group('Real VM LCOV parity with package:coverage', () {
    test(
      'matches package:coverage across classes, mixins, extensions, '
      'getters/setters, constructors, parts, closures, and top-level functions',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'cov_parity_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));

        final mixinFile = File('${tmp.path}/cross_mixin.dart')
          ..writeAsStringSync('''
mixin CrossMixin {
  int crossHit(int x) => x + 1;
  int crossMiss() => 99;
}
''');
        final partFile = File('${tmp.path}/fixture_part.dart')
          ..writeAsStringSync('''
part of 'fixture.dart';

int partHit(int n) {
  int partClosure(int k) => k * 2;
  return n > 0 ? partClosure(n) : 0;
}

int partMiss() => 42;
''');
        final mainFile = File('${tmp.path}/fixture.dart')
          ..writeAsStringSync('''
import 'dart:isolate';

import 'cross_mixin.dart';

part 'fixture_part.dart';

int topHit(int a) {
  int nestedHit(int b) => a + b;
  int nestedMiss() => 7;
  if (a < 0) {
    return nestedMiss();
  }
  return nestedHit(1);
}

int topMiss() => 123;

mixin LocalMixin {
  int localHit() => 10;
  int localMiss() => 20;
}

class Base {
  Base();
  Base.named(this.field);
  factory Base.make() => Base();

  int field = 3;
  int get value => field;
  set value(int next) => field = next;
  int operator +(int other) => field + other;

  static int staticHit() => 5;
  static int staticMiss() => 6;
}

class Derived extends Base with LocalMixin, CrossMixin {
  Derived() : super();

  @override
  int get value => super.value + 1;
}

abstract class AbstractShape {
  int area();
  int concrete() => 8;
}

extension IntExt on int {
  int doubled() => this * 2;
  int tripled() => this * 3;
}

extension type Meter(int raw) {
  int asCm() => raw * 100;
  int unused() => 0;
}

Future<void> main() async {
  final d = Derived();
  d.value = 10;
  final named = Base.named(2);
  final made = Base.make();
  final int sum =
      topHit(3) +
      partHit(4) +
      d.value +
      (d + 1) +
      d.localHit() +
      d.crossHit(2) +
      Base.staticHit() +
      named.field +
      made.field +
      5.doubled() +
      Meter(2).asCm();
  if (sum < 0) {
    print(AbstractShape);
  }
  final int isolated = await Isolate.run(() => topHit(1));
  if (isolated < 0) {
    throw StateError('unreachable');
  }
}
''');

        final uriMap = <String, String>{
          mainFile.uri.toString(): 'pkg/lib/fixture.dart',
          partFile.uri.toString(): 'pkg/lib/fixture_part.dart',
          mixinFile.uri.toString(): 'pkg/lib/cross_mixin.dart',
        };
        final Set<String> manifest = parseManifest(uriMap.values);

        // 1. Reference run via package:coverage.
        final refInfo = File('${tmp.path}/ref_service.json');
        final Process refProc = await Process.start(
          Platform.resolvedExecutable,
          [
            ..._legacyServiceFlags,
            '--pause-isolates-on-exit',
            '--enable-vm-service=0',
            '--branch-coverage',
            '--write-service-info=${refInfo.path}',
            mainFile.path,
          ],
        );
        addTearDown(refProc.kill);
        final Uri refUri = await awaitServiceUri(refInfo, refProc.exitCode);
        final Map<String, dynamic> refJson = await pkg_coverage.collect(
          refUri,
          true,
          true,
          false,
          const <String>{},
          functionCoverage: true,
          branchCoverage: true,
          timeout: const Duration(seconds: 15),
        );
        expect(await refProc.exitCode, 0);
        final LcovResult refLcov = lcovFromCoverage(
          coverageJson: refJson,
          uriMap: uriMap,
          manifest: manifest,
        );
        expect(refLcov.error, isNull);

        // 2. Production CoverageSession run with our collector.
        final uriMapFile = File('${tmp.path}/map.json')
          ..writeAsStringSync(jsonEncode(uriMap));
        final manifestFile = File('${tmp.path}/manifest')
          ..writeAsStringSync('${manifest.join('\n')}\n');
        final ourInfo = File('${tmp.path}/our_service.json');
        final ourOut = File('${tmp.path}/our.lcov');
        final ourConfig = CoverageConfig(
          output: ourOut.path,
          uriMapPath: uriMapFile.path,
          manifestPath: manifestFile.path,
          generatedPath: null,
          serviceInfoPath: ourInfo.path,
        );
        final Process ourProc = await Process.start(
          Platform.resolvedExecutable,
          [...ourConfig.vmFlags, mainFile.path],
        );
        addTearDown(ourProc.kill);
        final session = CoverageSession.attach(ourConfig, ourProc);
        final int ourVmCode = await ourProc.exitCode;
        expect(await session.finish(ourVmCode), 0);

        final String ourLcov = ourOut.readAsStringSync();
        expect(ourLcov, equals(refLcov.lcov));
        expect(ourLcov, contains('SF:pkg/lib/fixture.dart\n'));
        expect(ourLcov, contains('SF:pkg/lib/fixture_part.dart\n'));
        expect(ourLcov, contains('SF:pkg/lib/cross_mixin.dart\n'));
        expect(ourLcov, contains('FNDA:0,topMiss\n'));
        expect(ourLcov, contains('FNDA:0,partMiss\n'));
        expect(ourLcov, contains('FNDA:0,Base.staticMiss\n'));
        expect(ourLcov, contains('FNDA:0,IntExt.tripled\n'));
        expect(ourLcov, contains('BRDA:'));
      },
    );

    test('honours coverage:ignore-line, ignore-start/end, and ignore-file in real VM run', () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'cov_ignore_vm_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));

      final ignoredFile = File('${tmp.path}/ignored_file.dart')
        ..writeAsStringSync('''
// coverage:ignore-file
int alwaysIgnoredFileFn(int x) {
  if (x < 0) {
    return -1;
  }
  return x + 1;
}
''');
      final mainFile = File('${tmp.path}/main.dart')
        ..writeAsStringSync('''
import 'ignored_file.dart';

int exercise(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-line
  }
  // coverage:ignore-start
  if (n > 1000) {
    return 1000;
  }
  // coverage:ignore-end
  return n == 0 ? 0 : 1;
}

int ignoredFunction() => 7; // coverage:ignore-line

// coverage:ignore-start
int ignoredBlockFunction(int v) {
  return v > 0 ? v : 0;
}
// coverage:ignore-end

void main() {
  exercise(0);
  exercise(5);
  alwaysIgnoredFileFn(1);
}
''');

      final uriMap = <String, String>{
        mainFile.uri.toString(): 'pkg/lib/main.dart',
        ignoredFile.uri.toString(): 'pkg/lib/ignored_file.dart',
      };
      final Set<String> manifest = parseManifest(uriMap.values);

      // 1. Reference run via package:coverage with checkIgnoredLines: true.
      final refInfo = File('${tmp.path}/ref_service.json');
      final Process refProc = await Process.start(Platform.resolvedExecutable, [
        ..._legacyServiceFlags,
        '--pause-isolates-on-exit',
        '--enable-vm-service=0',
        '--branch-coverage',
        '--write-service-info=${refInfo.path}',
        mainFile.path,
      ]);
      addTearDown(refProc.kill);
      final Uri refUri = await awaitServiceUri(refInfo, refProc.exitCode);
      final Map<String, dynamic> refJson = await pkg_coverage.collect(
        refUri,
        true,
        true,
        false,
        const <String>{},
        functionCoverage: true,
        branchCoverage: true,
        timeout: const Duration(seconds: 15),
      );
      expect(await refProc.exitCode, 0);
      final LcovResult refLcov = lcovFromCoverage(
        coverageJson: refJson,
        uriMap: uriMap,
        manifest: manifest,
      );
      expect(refLcov.error, isNull);
      final List<Map<String, dynamic>> rawList = (refJson['coverage'] as List)
          .cast<Map<String, dynamic>>();
      final Map<String, pkg_coverage.HitMap> stockHitMaps =
          pkg_coverage.HitMap.parseJsonSync(
            rawList,
            checkIgnoredLines: true,
            ignoredLinesInFilesCache: <String, List<List<int>>?>{},
            resolver: _TestFileUriResolver(),
          );
      final String stockLcov = stockHitMaps.formatLcov(
        _TestMapResolver(uriMap),
      );

      // 2. Production CoverageSession run with our collector.
      final uriMapFile = File('${tmp.path}/map.json')
        ..writeAsStringSync(jsonEncode(uriMap));
      final manifestFile = File('${tmp.path}/manifest')
        ..writeAsStringSync('${manifest.join('\n')}\n');
      final ourInfo = File('${tmp.path}/service.json');
      final ourOut = File('${tmp.path}/out.lcov');
      final config = CoverageConfig(
        output: ourOut.path,
        uriMapPath: uriMapFile.path,
        manifestPath: manifestFile.path,
        generatedPath: null,
        serviceInfoPath: ourInfo.path,
      );
      final Process proc = await Process.start(Platform.resolvedExecutable, [
        ...config.vmFlags,
        mainFile.path,
      ]);
      addTearDown(proc.kill);
      final session = CoverageSession.attach(config, proc);
      final int vmCode = await proc.exitCode;
      expect(await session.finish(vmCode), 0);

      final String lcov = ourOut.readAsStringSync();
      expect(lcov, equals(refLcov.lcov));
      expect(lcov, contains('SF:pkg/lib/main.dart\n'));
      expect(lcov, isNot(contains('SF:pkg/lib/ignored_file.dart')));
      expect(stockLcov, isNot(contains('SF:pkg/lib/ignored_file.dart')));
      // Line 5 (`return -1; // coverage:ignore-line`) and lines 8-10 (`ignore-start`/`end`) are excluded.
      expect(lcov, isNot(contains('DA:5,')));
      expect(lcov, isNot(contains('DA:8,')));
      expect(lcov, isNot(contains('DA:9,')));
      expect(lcov, isNot(contains('BRDA:8,')));
      // Exercised line 12 (`return n == 0 ? 0 : 1;`) and branch on line 4 remain.
      expect(lcov, contains('DA:12,1\n'));
      expect(lcov, contains('BRDA:4,'));
      // DA/LF/LH/BRDA match stock package:coverage.
      for (final tag in ['DA:', 'LF:', 'LH:', 'BRDA:']) {
        final List<String> ours = _linesStarting(lcov, tag);
        final List<String> stock = _linesStarting(stockLcov, tag);
        expect(ours, equals(stock), reason: 'mismatch for $tag');
      }
      // Ignored functions must not emit FN/FNDA records.
      expect(lcov, isNot(contains('ignoredFunction')));
      expect(lcov, isNot(contains('ignoredBlockFunction')));
    });
  });
}

List<String> _linesStarting(String text, String prefix) => <String>[
  for (final String line in const LineSplitter().convert(text))
    if (line.startsWith(prefix)) line,
];

class _TestFileUriResolver implements pkg_coverage.Resolver {
  @override
  String? get packagesPath => null;

  @override
  String? get packagePath => null;

  @override
  String? get sdkRoot => null;

  @override
  List<String> get failed => const [];

  @override
  String? resolve(String scriptUri) {
    final Uri? uri = Uri.tryParse(scriptUri);
    if (uri == null || uri.scheme != 'file') return null;
    return File.fromUri(uri).path;
  }

  @override
  String? resolveSymbolicLinks(String path) => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestMapResolver implements pkg_coverage.Resolver {
  _TestMapResolver(this._map);

  final Map<String, String> _map;

  @override
  String? get packagesPath => null;

  @override
  String? get packagePath => null;

  @override
  String? get sdkRoot => null;

  @override
  List<String> get failed => const [];

  @override
  String? resolve(String scriptUri) => _map[scriptUri];

  @override
  String? resolveSymbolicLinks(String path) => path;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeVmWebSocket {
  _FakeVmWebSocket._(
    this._server, {
    required this.scriptUri,
    required this.classCount,
    required this.funcsPerClass,
    this.scriptCount = 1,
    this.sharedLibrary = false,
    this.duplicateRangePerScript = false,
    this.duplicateClassRefInLibrary = false,
    this.omitLibraryOnScript = false,
    this.omitClassesOnLibrary = false,
    this.objectGates = const {},
    this.sentinelObjectIds = const {},
    this.errorObjectIds = const {},
    this.extraIgnoredScriptUri,
    this.omitLocationOnFirstFuncRef = false,
    this.omitLineOnSecondFuncRef = false,
    this.omitOwnerNameOnFuncRef = false,
    this.exitWithoutPausing = false,
    this.multiIsolateGroups = false,
    this.omitScriptUriOnFuncRef = false,
    this.sentinelIsolateId,
    this.emitStreamedSuiteAfterGetVm = false,
    this.reportNoLines = false,
  }) {
    _server.listen((request) async {
      final WebSocket ws = await WebSocketTransformer.upgrade(request);
      _sockets.add(ws);
      ws.listen((raw) {
        unawaited(_onMessage(ws, raw as String));
      });
    });
  }

  final HttpServer _server;
  final String scriptUri;
  final int classCount;
  final int funcsPerClass;
  final int scriptCount;
  final bool sharedLibrary;
  final bool duplicateRangePerScript;
  final bool duplicateClassRefInLibrary;
  final bool omitLibraryOnScript;
  final bool omitClassesOnLibrary;
  final Map<String, Completer<void>> objectGates;
  final Set<String> sentinelObjectIds;
  final Map<String, String> errorObjectIds;
  final String? extraIgnoredScriptUri;
  final bool omitLocationOnFirstFuncRef;
  final bool omitLineOnSecondFuncRef;
  final bool omitOwnerNameOnFuncRef;
  final bool exitWithoutPausing;
  final bool multiIsolateGroups;
  final bool omitScriptUriOnFuncRef;
  final String? sentinelIsolateId;
  final bool emitStreamedSuiteAfterGetVm;
  final bool reportNoLines;
  final List<WebSocket> _sockets = <WebSocket>[];
  final Completer<void> resumed = Completer<void>();
  int getObjectCalls = 0;
  final List<String> objectIds = <String>[];
  final List<String> sourceReportIsolateIds = <String>[];
  final List<String> objectIsolateIds = <String>[];
  final Map<String, Completer<void>> _requestedCompleters =
      <String, Completer<void>>{};
  bool _closed = false;

  Uri get httpUri => Uri.parse('http://127.0.0.1:${_server.port}/');

  Future<void> waitForObjectRequest(String objectId) =>
      _requestedCompleters.putIfAbsent(objectId, Completer<void>.new).future;

  static Future<_FakeVmWebSocket> start({
    required String scriptUri,
    required int classCount,
    required int funcsPerClass,
    int scriptCount = 1,
    bool sharedLibrary = false,
    bool duplicateRangePerScript = false,
    bool duplicateClassRefInLibrary = false,
    bool omitLibraryOnScript = false,
    bool omitClassesOnLibrary = false,
    Map<String, Completer<void>> objectGates = const {},
    Set<String> sentinelObjectIds = const {},
    Map<String, String> errorObjectIds = const {},
    String? extraIgnoredScriptUri,
    bool omitLocationOnFirstFuncRef = false,
    bool omitLineOnSecondFuncRef = false,
    bool omitOwnerNameOnFuncRef = false,
    bool exitWithoutPausing = false,
    bool multiIsolateGroups = false,
    bool omitScriptUriOnFuncRef = false,
    String? sentinelIsolateId,
    bool emitStreamedSuiteAfterGetVm = false,
    bool reportNoLines = false,
  }) async => _FakeVmWebSocket._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    scriptUri: scriptUri,
    classCount: classCount,
    funcsPerClass: funcsPerClass,
    scriptCount: scriptCount,
    sharedLibrary: sharedLibrary,
    duplicateRangePerScript: duplicateRangePerScript,
    duplicateClassRefInLibrary: duplicateClassRefInLibrary,
    omitLibraryOnScript: omitLibraryOnScript,
    omitClassesOnLibrary: omitClassesOnLibrary,
    objectGates: objectGates,
    sentinelObjectIds: sentinelObjectIds,
    errorObjectIds: errorObjectIds,
    extraIgnoredScriptUri: extraIgnoredScriptUri,
    omitLocationOnFirstFuncRef: omitLocationOnFirstFuncRef,
    omitLineOnSecondFuncRef: omitLineOnSecondFuncRef,
    omitOwnerNameOnFuncRef: omitOwnerNameOnFuncRef,
    exitWithoutPausing: exitWithoutPausing,
    multiIsolateGroups: multiIsolateGroups,
    omitScriptUriOnFuncRef: omitScriptUriOnFuncRef,
    sentinelIsolateId: sentinelIsolateId,
    emitStreamedSuiteAfterGetVm: emitStreamedSuiteAfterGetVm,
    reportNoLines: reportNoLines,
  );

  Future<void> _onMessage(WebSocket ws, String raw) async {
    final msg = jsonDecode(raw) as Map<String, dynamic>;
    final Object? id = msg['id'];
    final method = msg['method'] as String;
    final Map<String, dynamic> params =
        (msg['params'] as Map?)?.cast<String, dynamic>() ?? const {};
    if (method == 'getObject') {
      final objectId = params['objectId'] as String;
      getObjectCalls++;
      objectIds.add(objectId);
      objectIsolateIds.add(params['isolateId'] as String);
      final Completer<void> req = _requestedCompleters.putIfAbsent(
        objectId,
        Completer<void>.new,
      );
      if (!req.isCompleted) req.complete();
      final Completer<void>? gate = objectGates[objectId];
      if (gate != null) await gate.future;
      if (_closed || ws.readyState != WebSocket.open) return;
      final String? errorMessage = errorObjectIds[objectId];
      if (errorMessage != null) {
        ws.add(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'code': -32000, 'message': errorMessage},
          }),
        );
        return;
      }
    }
    if (_closed || ws.readyState != WebSocket.open) return;
    ws.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'result': _handle(method, params, ws),
      }),
    );
  }

  Future<void> close() async {
    _closed = true;
    for (final Completer<void> gate in objectGates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    for (final WebSocket ws in _sockets) {
      await ws.close();
    }
    await _server.close(force: true);
  }

  String _scriptUriForIndex(int index) =>
      scriptCount == 1 ? scriptUri : 'package:pkg/s$index.dart';

  int _libIndexForScript(int scriptIndex) => sharedLibrary ? 0 : scriptIndex;

  Map<String, Object> _scriptRefForIndex(int index) => {
    'type': '@Script',
    'fixedId': true,
    'id': 'scripts/$index',
    'uri': _scriptUriForIndex(index),
  };

  Map<String, Object> _libRefForIndex(int libIndex) => {
    'type': '@Library',
    'fixedId': true,
    'id': 'libraries/$libIndex',
    'name': 'pkg$libIndex',
    'uri': _scriptUriForIndex(libIndex),
  };

  Map<String, dynamic> _handle(
    String method,
    Map<String, dynamic> params,
    WebSocket ws,
  ) {
    final Map<String, Object> scriptRef = _scriptRefForIndex(0);
    final Map<String, Object> libRef = _libRefForIndex(0);
    final Map<String, Object> isoMain = {
      'type': '@Isolate',
      'fixedId': true,
      'id': 'isolates/1',
      'name': 'main',
      'number': '1',
      'isolateGroupId': 'isolateGroups/1',
    };
    final Map<String, Object> isoSiblingSameGroup = {
      'type': '@Isolate',
      'fixedId': true,
      'id': 'isolates/2',
      'name': 'worker1',
      'number': '2',
      'isolateGroupId': 'isolateGroups/1',
    };
    final Map<String, Object> isoGroup2 = {
      'type': '@Isolate',
      'fixedId': true,
      'id': 'isolates/3',
      'name': 'worker2',
      'number': '3',
      'isolateGroupId': 'isolateGroups/2',
    };
    switch (method) {
      case 'getVM':
        final List<Map<String, Object>> isolates = [
          if (multiIsolateGroups) ...[isoSiblingSameGroup, isoGroup2],
          if (exitWithoutPausing)
            {
              'type': '@Isolate',
              'fixedId': true,
              'id': 'isolates/lost',
              'name': 'lost',
              'number': '9',
              'isolateGroupId': 'isolateGroups/lost',
            },
          isoMain,
        ];
        if (exitWithoutPausing) {
          ws.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'method': 'streamNotify',
              'params': {
                'streamId': 'Isolate',
                'event': {
                  'type': 'Event',
                  'kind': 'IsolateExit',
                  'isolate': {
                    'type': '@Isolate',
                    'fixedId': true,
                    'id': 'isolates/lost',
                    'name': 'lost',
                    'number': '9',
                    'isolateGroupId': 'isolateGroups/lost',
                  },
                },
              },
            }),
          );
        }
        if (emitStreamedSuiteAfterGetVm) {
          scheduleMicrotask(() {
            final Map<String, Object> helper = {
              'type': '@Isolate',
              'fixedId': true,
              'id': 'isolates/helper',
              'name': 'helper',
              'number': '10',
              'isolateGroupId': 'isolateGroups/1',
            };
            final Map<String, Object> suite = {
              'type': '@Isolate',
              'fixedId': true,
              'id': 'isolates/suite',
              'name': 'test_suite:suite.dart',
              'number': '11',
              'isolateGroupId': 'isolateGroups/suite',
            };
            void sendEvent(
              String stream,
              String kind,
              Map<String, Object> iso,
            ) {
              ws.add(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'method': 'streamNotify',
                  'params': {
                    'streamId': stream,
                    'event': {'type': 'Event', 'kind': kind, 'isolate': iso},
                  },
                }),
              );
            }

            sendEvent('Isolate', 'IsolateStart', helper);
            sendEvent('Isolate', 'IsolateStart', suite);
            sendEvent('Debug', 'PauseExit', helper);
            sendEvent('Debug', 'PauseExit', suite);
            sendEvent('Debug', 'PauseExit', isoMain);
          });
        }
        return {'type': 'VM', 'name': 'vm', 'isolates': isolates};
      case 'streamListen':
        return {'type': 'Success'};
      case 'getIsolate':
        final isoId = params['isolateId'] as String;
        final Map<String, Object> ref = switch (isoId) {
          'isolates/2' => isoSiblingSameGroup,
          'isolates/3' => isoGroup2,
          _ => isoMain,
        };
        final bool paused =
            !emitStreamedSuiteAfterGetVm || isoId != 'isolates/1';
        return {
          'type': 'Isolate',
          'id': isoId,
          'name': ref['name'],
          'number': ref['number'],
          'isolateGroupId': ref['isolateGroupId'],
          'pauseEvent': {
            'type': 'Event',
            'kind': isoId == 'isolates/lost' || !paused
                ? 'Resume'
                : 'PauseExit',
            'isolate': ref,
          },
          'libraries': [libRef],
        };
      case 'resume':
        if ((params['isolateId'] as String?) == 'isolates/1' &&
            !resumed.isCompleted) {
          resumed.complete();
        }
        return {'type': 'Success'};
      case 'getSourceReport':
        sourceReportIsolateIds.add(params['isolateId'] as String);
        if (reportNoLines) {
          return {
            'type': 'SourceReport',
            'scripts': const <Object>[],
            'ranges': const <Object>[],
          };
        }
        final scripts = <Map<String, Object>>[
          for (var s = 0; s < scriptCount; s++) _scriptRefForIndex(s),
          if (extraIgnoredScriptUri != null)
            {
              'type': '@Script',
              'fixedId': true,
              'id': 'scripts/ignored',
              'uri': extraIgnoredScriptUri!,
            },
        ];
        final ranges = <Map<String, Object>>[
          for (var s = 0; s < scriptCount; s++) ...[
            {
              'scriptIndex': s,
              'startPos': 0,
              'endPos': 1000,
              'compiled': true,
              'coverage': {
                'hits': [10, 30],
                'misses': [11, 12],
              },
              'branchCoverage': {
                'hits': [10],
                'misses': [11],
              },
            },
            if (duplicateRangePerScript && s == 0)
              {
                'scriptIndex': 0,
                'startPos': 1001,
                'endPos': 1100,
                'compiled': true,
                'coverage': {
                  'hits': [10],
                  'misses': const <int>[],
                },
              },
          ],
          if (extraIgnoredScriptUri != null)
            {
              'scriptIndex': scriptCount,
              'startPos': 0,
              'endPos': 100,
              'compiled': true,
              'coverage': {
                'hits': [1],
                'misses': const <int>[],
              },
            },
        ];
        return {'type': 'SourceReport', 'scripts': scripts, 'ranges': ranges};
      case 'getObject':
        final objectId = params['objectId'] as String;
        if ((sentinelIsolateId != null &&
                params['isolateId'] == sentinelIsolateId) ||
            sentinelObjectIds.contains(objectId)) {
          return {
            'type': 'Sentinel',
            'kind': 'Collected',
            'valueAsString': '<collected>',
          };
        }
        if (objectId.startsWith('scripts/')) {
          final int s = int.parse(objectId.substring('scripts/'.length));
          final table = <List<int>>[];
          for (var c = 0; c < classCount; c++) {
            for (var f = 0; f < funcsPerClass; f++) {
              final int line = 10 + c * funcsPerClass + f;
              final int token = 10 + c * funcsPerClass + f;
              table.add([line, token, 1]);
            }
          }
          return {
            'type': 'Script',
            'fixedId': true,
            'id': objectId,
            'uri': _scriptUriForIndex(s),
            if (!omitLibraryOnScript)
              'library': _libRefForIndex(_libIndexForScript(s)),
            'tokenPosTable': table,
          };
        }
        if (objectId.startsWith('libraries/')) {
          final int l = int.parse(objectId.substring('libraries/'.length));
          final Map<String, Object> targetLibRef = _libRefForIndex(l);
          final List<Map<String, Object>> classRefs = [
            for (var c = 0; c < classCount; c++)
              {
                'type': '@Class',
                'fixedId': true,
                'id': scriptCount == 1 ? 'classes/$c' : 'classes/${l}_$c',
                'name': 'C$c',
                'library': targetLibRef,
              },
          ];
          if (duplicateClassRefInLibrary && classRefs.isNotEmpty) {
            classRefs.add(classRefs.first);
          }
          return {
            'type': 'Library',
            'fixedId': true,
            'id': objectId,
            'name': 'pkg$l',
            'uri': _scriptUriForIndex(l),
            'dependencies': const <Object>[],
            'scripts': [
              if (sharedLibrary)
                for (var s = 0; s < scriptCount; s++) _scriptRefForIndex(s)
              else
                _scriptRefForIndex(l),
            ],
            'variables': const <Object>[],
            'functions': const <Object>[],
            if (!omitClassesOnLibrary) 'classes': classRefs,
          };
        }
        if (objectId.startsWith('classes/')) {
          final String suffix = objectId.substring('classes/'.length);
          final int l;
          final int c;
          if (suffix.contains('_')) {
            final List<String> parts = suffix.split('_');
            l = int.parse(parts[0]);
            c = int.parse(parts[1]);
          } else {
            l = 0;
            c = int.parse(suffix);
          }
          final Map<String, Object> targetLibRef = _libRefForIndex(l);
          final Map<String, Object> targetScriptRef = _scriptRefForIndex(l);
          final Map<String, Object> classRef = {
            'type': '@Class',
            'fixedId': true,
            'id': objectId,
            if (!omitOwnerNameOnFuncRef) 'name': 'C$c',
            'library': targetLibRef,
          };
          return {
            'type': 'Class',
            'fixedId': true,
            'id': objectId,
            'name': 'C$c',
            'library': targetLibRef,
            'functions': [
              for (var f = 0; f < funcsPerClass; f++)
                _funcJson(c, f, classRef, targetScriptRef),
            ],
          };
        }
        if (objectId.startsWith('funcs/')) {
          final List<String> parts = objectId
              .substring('funcs/'.length)
              .split('_');
          final int c = int.parse(parts[0]);
          final int f = int.parse(parts[1]);
          final Map<String, Object> classRef = {
            'type': '@Class',
            'fixedId': true,
            'id': 'classes/$c',
            'name': 'C$c',
            'library': libRef,
          };
          return _funcJson(c, f, classRef, scriptRef, isFull: true);
        }
        throw StateError('unexpected objectId: $objectId');
      default:
        throw StateError('unexpected method: $method');
    }
  }

  Map<String, dynamic> _funcJson(
    int c,
    int f,
    Map<String, dynamic> classRef,
    Map<String, dynamic> scriptRef, {
    bool isFull = false,
  }) {
    final int line = 10 + c * funcsPerClass + f;
    final bool skipLoc =
        !isFull && omitLocationOnFirstFuncRef && c == 0 && f == 0;
    final bool skipLine =
        !isFull && omitLineOnSecondFuncRef && c == 0 && f == 1;
    final funcScriptRef = omitScriptUriOnFuncRef
        ? <String, dynamic>{
            'type': '@Script',
            'fixedId': true,
            'id': 'scripts/0',
          }
        : scriptRef;
    return {
      'type': isFull ? 'Function' : '@Function',
      'fixedId': true,
      'id': 'funcs/${c}_$f',
      'name': 'm$f',
      'owner': classRef,
      'static': false,
      'const': false,
      'implicit': false,
      'abstract': false,
      'isGetter': false,
      'isSetter': false,
      if (!skipLoc)
        'location': {
          'type': 'SourceLocation',
          'script': funcScriptRef,
          'tokenPos': line,
          if (!skipLine) 'line': line,
        },
    };
  }
}
