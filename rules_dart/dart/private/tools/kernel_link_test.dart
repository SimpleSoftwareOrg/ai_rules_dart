// Tests the `kernel_link` persistent worker's top-level error handler: a
// request that fails before linking still gets an answered response, and the
// error is also written to stderr (Bazel keeps worker stderr in the worker
// log). And its timing line (`--worker-timing`): one per request, naming what
// the caches served and why they dropped what they kept, and none when off.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'kernel_link.dart' show KernelLinkCache;
import 'lib/worker_protocol.dart' show WorkerFrames, WorkerReader, sha256Of;

late String _toolDillPath;
late String _dartBin;
late Directory _tmp;

void main(List<String> args) {
  final r = Runfiles.create();
  if (args.length >= 2) {
    _toolDillPath = r.rlocation(args[0]);
    // `kernel_link` is an AOT snapshot: `dartaotruntime`, next to `dart`, runs it.
    final String dart = r.rlocation(args[1]);
    _dartBin =
        '${File(dart).parent.path}/dartaotruntime'
        '${Platform.isWindows ? '.exe' : ''}';
  } else {
    _toolDillPath = '';
    _dartBin = '';
  }

  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('kernel_link_test.');
  });

  tearDown(() {
    _tmp.deleteSync(recursive: true);
  });

  test('default cache cap is 512 MB for one shared multiplex worker', () {
    expect(KernelLinkCache().maxCacheBytes, 512 * 1024 * 1024);
  });

  test(
    'persistent worker answers a failing request and logs to stderr',
    skip: _toolDillPath.isEmpty ? 'kernel_link worker not in runfiles' : null,
    () async {
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      // A `@`-file that does not exist: param expansion throws before any
      // linking runs, exercising the worker's top-level handler.
      proc.stdin.add(
        _requestFrameForTest(['@${_tmp.path}/no-such-param-file.txt'], 5),
      );
      await proc.stdin.flush();
      final (
        int code,
        String output,
        int requestId,
      ) = await _readResponseForTest(StreamIterator(proc.stdout))
          .timeout(const Duration(minutes: 2));
      expect(requestId, 5);
      expect(code, 1);
      expect(output, contains('unhandled exception'));
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(await stderrFuture, contains('unhandled exception'));
    },
  );

  group(
    'shared test part',
    skip: _toolDillPath.isEmpty ? 'kernel_link worker not in runfiles' : null,
    () {
      void writeModule(
        String dir,
        List<
          ({
            String dill,
            List<String> defines,
            List<String> imports,
            String bytes,
          })
        >
        sccs,
      ) {
        Directory(dir).createSync(recursive: true);
        final entries = <Map<String, Object>>[];
        for (final scc in sccs) {
          File('$dir/${scc.dill}').writeAsStringSync(scc.bytes);
          entries.add({
            'dill': scc.dill,
            'defines': scc.defines,
            'imports': scc.imports,
          });
        }
        File('$dir/index.json')
            .writeAsStringSync(jsonEncode({'version': 1, 'sccs': entries}));
      }

      Future<ProcessResult> runLink(List<String> args) =>
          Process.run(_dartBin, [_toolDillPath, ...args]);

      test('chooses the core reached by multiple outermost files', () async {
        final root = '${_tmp.path}/outer';
        final lib = '$root/lib.kmod';
        writeModule(lib, [
          (
            dill: 'o1.dill',
            defines: ['pkg/o1.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O1',
          ),
          (
            dill: 'o2.dill',
            defines: ['pkg/o2.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O2',
          ),
          (
            dill: 'core.dill',
            defines: ['pkg/core.dart'],
            imports: <String>[],
            bytes: 'CORE_DATA',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--seed-module',
          lib,
          partOut,
          lib,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsStringSync(), 'CORE_DATA');
        expect(File(keysOut).readAsLinesSync(), [
          '$lib:core.dill',
          '$lib:core.dill',
        ]);
      });

      test('falls back to all own files when only one file is outer', () async {
        final root = '${_tmp.path}/single_outer';
        final lib = '$root/lib.kmod';
        writeModule(lib, [
          (
            dill: 'barrel.dill',
            defines: ['pkg/barrel.dart'],
            imports: ['pkg/a.dart', 'pkg/b.dart'],
            bytes: 'B',
          ),
          (
            dill: 'a.dill',
            defines: ['pkg/a.dart'],
            imports: ['pkg/shared.dart'],
            bytes: 'A',
          ),
          (
            dill: 'b.dill',
            defines: ['pkg/b.dart'],
            imports: ['pkg/shared.dart'],
            bytes: 'B2',
          ),
          (
            dill: 'shared.dill',
            defines: ['pkg/shared.dart'],
            imports: <String>[],
            bytes: 'SHARED_BYTES',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--seed-module',
          lib,
          partOut,
          lib,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsStringSync(), 'SHARED_BYTES');
        expect(File(keysOut).readAsLinesSync().first, '$lib:shared.dill');
      });

      test('counts each file of an import cycle', () async {
        final root = '${_tmp.path}/cycle';
        final lib = '$root/lib.kmod';
        final dep = '$root/dep.kmod';
        writeModule(dep, [
          (
            dill: 'd.dill',
            defines: ['dep/d.dart'],
            imports: <String>[],
            bytes: 'DEP_DATA',
          ),
        ]);
        writeModule(lib, [
          (
            dill: 'cyc.dill',
            defines: ['pkg/a.dart', 'pkg/b.dart', 'pkg/c.dart'],
            imports: ['dep/d.dart'],
            bytes: 'CYC',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--seed-module',
          lib,
          partOut,
          lib,
          dep,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsStringSync(), 'DEP_DATACYC');
        expect(File(keysOut).readAsLinesSync(), [
          '$lib:cyc.dill',
          '$dep:d.dill',
          '$lib:cyc.dill',
        ]);
      });

      test('writes empty part and keys when there is no gain', () async {
        final root = '${_tmp.path}/no_gain';
        final lib = '$root/lib.kmod';
        writeModule(lib, [
          (
            dill: 'a.dill',
            defines: ['pkg/a.dart'],
            imports: <String>[],
            bytes: 'AAA',
          ),
          (
            dill: 'b.dill',
            defines: ['pkg/b.dart'],
            imports: <String>[],
            bytes: 'BBB',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--seed-module',
          lib,
          partOut,
          lib,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsBytesSync(), isEmpty);
        expect(File(keysOut).readAsStringSync(), isEmpty);
      });

      test('omits --part-skip packages from part and keys', () async {
        final root = '${_tmp.path}/skip';
        final lib = '$root/lib.kmod';
        final base = '$root/base.kmod';
        writeModule(base, [
          (
            dill: 'base.dill',
            defines: ['base/b.dart'],
            imports: <String>[],
            bytes: 'BASE',
          ),
        ]);
        writeModule(lib, [
          (
            dill: 'o1.dill',
            defines: ['pkg/o1.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O1',
          ),
          (
            dill: 'o2.dill',
            defines: ['pkg/o2.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O2',
          ),
          (
            dill: 'core.dill',
            defines: ['pkg/core.dart'],
            imports: ['base/b.dart'],
            bytes: 'CORE',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--part-skip',
          base,
          '--seed-module',
          lib,
          partOut,
          lib,
          base,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsStringSync(), 'CORE');
        expect(File(keysOut).readAsLinesSync(), [
          '$lib:core.dill',
          '$lib:core.dill',
        ]);
      });

      test('a library in a circle of modules gets no part', () async {
        final root = '${_tmp.path}/circle';
        final lib = '$root/lib.kmod';
        final dep = '$root/dep.kmod';
        writeModule(lib, [
          for (final n in ['1', '2'])
            (
              dill: 'o$n.dill',
              defines: ['pkg/o$n.dart'],
              imports: ['dep/d.dart'],
              bytes: 'O$n',
            ),
        ]);
        writeModule(dep, [
          (
            dill: 'd.dill',
            defines: ['dep/d.dart'],
            imports: ['pkg/o1.dart'],
            bytes: 'D',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        final keysOut = '$root/lib.part.keys';
        final ProcessResult res = await runLink([
          '--part-of',
          lib,
          '--part-keys-out',
          keysOut,
          '--seed-module',
          lib,
          partOut,
          lib,
          dep,
        ]);
        expect(res.exitCode, 0, reason: '${res.stderr}');
        expect(File(partOut).readAsBytesSync(), isEmpty);
        expect(File(keysOut).readAsStringSync(), isEmpty);
      });

      test('split and whole programs hold the same kernels; unreachable test gets empty part', () async {
        final root = '${_tmp.path}/equivalence';
        final lib = '$root/lib.kmod';
        final dep = '$root/dep.kmod';
        final hitEntry = '$root/hit.kmod';
        final missEntry = '$root/miss.kmod';
        writeModule(dep, [
          (
            dill: 'd.dill',
            defines: ['dep/d.dart'],
            imports: <String>[],
            bytes: 'DDD',
          ),
        ]);
        writeModule(lib, [
          (
            dill: 'o1.dill',
            defines: ['pkg/o1.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O1',
          ),
          (
            dill: 'o2.dill',
            defines: ['pkg/o2.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O2',
          ),
          (
            dill: 'core.dill',
            defines: ['pkg/core.dart'],
            imports: ['dep/d.dart'],
            bytes: 'CORE',
          ),
          (
            dill: 'leaf.dill',
            defines: ['pkg/leaf.dart'],
            imports: <String>[],
            bytes: 'LEAF',
          ),
        ]);
        writeModule(hitEntry, [
          (
            dill: 'e.dill',
            defines: <String>[],
            imports: ['pkg/o1.dart'],
            bytes: 'E1',
          ),
        ]);
        writeModule(missEntry, [
          (
            dill: 'e.dill',
            defines: <String>[],
            imports: ['pkg/leaf.dart'],
            bytes: 'E2',
          ),
        ]);

        final partOut = '$root/out/lib.part.dill';
        final keysOut = '$root/out/lib.part.keys';
        Directory('$root/out').createSync();
        expect(
          (await runLink([
            '--part-of',
            lib,
            '--part-keys-out',
            keysOut,
            '--seed-module',
            lib,
            partOut,
            lib,
            dep,
          ])).exitCode,
          0,
        );

        final wholeOut = '$root/tests/whole.dill';
        final splitOut = '$root/tests/split.dill';
        final splitPart = '$root/tests/split.part';
        final missOut = '$root/tests/miss.dill';
        final missPart = '$root/tests/miss.part';
        Directory('$root/tests').createSync();

        expect((await runLink([wholeOut, hitEntry, lib, dep])).exitCode, 0);
        expect(
          (await runLink([
            '--part',
            partOut,
            '--part-keys',
            keysOut,
            '--part-output',
            splitPart,
            splitOut,
            hitEntry,
            lib,
            dep,
          ])).exitCode,
          0,
        );
        expect(
          Link(splitPart).existsSync(),
          isTrue,
          reason: 'reaching test writes a relative symlink to the part',
        );
        expect(Link(splitPart).targetSync(), '../out/lib.part.dill');
        expect(File(wholeOut).readAsStringSync(), 'E1DDDCOREO1');
        expect(File(splitOut).readAsStringSync(), 'E1O1');
        expect(File(splitPart).readAsStringSync(), 'DDDCORE');

        // Unreachable test gets an empty file, not a symlink, and a whole program.
        expect(
          (await runLink([
            '--part',
            partOut,
            '--part-keys',
            keysOut,
            '--part-output',
            missPart,
            missOut,
            missEntry,
            lib,
            dep,
          ])).exitCode,
          0,
        );
        expect(
          FileSystemEntity.typeSync(missPart, followLinks: false),
          FileSystemEntityType.file,
        );
        expect(File(missPart).readAsBytesSync(), isEmpty);
        expect(File(missOut).readAsStringSync(), 'E2LEAF');
      }, skip: Platform.isWindows ? 'no part is linked there' : null);

      test('writes a regular .part_ref manifest without symlinks on every platform', () async {
        final root = '${_tmp.path}/part_ref_manifest';
        final lib = '$root/lib.kmod';
        final hitEntry = '$root/hit_entry.kmod';
        final missEntry = '$root/miss_entry.kmod';
        writeModule(lib, [
          (
            dill: 'core.dill',
            defines: ['pkg/core.dart'],
            imports: <String>[],
            bytes: 'CORE',
          ),
          (
            dill: 'o1.dill',
            defines: ['pkg/o1.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O1',
          ),
          (
            dill: 'o2.dill',
            defines: ['pkg/o2.dart'],
            imports: ['pkg/core.dart'],
            bytes: 'O2',
          ),
          (
            dill: 'leaf.dill',
            defines: ['pkg/leaf.dart'],
            imports: <String>[],
            bytes: 'LEAF',
          ),
        ]);
        writeModule(hitEntry, [
          (
            dill: 'e1.dill',
            defines: <String>[],
            imports: ['pkg/o1.dart'],
            bytes: 'E1',
          ),
        ]);
        writeModule(missEntry, [
          (
            dill: 'e2.dill',
            defines: <String>[],
            imports: ['pkg/leaf.dart'],
            bytes: 'E2',
          ),
        ]);

        final partOut = '$root/out/lib.part.dill';
        final keysOut = '$root/out/lib.part.keys';
        Directory('$root/out').createSync(recursive: true);
        expect(
          (await runLink([
            '--part-of',
            lib,
            '--part-keys-out',
            keysOut,
            '--seed-module',
            lib,
            partOut,
            lib,
          ])).exitCode,
          0,
        );

        Directory('$root/tests').createSync(recursive: true);
        final splitOut = '$root/tests/split.dill';
        final splitRef = '$root/tests/split.part_ref';
        final missOut = '$root/tests/miss.dill';
        final missRef = '$root/tests/miss.part_ref';

        final ProcessResult hitRes = await runLink([
          '--part-keys',
          keysOut,
          '--part-ref',
          '_main/out/lib.part.dill',
          '--part-ref-output',
          splitRef,
          splitOut,
          hitEntry,
          lib,
        ]);
        expect(hitRes.exitCode, 0, reason: '${hitRes.stderr}');
        expect(
          FileSystemEntity.typeSync(splitRef, followLinks: false),
          FileSystemEntityType.file,
        );
        expect(File(splitRef).readAsStringSync(), '_main/out/lib.part.dill\n');
        expect(File(splitOut).readAsStringSync(), 'E1O1');
        expect(File(partOut).readAsStringSync(), 'CORE');

        final ProcessResult missRes = await runLink([
          '--part-keys',
          keysOut,
          '--part-ref',
          '_main/out/lib.part.dill',
          '--part-ref-output',
          missRef,
          missOut,
          missEntry,
          lib,
        ]);
        expect(missRes.exitCode, 0, reason: '${missRes.stderr}');
        expect(
          FileSystemEntity.typeSync(missRef, followLinks: false),
          FileSystemEntityType.file,
        );
        expect(File(missRef).readAsBytesSync(), isEmpty);
        expect(File(missOut).readAsStringSync(), 'E2LEAF');
      });

      for (final folder in ['k8-opt', 'cfg']) {
        test('takes no part whose keys name the folder $folder', () async {
          final root = '${_tmp.path}/other_folder_$folder';
          final lib = '$root/k8-fastbuild/lib.kmod';
          final entry = '$root/k8-fastbuild/entry.kmod';
          writeModule(lib, [
            (
              dill: 'a.dill',
              defines: ['pkg/a.dart'],
              imports: <String>[],
              bytes: 'FAST',
            ),
          ]);
          writeModule(entry, [
            (
              dill: 'e.dill',
              defines: <String>[],
              imports: ['pkg/a.dart'],
              bytes: 'E',
            ),
          ]);
          // The same module at the same place of another folder, with other bytes.
          final part = '$root/lib.part.dill';
          File(part).writeAsStringSync('OTHER');
          final key = '$root/$folder/lib.kmod:a.dill';
          final keys = '$root/lib.part.keys';
          File(keys).writeAsStringSync('$key\n$key');
          final out = '$root/out.dill';
          final outPart = '$root/out.part';
          final ProcessResult linked = await runLink([
            '--part',
            part,
            '--part-keys',
            keys,
            '--part-output',
            outPart,
            out,
            entry,
            lib,
          ]);
          expect(linked.exitCode, 0, reason: '${linked.stderr}');
          expect(File(out).readAsStringSync(), 'EFAST');
          expect(
            FileSystemEntity.typeSync(outPart, followLinks: false),
            FileSystemEntityType.file,
          );
          expect(File(outPart).readAsBytesSync(), isEmpty);
        });
      }

      test('fails clearly for missing or malformed part keys file', () async {
        final root = '${_tmp.path}/bad_keys';
        final lib = '$root/lib.kmod';
        final entry = '$root/entry.kmod';
        writeModule(lib, [
          (
            dill: 'a.dill',
            defines: ['pkg/a.dart'],
            imports: <String>[],
            bytes: 'A',
          ),
        ]);
        writeModule(entry, [
          (
            dill: 'e.dill',
            defines: <String>[],
            imports: ['pkg/a.dart'],
            bytes: 'E',
          ),
        ]);
        final partOut = '$root/lib.part.dill';
        File(partOut).writeAsStringSync('A');

        // Missing keys file.
        final ProcessResult missing = await runLink([
          '--part',
          partOut,
          '--part-keys',
          '$root/does_not_exist.keys',
          '--part-output',
          '$root/out.part',
          '$root/out.dill',
          entry,
          lib,
        ]);
        expect(missing.exitCode, 1);
        expect('${missing.stderr}', contains('cannot read part keys file'));

        // Single non-empty line (no member keys).
        final singleLine = File('$root/single.keys')
          ..writeAsStringSync('$lib:a.dill');
        final ProcessResult single = await runLink([
          '--part',
          partOut,
          '--part-keys',
          singleLine.path,
          '--part-output',
          '$root/out1.part',
          '$root/out1.dill',
          entry,
          lib,
        ]);
        expect(single.exitCode, 1);
        expect('${single.stderr}', contains('malformed part keys file'));

        // Bad key format (missing colon).
        final noColon = File('$root/nocolon.keys')
          ..writeAsStringSync('badkey\nbadkey');
        final ProcessResult malformed = await runLink([
          '--part',
          partOut,
          '--part-keys',
          noColon.path,
          '--part-output',
          '$root/out2.part',
          '$root/out2.dill',
          entry,
          lib,
        ]);
        expect(malformed.exitCode, 1);
        expect('${malformed.stderr}', contains('expected <kmod>:<dill>'));

        // Root key not listed among members.
        final badRoot = File('$root/badroot.keys')
          ..writeAsStringSync('$lib:root.dill\n$lib:a.dill');
        final ProcessResult missingRoot = await runLink([
          '--part',
          partOut,
          '--part-keys',
          badRoot.path,
          '--part-output',
          '$root/out3.part',
          '$root/out3.dill',
          entry,
          lib,
        ]);
        expect(missingRoot.exitCode, 1);
        expect('${missingRoot.stderr}', contains('not listed among members'));
      });

      test('fails clearly for incomplete part flag combinations', () async {
        final root = '${_tmp.path}/bad_flags';
        final lib = '$root/lib.kmod';
        final entry = '$root/entry.kmod';
        writeModule(lib, [
          (
            dill: 'a.dill',
            defines: ['pkg/a.dart'],
            imports: <String>[],
            bytes: 'A',
          ),
        ]);
        writeModule(entry, [
          (
            dill: 'e.dill',
            defines: <String>[],
            imports: ['pkg/a.dart'],
            bytes: 'E',
          ),
        ]);

        final ProcessResult noKeysOut = await runLink([
          '--part-of',
          lib,
          '--seed-module',
          lib,
          '$root/out.dill',
          lib,
        ]);
        expect(noKeysOut.exitCode, 1);
        expect('${noKeysOut.stderr}', contains('--part-keys-out'));

        final ProcessResult missingPart = await runLink([
          '--part-output',
          '$root/out.part',
          '$root/out2.dill',
          entry,
          lib,
        ]);
        expect(missingPart.exitCode, 1);
        expect('${missingPart.stderr}', contains('--part-output requires'));

        final ProcessResult missingPartRef = await runLink([
          '--part-ref-output',
          '$root/out.part_ref',
          '$root/out3.dill',
          entry,
          lib,
        ]);
        expect(missingPartRef.exitCode, 1);
        expect(
          '${missingPartRef.stderr}',
          contains('--part-ref-output requires'),
        );
      });
    },
  );

  group('a module whose kernels are bundled', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    /// A module `dep` of three kernels, `a` (imports `b`), `b` and `c`, and an
    /// entry that imports `a`: one file per kernel when [bundled] is false,
    /// else `a` and `b` in one bundle and `c` in another.
    List<String> write({
      required bool bundled,
      int offsetOfB = 3,
      bool dropOffsetOfB = false,
    }) {
      final name = bundled ? 'bundled' : 'plain';
      File('${_tmp.path}/$name/entry/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/a.dart"]}]}',
        );
      File('${_tmp.path}/$name/entry/entry.dill').writeAsStringSync('E');
      const kernels = [
        ('0.dill', 'dep/lib/a.dart', ['dep/lib/b.dart'], 'AAA'),
        ('1.dill', 'dep/lib/b.dart', <String>[], 'BB'),
        ('2.dill', 'dep/lib/c.dart', <String>[], 'C'),
      ];
      final entries = <Map<String, Object>>[];
      for (final (
            int i,
            (String dill, String key, List<String> imports, String bytes),
          )
          in kernels.indexed) {
        entries.add({
          'dill': dill,
          'defines': [key],
          'imports': imports,
          if (bundled) ...{
            'bundle': i < 2 ? 'k0.bin' : 'k1.bin',
            if (!(dropOffsetOfB && i == 1)) 'offset': i == 1 ? offsetOfB : 0,
            'length': bytes.length,
          },
        });
        if (!bundled) {
          File('${_tmp.path}/$name/dep/$dill')
            ..createSync(recursive: true)
            ..writeAsStringSync(bytes);
        }
      }
      if (bundled) {
        File('${_tmp.path}/$name/dep/k0.bin')
          ..createSync(recursive: true)
          ..writeAsStringSync('AAABB');
        File('${_tmp.path}/$name/dep/k1.bin').writeAsStringSync('C');
      }
      File('${_tmp.path}/$name/dep/index.json').writeAsStringSync(
        jsonEncode({'version': bundled ? 2 : 1, 'sccs': entries}),
      );
      return [
        '${_tmp.path}/$name/out.dill',
        '${_tmp.path}/$name/entry',
        '${_tmp.path}/$name/dep',
      ];
    }

    test(
      'links the same bytes as a module of one file per kernel',
      skip: skip,
      () async {
        for (final bundled in [false, true]) {
          final List<String> args = write(bundled: bundled);
          final ProcessResult result = await Process.run(_dartBin, [
            _toolDillPath,
            ...args,
          ]);
          expect(result.exitCode, 0, reason: '${result.stderr}');
        }
        final List<int> plain = File('${_tmp.path}/plain/out.dill')
            .readAsBytesSync();
        final List<int> bundled = File('${_tmp.path}/bundled/out.dill')
            .readAsBytesSync();
        // The entry and the two kernels it reaches; `c` is not reached.
        expect(
          utf8.decode(plain),
          allOf(
            startsWith('E'),
            contains('AAA'),
            contains('BB'),
            isNot(contains('C')),
          ),
        );
        expect(bundled, plain);
      },
    );

    test('writes the base after the delta when asked to', skip: skip, () async {
      final keys = File('${_tmp.path}/base.keys')
        ..writeAsStringSync('dep/lib/b.dart\n');
      final base = File('${_tmp.path}/base.dill')..writeAsStringSync('BASE');
      final List<String> args = write(bundled: false);
      final ProcessResult result = await Process.run(_dartBin, [
        _toolDillPath,
        '--base-keys',
        keys.path,
        '--append-base',
        base.path,
        ...args,
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(File(args.first).readAsStringSync(), 'EAAABASE');
    });

    test(
      'names the kernel an index puts outside its bundle',
      skip: skip,
      () async {
        final List<String> args = write(bundled: true, offsetOfB: 9);
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          ...args,
        ]);
        expect(result.exitCode, isNot(0));
        expect('${result.stderr}', contains('the index lists'));
        expect('${result.stderr}', contains('dep:1.dill'));
      },
    );

    test(
      'a missing offset fails naming the kernel and its bundle',
      skip: skip,
      () async {
        final List<String> args = write(bundled: true, dropOffsetOfB: true);
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          ...args,
        ]);
        expect(result.exitCode, isNot(0));
        expect('${result.stderr}', contains('dep:1.dill'));
        expect('${result.stderr}', contains('dep/k0.bin'));
        expect('${result.stderr}', isNot(contains("type 'Null'")));
      },
    );

    test(
      'writes and skips --base-keys identically for bundled and plain modules',
      skip: skip,
      () async {
        for (final bundled in [false, true]) {
          final name = bundled ? 'bundled' : 'plain';
          final List<String> args = write(bundled: bundled);
          final baseKeys = '${_tmp.path}/$name/base.keys';
          final ProcessResult seed = await Process.run(_dartBin, [
            _toolDillPath,
            '--seed-module',
            '${_tmp.path}/$name/dep',
            '--write-keys',
            baseKeys,
            '${_tmp.path}/$name/base.dill',
          ]);
          expect(seed.exitCode, 0, reason: '${seed.stderr}');
          final ProcessResult delta = await Process.run(_dartBin, [
            _toolDillPath,
            '--base-keys',
            baseKeys,
            '${_tmp.path}/$name/delta.dill',
            ...args.skip(1),
          ]);
          expect(delta.exitCode, 0, reason: '${delta.stderr}');
        }
        expect(
          File('${_tmp.path}/bundled/base.dill').readAsBytesSync(),
          File('${_tmp.path}/plain/base.dill').readAsBytesSync(),
        );
        expect(
          File('${_tmp.path}/bundled/delta.dill').readAsBytesSync(),
          File('${_tmp.path}/plain/delta.dill').readAsBytesSync(),
        );
      },
    );
  });

  group(
    'two builds of one library',
    skip: _toolDillPath.isEmpty ? 'kernel_link worker not in runfiles' : null,
    () {
      const plain = 'bazel-out/k8-fastbuild/bin';
      const opt = 'bazel-out/k8-opt/bin';

      /// A module of one kernel that defines [library], in the directory [dir].
      String module(
        String dir,
        String library,
        String bytes, {
        List<String> imports = const [],
        ({String file, int offset})? bundle,
      }) {
        final path = '${_tmp.path}/$dir';
        Directory(path).createSync(recursive: true);
        File('$path/index.json').writeAsStringSync(
          jsonEncode({
            'version': bundle == null ? 1 : 2,
            'sccs': [
              {
                'dill': '0.dill',
                'defines': [library],
                'imports': imports,
                if (bundle != null) ...{
                  'bundle': 'k0.bin',
                  'offset': bundle.offset,
                  'length': bytes.length,
                },
              },
            ],
          }),
        );
        File('$path/${bundle == null ? '0.dill' : 'k0.bin'}')
            .writeAsStringSync(bundle == null ? bytes : bundle.file);
        return dir;
      }

      /// The entry of `//app:app`, which imports each of [libraries].
      String entry(List<String> libraries) => module(
        '$plain/app/app.entry.kmod',
        'app/main.dart',
        'E',
        imports: libraries,
      );

      /// Links [modules] in a process of its own: the program and what it said.
      Future<(String, String)> link(List<String> modules) async {
        final ProcessResult result = await Process.run(
          _dartBin,
          [_toolDillPath, '--label=//app:app', 'out.dill', ...modules],
          workingDirectory: _tmp.path,
          environment: {'RULES_DART_WORKER_TIMING': ''},
        );
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(result.stdout, isEmpty);
        return (
          File('${_tmp.path}/out.dill').readAsStringSync(),
          '${result.stderr}',
        );
      }

      test('that differ are named, in either order, and change nothing', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'plain');
        final String b = module('$opt/lib/a.kmod', 'lib/a.dart', 'opti!');
        for (final (List<String> deps, String taken, String left, String bytes)
            in [
              ([a, b], plain, opt, 'plain'),
              ([b, a], opt, plain, 'opti!'),
            ]) {
          final (String program, String said) = await link([e, ...deps]);
          expect(program, 'E$bytes');
          expect(
            said,
            startsWith(
              'WARNING: //app:app uses a library in two builds that are not '
              'the same. A program can hold only one of the two; the order of '
              '`deps` decides which.\n'
              '  //lib:a\n'
              '    in the program: the build in $taken\n'
              '    left out:       the build in $left\n',
            ),
          );
          expect(
            said,
            contains(
              '\n  bazel cquery --noimplicit_deps "allpaths(//app:app, '
              "filter('//:?lib.a\$', deps(//app:app)))\"\n",
            ),
          );
          expect(await link([e, deps.first]), (program, ''));
        }
      });

      test('that are equal are not named', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'same');
        final String b = module('$opt/lib/a.kmod', 'lib/a.dart', 'same');
        expect(await link([e, a, b]), ('Esame', ''));
      });

      test('of another length are named', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'short');
        final String b = module('$opt/lib/a.kmod', 'lib/a.dart', 'longer');
        expect((await link([e, a, b])).$2, contains('  //lib:a\n'));
      });

      test(
        'are not named when the program does not reach the library',
        () async {
          final String e = entry(['lib/b.dart']);
          final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'plain');
          final String b = module('$opt/lib/a.kmod', 'lib/a.dart', 'opti!');
          final String c = module('$plain/lib/b.kmod', 'lib/b.dart', 'B');
          expect(await link([e, a, b, c]), ('EB', ''));
        },
      );

      test('are one path in two output folders', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'plain');
        final String b = module('$opt/lib/b.kmod', 'lib/a.dart', 'opti!');
        expect(await link([e, a, b]), ('Eplain', ''));
      });

      test('are found in bundles by the kernel, not by the file', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module(
          '$plain/lib/a.kmod',
          'lib/a.dart',
          'same',
          bundle: (file: 'same', offset: 0),
        );
        final String b = module(
          '$opt/lib/a.kmod',
          'lib/a.dart',
          'same',
          bundle: (file: 'XXsame', offset: 2),
        );
        final String c = module(
          'bazel-out/k8-dbg/bin/lib/a.kmod',
          'lib/a.dart',
          'else',
          bundle: (file: 'XXelse', offset: 2),
        );
        expect(await link([e, a, b]), ('Esame', ''));
        expect((await link([e, a, c])).$2, contains('  //lib:a\n'));
      });

      test('are named five times at most', () async {
        final List<String> libraries = [
          for (var i = 0; i < 7; i++) 'lib/a$i.dart',
        ];
        final (_, String said) = await link([
          entry(libraries),
          for (var i = 0; i < 7; i++) ...[
            module('$plain/lib/a$i.kmod', libraries[i], 'plain'),
            module('$opt/lib/a$i.kmod', libraries[i], 'opti!'),
          ],
        ]);
        expect(
          said,
          startsWith('WARNING: //app:app uses 7 libraries in two builds '),
        );
        expect(
          RegExp(r'^  //lib:a\d$', multiLine: true).allMatches(said),
          hasLength(5),
        );
        expect(said, contains('  //lib:a4\n'));
        expect(said, contains('\n  and 2 more\n'));
      });

      test(
        'are found by a pattern that fits the name of their target',
        () async {
          for (final (
                String name,
                bool flutter,
                String label,
                List<String> fits,
                List<String> not,
              )
              in [
                ('x', false, '//:x', ['//:x'], ['//a:x', '//:x_test']),
                ('a/x', false, '//a:x', ['//a:x', '//:a/x'], ['//b/a:x']),
                ('a/s/x', false, '//a/s:x', ['//a/s:x', '//a:s/x'], ['//a:x']),
                (
                  'a/p.flutter',
                  false,
                  '//a:p.flutter',
                  ['//a:p.flutter'],
                  ['//a:p'],
                ),
                ('a/p.entry', false, '//a:p.entry', ['//a:p.entry'], ['//a:p']),
                (
                  'a/p.tracked',
                  false,
                  '//a:p.tracked',
                  ['//a:p.tracked'],
                  ['//a:p'],
                ),
                (
                  'a/p.app_debug',
                  false,
                  '//a:p.app_debug',
                  ['//a:p.app_debug'],
                  ['//a:p'],
                ),
                (
                  'external/ext+/a+b/x',
                  false,
                  '@@ext+//a+b:x',
                  ['@@ext+//a+b:x', '@ext//a+b:x'],
                  ['@@ext+//a+b:y'],
                ),
                ('a/x.flutter', true, '//a:x', ['//a:x'], ['//a:x.dart']),
                (
                  'a/p.flutter.flutter',
                  true,
                  '//a:p.flutter',
                  ['//a:p.flutter'],
                  ['//a:p'],
                ),
                (
                  'a/p.tracked.flutter',
                  true,
                  '//a:p',
                  ['//a:p', '//a:p.tracked'],
                  ['//a:p.dart'],
                ),
                (
                  'a/p.app_debug.flutter',
                  true,
                  '//a:p',
                  ['//a:p', '//a:p.app_debug'],
                  ['//a:p.dart'],
                ),
                (
                  'a/x.app_debug.tracked.flutter',
                  true,
                  '//a:x',
                  ['//a:x', '//a:x.tracked', '//a:x.app_debug'],
                  ['//a:x.dart'],
                ),
              ]) {
            final String e = module(
              '$plain/app/app.${flutter ? 'flutter_entry' : 'entry'}.kmod',
              'app/main.dart',
              'E',
              imports: ['lib/a.dart'],
            );
            final (_, String said) = await link([
              e,
              module('$plain/$name.kmod', 'lib/a.dart', 'plain'),
              module('$opt/$name.kmod', 'lib/a.dart', 'opti!'),
            ]);
            expect(said, contains('\n  $label\n'), reason: name);
            final pattern = RegExp(
              RegExp(
                r"^  bazel cquery .*filter\('(.*)', deps\(//app:app\)\)\)\x22$",
                multiLine: true,
              ).firstMatch(said)![1]!,
            );
            for (final fit in fits) {
              expect(fit, matches(pattern), reason: name);
            }
            for (final other in not) {
              expect(other, isNot(matches(pattern)), reason: name);
            }
          }
        },
      );

      test('prints the path without guessing under _test_vm', () async {
        for (final name in [
          'pkg/_test_vm/a',
          '_test_vm/a',
          'pkg/_test_vm/sub/a',
        ]) {
          final String e = entry(['lib/a.dart']);
          final (_, String said) = await link([
            e,
            module('$plain/$name.kmod', 'lib/a.dart', 'plain'),
            module('$opt/$name.kmod', 'lib/a.dart', 'opti!'),
          ]);
          expect(said, contains('\n  $name.kmod\n'), reason: name);
          expect(
            said,
            contains('in the program: the build in $plain'),
            reason: name,
          );
          expect(
            said,
            contains('left out:       the build in $opt'),
            reason: name,
          );
          expect(said, isNot(contains('bazel cquery')), reason: name);
        }
      });

      test('are compared by the digests of a request that has them', () async {
        final String e = entry(['lib/a.dart']);
        final String a = module('$plain/lib/a.kmod', 'lib/a.dart', 'plain');
        final String b = module('$opt/lib/a.kmod', 'lib/a.dart', 'opti!');
        Uint8List digestOf(String path) => Uint8List.fromList(
          sha256Of(File('${_tmp.path}/$path').readAsBytesSync()),
        );
        final digests = <String, Uint8List>{
          for (final String dir in [e, a, b])
            for (final file in ['index.json', '0.dill'])
              '$dir/$file': digestOf('$dir/$file'),
        };
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
        ], workingDirectory: _tmp.path);
        final StreamIterator<List<int>> responses = StreamIterator(proc.stdout);
        Future<String> ask(
          int id,
          Map<String, Uint8List> inputs, {
          String label = '//app:app',
        }) async {
          proc.stdin.add(
            _requestFrameForTest(
              ['--label=$label', 'out.dill', e, a, b],
              id,
              inputs: inputs,
            ),
          );
          await proc.stdin.flush();
          final (
            int code,
            String output,
            int requestId,
          ) = await _readResponseForTest(responses)
              .timeout(const Duration(minutes: 2));
          expect((code, requestId), (0, id), reason: output);
          return output;
        }

        expect(await ask(1, digests), contains('  //lib:a\n'));
        // Equal digests settle it: what the files hold is not read.
        expect(
          await ask(2, {...digests, '$b/0.dill': digests['$a/0.dill']!}),
          isEmpty,
        );
        // Bundles, as a module of two or more kernels has them: the same.
        for (final (String dir, String bytes) in [(a, 'plain'), (b, 'opti!')]) {
          module(
            dir,
            'lib/a.dart',
            bytes,
            bundle: (file: 'XX$bytes', offset: 2),
          );
          digests
            ..['$dir/index.json'] = digestOf('$dir/index.json')
            ..['$dir/k0.bin'] = digestOf('$dir/k0.bin');
        }
        expect(await ask(3, digests), contains('  //lib:a\n'));
        expect(
          await ask(4, {...digests, '$b/k0.bin': digests['$a/k0.bin']!}),
          isEmpty,
        );
        // A label from another repository starts with `@` and is kept as one
        // argument rather than expanded as a params file.
        final String extSaid = await ask(5, digests, label: '@@x+//:y');
        expect(extSaid, contains('WARNING: @@x+//:y uses a library '));
        expect(
          extSaid,
          contains(
            "\"allpaths(@@x+//:y, filter('//:?lib.a\$', deps(@@x+//:y)))\"",
          ),
        );
        // Equal bundle digests do not settle it when the kernels sit at
        // different offsets in the file.
        module(
          a,
          'lib/a.dart',
          'plain',
          bundle: (file: 'plainopti!', offset: 0),
        );
        module(
          b,
          'lib/a.dart',
          'opti!',
          bundle: (file: 'plainopti!', offset: 5),
        );
        for (final dir in [a, b]) {
          digests
            ..['$dir/index.json'] = digestOf('$dir/index.json')
            ..['$dir/k0.bin'] = digestOf('$dir/k0.bin');
        }
        expect(await ask(6, digests), contains('  //lib:a\n'));
        // Old command line without `--label=` still links cleanly and warns
        // without shifting any positional argument.
        proc.stdin.add(
          _requestFrameForTest(['out.dill', e, a, b], 7, inputs: digests),
        );
        await proc.stdin.flush();
        final (
          int oldCode,
          String oldOutput,
          int oldId,
        ) = await _readResponseForTest(responses)
            .timeout(const Duration(minutes: 2));
        expect((oldCode, oldId), (0, 7), reason: oldOutput);
        expect(oldOutput, contains('WARNING: PROGRAM uses a library '));
        expect(File('${_tmp.path}/out.dill').readAsStringSync(), 'Eplain');
        // Equal bundle digests with the same offset do not settle it when the
        // lengths differ.
        module(a, 'lib/a.dart', 'plain', bundle: (file: 'plainX', offset: 0));
        module(b, 'lib/a.dart', 'plainX', bundle: (file: 'plainX', offset: 0));
        for (final dir in [a, b]) {
          digests
            ..['$dir/index.json'] = digestOf('$dir/index.json')
            ..['$dir/k0.bin'] = digestOf('$dir/k0.bin');
        }
        expect(await ask(8, digests), contains('  //lib:a\n'));
        // Differing bundle digests still stay silent when the kernel slice
        // bytes are equal.
        module(a, 'lib/a.dart', 'same!', bundle: (file: 'AAAsame!', offset: 3));
        module(b, 'lib/a.dart', 'same!', bundle: (file: 'BBsame!', offset: 2));
        for (final dir in [a, b]) {
          digests
            ..['$dir/index.json'] = digestOf('$dir/index.json')
            ..['$dir/k0.bin'] = digestOf('$dir/k0.bin');
        }
        expect(await ask(9, digests), isEmpty);
        // A missing digest falls back to comparing lengths and bytes.
        final withoutDigest = Map<String, Uint8List>.of(digests)
          ..remove('$b/k0.bin');
        expect(await ask(10, withoutDigest), isEmpty);
        module(b, 'lib/a.dart', 'diff!', bundle: (file: 'BBdiff!', offset: 2));
        withoutDigest['$b/index.json'] = digestOf('$b/index.json');
        expect(await ask(11, withoutDigest), contains('  //lib:a\n'));
        // A standalone kernel beside a bundled one compares slice bytes:
        // silent when equal (even with differing digests), warning when not.
        module(a, 'lib/a.dart', 'same!');
        module(b, 'lib/a.dart', 'same!', bundle: (file: 'XXsame!', offset: 2));
        final mixed = <String, Uint8List>{
          for (final file in ['index.json', '0.dill'])
            '$e/$file': digestOf('$e/$file'),
          '$a/index.json': digestOf('$a/index.json'),
          '$a/0.dill': digestOf('$a/0.dill'),
          '$b/index.json': digestOf('$b/index.json'),
          '$b/k0.bin': digestOf('$b/k0.bin'),
        };
        expect(await ask(12, mixed), isEmpty);
        module(b, 'lib/a.dart', 'diff!', bundle: (file: 'XXdiff!', offset: 2));
        mixed
          ..['$b/index.json'] = digestOf('$b/index.json')
          ..['$b/k0.bin'] = digestOf('$b/k0.bin');
        expect(await ask(13, mixed), contains('  //lib:a\n'));
        await proc.stdin.close();
        expect(await proc.exitCode, 0);
      });
    },
  );

  group('gather buffer across kernel sizes and worker requests', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    Uint8List filled(int length, int seed) => Uint8List.fromList([
      for (var i = 0; i < length; i++) (seed + i) & 0xff,
    ]);

    test(
      'preserves exact bytes across boundary, empty, and oversized kernels',
      skip: skip,
      () async {
        const int bufferBytes = 1 << 18;
        final Uint8List platformBytes = filled(33, 1);
        final Uint8List entryBytes = filled(50, 17);
        // Dependency order is reversed relative to import chain: entry -> d0 ->
        // ... -> d6, so `_emitLinked` emits d6 .. d0 after entry.
        final payloads = <Uint8List>[
          filled(25, 99), // trailing small kernel flushed on close
          filled(300 * 1024, 71), // oversized (> 256 KB) direct write
          filled(17, 55), // small kernel flushed before oversized kernel
          filled(bufferBytes, 43), // exact buffer size (256 KB)
          Uint8List(0), // empty kernel at full buffer boundary
          filled(bufferBytes - 100, 31), // fills buffer to exact capacity
          filled(50, 23), // initial small dep kernel (50 + 50 entry = 100)
        ];
        final dir = Directory('${_tmp.path}/gather')..createSync();
        File('${dir.path}/platform.dill').writeAsBytesSync(platformBytes);

        final entryDir = Directory('${dir.path}/entry')..createSync();
        File('${entryDir.path}/entry.dill').writeAsBytesSync(entryBytes);
        File('${entryDir.path}/index.json').writeAsStringSync(
          jsonEncode({
            'version': 1,
            'sccs': [
              {
                'dill': 'entry.dill',
                'defines': <String>[],
                'imports': ['dep/lib/k0.dart'],
              },
            ],
          }),
        );

        final depDir = Directory('${dir.path}/dep')..createSync();
        final sccs = <Map<String, Object>>[];
        for (var i = 0; i < payloads.length; i++) {
          final dill = '$i.dill';
          File('${depDir.path}/$dill').writeAsBytesSync(payloads[i]);
          sccs.add({
            'dill': dill,
            'defines': ['dep/lib/k$i.dart'],
            'imports': i + 1 < payloads.length
                ? ['dep/lib/k${i + 1}.dart']
                : <String>[],
          });
        }
        File('${depDir.path}/index.json')
            .writeAsStringSync(jsonEncode({'version': 1, 'sccs': sccs}));

        final outPath = '${dir.path}/out.dill';
        final ProcessResult result = await Process.run(_dartBin, [
          _toolDillPath,
          '--platform',
          '${dir.path}/platform.dill',
          outPath,
          entryDir.path,
          depDir.path,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');

        final expected = BytesBuilder(copy: false)
          ..add(platformBytes)
          ..add(entryBytes);
        payloads.reversed.forEach(expected.add);
        expect(File(outPath).readAsBytesSync(), expected.toBytes());
      },
    );

    test(
      'reuses gather buffer across worker requests including emit failures',
      skip: skip,
      () async {
        final dir = Directory('${_tmp.path}/worker_gather')..createSync();
        // Request 1: large entry + dep kernel to populate the buffer with 0xAA.
        final r1Entry = Directory('${dir.path}/r1_entry')..createSync();
        final r1Bytes = Uint8List(200 * 1024)..fillRange(0, 200 * 1024, 0xAA);
        File('${r1Entry.path}/entry.dill').writeAsBytesSync(r1Bytes);
        File('${r1Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": []}]}',
        );

        // Request 2: valid entry buffered in `_gathered`, followed by a bundled
        // dep whose out-of-range offset throws inside `_emitLinked`.
        final r2Entry = Directory('${dir.path}/r2_entry')..createSync();
        final r2EntryBytes = Uint8List(32)..fillRange(0, 32, 0xCC);
        File('${r2Entry.path}/entry.dill').writeAsBytesSync(r2EntryBytes);
        File('${r2Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/bad.dart"]}]}',
        );
        final r2Dep = Directory('${dir.path}/r2_dep')..createSync();
        File('${r2Dep.path}/bundle.bin').writeAsBytesSync(Uint8List(4));
        File('${r2Dep.path}/index.json').writeAsStringSync(
          '{"version": 2, "sccs": [{"dill": "bad.dill", '
          '"defines": ["dep/lib/bad.dart"], "imports": [], '
          '"bundle": "bundle.bin", "offset": 99, "length": 4}]}',
        );

        // Request 3: small entry kernel with 0x55 bytes; must not see 0xAA/0xCC.
        final r3Entry = Directory('${dir.path}/r3_entry')..createSync();
        final r3Bytes = Uint8List(19)..fillRange(0, 19, 0x55);
        File('${r3Entry.path}/entry.dill').writeAsBytesSync(r3Bytes);
        File('${r3Entry.path}/index.json').writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": []}]}',
        );

        final out1 = '${dir.path}/out1.dill';
        final out2 = '${dir.path}/out2.dill';
        final out3 = '${dir.path}/out3.dill';
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
        ]);
        final StreamIterator<List<int>> it = StreamIterator(proc.stdout);
        for (final (id, args) in [
          (1, [out1, r1Entry.path]),
          (2, [out2, r2Entry.path, r2Dep.path]),
          (3, [out3, r3Entry.path]),
        ]) {
          proc.stdin.add(_requestFrameForTest(args, id));
          await proc.stdin.flush();
          final (
            int code,
            String output,
            int gotId,
          ) = await _readResponseForTest(it)
              .timeout(const Duration(minutes: 2));
          expect(gotId, id);
          if (id == 2) {
            expect(code, isNot(0));
            expect(output, contains('the index lists'));
          } else {
            expect(code, 0, reason: output);
          }
        }
        await proc.stdin.close();
        expect(await proc.exitCode, 0);
        expect(File(out1).readAsBytesSync(), r1Bytes);
        expect(File(out3).readAsBytesSync(), r3Bytes);
      },
    );
  });

  group('with --worker-timing', () {
    final String? skip = _toolDillPath.isEmpty
        ? 'kernel_link worker not in runfiles'
        : null;

    /// Writes an entry module that imports the one library of a dependency
    /// module, and returns the link's arguments.
    List<String> writeModules([String at = '']) {
      File('${_tmp.path}/${at}entry/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "entry.dill", "defines": [], '
          '"imports": ["dep/lib/a.dart"]}]}',
        );
      File('${_tmp.path}/${at}entry/entry.dill').writeAsStringSync('entry');
      File('${_tmp.path}/${at}dep/index.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '{"version": 1, "sccs": [{"dill": "0.dill", '
          '"defines": ["dep/lib/a.dart"], "imports": []}]}',
        );
      File('${_tmp.path}/${at}dep/0.dill').writeAsStringSync('dep');
      return [
        '${_tmp.path}/out.dill',
        for (final module in ['entry', 'dep'])
          if (at.isEmpty) '${_tmp.path}/$module' else '$at$module',
      ];
    }

    /// Each input's digest, as Bazel sends it.
    Map<String, Uint8List> digests([String at = '']) => {
      for (final path in [
        'base.keys',
        'entry/index.json',
        'entry/entry.dill',
        'dep/index.json',
        'dep/0.dill',
      ])
        if (File('${_tmp.path}/$at$path') case final file
            when file.existsSync())
          at.isEmpty ? '${_tmp.path}/$path' : '$at$path': utf8.encode(
            [
              for (final int byte in sha256Of(file.readAsBytesSync()))
                byte.toRadixString(16).padLeft(2, '0'),
            ].join(),
          ),
    };

    test(
      'writes one line per request: the phases, what the caches did, and '
      'why they dropped what they kept',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
          '--worker-timing',
        ]);
        final Future<String> stderrFuture = proc.stderr
            .transform(utf8.decoder)
            .join();
        final responses = StreamIterator<List<int>>(proc.stdout);
        for (final (int id, String dep) in [
          (1, 'dep'),
          (2, 'dep'),
          (3, 'new'),
        ]) {
          File('${_tmp.path}/dep/0.dill').writeAsStringSync(dep);
          proc.stdin.add(_requestFrameForTest(args, id, inputs: digests()));
          await proc.stdin.flush();
          final (
            int code,
            String output,
            int requestId,
          ) = await _readResponseForTest(responses)
              .timeout(const Duration(minutes: 2));
          expect((code, output, requestId), (0, '', id));
        }
        await proc.stdin.close();
        expect(await proc.exitCode, 0);
        expect(File('${_tmp.path}/out.dill').readAsStringSync(), 'entrynew');
        final List<String> lines = const LineSplitter().convert(
          await stderrFuture,
        );
        final phases =
            'kernel_link: timing ${RegExp.escape(args.first)} '
            r'total=\d+ms index=\d+ms walk=\d+ms read=\d+ms write=\d+ms '
            'kernels=2';
        expect(lines, [
          matches(
            RegExp(
              '^$phases hits=0 reads=4 stale=0 evicted=0 uncacheable=0 '
              'cache=0MB exit=0 '
              r'reason=cold-start: the first request of this worker$',
            ),
          ),
          matches(
            RegExp(
              '^$phases hits=4 reads=0 stale=0 evicted=0 uncacheable=0 '
              r'cache=0MB exit=0$',
            ),
          ),
          matches(
            RegExp(
              '^$phases hits=3 reads=1 stale=1 evicted=0 uncacheable=0 '
              'cache=0MB exit=0 '
              r'reason=changed: 1 cached inputs had new contents$',
            ),
          ),
        ]);
      },
    );

    /// Links [args] [times] times in one worker started with [flags], each
    /// request with the digests of its inputs, and returns the worker's timing
    /// lines.
    Future<List<String>> linkInWorker(
      List<String> args, {
      List<String> flags = const [],
      int times = 2,
    }) async {
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
        '--worker-timing',
        ...flags,
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      final responses = StreamIterator<List<int>>(proc.stdout);
      for (var id = 1; id <= times; id++) {
        proc.stdin.add(_requestFrameForTest(args, id, inputs: digests()));
        await proc.stdin.flush();
        final (
          int code,
          String output,
          int requestId,
        ) = await _readResponseForTest(responses)
            .timeout(const Duration(minutes: 2));
        expect((code, output, requestId), (0, '', id));
      }
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      return const LineSplitter().convert(await stderrFuture);
    }

    test(
      'keeps a kernel of an app-sized link, which a 128 MB budget did not',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        // A kernel over the old 16 MB single-kernel limit (a sixteenth of the
        // old 128 MB budget would not hold the kernels of a 60k-file app).
        final big = Uint8List(20 << 20);
        File('${_tmp.path}/dep/0.dill').writeAsBytesSync(big);
        final List<String> lines = await linkInWorker(args);
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 stale=0 evicted=0 uncacheable=0 ')),
          matches(RegExp(' hits=4 reads=0 stale=0 evicted=0 uncacheable=0 ')),
        ]);
        expect(
          File('${_tmp.path}/out.dill').lengthSync(),
          'entry'.length + big.length,
        );
      },
    );

    test(
      'keeps no more than --max-cache-mb, the last one given',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        File('${_tmp.path}/dep/0.dill').writeAsBytesSync(Uint8List(2 << 20));
        final List<String> lines = await linkInWorker(
          args,
          flags: ['--max-cache-mb=64', '--max-cache-mb=1'],
        );
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 stale=0 evicted=0 uncacheable=1 ')),
          matches(
            RegExp(
              ' hits=3 reads=1 stale=0 evicted=0 uncacheable=1 .* '
              r'reason=uncacheable: 1 inputs over the size limits$',
            ),
          ),
        ]);
        final List<String> none = await linkInWorker(
          args,
          flags: ['--max-cache-mb=0'],
        );
        expect(none.last, matches(RegExp(' hits=0 reads=4 .* uncacheable=4 ')));
        expect(
          File('${_tmp.path}/out.dill').lengthSync(),
          'entry'.length + (2 << 20),
        );
      },
    );

    for (final at in ['', 'bazel-out/bin/']) {
      test(
        'keeps nothing of a file that changed after Bazel looked at it'
        "${at.isEmpty ? '' : ', below bazel-out'}",
        skip: skip,
        () async {
          final List<String> args = writeModules(at);
          final keys = File('${_tmp.path}/${at}base.keys')
            ..writeAsStringSync('other/lib/o.dart\n');
          final String index = File('${_tmp.path}/${at}dep/index.json')
              .readAsStringSync();
          File('${_tmp.path}/${at}dep/1.dill').writeAsStringSync('other');
          final Process proc = await Process.start(
            File(_dartBin).absolute.path,
            [File(_toolDillPath).absolute.path, '--persistent_worker'],
            workingDirectory: _tmp.path,
          );
          final responses = StreamIterator<List<int>>(proc.stdout);
          var id = 0;
          Future<String> link(Map<String, Uint8List> sent) async {
            proc.stdin.add(
              _requestFrameForTest(
                [
                  '--base-keys',
                  if (at.isEmpty) keys.path else '${at}base.keys',
                  ...args,
                ],
                ++id,
                inputs: sent,
              ),
            );
            await proc.stdin.flush();
            final (int code, String output, _) = await _readResponseForTest(
              responses,
            ).timeout(const Duration(minutes: 2));
            expect((code, output), (0, ''));
            return File('${_tmp.path}/out.dill').readAsStringSync();
          }

          for (final (String path, String late, String answer) in [
            ('dep/0.dill', 'late', 'entrylate'),
            ('entry/entry.dill', 'LATE', 'LATEdep'),
            (
              'dep/index.json',
              index.replaceAll('0.dill', '1.dill'),
              'entryother',
            ),
            ('base.keys', 'dep/lib/a.dart\n', 'entry'),
          ]) {
            final file = File('${_tmp.path}/$at$path');
            final String good = file.readAsStringSync();
            // Bazel has never sent this digest before.
            file.writeAsStringSync('$good ');
            final Map<String, Uint8List> sent = digests(at);
            // After the request was sent, and long before the worker sees it.
            file.writeAsStringSync(late);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(await link(sent), answer, reason: path);
            file.writeAsStringSync('$good ');
            expect(
              (await link(sent)).replaceAll(' ', ''),
              'entrydep',
              reason: path,
            );
            file.writeAsStringSync(good);
          }
          await proc.stdin.close();
          expect(await proc.exitCode, 0);
        },
      );
    }

    test('writes nothing when it is off', skip: skip, () async {
      final List<String> args = writeModules();
      final Process proc = await Process.start(_dartBin, [
        _toolDillPath,
        '--persistent_worker',
      ]);
      final Future<String> stderrFuture = proc.stderr
          .transform(utf8.decoder)
          .join();
      proc.stdin.add(_requestFrameForTest(args, 1, inputs: digests()));
      await proc.stdin.flush();
      final (int code, _, _) = await _readResponseForTest(
        StreamIterator<List<int>>(proc.stdout),
      ).timeout(const Duration(minutes: 2));
      expect(code, 0);
      await proc.stdin.close();
      expect(await proc.exitCode, 0);
      expect(await stderrFuture, isEmpty);
    });

    test(
      'is on by itself with $_timingEnv=1, and off without it',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final ProcessResult on = await Process.run(
          _dartBin,
          [_toolDillPath, ...args],
          environment: {_timingEnv: '1'},
        );
        expect(on.exitCode, 0, reason: '${on.stderr}');
        expect(
          on.stderr,
          matches(
            RegExp(
              r'^kernel_link: timing \S+ total=\d+ms .* exit=0 '
              r'reason=cold-start: the first request of this worker\n$',
            ),
          ),
        );
        final ProcessResult off = await Process.run(
          _dartBin,
          [_toolDillPath, ...args],
          environment: {_timingEnv: ''},
        );
        expect(off.exitCode, 0, reason: '${off.stderr}');
        expect(off.stderr, isEmpty);
      },
    );

    test(
      'multiplex worker serves concurrent requests sharing cache',
      skip: skip,
      () async {
        final List<String> args = writeModules();
        final out1 = '${_tmp.path}/out1.dill';
        final out2 = '${_tmp.path}/out2.dill';
        final Process proc = await Process.start(_dartBin, [
          _toolDillPath,
          '--persistent_worker',
          '--worker-timing',
        ]);
        final Future<String> stderrFuture = proc.stderr
            .transform(utf8.decoder)
            .join();
        // Send two concurrent requests back-to-back without awaiting the first.
        proc.stdin.add(
          _requestFrameForTest([out1, ...args.skip(1)], 10, inputs: digests()),
        );
        proc.stdin.add(
          _requestFrameForTest([out2, ...args.skip(1)], 11, inputs: digests()),
        );
        await proc.stdin.flush();
        await proc.stdin.close();
        final List<Uint8List> frames = await WorkerFrames(proc.stdout)
            .toList()
            .timeout(const Duration(minutes: 2));
        expect(await proc.exitCode, 0);
        final got = <(int, String, int)>[];
        for (final frame in frames) {
          final reader = WorkerReader(frame);
          var code = 0;
          var output = '';
          var requestId = 0;
          while (!reader.isDone) {
            final int tag = reader.varint();
            switch (tag >> 3) {
              case 1:
                code = reader.varint();
              case 2:
                output = utf8.decode(reader.bytes());
              case 3:
                requestId = reader.varint();
              default:
                reader.skip(tag & 7);
            }
          }
          got.add((code, output, requestId));
        }
        expect(got, [(0, '', 10), (0, '', 11)]);
        expect(File(out1).readAsStringSync(), 'entrydep');
        expect(File(out2).readAsStringSync(), 'entrydep');
        final List<String> lines = const LineSplitter().convert(
          await stderrFuture,
        );
        expect(lines, [
          matches(RegExp(' hits=0 reads=4 ')),
          matches(RegExp(' hits=4 reads=0 ')),
        ]);
      },
    );
  });
}

