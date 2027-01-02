import 'dart:convert';
import 'dart:io';

import 'package:perf/bench.dart';
import 'package:test/test.dart';

const _bin = 'execroot/_main/bazel-out/k8-fastbuild/bin';
const _flutter = 'ai_rules_flutter++flutter+deps__flutter';

DiskFile _file(String inode, int size, String path) =>
    (inode: inode, size: size, path: path);

DiskCount _count(List<DiskFile> outputBase, {Map<String, String>? contents}) =>
    countDisk(
      'linux',
      downloads: const [],
      unpacked: const [],
      outputBase: outputBase,
      digest: (path) => (contents ?? const {})[path] ?? path,
    );

DiskCount _sizes(Map<String, int> bytes) => DiskCount('linux', {
  for (final row in diskRows) row: 0,
  ...bytes,
}, notCounted: 0);

void main() {
  group('the kind of an output', () {
    const pages = {'k8-fastbuild/bin/app_web'};
    final kinds = {
      'external/ai_rules_dart+/dart/private/tools/compile_wrapper.aot':
          "the rules' own tools",
      'external/ai_rules_flutter++flutter+flutter_linux-x64/module_compiler.dill':
          "the rules' own tools",
      'external/ai_rules_dart++pub+dart_pub__analyzer/analyzer.kmod':
          "the rules' own tools",
      'external/ai_rules_dart++dart+dart_linux-x64/dart_toolchain.quiet_vm/bin/dartvm':
          "the rules' own tools",
      'app_web/modules/_main/app.flavour/$_flutter/_/flutter.jsmod/0.js':
          'web page',
      'app_web/canvaskit/canvaskit.wasm': 'web page',
      'app_web_kernel/app.dill': 'kernels',
      'app.flavour/$_flutter/_/flutter.flutter.kmod': 'per-app copies',
      'external/$_flutter/flutter.app_debug.tracked.flutter.kmod/0':
          'shared modules',
      'external/$_flutter/flutter.dart_analyzer_summary.sum': 'shared modules',
      'app.dill': 'kernels',
      'external/ai_rules_flutter++flutter+deps__flutter_test/'
              'flutter_test.compiled.flutter_base_snapshot/vm_snapshot_data.bin':
          'snapshots',
      'app/data/flutter_assets/kernel_blob.bin': 'kernels',
      'app_base.apk': 'native libraries and packages',
      'app/data/flutter_assets/NOTICES.Z': 'other outputs',
    };
    kinds.forEach((path, kind) {
      test(
        path,
        () => expect(outputKind('k8-fastbuild/bin/$path', pages), kind),
      );
      test('$path is a listed kind', () => expect(outputKinds, contains(kind)));
    });

    test('a page is a directory with a bootstrap script', () {
      expect(webPages(['a/app_web/flutter_bootstrap.js', 'a/other/main.js']), {
        'a/app_web',
      });
    });
  });

  group('the count', () {
    test('a file with two names counts once, in the first section', () {
      final count = countDisk(
        'linux',
        downloads: [_file('1', 100, 'a')],
        unpacked: [_file('1', 100, 'b'), _file('2', 10, 'c')],
        outputBase: [
          _file('2', 10, '$_bin/c.dill'),
          _file('3', 1, '$_bin/d.dill'),
          _file('3', 1, '$_bin/e.dill'),
        ],
        digest: (path) => path,
      );
      expect(count.bytes['downloads'], 100);
      expect(count.bytes['unpacked repositories'], 10);
      expect(count.bytes['build outputs'], 1);
      expect(count.bytes['total'], 111);
      expect(count.bytes['identical copies'], 0);
    });

    test("Bazel's own files and the logs are not outputs", () {
      final count = _count([
        _file(
          '1',
          1,
          'sandbox/linux-sandbox/1/execroot/_main/bazel-out/k8/bin/a',
        ),
        _file('2', 10, 'action_cache/action_journal_v1.blaze'),
        _file('3', 100, 'execroot/_main/bazel-out/_tmp/actions/stdout-1'),
        _file(
          '4',
          1000,
          'execroot/_main/bazel-out/k8-fastbuild/testlogs/t/test.log',
        ),
        _file('5', 10000, 'execroot/_main/bazel-out/volatile-status.txt'),
        _file('6', 100000, 'external/sdk/bin/dart'),
        _file('7', 1000000, '$_bin/app.dill'),
      ]);
      expect(count.notCounted, 11111);
      expect(count.bytes['unpacked repositories'], 100000);
      expect(count.bytes['build outputs'], 1000000);
    });

    test('the kinds add up to the outputs', () {
      final count = _count([
        _file('1', 1, '$_bin/app_web/flutter_bootstrap.js'),
        _file('2', 2, '$_bin/app.flavour/x.kmod'),
        _file('3', 4, '$_bin/x.kmod'),
        _file('4', 8, '$_bin/x.dill'),
        _file('5', 16, '$_bin/x.txt'),
      ]);
      expect(count.bytes['build outputs'], 31);
      expect(
        outputKinds.map((k) => count.bytes[k]!).reduce((a, b) => a + b),
        31,
      );
    });

    test('identical copies are the repeats of one content', () {
      final count = _count(
        [
          _file('1', 10, '$_bin/a.kmod'),
          _file('2', 10, '$_bin/b.kmod'),
          _file('3', 10, '$_bin/c.kmod'),
          _file('4', 10, '$_bin/other.kmod'),
        ],
        contents: {for (final f in 'abc'.split('')) '$_bin/$f.kmod': 'same'},
      );
      expect(count.bytes['identical copies'], 20);
    });
  });

  group('the check', () {
    final limits = DiskLimits({
      'linux': _sizes({'total': 2000000000, 'kernels': 400000000}).bytes,
    });

    test('growth within the room passes', () {
      final verdict = checkDisk(
        _sizes({'total': 2099000000, 'kernels': 419000000}),
        limits,
      );
      expect(verdict.over, isEmpty);
      expect(verdict.under, isEmpty);
    });

    test('growth over the room names the kind', () {
      final verdict = checkDisk(
        _sizes({'total': 2050000000, 'kernels': 450000000}),
        limits,
      );
      expect(verdict.over, ['kernels: 450.0 MB, recorded 400.0 MB (+50.0 MB)']);
    });

    test('a kind that was not there has the floor only', () {
      DiskCount web(int bytes) => _sizes({
        'total': 2000000000,
        'kernels': 400000000,
        'web page': bytes,
      });
      expect(checkDisk(web(9000000), limits).over, isEmpty);
      expect(checkDisk(web(11000000), limits).over, hasLength(1));
    });

    test('a size far below asks for a lower limit and does not fail', () {
      final verdict = checkDisk(
        _sizes({'total': 1800000000, 'kernels': 400000000}),
        limits,
      );
      expect(verdict.over, isEmpty);
      expect(verdict.under.single, startsWith('total: 1800.0 MB'));
    });

    test('an example without a recorded size fails', () {
      expect(checkDisk(_sizes({}), const DiskLimits({})).over, hasLength(1));
    });

    test('the limits file reads back, with the largest of the counts', () {
      final file = jsonDecode(
        jsonEncode(
          limits.record([
            _sizes({'total': 5}),
            _sizes({'total': 7}),
          ], how: 'two runs'),
        ),
      );
      final read = DiskLimits.fromJson((file as Map).cast<String, Object?>());
      expect(read.examples['linux']!['total'], 7);
      expect(read.how, 'two runs');
      expect(read.room, 0.05);
    });
  });

  // `bench disk` lists files with GNU find; the examples are built on Linux.
  group('bench disk', testOn: 'linux', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('disk_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    // A Bazel that writes one file of each section, and one link.
    String repo({int extra = 0}) {
      final root = '${dir.path}/repo';
      for (final e in diskExamples) {
        Directory('$root/${e.workspace}').createSync(recursive: true);
      }
      File('$root/rules_flutter/.bazelversion').writeAsStringSync('9.3.0\n');
      File('$root/bazel').writeAsStringSync('''
#!/bin/bash
set -eu
base="\${1#--output_base=}"
[ "\$2" != shutdown ] || exit 0
test -s .bazelversion
grep -q override_module=ai_rules_flutter= .bazelrc.user
for a in "\$@"; do case "\$a" in
  --repository_cache=*) downloads="\${a#*=}";;
  --repo_contents_cache=*) unpacked="\${a#*=}";;
esac; done
out="\$base/execroot/_main/bazel-out/k8-fastbuild/bin"
mkdir -p "\$downloads" "\$unpacked" "\$out" "\$base/action_cache"
head -c 100 /dev/zero > "\$downloads/sdk.zip"
head -c 300 /dev/zero > "\$unpacked/dart"
head -c 50 /dev/zero > "\$out/app.dill"
head -c 50 /dev/zero > "\$out/copy.dill"
ln "\$out/app.dill" "\$out/second_name.dill"
ln -s "\$unpacked/dart" "\$out/link"
head -c $extra /dev/zero > "\$out/extra.bin"
head -c 7 /dev/zero > "\$base/action_cache/journal"
''');
      Process.runSync('chmod', ['+x', '$root/bazel']);
      return root;
    }

    Future<int> disk(String root, String scratch, List<String> more) => bench([
      'disk',
      '--example=linux',
      '--repo=$root',
      '--bazel=$root/bazel',
      '--scratch=${dir.path}/$scratch',
      ...more,
    ]);

    test(
      'counts a build, records it, and fails when an output is added',
      () async {
        final root = repo();
        final out = '${dir.path}/counts.jsonl';
        expect(await disk(root, 'one', ['--out=$out']), 0);
        final count = DiskCount.fromJson(
          (jsonDecode(File(out).readAsStringSync()) as Map)
              .cast<String, Object?>(),
        );
        expect(count.notCounted, 7);
        expect(
          {
            for (final e in count.bytes.entries)
              if (e.value > 0) e.key: e.value,
          },
          {
            'total': 500,
            'downloads': 100,
            'unpacked repositories': 300,
            'build outputs': 100,
            'kernels': 100,
            'identical copies': 50,
          },
        );

        final limits = '${dir.path}/limits.json';
        File(limits).writeAsStringSync(
          '{"how": "", "room": 0.05, "floor": 1000, "examples": {}}',
        );
        expect(
          await bench([
            'disk',
            '--counts=$out',
            '--limits=$limits',
            '--record',
            '--how=test', //
          ]),
          0,
        );
        expect(await disk(root, 'two', ['--limits=$limits']), 0);

        final report = '${dir.path}/report';
        repo(extra: 2000);
        expect(
          await disk(root, 'three', ['--limits=$limits', '--report=$report']),
          1,
        );
        expect(
          File(report).readAsStringSync(),
          matches(RegExp(r'\| - other outputs \|.*\| OVER \|')),
        );
      },
    );

    test('refuses a scratch with an earlier count', () async {
      final root = repo();
      Directory('${dir.path}/old/disk-linux').createSync(recursive: true);
      await expectLater(disk(root, 'old', []), throwsStateError);
    });

    test('refuses an unknown example', () async {
      expect(
        await bench(['disk', '--example=x', '--repo=/', '--scratch=/x']),
        2,
      );
    });
  });
}