const _timingEnv = 'RULES_DART_WORKER_TIMING';

void _writeVarintForTest(BytesBuilder out, int value) {
  var rest = value;
  while (rest >= 0x80) {
    out.addByte((rest & 0x7f) | 0x80);
    rest >>= 7;
  }
  out.addByte(rest);
}

/// One framed `WorkRequest` carrying [arguments] and the digest of each of
/// [inputs] as request [requestId].
Uint8List _requestFrameForTest(
  List<String> arguments,
  int requestId, {
  Map<String, Uint8List> inputs = const {},
}) {
  final message = BytesBuilder();
  for (final argument in arguments) {
    message.addByte(0x0a);
    final Uint8List bytes = utf8.encode(argument);
    _writeVarintForTest(message, bytes.length);
    message.add(bytes);
  }
  for (final MapEntry<String, Uint8List> input in inputs.entries) {
    final entry = BytesBuilder()..addByte(0x0a);
    final Uint8List path = utf8.encode(input.key);
    _writeVarintForTest(entry, path.length);
    entry
      ..add(path)
      ..addByte(0x12);
    _writeVarintForTest(entry, input.value.length);
    entry.add(input.value);
    final Uint8List bytes = entry.toBytes();
    message.addByte(0x12);
    _writeVarintForTest(message, bytes.length);
    message.add(bytes);
  }
  message.addByte(0x18);
  _writeVarintForTest(message, requestId);
  final frame = BytesBuilder();
  final Uint8List payload = message.toBytes();
  _writeVarintForTest(frame, payload.length);
  frame.add(payload);
  return frame.toBytes();
}

/// Reads one framed `WorkResponse` from [it] as (exit code, output, request
/// id). Bytes after the response are dropped, so [it] serves one worker that
/// answers one request at a time.
Future<(int, String, int)> _readResponseForTest(
  StreamIterator<List<int>> it,
) async {
  final buf = <int>[];
  var pos = 0;
  Future<int> byte() async {
    while (pos >= buf.length) {
      if (!await it.moveNext()) {
        throw StateError('worker stdout ended mid-response');
      }
      buf.addAll(it.current);
    }
    return buf[pos++];
  }

  Future<int> varint() async {
    var result = 0;
    var shift = 0;
    while (true) {
      final int b = await byte();
      result |= (b & 0x7f) << shift;
      if (b < 0x80) return result;
      shift += 7;
    }
  }

  Future<Uint8List> bytes(int n) async {
    final out = <int>[];
    while (out.length < n) {
      out.add(await byte());
    }
    return Uint8List.fromList(out);
  }

  final Uint8List payload = await bytes(await varint());
  var exitCode = 0;
  var output = '';
  var requestId = 0;
  var p = 0;
  int v() {
    var r = 0;
    var s = 0;
    while (true) {
      final int b = payload[p++];
      r |= (b & 0x7f) << s;
      if (b < 0x80) return r;
      s += 7;
    }
  }

  while (p < payload.length) {
    switch (v()) {
      case 0x08:
        exitCode = v();
      case 0x12:
        final int n = v();
        output = utf8.decode(payload.sublist(p, p + n));
        p += n;
      case 0x18:
        requestId = v();
      default:
        throw StateError('unexpected WorkResponse field');
    }
  }
  return (exitCode, output, requestId);
}
