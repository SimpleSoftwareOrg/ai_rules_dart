// Tests for the app-JIT snapshot training tool (see `app_jit_snapshot.dart`).
//
// The constant-path tests train at test directories under TEST_TMPDIR through
// the `RULES_DART_JIT_TRAIN_DIR`/`RULES_DART_JIT_TRAIN_LOCK` overrides, never
// at the real shared paths. CI cannot exercise a second uid, so the
// cross-user cases run as same-uid variants: an unopenable mode stands in for
// a foreign lock, an unremovable entry for another user's leftover, and a
// patched owner check for another user's uid, while a real second-user
// training runs in environments with two uids, not here.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import '../../guard/lib/directive_guard.dart' as guard;
import 'app_jit_snapshot.dart' as snapshot;
import 'app_jit_snapshot_test_support.dart';
import 'comma_patch.dart' as comma;
import 'jit_lock.dart' as locks;
import 'dill_reader.dart'
    show dillCanonicalRoots, dillLibraryReferences, dillSourceUris;

typedef _UmaskNative = ffi.Int Function(ffi.Uint32);
typedef _UmaskDart = int Function(int);
typedef _TestMallocNative = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _TestMallocDart = ffi.Pointer<ffi.Uint8> Function(int);
typedef _TestFreeNative = ffi.Void Function(ffi.Pointer<ffi.Uint8>);
typedef _TestFreeDart = void Function(ffi.Pointer<ffi.Uint8>);
typedef _TestStatxNative = ffi.Int Function(
  ffi.Int,
  ffi.Pointer<ffi.Uint8>,
  ffi.Int,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
);
typedef _TestStatxDart = int Function(
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
  ffi.Pointer<ffi.Uint8>,
);

/// Sets the process umask to [mask], returning the previous mask.
int _setUmask(int mask) {
  final lib = ffi.DynamicLibrary.process();
  final _UmaskDart umask = lib.lookupFunction<_UmaskNative, _UmaskDart>(
    'umask',
  );
  return umask(mask);
}

/// Why the POSIX-only cases skip on Windows: they drive `dartaotruntime`,
/// `bin/dart` and the `app_jit_snapshot` wrapper through POSIX scratch
/// layouts that the Windows toolchain does not provide.
const _windowsSkip =
    'POSIX-only: relies on POSIX scratch-directory and executable layouts';

void main(List<String> args) {
  late Directory tmp;
  late int Function(String, int) realMkdir;
  late bool Function(String) realRemoveStale;
  late int Function() realOwnUid;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('app_jit_snapshot_test_');
    // Other builds on this host train at the real constant paths
    // concurrently: every training in this file uses test directories.
    snapshot.trainDirOverride = '${tmp.path}/jit_train';
    snapshot.trainLockOverride = '${tmp.path}/jit_train.lock';
    snapshot.trainKeyOverride = null;
    snapshot.lockTimeoutSecs = snapshot.defaultLockTimeoutSecs;
    realMkdir = snapshot.mkdirExclusive;
    realRemoveStale = snapshot.removeStaleEntry;
    realOwnUid = snapshot.ownUid;
  });

  tearDown(() {
    snapshot.trainDirOverride = null;
    snapshot.trainLockOverride = null;
    snapshot.trainKeyOverride = null;
    snapshot.lockTimeoutSecs = snapshot.defaultLockTimeoutSecs;
    snapshot.mkdirExclusive = realMkdir;
    snapshot.removeStaleEntry = realRemoveStale;
    snapshot.ownUid = realOwnUid;
    if (!Platform.isWindows) {
      // Files and directories alike: a test may leave a read-only tree, and
      // deleting it needs owner access on every directory on the way down.
      for (final FileSystemEntity entity in tmp.listSync(recursive: true)) {
        if (entity is! Link) {
          snapshot.chmodFile(entity.path, 0x1ed);
        }
      }
    }
    tmp.deleteSync(recursive: true);
  });

  /// Copies the tool and the sources it imports (`comma_patch.dart`,
  /// `dill_reader.dart`, and the guard library the reader resolves URIs
  /// through) into a fresh directory under [tmp] so a subprocess can run the
  /// tool from source, and returns the entry path. The copies keep their
  /// workspace-relative layout, the way the build stages them (see the
  /// `jit_tool_srcs` bundle in BUILD.bazel). Under Bazel the files come from
  /// the test's `args`; a direct `dart test` run resolves them beside this
  /// test.
  String stageTool() {
    const List<({String sibling, String staged})> sources = [
      (
        staged: 'dart/private/tools/app_jit_snapshot.dart',
        sibling: 'app_jit_snapshot.dart',
      ),
      (
        staged: 'dart/private/tools/comma_patch.dart',
        sibling: 'comma_patch.dart',
      ),
      (
        staged: 'dart/private/tools/dill_reader.dart',
        sibling: 'dill_reader.dart',
      ),
      (staged: 'dart/private/tools/jit_lock.dart', sibling: 'jit_lock.dart'),
      (
        staged: 'dart/private/tools/jit_policy.dart',
        sibling: 'jit_policy.dart',
      ),
      (
        staged: 'dart/guard/lib/directive_guard.dart',
        sibling: '../../guard/lib/directive_guard.dart',
      ),
      (
        staged: 'dart/private/tools/app_jit_aot_args.dart',
        sibling: 'app_jit_aot_args.dart',
      ),
    ];
    final dir = Directory(
      '${tmp.path}/tool_${DateTime.now().microsecondsSinceEpoch}',
    )..createSync(recursive: true);
    for (var i = 0; i < sources.length; i++) {
      final String from = args.length > i
          ? Runfiles.create().rlocation(args[i])
          : File.fromUri(Platform.script.resolve(sources[i].sibling)).path;
      final to = File('${dir.path}/${sources[i].staged}')
        ..createSync(recursive: true);
      to.writeAsBytesSync(File(from).readAsBytesSync());
    }
    return '${dir.path}/dart/private/tools/app_jit_snapshot.dart';
  }

  /// Stages the tool with one source replacement applied (failing the test
  /// when [from] is missing, so a silent no-op patch cannot pass), for tests
  /// that force an error path a live host cannot produce on demand.
  String stagePatchedTool(String from, String to) {
    final String staged = stageTool();
    final String source = File(staged).readAsStringSync();
    expect(source, contains(from), reason: 'patch anchor present');
    File(staged).writeAsStringSync(source.replaceFirst(from, to));
    return staged;
  }

  /// Compiles [source] to a kernel file named [name].dill under [tmp] (as in
  /// real builds the training input is a compiled kernel), returning its path.
  String compileDill(String source, String name) {
    File('${tmp.path}/$name.dart').writeAsStringSync(source);
    final dill = File('${tmp.path}/$name.dill');
    final ProcessResult compileRes = Process.runSync(
      Platform.resolvedExecutable,
      ['compile', 'kernel', '${tmp.path}/$name.dart', '-o', dill.path],
    );
    expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');
    return dill.path;
  }

  /// The test training paths for a staged tool subprocess, which cannot see
  /// the in-process overrides: the same directories the in-process
  /// [snapshot.constantTrainDir] and [snapshot.constantTrainLock] name.
  Map<String, String> constantTrainEnv() => {
    'RULES_DART_JIT_TRAIN_DIR': snapshot.constantTrainDir,
    'RULES_DART_JIT_TRAIN_LOCK': snapshot.constantTrainLock,
  };

  /// Paths beside [lockPath] whose names start with the lock's file name:
  /// publish temporaries (see `jitCreateAndPublishLock`), never the lock
  /// itself.
  List<String> lockTemps(String lockPath) {
    final Directory parent = File(lockPath).parent;
    if (!parent.existsSync()) return [];
    final String base = lockPath.split(Platform.pathSeparator).last;
    final temps = <String>[];
    for (final FileSystemEntity entity in parent.listSync()) {
      if (entity.path == lockPath) continue;
      if (entity.path.split(Platform.pathSeparator).last.startsWith('$base.')) {
        temps.add(entity.path);
      }
    }
    return temps;
  }

  /// Writes a lock-holder script under [tmp] that takes a [shared] or
  /// exclusive lock on its first argument, prints `held` once taken, and
  /// holds it for its second argument's seconds. Returns its path.
  String writeLockHolder({bool shared = false}) {
    final holder = File('${tmp.path}/lock_holder.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        'void main(List<String> args) {\n'
        '  final lock = File(args[0]).openSync(mode: FileMode.append);\n'
        '  lock.lockSync(\n'
        '    ${shared ? 'FileLock.blockingShared' : 'FileLock.blockingExclusive'},\n'
        '  );\n'
        "  stdout.writeln('held');\n"
        '  sleep(Duration(seconds: int.parse(args[1])));\n'
        '}\n',
      );
    return holder.path;
  }

  /// Starts [holderScript] holding [lockPath] for [seconds], waiting for its
  /// `held` line. The caller kills the returned process.
  Future<Process> startLockHolder(
    String holderScript,
    String lockPath,
    String seconds,
  ) async {
    final Process holder = await Process.start(Platform.resolvedExecutable, [
      holderScript,
      lockPath,
      seconds,
    ]);
    final String held = await holder.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 60));
    expect(held, 'held', reason: 'holder took $lockPath');
    return holder;
  }

  /// The current user name, for pinning the owner naming in fail-closed errors.
  String currentUserName() {
    final ProcessResult res = Process.runSync('id', ['-un']);
    expect(res.exitCode, 0);
    return (res.stdout as String).trim();
  }

  /// Trains [dill] to [out] in-process at the constant training path,
  /// returning the snapshot bytes. Fails the test when the run leaves
  /// anything but the snapshot beside the output: the fallback trains into a
  /// scratch directory beside the output, so leftovers prove the constant
  /// path was not used.
  List<int> trainAtConstant({required String dill, required String out}) {
    final outJit = File(out);
    snapshot.main([
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=${outJit.path}',
      '--env=TMPDIR=.',
      '--env=HOME=.',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ]);
    expect(outJit.existsSync(), isTrue, reason: 'snapshot written to $out');
    expect(
      outJit.parent.listSync().map((e) => e.path.split('/').last).toList(),
      ['app.jit'],
      reason: 'no training scratch may stay beside the output ($out)',
    );
    return outJit.readAsBytesSync();
  }

  /// Patches the SDK snapshot at [inputPath] into [tmp], failing the test
  /// when the pattern is missing: the build's declared patch action in test
  /// form, with the SDK snapshot in and the patched copy out.
  String patchSnapshot(String inputPath, String kind) {
    final out = File('${tmp.path}/patched_$kind.snapshot');
    final String? error = comma.patchSnapshotFile(
      inputPath: inputPath,
      outputPath: out.path,
      sdkVersion: Platform.version.split(' ').first,
      snapshotKind: kind,
    );
    expect(error, isNull, reason: '$inputPath: $error');
    return out.path;
  }

  /// A child environment whose temp directories are [scratch] and whose home
  /// is [home]: nothing the child spawns may use the shared system temp.
  Map<String, String> scratchEnv(String scratch, String home) {
    final env = <String, String>{
      'HOME': home,
      'USERPROFILE': home,
      'TMPDIR': scratch,
      'TEMP': scratch,
      'TMP': scratch,
    };
    const keep = {
      'systemroot',
      'windir',
      'systemdrive',
      'comspec',
      'pathext',
      'path',
      'number_of_processors',
      'processor_architecture',
    };
    for (final MapEntry<String, String> entry in Platform.environment.entries) {
      if (keep.contains(entry.key.toLowerCase())) env[entry.key] = entry.value;
    }
    return env;
  }

  for (final mode in [0x124 /* 0444 */, 0x16d /* 0555 */]) {
    final String octal = mode.toRadixString(8).padLeft(4, '0');
    test(
      'writeAppAotElfExe writes an executable output when runtime input has mode $octal',
      () {
        final runtimeBytes = Uint8List.fromList([
          0x7f,
          0x45,
          0x4c,
          0x46,
          for (var i = 0; i < 100; i++) (i * 7) & 0xff,
        ]);
        final elfBytes = Uint8List.fromList([
          for (var i = 0; i < 250; i++) (i * 13 + 3) & 0xff,
        ]);

        final runtime = File('${tmp.path}/dartaotruntime')
          ..writeAsBytesSync(runtimeBytes);
        final elf = File('${tmp.path}/snapshot.elf')
          ..writeAsBytesSync(elfBytes);
        snapshot.chmodFile(runtime.path, mode);
        snapshot.chmodFile(elf.path, 0x124);

        final output = File('${tmp.path}/out/bin/tool');
        snapshot.writeAppAotElfExe(
          dartaotruntime: runtime,
          snapshotElf: elf,
          output: output,
        );

        expect(output.existsSync(), isTrue);
        if (!Platform.isWindows) {
          expect(output.statSync().mode & 0x1ff, 0x1ed);
        }

        final Uint8List written = output.readAsBytesSync();
        const pageSize = 65536;
        final expectedOffset = pageSize;
        expect(written.length, expectedOffset + elfBytes.length + 16);
        expect(written.sublist(0, runtimeBytes.length), runtimeBytes);
        expect(
          written.sublist(runtimeBytes.length, expectedOffset),
          everyElement(0),
        );
        expect(
          written.sublist(expectedOffset, expectedOffset + elfBytes.length),
          elfBytes,
        );

        final trailer = ByteData.sublistView(
          written,
          written.length - 16,
          written.length,
        );
        expect(trailer.getUint64(0, Endian.little), expectedOffset);
        expect(written.sublist(written.length - 8), [
          0xdc,
          0xdc,
          0xf6,
          0xf6,
          0x00,
          0x00,
          0x00,
          0x00,
        ]);
      },
    );
  }

  test('writeAppAotElfExe replaces a pre-existing read-only output file', () {
    final runtime = File('${tmp.path}/dartaotruntime')
      ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 1, 2, 3]);
    final elf = File('${tmp.path}/snapshot.elf')..writeAsBytesSync([4, 5, 6]);
    final output = File('${tmp.path}/out/tool')..createSync(recursive: true);
    output.writeAsBytesSync([9, 9, 9]);
    snapshot.chmodFile(runtime.path, 0x16d);
    snapshot.chmodFile(output.path, 0x124);

    snapshot.writeAppAotElfExe(
      dartaotruntime: runtime,
      snapshotElf: elf,
      output: output,
    );

    expect(output.existsSync(), isTrue);
    if (!Platform.isWindows) {
      expect(output.statSync().mode & 0x1ff, 0x1ed);
    }
    expect(output.lengthSync(), 65536 + 3 + 16);
  });

  group('Mach-O exe writer and runtime detection', () {
    Uint8List machOCmd(int cmd, int size) {
      final buf = Uint8List(size);
      ByteData.sublistView(buf)
        ..setUint32(0, cmd, Endian.little)
        ..setUint32(4, size, Endian.little);
      return buf;
    }

    Uint8List segment64Cmd({
      required String name,
      required int vmaddr,
      required int vmsize,
      required int fileoff,
      required int filesize,
      List<({String name, int addr, int size, int offset, int reloff})>
          sections =
          const [],
    }) {
      final Uint8List buf = machOCmd(0x19, 72 + 80 * sections.length);
      buf.setAll(8, name.codeUnits.take(16));
      final bd = ByteData.sublistView(buf)
        ..setUint64(24, vmaddr, Endian.little)
        ..setUint64(32, vmsize, Endian.little)
        ..setUint64(40, fileoff, Endian.little)
        ..setUint64(48, filesize, Endian.little)
        ..setUint32(64, sections.length, Endian.little);
      for (var i = 0; i < sections.length; i++) {
        final ({String name, int addr, int size, int offset, int reloff}) s =
            sections[i];
        final int base = 72 + 80 * i;
        buf
          ..setAll(base, s.name.codeUnits.take(16))
          ..setAll(base + 16, name.codeUnits.take(16));
        bd
          ..setUint64(base + 32, s.addr, Endian.little)
          ..setUint64(base + 40, s.size, Endian.little)
          ..setUint32(base + 48, s.offset, Endian.little)
          ..setUint32(base + 56, s.reloff, Endian.little);
      }
      return buf;
    }

    Uint8List noteCmd(String owner, int offset, int size) {
      final Uint8List buf = machOCmd(0x31, 40);
      buf.setAll(8, owner.codeUnits.take(16));
      ByteData.sublistView(buf)
        ..setUint64(24, offset, Endian.little)
        ..setUint64(32, size, Endian.little);
      return buf;
    }

    Uint8List linkeditDataCmd(int cmd, int dataoff, int datasize) {
      final Uint8List buf = machOCmd(cmd, 16);
      ByteData.sublistView(buf)
        ..setUint32(8, dataoff, Endian.little)
        ..setUint32(12, datasize, Endian.little);
      return buf;
    }

    Uint8List buildSyntheticMachO({
      int linkeditOffset = 16384,
      int linkeditSize = 512,
      bool includeCustom = true,
      bool includeLinkedit = true,
      bool includeCodeSignature = true,
      bool includeSnapshotNote = false,
      bool include32BitSegment = false,
      bool includeRichCommands = false,
    }) {
      final cmds = <Uint8List>[
        segment64Cmd(
          name: '__TEXT',
          vmaddr: 0x100000000,
          vmsize: 0x4000,
          fileoff: 0,
          filesize: linkeditOffset,
          sections: [
            (
              name: '__text',
              addr: 0x100000800,
              size: 0x100,
              offset: 2048,
              reloff: 0,
            ),
            if (includeRichCommands)
              (
                name: '__link_sec',
                addr: 0x100004060,
                size: 0x20,
                offset: linkeditOffset + 100,
                reloff: linkeditOffset + 110,
              ),
          ],
        ),
        if (includeCustom)
          segment64Cmd(
            name: '__CUSTOM',
            vmaddr: 0,
            vmsize: 0,
            fileoff: 0,
            filesize: 0,
            sections: const [
              (
                name: '__space_for_note',
                addr: 0,
                size: 0,
                offset: 0,
                reloff: 0,
              ),
            ],
          ),
        if (include32BitSegment) machOCmd(0x1, 56),
        if (includeSnapshotNote) noteCmd('__dart_app_snap', 4096, 16),
        if (includeRichCommands) ...[
          () {
            final Uint8List cmd = machOCmd(0x80000028, 24); // LC_MAIN
            ByteData.sublistView(cmd)
              ..setUint64(8, 2048, Endian.little)
              ..setUint64(16, 0, Endian.little);
            return cmd;
          }(),
          () {
            final Uint8List cmd = machOCmd(0x2, 24); // LC_SYMTAB
            ByteData.sublistView(cmd)
              ..setUint32(8, linkeditOffset + 16, Endian.little)
              ..setUint32(12, 4, Endian.little)
              ..setUint32(16, linkeditOffset + 64, Endian.little)
              ..setUint32(20, 32, Endian.little);
            return cmd;
          }(),
          () {
            final Uint8List cmd = machOCmd(0xb, 80); // LC_DYSYMTAB
            ByteData.sublistView(cmd)
              ..setUint32(32, 0, Endian.little) // tocoff stays 0
              ..setUint32(40, linkeditOffset + 80, Endian.little)
              ..setUint32(48, linkeditOffset + 88, Endian.little)
              ..setUint32(56, linkeditOffset + 96, Endian.little)
              ..setUint32(64, linkeditOffset + 104, Endian.little)
              ..setUint32(72, linkeditOffset + 112, Endian.little);
            return cmd;
          }(),
          () {
            final Uint8List cmd = machOCmd(0x80000022, 48); // LC_DYLD_INFO_ONLY
            ByteData.sublistView(cmd)
              ..setUint32(8, 0, Endian.little) // rebase_off stays 0
              ..setUint32(16, linkeditOffset + 120, Endian.little)
              ..setUint32(24, linkeditOffset + 128, Endian.little)
              ..setUint32(32, linkeditOffset + 136, Endian.little)
              ..setUint32(40, linkeditOffset + 144, Endian.little);
            return cmd;
          }(),
          linkeditDataCmd(0x80000033, linkeditOffset + 160, 16), // EXPORTS_TRIE
          linkeditDataCmd(
            0x80000034,
            linkeditOffset + 176,
            16,
          ), // CHAINED_FIXUPS
          linkeditDataCmd(0x26, linkeditOffset + 192, 16), // FUNCTION_STARTS
          linkeditDataCmd(0x29, linkeditOffset + 208, 16), // DATA_IN_CODE
          noteCmd('early_note', 3072, 12),
          noteCmd('other_note', linkeditOffset + 224, 16),
        ],
        if (includeLinkedit)
          segment64Cmd(
            name: '__LINKEDIT',
            vmaddr: 0x100004000,
            vmsize: 0x4000,
            fileoff: linkeditOffset,
            filesize: linkeditSize,
          ),
        if (includeCodeSignature)
          linkeditDataCmd(0x1d, linkeditOffset + 256, 64),
      ];

      final int sizeofcmds = cmds.fold<int>(0, (sum, c) => sum + c.length);
      final int headersSize = 32 + sizeofcmds;
      expect(linkeditOffset, greaterThanOrEqualTo(headersSize));

      final image = Uint8List(linkeditOffset + linkeditSize);
      ByteData.sublistView(image)
        ..setUint32(0, 0xfeedfacf, Endian.little)
        ..setUint32(4, 0x0100000c, Endian.little) // CPU_TYPE_ARM64
        ..setUint32(12, 2, Endian.little) // MH_EXECUTE
        ..setUint32(16, cmds.length, Endian.little)
        ..setUint32(20, sizeofcmds, Endian.little);
      var at = 32;
      for (final c in cmds) {
        image.setAll(at, c);
        at += c.length;
      }
      for (var i = headersSize; i < linkeditOffset; i++) {
        image[i] = (i * 7 + 1) & 0xff;
      }
      for (var i = linkeditOffset; i < image.length; i++) {
        image[i] = (i * 11 + 5) & 0xff;
      }
      return image;
    }

    List<({int at, int cmd, int size})> parseCommands(Uint8List image) {
      final bd = ByteData.sublistView(image);
      final int count = bd.getUint32(16, Endian.little);
      final out = <({int at, int cmd, int size})>[];
      var at = 32;
      for (var i = 0; i < count; i++) {
        final int cmd = bd.getUint32(at, Endian.little);
        final int size = bd.getUint32(at + 4, Endian.little);
        out.add((at: at, cmd: cmd, size: size));
        at += size;
      }
      return out;
    }

    String readName16(Uint8List image, int offset) => String.fromCharCodes(
      image.sublist(offset, offset + 16).takeWhile((c) => c != 0),
    );

    test('writeAppAotMachOExe replaces __CUSTOM, aligns snapshot, and shifts all post-__LINKEDIT offsets', () {
      // Unaligned __LINKEDIT offset (20000) exercises alignment padding
      // before the snapshot as well as after it.
      const linkeditOffset = 20000;
      const noteOffset = 32768; // alignUp(20000, 16384)
      final snapBytes = Uint8List.fromList([
        for (var i = 0; i < 300; i++) (i * 19 + 7) & 0xff,
      ]);
      const snapshotEnd = 49152; // alignUp(32768 + 300, 16384)
      const int shift = snapshotEnd - linkeditOffset;

      final Uint8List rtBytes = buildSyntheticMachO(
        linkeditOffset: linkeditOffset,
        includeRichCommands: true,
      );
      final runtime = File('${tmp.path}/dartaotruntime')
        ..writeAsBytesSync(rtBytes);
      snapshot.chmodFile(runtime.path, 0x124); // 0444 read-only input
      final snapFile = File('${tmp.path}/app.snapshot.dylib')
        ..writeAsBytesSync(snapBytes);
      final outExe = File('${tmp.path}/out/bin/mac_tool');

      final signedPaths = <String>[];
      final int rc = snapshot.writeAppAotMachOExe(
        dartaotruntime: runtime,
        snapshot: snapFile,
        output: outExe,
        codesign: (String path) {
          signedPaths.add(path);
          return 0;
        },
      );
      expect(rc, 0);
      expect(signedPaths, [outExe.path]);
      expect(outExe.existsSync(), isTrue);
      if (!Platform.isWindows) {
        expect(outExe.statSync().mode & 0x1ff, 0x1ed);
      }

      final Uint8List written = outExe.readAsBytesSync();
      expect(written.length, snapshotEnd + (rtBytes.length - linkeditOffset));

      final origBd = ByteData.sublistView(rtBytes);
      final outBd = ByteData.sublistView(written);
      final int origSizeofcmds = origBd.getUint32(20, Endian.little);
      final int origHeadersSize = 32 + origSizeofcmds;
      final int newSizeofcmds = outBd.getUint32(20, Endian.little);
      expect(outBd.getUint32(0, Endian.little), 0xfeedfacf);
      expect(
        outBd.getUint32(16, Endian.little),
        origBd.getUint32(16, Endian.little),
      );
      expect(newSizeofcmds, origSizeofcmds - 152 + 40);
      // Header gap freed by dropping __CUSTOM (152 B -> 40 B) is zeroed.
      expect(
        written.sublist(32 + newSizeofcmds, origHeadersSize),
        everyElement(0),
      );

      final List<({int at, int cmd, int size})> cmds = parseCommands(written);
      // __CUSTOM was dropped.
      final List<int> segOffsets = [
        for (final c in cmds)
          if (c.cmd == 0x19) c.at,
      ];
      expect(segOffsets.map((at) => readName16(written, at + 8)).toList(), [
        '__TEXT',
        '__LINKEDIT',
      ]);

      // LC_NOTE('__dart_app_snap') was inserted immediately before __LINKEDIT.
      final int linkeditIndex = cmds.indexWhere(
        (c) => c.cmd == 0x19 && readName16(written, c.at + 8) == '__LINKEDIT',
      );
      expect(linkeditIndex, greaterThan(0));
      final ({int at, int cmd, int size}) snapNote = cmds[linkeditIndex - 1];
      expect(snapNote.cmd, 0x31);
      expect(snapNote.size, 40);
      expect(readName16(written, snapNote.at + 8), '__dart_app_snap');
      expect(outBd.getUint64(snapNote.at + 24, Endian.little), noteOffset);
      expect(
        outBd.getUint64(snapNote.at + 32, Endian.little),
        snapBytes.length,
      );

      // Virtual addresses stay unchanged; pre-__LINKEDIT offsets stay unchanged;
      // offsets >= __LINKEDIT shift by +shift.
      final int textAt = cmds.firstWhere((c) => c.cmd == 0x19).at;
      expect(outBd.getUint64(textAt + 24, Endian.little), 0x100000000);
      expect(outBd.getUint64(textAt + 40, Endian.little), 0);
      expect(outBd.getUint32(textAt + 72 + 48, Endian.little), 2048);
      expect(
        outBd.getUint32(textAt + 72 + 80 + 48, Endian.little),
        linkeditOffset + 100 + shift,
      );
      expect(
        outBd.getUint32(textAt + 72 + 80 + 56, Endian.little),
        linkeditOffset + 110 + shift,
      );

      final int linkeditAt = cmds[linkeditIndex].at;
      expect(outBd.getUint64(linkeditAt + 24, Endian.little), 0x100004000);
      expect(
        outBd.getUint64(linkeditAt + 40, Endian.little),
        linkeditOffset + shift,
      );

      final int mainAt = cmds.firstWhere((c) => c.cmd == 0x80000028).at;
      expect(outBd.getUint64(mainAt + 8, Endian.little), 2048);

      final int symtabAt = cmds.firstWhere((c) => c.cmd == 0x2).at;
      expect(
        outBd.getUint32(symtabAt + 8, Endian.little),
        linkeditOffset + 16 + shift,
      );
      expect(
        outBd.getUint32(symtabAt + 16, Endian.little),
        linkeditOffset + 64 + shift,
      );

      final int dysymtabAt = cmds.firstWhere((c) => c.cmd == 0xb).at;
      expect(outBd.getUint32(dysymtabAt + 32, Endian.little), 0);
      for (final pair in [(40, 80), (48, 88), (56, 96), (64, 104), (72, 112)]) {
        expect(
          outBd.getUint32(dysymtabAt + pair.$1, Endian.little),
          linkeditOffset + pair.$2 + shift,
        );
      }

      final int dyldInfoAt = cmds.firstWhere((c) => c.cmd == 0x80000022).at;
      expect(outBd.getUint32(dyldInfoAt + 8, Endian.little), 0);
      for (final pair in [(16, 120), (24, 128), (32, 136), (40, 144)]) {
        expect(
          outBd.getUint32(dyldInfoAt + pair.$1, Endian.little),
          linkeditOffset + pair.$2 + shift,
        );
      }

      for (final pair in [
        (0x80000033, 160), // LC_DYLD_EXPORTS_TRIE
        (0x80000034, 176), // LC_DYLD_CHAINED_FIXUPS
        (0x26, 192), // LC_FUNCTION_STARTS
        (0x29, 208), // LC_DATA_IN_CODE
        (0x1d, 256), // LC_CODE_SIGNATURE
      ]) {
        final int at = cmds.firstWhere((c) => c.cmd == pair.$1).at;
        expect(
          outBd.getUint32(at + 8, Endian.little),
          linkeditOffset + pair.$2 + shift,
        );
      }

      final int earlyNoteAt = cmds
          .firstWhere(
            (c) =>
                c.cmd == 0x31 && readName16(written, c.at + 8) == 'early_note',
          )
          .at;
      expect(outBd.getUint64(earlyNoteAt + 24, Endian.little), 3072);
      final int otherNoteAt = cmds
          .firstWhere(
            (c) =>
                c.cmd == 0x31 && readName16(written, c.at + 8) == 'other_note',
          )
          .at;
      expect(
        outBd.getUint64(otherNoteAt + 24, Endian.little),
        linkeditOffset + 224 + shift,
      );

      // Runtime bytes before __LINKEDIT, alignment padding, snapshot, and
      // shifted __LINKEDIT payload all match byte-for-byte.
      expect(
        written.sublist(origHeadersSize, linkeditOffset),
        rtBytes.sublist(origHeadersSize, linkeditOffset),
      );
      expect(written.sublist(linkeditOffset, noteOffset), everyElement(0));
      expect(
        written.sublist(noteOffset, noteOffset + snapBytes.length),
        snapBytes,
      );
      expect(
        written.sublist(noteOffset + snapBytes.length, snapshotEnd),
        everyElement(0),
      );
      expect(written.sublist(snapshotEnd), rtBytes.sublist(linkeditOffset));
    });

    test('writeAppAotMachOExe skips codesign when unsigned and replaces read-only output', () {
      final runtime = File('${tmp.path}/dartaotruntime_unsigned')
        ..writeAsBytesSync(buildSyntheticMachO(includeCodeSignature: false));
      final snap = File('${tmp.path}/snap.dylib')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final output = File('${tmp.path}/out/mac_tool')
        ..createSync(recursive: true)
        ..writeAsBytesSync([9, 9, 9]);
      snapshot.chmodFile(output.path, 0x124);

      var codesignCalls = 0;
      final int rc = snapshot.writeAppAotMachOExe(
        dartaotruntime: runtime,
        snapshot: snap,
        output: output,
        codesign: (_) {
          codesignCalls++;
          return 0;
        },
      );
      expect(rc, 0);
      expect(codesignCalls, 0);
      expect(output.existsSync(), isTrue);
      if (!Platform.isWindows) {
        expect(output.statSync().mode & 0x1ff, 0x1ed);
      }
      expect(output.lengthSync(), 32768 + 512);
    });

    test('writeAppAotMachOExe propagates non-zero codesign exit code', () {
      final runtime = File('${tmp.path}/dartaotruntime_signed')
        ..writeAsBytesSync(buildSyntheticMachO());
      final snap = File('${tmp.path}/snap.dylib')..writeAsBytesSync([1, 2]);
      final output = File('${tmp.path}/signed_fail');

      final int rc = snapshot.writeAppAotMachOExe(
        dartaotruntime: runtime,
        snapshot: snap,
        output: output,
        codesign: (_) => 17,
      );
      expect(rc, 17);
    });

    test('codesignMachOExecutable tries linker-signed first and falls back to plain ad-hoc', () {
      final calls = <List<String>>[];
      final int okFirst = snapshot.codesignMachOExecutable(
        '/tmp/out',
        codesignPath: '/usr/bin/codesign',
        runProcess: (exe, args) {
          calls.add([exe, ...args]);
          return ProcessResult(1, 0, '', '');
        },
      );
      expect(okFirst, 0);
      expect(calls, [
        [
          '/usr/bin/codesign',
          '-o',
          'linker-signed',
          '-f',
          '-s',
          '-',
          '/tmp/out',
        ],
      ]);

      calls.clear();
      var attempt = 0;
      final int okFallback = snapshot.codesignMachOExecutable(
        '/tmp/out',
        codesignPath: '/usr/bin/codesign',
        runProcess: (exe, args) {
          calls.add([exe, ...args]);
          return ProcessResult(1, attempt++ == 0 ? 1 : 0, '', '');
        },
      );
      expect(okFallback, 0);
      expect(calls, [
        [
          '/usr/bin/codesign',
          '-o',
          'linker-signed',
          '-f',
          '-s',
          '-',
          '/tmp/out',
        ],
        ['/usr/bin/codesign', '-f', '-s', '-', '/tmp/out'],
      ]);

      final int bothFail = snapshot.codesignMachOExecutable(
        '/tmp/out',
        codesignPath: '/usr/bin/codesign',
        runProcess: (exe, args) => ProcessResult(1, 23, '', ''),
      );
      expect(bothFail, 23);
    });

    test('writeAppAotMachOExe refuses runtimes with existing snapshot note or missing segments', () {
      final snap = File('${tmp.path}/snap.dylib')..writeAsBytesSync([1, 2, 3]);
      final out = File('${tmp.path}/bad_out');
      for (final MapEntry<String, Uint8List> entry in {
        'existing snapshot note': buildSyntheticMachO(
          includeSnapshotNote: true,
        ),
        'missing __CUSTOM': buildSyntheticMachO(includeCustom: false),
        'missing __LINKEDIT': buildSyntheticMachO(includeLinkedit: false),
        'ELF binary': Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 1, 2, 3]),
      }.entries) {
        final rt = File('${tmp.path}/rt_${entry.key.replaceAll(' ', '_')}')
          ..writeAsBytesSync(entry.value);
        expect(
          () => snapshot.writeAppAotMachOExe(
            dartaotruntime: rt,
            snapshot: snap,
            output: out,
          ),
          throwsFormatException,
          reason: entry.key,
        );
      }
    });

    test('isMachOExeRuntime accepts valid 64-bit LE Mach-O on macOS and rejects others', () {
      final valid = File('${tmp.path}/valid_rt')
        ..writeAsBytesSync(buildSyntheticMachO());
      expect(snapshot.isMachOExeRuntime(valid, hostIsMacOS: true), isTrue);
      expect(snapshot.isMachOExeRuntime(valid, hostIsMacOS: false), isFalse);
      expect(
        snapshot.isMachOExeRuntime(
          File('${tmp.path}/missing_rt'),
          hostIsMacOS: true,
        ),
        isFalse,
      );

      final rt32 = Uint8List.fromList(buildSyntheticMachO());
      ByteData.sublistView(rt32).setUint32(0, 0xfeedface, Endian.little);
      final rtBig = Uint8List.fromList(buildSyntheticMachO());
      ByteData.sublistView(rtBig).setUint32(0, 0xcffaedfe, Endian.little);
      final rtFat = Uint8List.fromList(buildSyntheticMachO());
      ByteData.sublistView(rtFat).setUint32(0, 0xbebafeca, Endian.little);
      final rtTruncated = Uint8List.fromList(buildSyntheticMachO());
      ByteData.sublistView(rtTruncated)
          .setUint32(20, 0x01000000, Endian.little);

      for (final MapEntry<String, Uint8List> entry in {
        '32-bit Mach-O': rt32,
        'big-endian 64-bit Mach-O': rtBig,
        'fat binary': rtFat,
        'truncated headers': rtTruncated,
        'short file': Uint8List.fromList([0xcf, 0xfa, 0xed, 0xfe]),
        'ELF': Uint8List.fromList([0x7f, 0x45, 0x4c, 0x46, 0, 0, 0, 0]),
        'PE': Uint8List.fromList([0x4d, 0x5a, 0x90, 0x00, 0, 0, 0, 0]),
        '32-bit LC_SEGMENT inside 64-bit': buildSyntheticMachO(
          include32BitSegment: true,
        ),
        'missing __CUSTOM': buildSyntheticMachO(includeCustom: false),
        'missing __LINKEDIT': buildSyntheticMachO(includeLinkedit: false),
        'existing __dart_app_snap note': buildSyntheticMachO(
          includeSnapshotNote: true,
        ),
      }.entries) {
        final f = File('${tmp.path}/reject_${entry.key.replaceAll(' ', '_')}')
          ..writeAsBytesSync(entry.value);
        expect(
          snapshot.isMachOExeRuntime(f, hostIsMacOS: true),
          isFalse,
          reason: entry.key,
        );
      }
    });

    test('aotDelegatesToDartCompile and aotSnapshotPath route correctly', () {
      final elfRt = File('${tmp.path}/elf_rt')
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0, 0, 0, 0]);
      final machoRt = File('${tmp.path}/macho_rt')
        ..writeAsBytesSync(buildSyntheticMachO());
      final nonCustomMachoRt = File('${tmp.path}/macho_no_custom')
        ..writeAsBytesSync(buildSyntheticMachO(includeCustom: false));

      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: true,
          targetDartaotruntime: nonCustomMachoRt.path,
          hostIsMacOS: true,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'jit-snapshot',
          isCross: false,
          targetDartaotruntime: elfRt.path,
          hostIsMacOS: false,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'aot-snapshot',
          isCross: false,
          targetDartaotruntime: elfRt.path,
          hostIsMacOS: false,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: elfRt.path,
          hostIsMacOS: false,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: nonCustomMachoRt.path,
          hostIsMacOS: false,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: elfRt.path,
          hostIsMacOS: false,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: machoRt.path,
          hostIsMacOS: true,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: machoRt.path,
          hostIsMacOS: false,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: nonCustomMachoRt.path,
          hostIsMacOS: true,
        ),
        isTrue,
      );

      // Deterministic snapshot paths: Mach-O exe writes beside output (not in
      // random scratch dir), so N_OSO symbol paths repeat across builds.
      expect(
        snapshot.aotSnapshotPath(
          mode: 'exe',
          outputPath: '/out/bin/app',
          tmpDirPath: '/out/bin/rules_dart_aot.RAND1',
          isMachOExe: true,
        ),
        '/out/bin/app.snapshot.dylib',
      );
      expect(
        snapshot.aotSnapshotPath(
          mode: 'exe',
          outputPath: '/out/bin/app',
          tmpDirPath: '/out/bin/rules_dart_aot.RAND2',
          isMachOExe: true,
        ),
        '/out/bin/app.snapshot.dylib',
      );
      expect(
        snapshot.aotSnapshotPath(
          mode: 'exe',
          outputPath: '/out/bin/app',
          tmpDirPath: '/out/bin/rules_dart_aot.RAND1',
          isMachOExe: false,
        ),
        '/out/bin/rules_dart_aot.RAND1/snapshot.elf',
      );
      expect(
        snapshot.aotSnapshotPath(
          mode: 'aot-snapshot',
          outputPath: '/out/bin/app.aot',
          tmpDirPath: '/out/bin/rules_dart_aot.RAND1',
          isMachOExe: false,
        ),
        '/out/bin/app.aot',
      );
    });
  });

  test('--gen-kernel preserves comma-containing defines in compiled dill', () {
    final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
    final exeSuffix = Platform.isWindows ? '.exe' : '';
    final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
    final String genKernel = patchSnapshot(
      '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot',
      'gen_kernel',
    );
    final platformDill = '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';

    final pkgConfig = File('${tmp.path}/package_config.json')
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    final mainDart = File('${tmp.path}/main.dart')
      ..writeAsStringSync(
        'void main() {\n'
        "  print(const String.fromEnvironment('COMMA_VAL', defaultValue: 'UNSET'));\n"
        '}\n',
      );
    final outDill = File('${tmp.path}/out.dill');

    snapshot.main([
      '--gen-kernel',
      dartaotruntime,
      '--comma-patched-snapshot',
      '--input-source=${mainDart.path}',
      genKernel,
      '--platform',
      platformDill,
      '--packages',
      pkgConfig.path,
      '-DCOMMA_VAL=a,b',
      '-o',
      outDill.path,
      mainDart.path,
    ]);

    expect(outDill.existsSync(), isTrue);
    final ProcessResult runRes = Process.runSync(Platform.resolvedExecutable, [
      outDill.path,
    ]);
    expect(runRes.exitCode, 0, reason: '${runRes.stdout}\n${runRes.stderr}');
    expect((runRes.stdout as String).trim(), 'a,b');
  });

  test(
    '--gen-kernel accepts the manifest-synthesized native-assets library',
    () {
      final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
      final exeSuffix = Platform.isWindows ? '.exe' : '';
      final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
      final String genKernel = patchSnapshot(
        '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot',
        'gen_kernel',
      );
      final platformDill =
          '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';

      final ws = Directory('${tmp.path}/na_ws')..createSync(recursive: true);
      File('${ws.path}/package_config.json')
          .writeAsStringSync('{"configVersion": 2, "packages": []}\n');
      final mainDart = File('${ws.path}/main.dart')
        ..writeAsStringSync('void main() {\n  print("native assets ok");\n}\n');
      // Every ABI section the rule layer can emit: only the host section is
      // read, and the rest must be harmless.
      final sections = <String>[
        for (final os in ['linux', 'macos', 'windows'])
          for (final arch in ['x64', 'arm64'])
            '"${os}_$arch": '
                '{"package:example/hook.dart": ["system", "libc.so.6"]}',
      ];
      final manifest = File('${ws.path}/native_assets.yaml')
        ..writeAsStringSync(
          '{"format-version": [1, 0, 0], '
          '"native-assets": {${sections.join(', ')}}}\n',
        );
      final outDill = File('${ws.path}/out.dill');

      snapshot.main([
        '--gen-kernel',
        dartaotruntime,
        '--comma-patched-snapshot',
        '--input-source=${mainDart.path}',
        '--input-source=${manifest.path}',
        genKernel,
        '--platform',
        platformDill,
        '--packages',
        '${ws.path}/package_config.json',
        '--native-assets',
        manifest.path,
        '-o',
        outDill.path,
        mainDart.path,
      ]);

      expect(outDill.existsSync(), isTrue);
      // The manifest was honored, not dropped: the output carries the front
      // end's synthetic entries, and the read-set check accepted them.
      final Uint8List outBytes = outDill.readAsBytesSync();
      expect(dillSourceUris(outBytes), contains('dummy'));
      expect(dillCanonicalRoots(outBytes), contains('vm:ffi:native-assets'));
    },
  );

  test('--aot preserves --enable-asserts in exe and aot-snapshot modes with and without --recorded-uses', () {
    final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
    final exeSuffix = Platform.isWindows ? '.exe' : '';
    final dartBin = '${sdkDir.path}/bin/dart$exeSuffix';
    final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
    final genKernel =
        '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot';
    final productPlatform =
        '${sdkDir.path}/lib/_internal/vm_platform_product.dill';
    final strongPlatform =
        '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';
    final platformDill = File(productPlatform).existsSync()
        ? productPlatform
        : strongPlatform;

    final pkgConfig = File('${tmp.path}/package_config.json')
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    final mainDart = File('${tmp.path}/assert_main.dart')
      ..writeAsStringSync(
        'void main(List<String> args) {\n'
        '  var ran = false;\n'
        '  assert(() {\n'
        '    ran = true;\n'
        '    return true;\n'
        '  }());\n'
        '  if (!ran) {\n'
        "    throw StateError('assert body was stripped');\n"
        '  }\n'
        "  assert(args.isEmpty, 'aot_assert_triggered');\n"
        '}\n',
      );
    final inDill = File('${tmp.path}/assert_main.dill');

    final ProcessResult gkRes = Process.runSync(dartaotruntime, [
      genKernel,
      '--platform=$platformDill',
      '--packages=${pkgConfig.path}',
      '-Ddart.vm.product=true',
      '-Ddart.vm.asan=false',
      '-Ddart.vm.msan=false',
      '-Ddart.vm.tsan=false',
      '--aot',
      '--tfa',
      '--no-embed-sources',
      '--enable-asserts',
      '-o',
      inDill.path,
      mainDart.path,
    ]);
    expect(gkRes.exitCode, 0, reason: '${gkRes.stdout}\n${gkRes.stderr}');

    // 1. exe mode with --enable-asserts (no --recorded-uses)
    final outExe = File('${tmp.path}/out_exe$exeSuffix');
    snapshot.main([
      '--aot',
      '--dart=$dartBin',
      '--mode=exe',
      '--enable-asserts',
      '-o',
      outExe.path,
      inDill.path,
    ]);
    expect(outExe.existsSync(), isTrue);
    final ProcessResult exePass = Process.runSync(outExe.path, const []);
    expect(exePass.exitCode, 0, reason: '${exePass.stderr}');
    final ProcessResult exeFail = Process.runSync(outExe.path, const [
      '--fail',
    ]);
    expect(exeFail.exitCode, isNot(0));
    expect(exeFail.stderr as String, contains('aot_assert_triggered'));

    // 2. exe mode with --enable-asserts AND --recorded-uses
    final outExeRecorded = File('${tmp.path}/out_exe_recorded$exeSuffix');
    final recordedUsesExe = File('${tmp.path}/exe.recorded_uses.json');
    snapshot.main([
      '--aot',
      '--dart=$dartBin',
      '--mode=exe',
      '--enable-asserts',
      '--recorded-uses=${recordedUsesExe.path}',
      '-o',
      outExeRecorded.path,
      inDill.path,
    ]);
    expect(outExeRecorded.existsSync(), isTrue);
    expect(recordedUsesExe.existsSync(), isTrue);
    final ProcessResult exeRecPass = Process.runSync(
      outExeRecorded.path,
      const [],
    );
    expect(exeRecPass.exitCode, 0, reason: '${exeRecPass.stderr}');
    final ProcessResult exeRecFail = Process.runSync(
      outExeRecorded.path,
      const ['--fail'],
    );
    expect(exeRecFail.exitCode, isNot(0));
    expect(exeRecFail.stderr as String, contains('aot_assert_triggered'));

    // 3. aot-snapshot mode with --enable-asserts AND --recorded-uses
    final outAotRecorded = File('${tmp.path}/out_recorded.aot');
    final recordedUsesAot = File('${tmp.path}/aot.recorded_uses.json');
    snapshot.main([
      '--aot',
      '--dart=$dartBin',
      '--mode=aot-snapshot',
      '--enable-asserts',
      '--recorded-uses=${recordedUsesAot.path}',
      '-o',
      outAotRecorded.path,
      inDill.path,
    ]);
    expect(outAotRecorded.existsSync(), isTrue);
    expect(recordedUsesAot.existsSync(), isTrue);
    final ProcessResult aotRecPass = Process.runSync(dartaotruntime, [
      outAotRecorded.path,
    ]);
    expect(aotRecPass.exitCode, 0, reason: '${aotRecPass.stderr}');
    final ProcessResult aotRecFail = Process.runSync(dartaotruntime, [
      outAotRecorded.path,
      '--fail',
    ]);
    expect(aotRecFail.exitCode, isNot(0));
    expect(aotRecFail.stderr as String, contains('aot_assert_triggered'));
  });

  test('--gen-kernel preserves comma-containing defines during constant evaluation and isolates --filesystem-root to declared inputs', () {
    final String dartBin = Platform.resolvedExecutable;
    final String sdkDir = File(dartBin).parent.parent.path;
    final exeSuffix = Platform.isWindows ? '.exe' : '';
    final dartaotruntime = '$sdkDir/bin/dartaotruntime$exeSuffix';
    final String genKernel = patchSnapshot(
      '$sdkDir/bin/snapshots/gen_kernel_aot.dart.snapshot',
      'gen_kernel',
    );
    final platformDill = '$sdkDir/lib/_internal/vm_platform_product.dill';
    final ws = Directory('${tmp.path}/gen_kernel_ws')
      ..createSync(recursive: true);

    File('${ws.path}/package_config.json').writeAsStringSync(
      '{"configVersion": 2, "packages": ['
      '{"name": "pkg", "rootUri": "org-dartlang-root:///pkg", "packageUri": "lib/"}'
      ']}\n',
    );
    // Untracked workspace shadow of generated file:
    File('${ws.path}/pkg/lib/gen.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync("const genOrigin = 'untracked-dot-shadow';\n");
    // Declared generated file in bazel-out:
    File('${ws.path}/bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync("const genOrigin = 'declared-bazel-out';\n");
    // Declared source file in .:
    File('${ws.path}/pkg/lib/hand.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync("const handOrigin = 'declared-dot';\n");
    // Stale generated shadow in bazel-out:
    File('${ws.path}/bazel-out/k8-fastbuild/bin/pkg/lib/hand.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync("const handOrigin = 'stale-bazel-out-shadow';\n");
    File('${ws.path}/app/bin/main.dart')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:pkg/gen.dart';\n"
        "import 'package:pkg/hand.dart';\n"
        "void main() {\n"
        "  const val = String.fromEnvironment('COMMA_DEFINE');\n"
        "  const eq = val == 'a,b';\n"
        "  print('\$val|\$eq|\$genOrigin|\$handOrigin');\n"
        "}\n",
      );
    final sourcesFile = File('${ws.path}/sources.params')
      ..writeAsStringSync(
        'app/bin/main.dart\n'
        'bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart\n'
        'pkg/lib/hand.dart\n',
      );
    final outDill = File('${ws.path}/bazel-out/k8-fastbuild/bin/out.dill');
    final Directory prevCwd = Directory.current;
    Directory.current = ws;
    try {
      snapshot.main([
        '--gen-kernel',
        dartaotruntime,
        '--comma-patched-snapshot',
        '--input-sources-file=${sourcesFile.path}',
        genKernel,
        '--platform',
        platformDill,
        '--packages',
        'package_config.json',
        '--filesystem-scheme',
        'org-dartlang-root',
        '--filesystem-root',
        '.',
        '--filesystem-root',
        'bazel-out/k8-fastbuild/bin',
        '-Ddart.vm.product=true',
        '-DCOMMA_DEFINE=a,b',
        '-o',
        'bazel-out/k8-fastbuild/bin/out.dill',
        'org-dartlang-root:///app/bin/main.dart',
      ]);
    } finally {
      Directory.current = prevCwd;
    }
    expect(outDill.existsSync(), isTrue);
    final ProcessResult runRes = Process.runSync(dartBin, [outDill.path]);
    expect(runRes.exitCode, 0, reason: '${runRes.stderr}');
    expect(
      (runRes.stdout as String).trim(),
      'a,b|true|declared-bazel-out|declared-dot',
    );
  });

  test('app-jit training takes no --packages and ignores ancestor .dart_tool', () {
    final String dartBin = Platform.resolvedExecutable;
    final workDir = Directory('${tmp.path}/nested/work')
      ..createSync(recursive: true);
    final trainScript = File('${workDir.path}/train.dart')
      ..writeAsStringSync('void main(List<String> args) {}\n');
    // The training input is a compiled kernel, as in real builds: kernel
    // training needs no package map, so no `--packages` value is passed.
    final trainDill = File('${workDir.path}/train.dill');
    final ProcessResult compileRes = Process.runSync(dartBin, [
      'compile',
      'kernel',
      trainScript.path,
      '-o',
      trainDill.path,
    ]);
    expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');
    // Poison the ancestor directory with a malformed
    // .dart_tool/package_config.json after compiling: with no `--packages`
    // value the training must not walk up to it (a source compile would
    // fail on the malformed file, which is why real trainings train
    // kernels, never sources).
    File('${tmp.path}/.dart_tool/package_config.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{malformed package_config');
    final outJit = File('${workDir.path}/out.jit');

    // A planted fixed-path training VM from the old layout: the training
    // must neither read nor execute it. The plant lives at a per-test path:
    // this suite's tests (and the planner suite's) run concurrently, and a
    // shared fixed plant would race between processes.
    // The tag is the per-test tmp directory's basename: unique even when
    // every shard process shares one pid (sandboxed) and one /tmp.
    final String plantTag = tmp.path.split(Platform.pathSeparator).last;
    final plantedVm = File(
      '${Directory.systemTemp.path}/rules_dart_vm-planted-appjit-test.$plantTag',
    )..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0x99]);
    try {
      snapshot.main([
        '--dart=$dartBin',
        '--snapshot=${outJit.path}',
        '--copy=train.dill=${trainDill.path}',
        '--',
        'train.dill',
      ]);
      expect(outJit.existsSync(), isTrue);
      // The training VM lives inside the training scratch directory, which
      // is deleted afterwards: nothing undeclared stays beside the declared
      // output, and the planted file is untouched.
      expect(
        Directory('${outJit.path}.vm').existsSync(),
        isFalse,
        reason: 'no training-VM directory may stay beside the output',
      );
      expect(
        workDir
            .listSync()
            .where(
              (e) => e.path
                  .split(Platform.pathSeparator)
                  .last
                  .startsWith('rules_dart_snapshot.'),
            )
            .toList(),
        isEmpty,
        reason: 'no training scratch may stay beside the output',
      );
      expect(plantedVm.readAsBytesSync(), [0x7f, 0x45, 0x4c, 0x46, 0x99]);
    } finally {
      if (plantedVm.existsSync()) plantedVm.deleteSync();
    }
  });

  test(
    'stageTrainingArgs absolutizes staged paths and passes the rest through',
    () {
      final trainDir = Directory('${tmp.path}/train');
      List<String> stage(List<String> args) => snapshot.stageTrainingArgs(
        args,
        trainDir,
        stagedFiles: {
          'input.dill',
          'test/main_test.dart',
          'runner.dill',
          'dart/private/tools/runner_training_test.dart',
        },
        stagedTrees: const ['precompiled'],
      );

      // The script names a file under the training dir, even when later
      // arguments naming the same staged files stay relative.
      expect(stage(['input.dill']), ['${trainDir.path}/input.dill']);
      expect(stage(['input.dill', 'input.dill']), [
        '${trainDir.path}/input.dill',
        'input.dill',
      ]);
      expect(stage(['test/main_test.dart']), [
        '${trainDir.path}/test/main_test.dart',
      ]);
      // A `--flag=value` form keeps its flag and absolutizes a staged value.
      expect(stage(['--precompiled=precompiled']), [
        '--precompiled=${trainDir.path}/precompiled',
      ]);
      // Flags, test names, URIs and absolute paths pass through untouched.
      expect(
        stage([
          'runner.dill',
          '--precompiled=precompiled',
          '--reporter=expanded',
          '--timeout=300s',
          'dart/private/tools/runner_training_test.dart',
        ]),
        [
          '${trainDir.path}/runner.dill',
          '--precompiled=${trainDir.path}/precompiled',
          '--reporter=expanded',
          '--timeout=300s',
          // The runner joins the test path it is given onto the absolute
          // `--precompiled` directory itself, so the test path must stay
          // relative even though its source is staged.
          'dart/private/tools/runner_training_test.dart',
        ],
      );
      // Flags, test names, URIs and absolute paths pass through untouched.
      expect(
        stage([
          '--deterministic',
          '--enable-asserts',
          'a passing test name',
          'package:mypkg/mypkg.dart',
          'dart:async',
          '/abs/path.dart',
          '--out=/abs/out.jit',
          '--flag=',
        ]),
        [
          '--deterministic',
          '--enable-asserts',
          'a passing test name',
          'package:mypkg/mypkg.dart',
          'dart:async',
          '/abs/path.dart',
          '--out=/abs/out.jit',
          '--flag=',
        ],
      );
    },
  );

  test('stageTrainingArgs absolutizes files under staged trees', () {
    final trainDir = Directory('${tmp.path}/train');
    List<String> stage(List<String> args) => snapshot.stageTrainingArgs(
      args,
      trainDir,
      stagedFiles: const {},
      stagedTrees: const ['precompiled'],
    );

    expect(stage(['--precompiled=precompiled']), [
      '--precompiled=${trainDir.path}/precompiled',
    ]);
    expect(stage(['precompiled/a.kmod']), [
      '${trainDir.path}/precompiled/a.kmod',
    ]);
    // A same-named file outside the tree is not staged: only the tree root
    // and what is under it are rewritten.
    expect(stage(['other/precompiled']), ['other/precompiled']);
  });

  test(
    'absoluteHomeEnv resolves scratch-relative home variables absolutely',
    () {
      final trainDir = Directory('${tmp.path}/train');
      // An absolute path on the host: '/abs/cache' reads absolute on POSIX
      // but drive-relative on Windows, so derive it from the test's own
      // temporary directory, which is absolute on every OS.
      final absCache = '${tmp.path}/cache';
      final Map<String, String> staged = snapshot.absoluteHomeEnv({
        'HOME': '.',
        'TMPDIR': 'scratch-tmp',
        'DART_TEST_CONFIG': 'none/DartTest.yaml',
        'PUB_CACHE': absCache,
      }, trainDir);

      expect(staged['HOME'], '${trainDir.path}/.');
      expect(staged['TMPDIR'], '${trainDir.path}/scratch-tmp');
      // Non-home variables keep their value, resolving against the training
      // directory at runtime.
      expect(staged['DART_TEST_CONFIG'], 'none/DartTest.yaml');
      expect(staged['PUB_CACHE'], absCache);
    },
  );

  /// Why the constant-training-path tests skip on Windows: there each build
  /// trains in a private scratch directory whose path names the build, so
  /// equal inputs train different bytes by design (see the Windows paragraph
  /// in the app_jit_snapshot.dart header).
  const posixOnlyReason =
      'constant-path training is POSIX-only: on Windows each build trains '
      'in a private scratch directory whose path names the build, so equal '
      'inputs train different bytes by design';

  test('app-jit training matches across working-directory layouts', () {
    final String dartBin = Platform.resolvedExecutable;
    // A JIT-heavy program: hot loops that optimize, several small classes,
    // string-keyed maps, closures. Training this in varying directories
    // trains different bytes from the same inputs (systematically, not
    // rarely); at the constant training path every layout must write one
    // snapshot.
    final trainScript = File('${tmp.path}/layout_train.dart')
      ..writeAsStringSync(
        'class K0 { final int v; K0(this.v); int f() => v * 2 + 1; }\n'
        'class K1 { final String s; K1(this.s); int f() => s.length * 3; }\n'
        'class K2 { final double d; K2(this.d); int f() => d.toInt() - 7; }\n'
        'class K3 { final List<int> l; K3(this.l); int f() => l.fold(0, (a, b) => a + b); }\n'
        'class K4 { final Map<String, int> m; K4(this.m); int f() => m.values.fold(0, (a, b) => a + b); }\n'
        'class K5 { final bool b; K5(this.b); int f() => b ? 11 : 13; }\n'
        'class K6 { final int a, c; K6(this.a, this.c); int f() => a * a + c; }\n'
        'class K7 { final String x, y; K7(this.x, this.y); int f() => (x + y).length; }\n'
        'int apply(Object o) => (o as dynamic).f() as int;\n'
        'void main() {\n'
        '  final objs = <Object>[K0(3), K1(\'abc\'), K2(2.5), K3([1, 2, 3]), K4({\'a\': 1}), K5(true), K6(4, 5), K7(\'x\', \'yy\')];\n'
        '  final table = <String, int Function(int)>{};\n'
        '  for (var i = 0; i < objs.length; i++) {\n'
        '    final o = objs[i];\n'
        '    table[\'k\$i\'] = (int x) => apply(o) + x + i;\n'
        '  }\n'
        '  var acc = 0;\n'
        '  for (var iter = 0; iter < 5000; iter++) {\n'
        '    for (var k = 0; k < objs.length; k++) {\n'
        '      acc += table[\'k\$k\']!(iter & 255) + apply(objs[(iter + k) % objs.length]);\n'
        '    }\n'
        '  }\n'
        '  print(acc);\n'
        '}\n',
      );
    // The training input is a compiled kernel, as in real builds (the
    // `jit-snapshot` action trains `input.dill`): compiling once keeps the
    // input bytes fixed, so only the working directories vary.
    final trainDill = File('${tmp.path}/layout_train.dill');
    final ProcessResult compileRes = Process.runSync(dartBin, [
      'compile',
      'kernel',
      trainScript.path,
      '-o',
      trainDill.path,
    ]);
    expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');

    // Layouts: nine splits with the same total path length but different
    // content (the sandboxed-vs-local shape that trained different bytes),
    // sixteen lengths covering every length mod 16 (a past fixed-length
    // design trained different bytes by length mod 16), one long output
    // directory near the old 290-character budget (which now simply works),
    // and a rerun of the first layout. Every training of the same kernel
    // must write one snapshot.
    String repeat(String char, int count) => List.filled(count, char).join();
    final layoutNames = <String>[
      for (final i in [1, 2, 3, 8, 13, 21, 29, 37, 39])
        'mid/x/m/${repeat('a', i)}/${repeat('b', 40 - i)}/bin/pkg',
      // Sixteen consecutive lengths: whatever `${tmp.path}/layouts` reads,
      // the output directories cover every residue mod 16.
      for (var k = 1; k <= 16; k++) 'mod/${repeat('e', k)}',
      // Near the old 290-character budget (POSIX only, like the rest of
      // this test).
      'long/${repeat('x', 220)}/pkg',
      'mid/x/m/${repeat('a', 1)}/${repeat('b', 39)}/bin/pkg/rerun',
    ];
    expect(layoutNames.length, greaterThanOrEqualTo(12));
    // The sixteen `mod/` output directories really do cover every residue:
    // their lengths are consecutive whatever `${tmp.path}` reads.
    expect({
      for (final layout in layoutNames)
        '${tmp.path}/layouts/$layout'.length % 16,
    }, equals({for (var r = 0; r < 16; r++) r}));

    List<int> trainIn(String layout) {
      final root = Directory('${tmp.path}/layouts/$layout')
        ..createSync(recursive: true);
      final outJit = File('${root.path}/app.jit');
      snapshot.main([
        '--dart=$dartBin',
        '--snapshot=${outJit.path}',
        '--env=TMPDIR=.',
        '--env=HOME=.',
        '--copy=input.dill=${trainDill.path}',
        '--',
        'input.dill',
      ]);
      expect(outJit.existsSync(), isTrue, reason: 'snapshot in $layout');
      // Nothing undeclared stays behind: neither the training VM copy nor
      // the training scratch directory.
      final List<FileSystemEntity> leftovers = root
          .listSync()
          .where((e) => e.path != outJit.path)
          .toList();
      expect(leftovers, isEmpty, reason: 'no leftovers in $layout: $leftovers');
      return outJit.readAsBytesSync();
    }

    final List<int> first = trainIn(layoutNames.first);
    for (final String layout in layoutNames.skip(1)) {
      expect(trainIn(layout), equals(first), reason: 'layout $layout');
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('app-jit training failure leaves no scratch beside the output', () {
    // A training run that fails (here: the program throws) must fail the
    // tool without stranding its scratch directory. The tool exits on
    // failure, so it runs in a subprocess: an in-process exit would kill
    // this test runner.
    final String tool = stageTool();
    final failScript = File('${tmp.path}/fail_train.dart')
      ..writeAsStringSync(
        'void main(List<String> args) {\n  throw "nope";\n}\n',
      );
    final failDill = File('${tmp.path}/fail_train.dill');
    final ProcessResult compileRes = Process.runSync(
      Platform.resolvedExecutable,
      ['compile', 'kernel', failScript.path, '-o', failDill.path],
    );
    expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');
    final outJit = File('${tmp.path}/fail/app.jit');
    final ProcessResult res = Process.runSync(
      Platform.resolvedExecutable,
      [
        tool,
        '--dart=${Platform.resolvedExecutable}',
        '--snapshot=${outJit.path}',
        '--copy=input.dill=${failDill.path}',
        '--',
        'input.dill',
      ],
      // The staged tool cannot see the in-process overrides.
      environment: constantTrainEnv(),
    );
    expect(res.exitCode, isNot(0));
    if (!Platform.isWindows) {
      // At the constant path the failed training must delete its directory
      // before releasing the lock, too.
      expect(
        FileSystemEntity.typeSync(
          snapshot.constantTrainDir,
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
        reason: 'constant training directory deleted on failure',
      );
    }
  });

  test(
    'training exception cleans up, releases the lock and names the cause',
    () {
      // An exception during training (here: the training VM binary is missing,
      // so staging it throws) must still delete the training directory and
      // release the lock, and must report the cause rather than only a raw
      // stack trace. The tool exits on failure, so it runs in a subprocess.
      final String tool = stageTool();
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'boom_train',
      );
      final outJit = File('${tmp.path}/boom_out/app.jit');
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        tool,
        '--dart=${tmp.path}/no-such-dart',
        '--snapshot=${outJit.path}',
        '--copy=input.dill=$dill',
        '--',
        'input.dill',
      ], environment: constantTrainEnv());
      expect(res.exitCode, isNot(0), reason: 'failed training must fail');
      expect(outJit.existsSync(), isFalse);
      final err = res.stderr as String;
      expect(err, contains('training in ${snapshot.constantTrainDir} failed'));
      expect(err, contains('no-such-dart'));
      expect(err, isNot(contains('Unhandled exception')));
      expect(
        FileSystemEntity.typeSync(
          snapshot.constantTrainDir,
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
        reason: 'constant training directory deleted on exception',
      );
      // The lock is released: a later training at the same paths succeeds.
      trainAtConstant(dill: dill, out: '${tmp.path}/boom_after/app.jit');
    },
    skip: Platform.isWindows ? posixOnlyReason : false,
  );

  test(
    'stale own entries are removed and training keeps constant-path bytes',
    () {
      // A stale entry of our own at the training path — file, symlink, FIFO —
      // is removed without being read, and the training uses the constant path
      // with unchanged bytes: no host state leaks into the shared output under
      // the same action key.
      final String trainDir = snapshot.constantTrainDir;
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'stale_train',
      );

      List<int> train(String name) =>
          trainAtConstant(dill: dill, out: '${tmp.path}/$name/app.jit');

      final List<int> first = train('stale_clear');
      expect(
        File(snapshot.constantTrainLock).existsSync(),
        isTrue,
        reason: 'lock file proves the constant path was used',
      );

      // A stale regular file of our own is removed, never read.
      File(trainDir).writeAsStringSync('stale');
      expect(train('stale_file'), equals(first));
      expect(
        FileSystemEntity.typeSync(trainDir, followLinks: false),
        FileSystemEntityType.notFound,
      );

      // A stale symlink of our own is unlinked as a link: its target keeps only
      // its sentinel, with its bytes untouched.
      final victim = Directory('${tmp.path}/stale_victim')..createSync();
      File('${victim.path}/sentinel').writeAsStringSync('untouched');
      Link(trainDir).createSync(victim.path);
      expect(train('stale_link'), equals(first));
      expect(
        FileSystemEntity.typeSync(trainDir, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(File('${victim.path}/sentinel').readAsStringSync(), 'untouched');
      expect(victim.listSync().map((e) => e.path.split('/').last).toList(), [
        'sentinel',
      ]);

      // A stale FIFO of our own is unlinked without blocking.
      final ProcessResult mkfifo = Process.runSync('mkfifo', [trainDir]);
      expect(mkfifo.exitCode, 0, reason: '${mkfifo.stderr}');
      expect(train('stale_fifo'), equals(first));
      expect(
        FileSystemEntity.typeSync(trainDir, followLinks: false),
        FileSystemEntityType.notFound,
      );
    },
    skip: Platform.isWindows ? posixOnlyReason : false,
  );

  test('removeStaleEntry removes any entry type without following links', () {
    final base = '${tmp.path}/entries';
    // A regular file.
    final file = File('$base/file')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    expect(snapshot.removeStaleEntry(file.path), isTrue);
    expect(file.existsSync(), isFalse);
    // An absent path is already clear.
    expect(snapshot.removeStaleEntry('$base/missing'), isTrue);
    // A symlink is unlinked as a link: its target is untouched.
    final target = Directory('$base/target')..createSync(recursive: true);
    File('${target.path}/sentinel').writeAsStringSync('untouched');
    final link = Link('$base/link');
    link.createSync(target.path);
    expect(snapshot.removeStaleEntry(link.path), isTrue);
    expect(
      FileSystemEntity.typeSync(link.path, followLinks: false),
      FileSystemEntityType.notFound,
    );
    expect(File('${target.path}/sentinel').readAsStringSync(), 'untouched');
    // A FIFO.
    final fifo = '$base/fifo';
    final ProcessResult mkfifo = Process.runSync('mkfifo', [fifo]);
    expect(mkfifo.exitCode, 0, reason: '${mkfifo.stderr}');
    expect(snapshot.removeStaleEntry(fifo), isTrue);
    expect(
      FileSystemEntity.typeSync(fifo, followLinks: false),
      FileSystemEntityType.notFound,
    );
    // A directory holding a nested symlink is removed without following the
    // link: the link's target keeps its file.
    final outerTarget = Directory('$base/outer_target')
      ..createSync(recursive: true);
    File('${outerTarget.path}/keep').writeAsStringSync('keep');
    final dir = Directory('$base/dir')..createSync(recursive: true);
    File('${dir.path}/inner.txt').writeAsStringSync('inner');
    Link('${dir.path}/escape').createSync(outerTarget.path);
    expect(snapshot.removeStaleEntry(dir.path), isTrue);
    expect(Directory(dir.path).existsSync(), isFalse);
    expect(File('${outerTarget.path}/keep').readAsStringSync(), 'keep');
    // The hook is replaceable: a false return pins the fail-closed path.
    final bool Function(String path) real = snapshot.removeStaleEntry;
    snapshot.removeStaleEntry = (_) => false;
    try {
      expect(snapshot.removeStaleEntry(file.path), isFalse);
    } finally {
      snapshot.removeStaleEntry = real;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('pre-existing lock file keeps its mode after a training run', () {
    // A pre-existing lock of our own opens append-only (we own it) and trains
    // under its flock, but its permissions are never relaxed through the
    // descriptor: only a temporary the publisher created itself with O_EXCL
    // ever has its mode changed, so a hard link planted at the lock path
    // cannot widen the linked-to file. The lock file is never written.
    final lock = File(snapshot.constantTrainLock);
    lock.writeAsStringSync('seed');
    snapshot.chmodFile(lock.path, 0x180); // 0600.
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'lockbits_train',
    );
    trainAtConstant(dill: dill, out: '${tmp.path}/lockbits/app.jit');
    expect(lock.statSync().mode & 0x1ff, 0x180, reason: 'mode never relaxed');
    expect(lock.readAsStringSync(), 'seed');
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('unwritable lock fails closed without the fallback flag', () {
    // A lock nobody can open append-only (as another user's 0644 lock looks
    // to us) fails the action instead of training under a shared lock: two
    // trainings holding one shared lock could both reach the constant path,
    // and the second would delete the first's live training directory as its
    // own. The tool runs in a subprocess (it exits on failure), with the
    // lock path pointed at the unwritable file through the environment: the
    // variables are the subprocess hook for the in-process overrides.
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'lockblocked_train',
    );
    final lock = File('${tmp.path}/foreign.lock')
      ..writeAsStringSync('not ours to open');
    snapshot.chmodFile(lock.path, 0x124); // 0444.
    final Map<String, String> trainEnv = {
      'RULES_DART_JIT_TRAIN_DIR': snapshot.constantTrainDir,
      'RULES_DART_JIT_TRAIN_LOCK': lock.path,
    };
    List<String> toolArgs(
      String snapshotOut, {
      bool fallback = false,
      String? offSwitch,
    }) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      if (offSwitch != null) '--off-switch=$offSwitch',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final outJit = '${tmp.path}/lockblocked_out/app.jit';
    final ProcessResult denied = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit),
      environment: trainEnv,
    );
    expect(denied.exitCode, isNot(0), reason: 'locked-out training must fail');
    expect(File(outJit).existsSync(), isFalse);
    final err = denied.stderr as String;
    expect(err, contains('cannot train in ${snapshot.constantTrainDir}'));
    expect(err, contains('cannot be opened for writing'));
    expect(err, contains(lock.path));
    expect(err, contains('regular file'));
    final ProcessResult id = Process.runSync('id', ['-u']);
    expect(id.exitCode, 0);
    expect(err, contains('owned by uid ${(id.stdout as String).trim()}'));
    expect(err, contains('chmod 0666'));
    expect(err, contains('jit_snapshot_fallback=true'));
    expect(err, contains('test_runner_snapshot=false'));
    expect(
      lock.readAsStringSync(),
      'not ours to open',
      reason: 'lock never touched',
    );
    final ProcessResult deniedHost = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit, offSwitch: 'test_suite_host'),
      environment: trainEnv,
    );
    expect(deniedHost.exitCode, isNot(0));
    expect(
      deniedHost.stderr,
      allOf(
        contains('--@rules_dart//dart:test_suite_host=false'),
        isNot(contains('test_runner_snapshot')),
      ),
      reason: 'the flag that turns off the snapshot that cannot be trained',
    );

    final allowedOut = '${tmp.path}/lockblocked_allowed/app.jit';
    final ProcessResult allowed = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(allowedOut, fallback: true),
      environment: trainEnv,
    );
    expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
    expect(File(allowedOut).existsSync(), isTrue);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('fallback notice says the snapshot stays cached until bazel clean', () {
    // A fallback-trained snapshot keeps the fallback bytes under the same
    // action key until `bazel clean`, so the one fallback notice must say so.
    // Same locked-out setup as the test above: the tool runs in a subprocess
    // (it exits on failure), with the lock path pointed at an unopenable file
    // through the environment.
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'cleannotice_train',
    );
    final lock = File('${tmp.path}/cleannotice.lock')
      ..writeAsStringSync('not ours to open');
    snapshot.chmodFile(lock.path, 0x124); // 0444.
    final ProcessResult res = Process.runSync(
      Platform.resolvedExecutable,
      [
        tool,
        '--dart=${Platform.resolvedExecutable}',
        '--snapshot=${tmp.path}/cleannotice_out/app.jit',
        '--fallback-allowed',
        '--copy=input.dill=$dill',
        '--',
        'input.dill',
      ],
      environment: {
        'RULES_DART_JIT_TRAIN_DIR': snapshot.constantTrainDir,
        'RULES_DART_JIT_TRAIN_LOCK': lock.path,
      },
    );
    expect(res.exitCode, 0, reason: '${res.stderr}');
    expect(File('${tmp.path}/cleannotice_out/app.jit').existsSync(), isTrue);
    final err = res.stderr as String;
    expect(err, contains('may not be reproducible'));
    expect(err, contains('bazel clean'));
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('failed publish names fixing the publish, not a phantom owner', () {
    // Nothing is at the lock path but the lock directory is read-only, so the
    // publish fails: the error must say the lock could not be published and
    // name fixing the publish, never an entry of unknown ownership with an
    // owner to remove it. The tool runs in a subprocess (it exits on
    // failure), with the lock path pointed under the read-only directory
    // through the environment. Same-uid (see the file header).
    final lockDir = Directory('${tmp.path}/pubfail_dir')..createSync();
    final lock = '${lockDir.path}/train.lock';
    snapshot.chmodFile(lockDir.path, 0x155); // 0555.
    try {
      final String tool = stageTool();
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'pubfail_train',
      );
      final trainDir = '${tmp.path}/pubfail_jit';
      final ProcessResult denied = Process.runSync(
        Platform.resolvedExecutable,
        [
          tool,
          '--dart=${Platform.resolvedExecutable}',
          '--snapshot=${tmp.path}/pubfail_out/app.jit',
          '--copy=input.dill=$dill',
          '--',
          'input.dill',
        ],
        environment: {
          'RULES_DART_JIT_TRAIN_DIR': trainDir,
          'RULES_DART_JIT_TRAIN_LOCK': lock,
        },
      );
      expect(denied.exitCode, isNot(0), reason: 'failed publish must fail');
      expect(File('${tmp.path}/pubfail_out/app.jit').existsSync(), isFalse);
      final err = denied.stderr as String;
      expect(err, contains('cannot train in $trainDir'));
      expect(err, contains('could not be published there'));
      expect(err, contains(lock));
      expect(err, isNot(contains('unknown ownership')));
      expect(err, contains('blocking entry or fix the lock directory'));
      expect(err, contains('jit_snapshot_fallback=true'));
      expect(err, contains('test_runner_snapshot=false'));
    } finally {
      snapshot.chmodFile(lockDir.path, 0x1c0); // 0700.
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('libc variadic calls bind through VarArgs', () {
    // `fcntl` and `open` are variadic in libc (`int fcntl(int, int, ...)`).
    // On Apple arm64 variadic arguments travel on the stack, so a fixed
    // binding passes the `struct flock` pointer where `fcntl` never reads
    // it and the holder lookup reports "unknown". Linux passes either way,
    // so this pins the binding shape itself; the deadline test below is the
    // behavioral cover. Both bindings live in the staged `jit_lock.dart`.
    final String appStaged = stageTool();
    final jitStaged = '${File(appStaged).parent.path}/jit_lock.dart';
    final String source =
        File(appStaged).readAsStringSync() + File(jitStaged).readAsStringSync();
    expect(
      source,
      contains('ffi.VarArgs<(ffi.Pointer<ffi.Uint8>,)>'),
      reason: 'fcntl binds its flock pointer as a variadic argument',
    );
    expect(
      source,
      contains('ffi.VarArgs<(ffi.Int,)>'),
      reason: 'open binds its mode as a variadic argument',
    );
  });

  test('two acquisitions of one training lock never both succeed', () async {
    // Two trainings of one key share `/tmp/rules_dart_jit-<key>.lock`: the
    // second must wait rather than share the first's live training directory.
    // The parent holds the lock through the same `jitTryExclusiveLock` a
    // training uses, and a child process takes the second acquisition. On
    // macOS the base wrote Linux's F_WRLCK 1 as Darwin's F_RDLCK, so both
    // acquisitions took shared read locks and both succeeded; on Linux 1 is
    // F_WRLCK and already conflicted.
    final String staged = stageTool();
    final script = File('${File(staged).parent.path}/try_lock.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        "import 'jit_lock.dart';\n"
        'void main(List<String> args) {\n'
        '  final opened = jitOpenLock(args[0]);\n'
        '  if (opened.fd < 0) {\n'
        "    stdout.writeln('open-failed');\n"
        '    exit(2);\n'
        '  }\n'
        '  final taken = jitTryExclusiveLock(opened.fd);\n'
        "  stdout.writeln(taken ? 'taken' : 'busy');\n"
        '  jitUnlockAndClose(opened.fd);\n'
        '}\n',
      );
    final lock = '${tmp.path}/keyed.lock';
    final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(lock);
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'first opens');
      expect(
        locks.jitTryExclusiveLock(opened.fd),
        isTrue,
        reason: 'first takes the lock',
      );
      final ProcessResult contender = Process.runSync(
        Platform.resolvedExecutable,
        [script.path, lock],
      );
      expect(contender.exitCode, 0, reason: '${contender.stderr}');
      expect(
        (contender.stdout as String).trim(),
        'busy',
        reason: 'the second acquisition waits for the first',
      );
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
    final ProcessResult after = Process.runSync(Platform.resolvedExecutable, [
      script.path,
      lock,
    ]);
    expect(after.exitCode, 0, reason: '${after.stderr}');
    expect(
      (after.stdout as String).trim(),
      'taken',
      reason: 'a later training takes the released lock',
    );
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('holder probe reports a competing reader', () async {
    // `F_GETLK` asks for the same exclusive write conflict the training lock
    // takes, so a blocking shared lock is a conflict too. Linux's F_WRLCK is
    // 1 (the value the base wrote into Darwin's F_RDLCK), so this passes there
    // on the base; on macOS the base asked for a read conflict, saw no
    // holder and reported "unknown".
    final String holderScript = writeLockHolder(shared: true);
    final lock = '${tmp.path}/reader.lock';
    File(lock).writeAsStringSync('');
    final Process holder = await startLockHolder(holderScript, lock, '30');
    try {
      expect(
        locks.jitLockHolderPid(lock),
        holder.pid,
        reason: 'the probe reports the competing reader as the holder',
      );
    } finally {
      holder.kill();
      await holder.exitCode;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('held lock fails after the deadline naming the holder', () async {
    // Another process holding the training lock must not hang the training
    // forever: the run waits until its deadline, then fails closed naming
    // the lock, the holder's PID, the deadline and the remedies. The tool
    // runs in a subprocess (it exits on failure).
    final String holderScript = writeLockHolder();
    final lock = '${tmp.path}/held.lock';
    final Process holder = await startLockHolder(holderScript, lock, '30');
    try {
      final String tool = stageTool();
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'deadline_train',
      );
      final trainDir = '${tmp.path}/held_jit';
      final trainEnv = {
        'RULES_DART_JIT_TRAIN_DIR': trainDir,
        'RULES_DART_JIT_TRAIN_LOCK': lock,
      };
      final outJit = '${tmp.path}/held_out/app.jit';
      final stopwatch = Stopwatch()..start();
      final ProcessResult denied = Process.runSync(
        Platform.resolvedExecutable,
        [
          tool,
          '--dart=${Platform.resolvedExecutable}',
          '--snapshot=$outJit',
          '--lock-timeout=2',
          '--copy=input.dill=$dill',
          '--',
          'input.dill',
        ],
        environment: trainEnv,
      );
      stopwatch.stop();
      expect(denied.exitCode, isNot(0), reason: 'held lock must fail');
      expect(File(outJit).existsSync(), isFalse);
      final err = denied.stderr as String;
      expect(err, contains('cannot train in $trainDir'));
      expect(err, contains(lock));
      expect(err, contains('${holder.pid}'));
      expect(err, contains('after waiting 2 seconds'));
      expect(err, contains('jit_snapshot_lock_timeout'));
      expect(err, contains('jit_snapshot_fallback=true'));
      expect(err, contains('test_runner_snapshot=false'));
      // A 2 s deadline waits without a notice: the first notice goes out
      // after 10 s of waiting.
      expect(err, isNot(contains('waiting for')));
      expect(
        stopwatch.elapsedMilliseconds,
        greaterThanOrEqualTo(1000),
        reason: 'the run waits out its deadline rather than failing fast',
      );
    } finally {
      holder.kill();
      await holder.exitCode;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('held lock falls back where allowed', () async {
    // At the deadline the training counts as unavailable, so with the
    // fallback allowed the run trains in scratch and succeeds.
    final String holderScript = writeLockHolder();
    final lock = '${tmp.path}/held_fb.lock';
    final Process holder = await startLockHolder(holderScript, lock, '30');
    try {
      final String tool = stageTool();
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'deadline_fb_train',
      );
      final trainEnv = {
        'RULES_DART_JIT_TRAIN_DIR': '${tmp.path}/held_fb_jit',
        'RULES_DART_JIT_TRAIN_LOCK': lock,
      };
      final outJit = '${tmp.path}/held_fb_out/app.jit';
      final ProcessResult allowed = Process.runSync(
        Platform.resolvedExecutable,
        [
          tool,
          '--dart=${Platform.resolvedExecutable}',
          '--snapshot=$outJit',
          '--lock-timeout=2',
          '--fallback-allowed',
          '--copy=input.dill=$dill',
          '--',
          'input.dill',
        ],
        environment: trainEnv,
      );
      expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
      expect(File(outJit).existsSync(), isTrue);
    } finally {
      holder.kill();
      await holder.exitCode;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('released lock trains before the deadline', () async {
    // A holder that releases mid-wait hands the lock over: the training
    // proceeds at the injected path with no fallback.
    final String holderScript = writeLockHolder();
    final Process holder = await startLockHolder(
      holderScript,
      snapshot.constantTrainLock,
      '1',
    );
    try {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'release_train',
      );
      final outJit = File('${tmp.path}/release_out/app.jit');
      snapshot.main([
        '--dart=${Platform.resolvedExecutable}',
        '--snapshot=${outJit.path}',
        '--lock-timeout=5',
        '--env=TMPDIR=.',
        '--env=HOME=.',
        '--copy=input.dill=$dill',
        '--',
        'input.dill',
      ]);
      expect(outJit.existsSync(), isTrue, reason: 'snapshot written');
      expect(
        FileSystemEntity.typeSync(
          snapshot.constantTrainDir,
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
        reason: 'training directory deleted after the run',
      );
    } finally {
      holder.kill();
      await holder.exitCode;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('no waiting notice when the lock is free', () {
    // A training that takes a free lock stays silent: notices go out only
    // past 10 s of waiting. The tool runs in a subprocess so its stderr can
    // be read back.
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'quiet_train',
    );
    final outJit = '${tmp.path}/quiet_out/app.jit';
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$outJit',
      '--lock-timeout=2',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ], environment: constantTrainEnv());
    expect(res.exitCode, 0, reason: '${res.stderr}');
    expect(File(outJit).existsSync(), isTrue);
    expect(res.stderr as String, isNot(contains('waiting for')));
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('train key selects keyed paths', () {
    // The key routes the training without touching the filesystem: with no
    // injected paths set, the keyed directory and lock name the key, and two
    // keys name different paths, so their trainings run in parallel.
    final String? realDir = snapshot.trainDirOverride;
    final String? realLock = snapshot.trainLockOverride;
    snapshot.trainDirOverride = null;
    snapshot.trainLockOverride = null;
    try {
      snapshot.trainKeyOverride = '0123456789abcdef';
      expect(snapshot.constantTrainDir, '/tmp/rules_dart_jit-0123456789abcdef');
      expect(
        snapshot.constantTrainLock,
        '/tmp/rules_dart_jit-0123456789abcdef.lock',
      );
      snapshot.trainKeyOverride = 'fedcba9876543210';
      expect(snapshot.constantTrainDir, '/tmp/rules_dart_jit-fedcba9876543210');
      expect(
        snapshot.constantTrainLock,
        '/tmp/rules_dart_jit-fedcba9876543210.lock',
      );
    } finally {
      snapshot.trainDirOverride = realDir;
      snapshot.trainLockOverride = realLock;
      snapshot.trainKeyOverride = null;
    }
  });

  test('a holder on one path does not block another', () async {
    // Per-path contention: a holder on one training lock leaves a training
    // at another path to take its own lock straight away.
    final String holderScript = writeLockHolder();
    final Process holder = await startLockHolder(
      holderScript,
      '${tmp.path}/other.lock',
      '30',
    );
    try {
      snapshot.trainDirOverride = '${tmp.path}/other_jit';
      snapshot.trainLockOverride = '${tmp.path}/own.lock';
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'other_train',
      );
      final outJit = File('${tmp.path}/other_out/app.jit');
      snapshot.main([
        '--dart=${Platform.resolvedExecutable}',
        '--snapshot=${outJit.path}',
        '--env=TMPDIR=.',
        '--env=HOME=.',
        '--copy=input.dill=$dill',
        '--',
        'input.dill',
      ]);
      expect(outJit.existsSync(), isTrue, reason: 'snapshot written');
    } finally {
      holder.kill();
      await holder.exitCode;
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test(
    'read-only own tree is cleared and training keeps constant-path bytes',
    () {
      // A crashed training can leave a read-only tree (Bazel inputs and
      // outputs are read-only and copies keep modes): an owned directory is
      // made writable before it is listed, so our own stale trees clear and
      // the training uses the constant path with unchanged bytes.
      final String trainDir = snapshot.constantTrainDir;
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'rotree_train',
      );
      final List<int> first = trainAtConstant(
        dill: dill,
        out: '${tmp.path}/rotree_clear/app.jit',
      );
      final deep = Directory('$trainDir/ro/deep')..createSync(recursive: true);
      File('${deep.path}/f').writeAsStringSync('stale');
      snapshot.chmodFile('$trainDir/ro', 0x155); // 0555.
      snapshot.chmodFile(deep.path, 0x155); // 0555.
      expect(
        trainAtConstant(dill: dill, out: '${tmp.path}/rotree_ro/app.jit'),
        equals(first),
      );
      expect(
        FileSystemEntity.typeSync(trainDir, followLinks: false),
        FileSystemEntityType.notFound,
      );
    },
    skip: Platform.isWindows ? posixOnlyReason : false,
  );

  test('unremovable blocker fails closed without the fallback flag', () {
    // A blocker no removal can take: the parent directory is read-only, so
    // unlinking the entry fails even for its owner. The tool runs in a
    // subprocess (it exits on failure), with the training paths pointed at
    // the blocker through the environment.
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'blocked_train',
    );
    final parent = Directory('${tmp.path}/blocked')..createSync();
    final blocker = File('${parent.path}/jit')
      ..writeAsStringSync('not ours to remove');
    snapshot.chmodFile(parent.path, 0x155); // 0555.
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final Map<String, String> trainEnv = {
      'RULES_DART_JIT_TRAIN_DIR': blocker.path,
      'RULES_DART_JIT_TRAIN_LOCK': snapshot.constantTrainLock,
    };
    try {
      final outJit = '${tmp.path}/blocked_out/app.jit';
      final ProcessResult denied = Process.runSync(
        Platform.resolvedExecutable,
        toolArgs(outJit),
        environment: trainEnv,
      );
      expect(denied.exitCode, isNot(0), reason: 'blocked training must fail');
      expect(File(outJit).existsSync(), isFalse);
      final err = denied.stderr as String;
      expect(err, contains('cannot train in ${blocker.path}'));
      expect(err, contains('cannot be removed'));
      expect(err, contains('regular file'));
      // The blocker is ours (same uid, unremovable only for its read-only
      // parent): the remedy asks us to remove the entry ourselves.
      expect(err, contains('Remove the entry, or pass'));
      final ProcessResult id = Process.runSync('id', ['-u']);
      expect(id.exitCode, 0);
      expect(err, contains('owned by uid ${(id.stdout as String).trim()}'));
      expect(err, contains('jit_snapshot_fallback=true'));
      expect(err, contains('test_runner_snapshot=false'));
      expect(
        File(blocker.path).readAsStringSync(),
        'not ours to remove',
        reason: 'blocker never touched',
      );

      final allowedOut = '${tmp.path}/blocked_allowed/app.jit';
      final ProcessResult allowed = Process.runSync(
        Platform.resolvedExecutable,
        toolArgs(allowedOut, fallback: true),
        environment: trainEnv,
      );
      expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
      expect(File(allowedOut).existsSync(), isTrue);
    } finally {
      snapshot.chmodFile(parent.path, 0x1ed);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('foreign training directory names its owner-or-root removal', () {
    // Another user's leftover training directory cannot be removed under
    // /tmp's sticky bit, so "Remove the entry" would tell the wrong fix: the
    // remedy must name its owner (or root) instead, as with a foreign lock.
    // Same-uid stand-in (see the file header): a staged copy of the tool
    // whose owner check answers a uid nothing owns, over a blocker no removal
    // can take. The tool runs in a subprocess (it exits on failure).
    final String tool = stagePatchedTool(
      'int Function() ownUid = jitOwnUid;',
      'int Function() ownUid = () => -1;',
    );
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'foreigndir_train',
    );
    final parent = Directory('${tmp.path}/foreigndir')..createSync();
    final blocker = File('${parent.path}/jit')
      ..writeAsStringSync('theirs to remove');
    snapshot.chmodFile(parent.path, 0x155); // 0555.
    final Map<String, String> trainEnv = {
      'RULES_DART_JIT_TRAIN_DIR': blocker.path,
      'RULES_DART_JIT_TRAIN_LOCK': snapshot.constantTrainLock,
    };
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    try {
      final outJit = '${tmp.path}/foreigndir_out/app.jit';
      final ProcessResult denied = Process.runSync(
        Platform.resolvedExecutable,
        toolArgs(outJit),
        environment: trainEnv,
      );
      expect(denied.exitCode, isNot(0), reason: 'foreign entry must fail');
      expect(File(outJit).existsSync(), isFalse);
      final err = denied.stderr as String;
      expect(err, contains('cannot train in ${blocker.path}'));
      expect(err, contains('cannot be removed'));
      expect(err, contains('regular file'));
      expect(err, contains('owned by uid'));
      expect(err, contains('Have its owner (or root) remove it'));
      expect(err, isNot(contains('Remove the entry')));
      expect(err, contains('jit_snapshot_fallback=true'));
      expect(
        File(blocker.path).readAsStringSync(),
        'theirs to remove',
        reason: 'blocker never touched',
      );

      final allowedOut = '${tmp.path}/foreigndir_allowed/app.jit';
      final ProcessResult allowed = Process.runSync(
        Platform.resolvedExecutable,
        toolArgs(allowedOut, fallback: true),
        environment: trainEnv,
      );
      expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
      expect(File(allowedOut).existsSync(), isTrue);
    } finally {
      snapshot.chmodFile(parent.path, 0x1ed);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('unclaimable training path fails closed without the fallback flag', () {
    // The delete-to-create race lost: another local user created the training
    // directory in the window, so the atomic mkdir claim sees EEXIST. Forced
    // through the mkdir hook in a staged copy of the tool; the in-process
    // hook resets in tearDown, and the failure names the blocker.
    final String tool = stagePatchedTool(
      'int Function(String path, int mode) mkdirExclusive = _libcMkdir;',
      'int Function(String path, int mode) mkdirExclusive = (_, __) => -1;',
    );
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'unclaimable_train',
    );
    final trainDir = '${tmp.path}/unclaimable_jit';
    final Map<String, String> trainEnv = {
      'RULES_DART_JIT_TRAIN_DIR': trainDir,
      'RULES_DART_JIT_TRAIN_LOCK': snapshot.constantTrainLock,
    };
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final outJit = '${tmp.path}/unclaimable_out/app.jit';
    final ProcessResult denied = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit),
      environment: trainEnv,
    );
    expect(denied.exitCode, isNot(0), reason: 'unclaimable training must fail');
    expect(File(outJit).existsSync(), isFalse);
    expect(denied.stderr as String, contains('cannot be claimed'));

    final allowedOut = '${tmp.path}/unclaimable_allowed/app.jit';
    final ProcessResult allowed = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(allowedOut, fallback: true),
      environment: trainEnv,
    );
    expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
    expect(File(allowedOut).existsSync(), isTrue);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('pre-existing lock file keeps its content after a training run', () {
    // The lock file opens append-only for its flock and is never written, so
    // a regular file already at the lock path trains (at the constant path,
    // under its flock) and keeps its bytes: no truncate-though-symlink, no
    // clobber.
    final String constant = snapshot.constantTrainDir;
    final String lock = snapshot.constantTrainLock;
    File(
      '${tmp.path}/lock_train.dart',
    ).writeAsStringSync('void main(List<String> args) {\n  print(10000);\n}\n');
    final trivialDill = File('${tmp.path}/lock_train.dill');
    final ProcessResult compileRes = Process.runSync(
      Platform.resolvedExecutable,
      [
        'compile',
        'kernel',
        '${tmp.path}/lock_train.dart',
        '-o',
        trivialDill.path,
      ],
    );
    expect(compileRes.exitCode, 0, reason: '${compileRes.stderr}');
    File(lock).writeAsStringSync('not-ours');
    snapshot.chmodFile(lock, 0x180); // 0600.
    final int modeBefore = File(lock).statSync().mode & 0x1ff;
    final outJit = File('${tmp.path}/lock_content/app.jit');
    snapshot.main([
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=${outJit.path}',
      '--env=TMPDIR=.',
      '--env=HOME=.',
      '--copy=input.dill=${trivialDill.path}',
      '--',
      'input.dill',
    ]);
    expect(outJit.existsSync(), isTrue, reason: 'snapshot written');
    expect(
      File(lock).readAsStringSync(),
      'not-ours',
      reason: 'lock file never truncated',
    );
    expect(
      File(lock).statSync().mode & 0x1ff,
      modeBefore,
      reason:
          'lock of our own keeps its mode: adopted locks are never chmodded',
    );
    expect(
      FileSystemEntity.typeSync(constant, followLinks: false),
      FileSystemEntityType.notFound,
      reason: 'constant training directory deleted after the run',
    );
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('missing lock is created 0666 under a restrictive umask', () {
    // Whatever umask the creator runs with, a freshly created lock ends up
    // world-writable through its descriptor, so a second user on a shared
    // host opens it.
    final lock = File(snapshot.constantTrainLock);
    if (lock.existsSync()) lock.deleteSync();
    final int previous = _setUmask(0x3f); // 077.
    try {
      final String dill = compileDill(
        'void main(List<String> args) {\n  print(10000);\n}\n',
        'umask_train',
      );
      trainAtConstant(dill: dill, out: '${tmp.path}/umask_out/app.jit');
    } finally {
      _setUmask(previous);
    }
    expect(lock.statSync().mode & 0x1ff, 0x1b6);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('new lock appears at 0666 atomically under a restrictive umask', () {
    // The publish construction (see `jitCreateAndPublishLock`): the temporary
    // is already 0666 while the lock path still names nothing, so the lock
    // appears at its final mode however the creator is scheduled. The hook
    // records the paths between the steps and the assertions run after the
    // call returns, before any later step, so a failing hook cannot strand
    // the temporary.
    final lockPath = '${tmp.path}/atomic.lock';
    final int previous = _setUmask(0x3f); // 077.
    try {
      String? seenTemp;
      var lockExistedBeforePublish = true;
      var tempModeBeforePublish = 0;
      final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(
        lockPath,
        onTempReady: (temp, _) {
          seenTemp = temp;
          tempModeBeforePublish = File(temp).statSync().mode & 0x1ff;
          lockExistedBeforePublish =
              FileSystemEntity.typeSync(lockPath, followLinks: false) !=
              FileSystemEntityType.notFound;
        },
      );
      try {
        expect(opened.fd, greaterThanOrEqualTo(0), reason: 'publish opens it');
        expect(seenTemp, isNotNull, reason: 'hook ran before the publish');
        expect(
          lockExistedBeforePublish,
          isFalse,
          reason: 'no narrow-mode lock ever existed',
        );
        expect(
          tempModeBeforePublish,
          0x1b6,
          reason: 'temporary already 0666 before the publish',
        );
        expect(File(lockPath).statSync().mode & 0x1ff, 0x1b6);
        expect(lockTemps(lockPath), isEmpty, reason: 'no temporary left');
      } finally {
        locks.jitUnlockAndClose(opened.fd);
      }
    } finally {
      _setUmask(previous);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test("publish loser opens the winner's lock", () {
    // Another process publishing between our temporary's chmod and our link
    // wins: our link fails with EEXIST and we open the winner's lock without
    // creating, leaving the winner's bytes untouched and our temporary
    // removed.
    final lockPath = '${tmp.path}/publock.lock';
    String? seenTemp;
    final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(
      lockPath,
      onTempReady: (temp, _) {
        seenTemp = temp;
        File(lockPath).writeAsStringSync('winner');
      },
    );
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'loser opens it');
      expect(
        File(lockPath).readAsStringSync(),
        'winner',
        reason: 'winner untouched',
      );
      expect(seenTemp, isNotNull, reason: 'hook ran before the publish');
      expect(
        FileSystemEntity.typeSync(seenTemp!, followLinks: false),
        FileSystemEntityType.notFound,
        reason: "loser's temporary removed",
      );
      expect(lockTemps(lockPath), isEmpty, reason: 'no temporary left');
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('published lock opens with link count 1 through the rename', () {
    // The atomic publish moves the temporary to the lock path without
    // replacing: the adopted descriptor already names the path, with no
    // second link left behind for a peer to trip over.
    final lockPath = '${tmp.path}/renamed.lock';
    final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(lockPath);
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'publish opens it');
      expect(
        locks.jitFdMatchesPath(opened.fd, lockPath),
        isTrue,
        reason: 'renamed temporary names its path',
      );
      expect(
        locks.jitStatEntry(lockPath)?.nlink,
        1,
        reason: 'no second link left',
      );
      expect(lockTemps(lockPath), isEmpty, reason: 'no temporary left');
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('failed publish leaves no temporary', () {
    // A directory at the lock path refuses both the link and the open: the
    // publish fails closed naming the directory, and the temporary is still
    // removed.
    final lockPath = '${tmp.path}/publockdir.lock';
    Directory(lockPath).createSync();
    final locks.JitLockOpen opened = locks.jitOpenLock(lockPath);
    expect(opened.fd, -1, reason: 'directory refused');
    expect(opened.detail, contains('directory'));
    expect(opened.detail, contains(lockPath));
    expect(opened.chmodRemedy, isFalse);
    expect(lockTemps(lockPath), isEmpty, reason: 'no temporary left');
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('uncreatable temporary reports the publish, not a phantom entry', () {
    // Nothing is at the lock path but the temporary cannot be created (the
    // lock directory is read-only): the failure must say the lock could not
    // be published, with the errno, rather than inventing an entry of unknown
    // ownership with an owner to remove it. Same-uid (see the file header).
    final dir = Directory('${tmp.path}/pubrodir')..createSync();
    final lockPath = '${dir.path}/publish.lock';
    snapshot.chmodFile(dir.path, 0x155); // 0555.
    try {
      final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(lockPath);
      expect(opened.fd, -1, reason: 'publish fails closed');
      expect(
        opened.detail,
        'the lock at $lockPath could not be published there (errno 13)',
      );
      expect(opened.chmodRemedy, isFalse, reason: 'no mode to chmod');
      expect(opened.ownEntry, isFalse, reason: 'no entry to own');
      expect(opened.publishFailed, isTrue, reason: 'publish remedy applies');
      expect(lockTemps(lockPath), isEmpty, reason: 'no temporary left');
    } finally {
      snapshot.chmodFile(dir.path, 0x1c0); // 0700.
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('refused link reports the publish, not a phantom entry', () {
    // The temporary is created, then the lock directory goes read-only before
    // the link: the refused `link()` must say the lock could not be
    // published, with the errno, rather than inventing an entry of unknown
    // ownership with an owner to remove it. Same-uid (see the file header).
    final dir = Directory('${tmp.path}/pubrolink')..createSync();
    final lockPath = '${dir.path}/publish.lock';
    final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(
      lockPath,
      onTempReady: (temp, _) {
        expect(
          FileSystemEntity.typeSync(lockPath, followLinks: false),
          FileSystemEntityType.notFound,
          reason: 'nothing at the lock path when the link runs',
        );
        snapshot.chmodFile(dir.path, 0x155); // 0555.
      },
    );
    try {
      expect(opened.fd, -1, reason: 'refused link fails closed');
      expect(
        opened.detail,
        'the lock at $lockPath could not be published there (errno 13)',
      );
      expect(opened.chmodRemedy, isFalse, reason: 'no mode to chmod');
      expect(opened.publishFailed, isTrue, reason: 'publish remedy applies');
    } finally {
      // The tool cannot unlink its temporary while the directory is
      // read-only: restore the mode first, then clear it.
      snapshot.chmodFile(dir.path, 0x1c0); // 0700.
      for (final String temp in lockTemps(lockPath)) {
        File(temp).deleteSync();
      }
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('leftover temporary neither blocks nor passes for the lock', () {
    // A killed publish leaves its temporary behind: the next run ignores it,
    // publishes under a new name, and never opens the leftover as the lock.
    final lockPath = '${tmp.path}/leftover.lock';
    final leftover = File('$lockPath.4242.81818.tmp')
      ..writeAsStringSync('stale temporary');
    final locks.JitLockOpen opened = locks.jitOpenLock(lockPath);
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'lock opens');
      expect(
        File(lockPath).readAsStringSync(),
        isEmpty,
        reason: 'fresh lock published beside the leftover',
      );
      expect(
        leftover.readAsStringSync(),
        'stale temporary',
        reason: 'leftover never taken for the lock',
      );
      expect(lockTemps(lockPath), [
        leftover.path,
      ], reason: 'only the planted leftover stays');
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('non-regular entries at the lock path fail closed without being followed', () {
    // A symlink, FIFO, directory or hard link at the lock path is never
    // followed and never created through: the action fails closed naming the
    // lock path, the entry's type and its owner, with the removal remedy (never
    // the `chmod 0666` remedy, which applies only when a regular lock's own
    // mode denies us). Same-uid variants (see the file header).
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'lockentry_train',
    );
    final victim = Directory('${tmp.path}/lockentry_victim')..createSync();
    File('${victim.path}/sentinel').writeAsStringSync('untouched');
    final String user = currentUserName();
    final String lockPath = snapshot.constantTrainLock;
    final cases = <String, ({void Function() plant, String kind})>{
      'symlink': (
        plant: () => Link(lockPath).createSync(victim.path),
        kind: 'symlink',
      ),
      'FIFO': (
        plant: () {
          final ProcessResult mkfifo = Process.runSync('mkfifo', [lockPath]);
          expect(mkfifo.exitCode, 0, reason: '${mkfifo.stderr}');
        },
        kind: 'FIFO',
      ),
      'directory': (
        plant: () => Directory(lockPath).createSync(),
        kind: 'directory',
      ),
      'hard link': (
        plant: () {
          final ProcessResult ln = Process.runSync('ln', [
            '${victim.path}/sentinel',
            lockPath,
          ]);
          expect(ln.exitCode, 0, reason: '${ln.stderr}');
        },
        // A planted hard link opens as a regular file: only its link count
        // refuses it, and the error still names it a regular file.
        kind: 'regular file',
      ),
    };
    for (final MapEntry<String, ({String kind, void Function() plant})> entry
        in cases.entries) {
      entry.value.plant();
      final outJit = '${tmp.path}/lockentry_${entry.key}_out/app.jit';
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        tool,
        '--dart=${Platform.resolvedExecutable}',
        '--snapshot=$outJit',
        '--copy=input.dill=$dill',
        '--',
        'input.dill',
      ], environment: constantTrainEnv());
      expect(res.exitCode, isNot(0), reason: '${entry.key} must fail');
      expect(File(outJit).existsSync(), isFalse);
      final err = res.stderr as String;
      expect(err, contains('cannot train in ${snapshot.constantTrainDir}'));
      expect(err, contains(lockPath));
      expect(err, contains(entry.value.kind));
      expect(err, contains('owned by uid'));
      expect(err, contains('($user)'));
      expect(err, contains('or root'));
      expect(err, isNot(contains('chmod 0666')));
      expect(err, contains('jit_snapshot_fallback=true'));
      // Cleared as found for the next case; the link's target stays untouched.
      expect(snapshot.removeStaleEntry(lockPath), isTrue);
    }
    expect(File('${victim.path}/sentinel').readAsStringSync(), 'untouched');
    expect(victim.listSync().map((e) => e.path.split('/').last).toList(), [
      'sentinel',
    ]);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('planted hard link names the extra links and their removal', () {
    // End to end through the staged tool: a hard link planted at the lock
    // path fails the action naming the entry's two hard links and their
    // removal, never "cannot be opened for writing" (which applies only when
    // the lock's own mode denies us). Same-uid (see the file header).
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'plantedlink_train',
    );
    final victim = File('${tmp.path}/plantedlink_victim')
      ..writeAsStringSync('private');
    final ProcessResult ln = Process.runSync('ln', [
      victim.path,
      snapshot.constantTrainLock,
    ]);
    expect(ln.exitCode, 0, reason: '${ln.stderr}');
    final outJit = '${tmp.path}/plantedlink_out/app.jit';
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$outJit',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ], environment: constantTrainEnv());
    expect(res.exitCode, isNot(0), reason: 'planted link must fail');
    expect(File(outJit).existsSync(), isFalse);
    final err = res.stderr as String;
    expect(err, contains('cannot train in ${snapshot.constantTrainDir}'));
    expect(err, contains(snapshot.constantTrainLock));
    expect(err, contains('regular file'));
    expect(err, contains('with 2 hard links'));
    expect(err, contains('extra hard links'));
    expect(
      err,
      contains('Have its owner (or root) remove the extra hard links'),
    );
    expect(err, isNot(contains('cannot be opened for writing')));
    expect(err, isNot(contains('chmod 0666')));
    expect(err, contains('jit_snapshot_fallback=true'));
    expect(snapshot.removeStaleEntry(snapshot.constantTrainLock), isTrue);
    expect(victim.readAsStringSync(), 'private', reason: 'victim untouched');
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('jitLstatSymbol binds the 64-bit variant on Intel macOS only', () {
    // On Intel macOS the plain `lstat` symbol reads the legacy 32-bit-inode
    // layout (wrong owner and type); the 64-bit one is `lstat$INODE64`.
    // Every other host reads the 64-bit layout through the plain symbol.
    expect(locks.jitLstatSymbol(isMacOS: true, isX64: true), 'lstat\$INODE64');
    expect(locks.jitLstatSymbol(isMacOS: true, isX64: false), 'lstat');
    expect(locks.jitLstatSymbol(isMacOS: false, isX64: true), 'lstat');
    expect(locks.jitLstatSymbol(isMacOS: false, isX64: false), 'lstat');
  });

  test('jitFstatSymbol binds the 64-bit variant on Intel macOS only', () {
    // On Intel macOS the plain `fstat` symbol reads the legacy 32-bit-inode
    // layout (wrong owner and type); the 64-bit one is `fstat$INODE64`.
    // Every other host reads the 64-bit layout through the plain symbol.
    expect(locks.jitFstatSymbol(isMacOS: true, isX64: true), 'fstat\$INODE64');
    expect(locks.jitFstatSymbol(isMacOS: true, isX64: false), 'fstat');
    expect(locks.jitFstatSymbol(isMacOS: false, isX64: true), 'fstat');
    expect(locks.jitFstatSymbol(isMacOS: false, isX64: false), 'fstat');
  });

  test('jitLinuxStatOffsets pins the 64-bit struct stat layout per ABI', () {
    // x86_64 lays the fields out as a u64 link count at 16, a u32 mode at 24
    // and a u32 uid at 28; aarch64 and 64-bit RISC-V follow the asm-generic
    // layout instead (a u32 mode at 16, a u32 link count at 20, a u32 uid at
    // 24). A 32-bit ABI has no pinned layout (i386 and 32-bit ARM differ, and
    // glibc's large-file redirection moves the fields): the fallback fails
    // closed instead of decoding guessed offsets.
    expect(locks.jitLinuxStatOffsets(abi: ffi.Abi.linuxX64), (
      nlink: 16,
      mode: 24,
      uid: 28,
    ), reason: 'x86_64 uses its own layout');
    for (final ffi.Abi abi in [ffi.Abi.linuxArm64, ffi.Abi.linuxRiscv64]) {
      expect(locks.jitLinuxStatOffsets(abi: abi), (
        nlink: 20,
        mode: 16,
        uid: 24,
      ), reason: '$abi uses the asm-generic layout');
    }
    for (final ffi.Abi abi in [
      ffi.Abi.linuxIA32,
      ffi.Abi.linuxArm,
      ffi.Abi.linuxRiscv32,
    ]) {
      expect(
        locks.jitLinuxStatOffsets(abi: abi),
        isNull,
        reason: '$abi fails the fallback closed',
      );
    }
  });

  test('jitLinuxStat64Calls pins the old-glibc calls per ABI', () {
    // Plain `fstat`/`lstat` are real symbols only since glibc 2.33 (older
    // glibc inlines them), so the fallback calls `__fxstat64`/`__lxstat64`
    // with `_STAT_VER`: 1 on x86_64, 0 on aarch64 and 64-bit RISC-V. A
    // 32-bit ABI has no pinned call (`stat64` is not `stat` there): the
    // fallback fails closed instead of decoding a guessed layout.
    expect(locks.jitLinuxStat64Calls(abi: ffi.Abi.linuxX64), (
      fstat: '__fxstat64',
      lstat: '__lxstat64',
      ver: 1,
    ), reason: 'x86_64 passes _STAT_VER_LINUX');
    for (final ffi.Abi abi in [ffi.Abi.linuxArm64, ffi.Abi.linuxRiscv64]) {
      expect(locks.jitLinuxStat64Calls(abi: abi), (
        fstat: '__fxstat64',
        lstat: '__lxstat64',
        ver: 0,
      ), reason: '$abi passes the generic _STAT_VER');
    }
    for (final ffi.Abi abi in [
      ffi.Abi.linuxIA32,
      ffi.Abi.linuxArm,
      ffi.Abi.linuxRiscv32,
    ]) {
      expect(
        locks.jitLinuxStat64Calls(abi: abi),
        isNull,
        reason: '$abi fails the fallback closed',
      );
    }
  });

  test('jitDecodeLinuxStat reads each ABI layout from raw bytes', () {
    // Synthetic `struct stat` bytes pin the decoder without the syscall. On
    // x86_64 the link count is a u64 whose high half is ignored (7 links with
    // garbage above); on aarch64 and 64-bit RISC-V the mode, link count and
    // uid sit at the asm-generic offsets. A 32-bit ABI decodes nothing.
    final x64 = List<int>.filled(64, 0);
    x64[16] = 7; // st_nlink low half.
    x64[20] = 0x34; // st_nlink high half: ignored.
    x64[21] = 0x12;
    x64[24] = 0xb6; // st_mode low byte of 0100666.
    x64[25] = 0x81; // st_mode high byte: 0100000 is a regular file.
    x64[28] = 0xe9; // st_uid low byte of 1001.
    x64[29] = 0x03;
    final locks.JitStat? x64stat = locks.jitDecodeLinuxStat(
      x64,
      abi: ffi.Abi.linuxX64,
    );
    expect(x64stat?.kind, 'regular file');
    expect(x64stat?.mode, 0x81b6);
    expect(x64stat?.uid, 1001);
    expect(x64stat?.nlink, 7);
    for (final ({ffi.Abi abi, int mode, int nlink, int uid}) entry in [
      (abi: ffi.Abi.linuxArm64, mode: 0x81b6, nlink: 5, uid: 1001),
      (abi: ffi.Abi.linuxRiscv64, mode: 0x81a4, nlink: 2, uid: 502),
    ]) {
      final bytes = List<int>.filled(64, 0);
      bytes[16] = entry.mode & 0xff; // st_mode.
      bytes[17] = (entry.mode >> 8) & 0xff;
      bytes[20] = entry.nlink; // st_nlink.
      bytes[24] = entry.uid & 0xff; // st_uid.
      bytes[25] = (entry.uid >> 8) & 0xff;
      final locks.JitStat? stat = locks.jitDecodeLinuxStat(
        bytes,
        abi: entry.abi,
      );
      expect(stat?.kind, 'regular file', reason: '${entry.abi} kind');
      expect(stat?.mode, entry.mode, reason: '${entry.abi} mode');
      expect(stat?.uid, entry.uid, reason: '${entry.abi} uid');
      expect(stat?.nlink, entry.nlink, reason: '${entry.abi} nlink');
    }
    expect(locks.jitDecodeLinuxStat(x64, abi: ffi.Abi.linuxIA32), isNull);
  });

  test('lock stat reads the statx device identity on Linux', () {
    // `jitStatEntry` must take the statx route, not the struct-stat fallback:
    // an independent in-test statx call decodes the same device major/minor
    // and inode the entry reports. With the 64-byte buffer the statx decode
    // threw out of range, the guard read it as "old libc", and the fallback's
    // device halves read instead.
    final file = File('${tmp.path}/statx_route')..writeAsStringSync('x');
    final locks.JitStat? info = locks.jitStatEntry(file.path);
    expect(info, isNotNull, reason: 'entry stats');
    expect(info!.kind, 'regular file');
    final lib = ffi.DynamicLibrary.process();
    final _TestMallocDart malloc = lib
        .lookupFunction<_TestMallocNative, _TestMallocDart>('malloc');
    final _TestFreeDart free = lib
        .lookupFunction<_TestFreeNative, _TestFreeDart>('free');
    final _TestStatxDart statx = lib
        .lookupFunction<_TestStatxNative, _TestStatxDart>('statx');
    final Uint8List pathBytes = utf8.encode(file.path);
    final ffi.Pointer<ffi.Uint8> pathPtr = malloc(pathBytes.length + 1);
    pathPtr.asTypedList(pathBytes.length + 1)
      ..setAll(0, pathBytes)
      ..[pathBytes.length] = 0;
    try {
      final ffi.Pointer<ffi.Uint8> buf = malloc(256);
      expect(buf == ffi.nullptr, isFalse, reason: 'statx buffer allocated');
      try {
        buf.asTypedList(256).fillRange(0, 256, 0);
        expect(
          statx(-100, pathPtr, 0x100, 0x7ff, buf),
          0,
          reason: 'in-test statx stats',
        );
        final view = ByteData.sublistView(buf.asTypedList(256));
        expect(
          info.id.devA,
          view.getUint32(136, Endian.little),
          reason: 'statx device major',
        );
        expect(
          info.id.devB,
          view.getUint32(140, Endian.little),
          reason: 'statx device minor',
        );
        expect(
          info.id.inoLo,
          view.getUint32(32, Endian.little),
          reason: 'statx inode low',
        );
        expect(
          info.id.inoHi,
          view.getUint32(36, Endian.little),
          reason: 'statx inode high',
        );
      } finally {
        free(buf);
      }
    } finally {
      free(pathPtr);
    }
  }, skip: Platform.isLinux ? false : 'statx(2) is Linux-only');

  test('jitOpenFlags pins O_* per OS and ABI', () {
    // Linux O_NOFOLLOW is architecture-specific: x86_64, IA-32 and RISC-V
    // number it 0400000 (asm-generic), while 32-bit ARM and arm64 number it
    // 0100000 (arm64 keeps the 32-bit numbering for compat; its 0400000 is
    // O_LARGEFILE, which would follow symlinks). 0x40000 would be O_NOATIME,
    // which the kernel refuses with EPERM on a file the caller does not own,
    // locking a second user out of the first user's lock again. O_RDWR,
    // O_CREAT, O_EXCL and O_NONBLOCK are the same on x86_64 and arm64.
    // O_CLOEXEC is 0x80000 on every Linux ABI: without it a spawned training
    // subprocess would inherit the lock descriptor.
    const noAtime = 0x40000;
    const cloexec = 0x80000;
    const creat = 0x40;
    const excl = 0x80;
    void checkNoFollow(ffi.Abi abi, int nofollow) {
      final locks.JitOpenFlags flags = locks.jitOpenFlags(
        isMacOS: false,
        abi: abi,
      );
      expect(
        flags.noCreate & nofollow,
        nofollow,
        reason: '$abi no-create carries O_NOFOLLOW',
      );
      expect(
        flags.create & nofollow,
        nofollow,
        reason: '$abi create carries O_NOFOLLOW',
      );
      expect(
        flags.noCreate & cloexec,
        cloexec,
        reason: '$abi no-create carries O_CLOEXEC',
      );
      expect(
        flags.create & cloexec,
        cloexec,
        reason: '$abi create carries O_CLOEXEC',
      );
      expect(
        flags.noCreate & (creat | noAtime),
        0,
        reason: '$abi no-create opens with neither O_CREAT nor O_NOATIME',
      );
      expect(flags.create & (creat | excl), creat | excl);
      final int read = locks.jitReadFlags(isMacOS: false, abi: abi);
      expect(
        read & nofollow,
        nofollow,
        reason: '$abi holder lookup carries O_NOFOLLOW',
      );
      expect(
        read & cloexec,
        cloexec,
        reason: '$abi holder lookup carries O_CLOEXEC',
      );
      expect(read & (creat | noAtime), 0);
    }

    for (final ffi.Abi abi in [
      ffi.Abi.linuxX64,
      ffi.Abi.linuxIA32,
      ffi.Abi.linuxRiscv32,
      ffi.Abi.linuxRiscv64,
    ]) {
      checkNoFollow(abi, 0x20000);
    }
    for (final ffi.Abi abi in [ffi.Abi.linuxArm, ffi.Abi.linuxArm64]) {
      checkNoFollow(abi, 0x8000);
    }
    // macOS values are unchanged and ABI-independent, with O_CLOEXEC set.
    for (final ffi.Abi abi in [ffi.Abi.macosX64, ffi.Abi.macosArm64]) {
      final locks.JitOpenFlags flags = locks.jitOpenFlags(
        isMacOS: true,
        abi: abi,
      );
      expect(flags.noCreate, 0x2 | 0x100 | 0x4 | 0x1000000);
      expect(flags.create, 0x2 | 0x100 | 0x4 | 0x200 | 0x800 | 0x1000000);
      expect(
        locks.jitReadFlags(isMacOS: true, abi: abi),
        0x0 | 0x100 | 0x4 | 0x1000000,
      );
    }
    // A Linux ABI with no pinned values fails closed instead of guessing.
    expect(
      () => locks.jitOpenFlags(isMacOS: false, abi: ffi.Abi.androidArm64),
      throwsUnsupportedError,
      reason: 'unpinned ABI stands in for an unknown Linux ABI',
    );
    expect(
      () => locks.jitReadFlags(isMacOS: false, abi: ffi.Abi.androidArm64),
      throwsUnsupportedError,
    );
  });

  test('jitCloexecFlag pins O_CLOEXEC per OS', () {
    // The lock and every temporary descriptor must not leak into a spawned
    // training subprocess: Linux numbers O_CLOEXEC 02000000 on every ABI,
    // macOS 0x1000000.
    expect(locks.jitCloexecFlag(isMacOS: false), 0x80000);
    expect(locks.jitCloexecFlag(isMacOS: true), 0x1000000);
  });

  test('jitFlockPidOffset pins the F_GETLK PID field per OS and ABI', () {
    // The holder-PID lookup reads the PID as a little-endian i32 at this
    // offset: 24 on the 64-bit Linux ABIs, where `l_start`/`l_len` are 64
    // bits wide, and 12 on the 32-bit ones, where they are 32 bits wide
    // (reading at 24 there would return padding as the PID). macOS reads it
    // at 16 on both architectures.
    for (final ffi.Abi abi in [
      ffi.Abi.linuxX64,
      ffi.Abi.linuxArm64,
      ffi.Abi.linuxRiscv64,
    ]) {
      expect(
        locks.jitFlockPidOffset(isMacOS: false, abi: abi),
        24,
        reason: '$abi reads the PID at 24',
      );
    }
    for (final ffi.Abi abi in [
      ffi.Abi.linuxIA32,
      ffi.Abi.linuxArm,
      ffi.Abi.linuxRiscv32,
    ]) {
      expect(
        locks.jitFlockPidOffset(isMacOS: false, abi: abi),
        12,
        reason: '$abi reads the PID at 12',
      );
    }
    for (final ffi.Abi abi in [ffi.Abi.macosX64, ffi.Abi.macosArm64]) {
      expect(
        locks.jitFlockPidOffset(isMacOS: true, abi: abi),
        16,
        reason: '$abi reads the PID at 16',
      );
    }
    expect(
      () => locks.jitFlockPidOffset(isMacOS: false, abi: ffi.Abi.androidArm64),
      throwsUnsupportedError,
      reason: 'unpinned ABI stands in for an unknown Linux ABI',
    );
  });

  test('lock open refuses a symlink at the open call itself', () {
    // The no-create open must carry O_NOFOLLOW: the link below points at a
    // real regular file, so any open that followed it would succeed, and no
    // path-based check precedes the open that could refuse it instead.
    // Same-uid (see the file header).
    final target = File('${tmp.path}/nofollow_target')
      ..writeAsStringSync('follow me');
    final link = '${tmp.path}/nofollow.lock';
    Link(link).createSync(target.path);
    final locks.JitLockOpen opened = locks.jitOpenLock(link);
    expect(opened.fd, -1, reason: 'symlink refused by the open call');
    expect(opened.detail, contains('symlink'));
    expect(opened.detail, contains(link));
    expect(opened.detail, contains('owned by uid'));
    expect(opened.chmodRemedy, isFalse);
    expect(
      target.readAsStringSync(),
      'follow me',
      reason: 'link target never touched',
    );
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('lock open refuses a hard link without touching the linked file', () {
    // A hard link planted at the lock path opens as a regular file we own, so
    // only the link count gives it away: adopting it would relax the linked-to
    // file's permissions through the descriptor onto a victim's private file
    // (on hosts with `protected_hardlinks` off). The open fails closed
    // instead, leaving the target's mode and bytes untouched. Same-uid (see
    // the file header).
    final victim = File('${tmp.path}/hardlink_victim')
      ..writeAsStringSync('private');
    snapshot.chmodFile(victim.path, 0x180); // 0600.
    final link = '${tmp.path}/hardlink.lock';
    final ProcessResult ln = Process.runSync('ln', [victim.path, link]);
    expect(ln.exitCode, 0, reason: '${ln.stderr}');
    final locks.JitLockOpen opened = locks.jitOpenLock(link);
    expect(opened.fd, -1, reason: 'hard link refused by link count');
    expect(opened.detail, contains('regular file'));
    expect(opened.detail, contains(link));
    expect(opened.detail, contains('owned by uid'));
    expect(opened.chmodRemedy, isFalse);
    expect(
      victim.statSync().mode & 0x1ff,
      0x180,
      reason: 'victim mode never relaxed',
    );
    expect(victim.readAsStringSync(), 'private');
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('lock with a publish-window sibling adopts', () {
    // A peer observing the legacy link publish between the link and the unlink
    // sees link count 2: with a sibling matching the temporary scheme statting
    // to the same entry the publish is still in flight, so the open adopts
    // instead of refusing. Same-uid (see the file header).
    final lockPath = '${tmp.path}/window.lock';
    File(lockPath).writeAsStringSync('publishing');
    final sibling = '$lockPath.$pid.81818.4242.7.tmp';
    final ProcessResult ln = Process.runSync('ln', [lockPath, sibling]);
    expect(ln.exitCode, 0, reason: '${ln.stderr}');
    final locks.JitLockOpen opened = locks.jitOpenLock(lockPath);
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'window adopts');
      expect(
        File(lockPath).readAsStringSync(),
        'publishing',
        reason: 'lock content kept',
      );
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('planted link without a window sibling names the extra links', () {
    // A hard link planted at the lock path has no sibling matching the
    // temporary scheme, so the open still refuses it — but the error must say
    // the entry has extra hard links and name their removal, not say the lock
    // cannot be opened for writing. Same-uid (see the file header).
    final victim = File('${tmp.path}/planted_victim')
      ..writeAsStringSync('private');
    final link = '${tmp.path}/planted.lock';
    final ProcessResult ln = Process.runSync('ln', [victim.path, link]);
    expect(ln.exitCode, 0, reason: '${ln.stderr}');
    final locks.JitLockOpen opened = locks.jitOpenLock(link);
    expect(opened.fd, -1, reason: 'planted link refused');
    expect(opened.detail, contains('regular file'));
    expect(opened.detail, contains(link));
    expect(opened.detail, contains('owned by uid'));
    expect(opened.detail, contains('with 2 hard links'));
    expect(opened.chmodRemedy, isFalse, reason: 'no mode to chmod');
    expect(victim.readAsStringSync(), 'private', reason: 'victim untouched');
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('jitFdMatchesPath trusts only a descriptor naming the lock path', () {
    // A held lock may have been deleted or replaced while it was taken (a /tmp
    // cleaner): a descriptor that no longer names the entry at the path
    // serializes nothing, so the caller reopens instead of trusting it. The
    // replacement arrives by rename, so both inodes live at once and the ids
    // cannot alias. Same-uid (see the file header).
    final lockPath = '${tmp.path}/match.lock';
    final locks.JitLockOpen opened = locks.jitCreateAndPublishLock(lockPath);
    try {
      expect(opened.fd, greaterThanOrEqualTo(0), reason: 'lock opens');
      expect(
        locks.jitFdMatchesPath(opened.fd, lockPath),
        isTrue,
        reason: 'held lock names its path',
      );
      File(lockPath).deleteSync();
      expect(
        locks.jitFdMatchesPath(opened.fd, lockPath),
        isFalse,
        reason: 'deleted lock no longer matches',
      );
      final replacement = File('${tmp.path}/match_replacement')
        ..writeAsStringSync('replacement');
      replacement.renameSync(lockPath);
      expect(
        locks.jitFdMatchesPath(opened.fd, lockPath),
        isFalse,
        reason: 'replaced lock no longer matches',
      );
    } finally {
      locks.jitUnlockAndClose(opened.fd);
    }
    expect(locks.jitFdMatchesPath(-1, lockPath), isFalse);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('held lock that stops matching its path fails closed', () {
    // Forcing the held-lock re-check to fail pins the wiring: every opened
    // lock is dropped and reopened, and giving up fails the action instead of
    // training in a directory another training owns (the tool exits on
    // failure, so it runs in a subprocess).
    final String tool = stagePatchedTool(
      'if (jitFdMatchesPath(fd, constantTrainLock)) return fd;',
      'if (false) return fd;',
    );
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'rematch_train',
    );
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final outJit = '${tmp.path}/rematch_out/app.jit';
    final ProcessResult denied = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit),
      environment: constantTrainEnv(),
    );
    expect(denied.exitCode, isNot(0), reason: 'unmatched lock must fail');
    expect(File(outJit).existsSync(), isFalse);
    final err = denied.stderr as String;
    expect(err, contains('cannot train in ${snapshot.constantTrainDir}'));
    expect(err, contains(snapshot.constantTrainLock));
    final allowedOut = '${tmp.path}/rematch_allowed/app.jit';
    final ProcessResult allowed = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(allowedOut, fallback: true),
      environment: constantTrainEnv(),
    );
    expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
    expect(File(allowedOut).existsSync(), isTrue);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('constant-dir training that throws falls back where allowed', () {
    // A missing `--dart` makes the constant-dir training itself throw (rather
    // than returning an exit code) when the training VM is staged: with the
    // fallback allowed the tool warns and retries in the private scratch
    // (which throws too, naming the scratch), without it the constant-dir
    // cause fails closed with no warning. Either way the constant directory
    // is still deleted. The tool exits on failure, so it runs in a
    // subprocess.
    final String tool = stageTool();
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'throw_train',
    );
    final missingDart = '${tmp.path}/no-such-dart';
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=$missingDart',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final outJit = '${tmp.path}/throw_out/app.jit';
    final ProcessResult denied = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit),
      environment: constantTrainEnv(),
    );
    expect(denied.exitCode, isNot(0), reason: 'throwing training must fail');
    expect(File(outJit).existsSync(), isFalse);
    final deniedErr = denied.stderr as String;
    expect(
      deniedErr,
      contains('training in ${snapshot.constantTrainDir} failed'),
    );
    expect(deniedErr, isNot(contains('may not be reproducible')));
    final allowedOut = '${tmp.path}/throw_allowed/app.jit';
    final ProcessResult allowed = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(allowedOut, fallback: true),
      environment: constantTrainEnv(),
    );
    expect(allowed.exitCode, isNot(0), reason: 'scratch training throws too');
    expect(File(allowedOut).existsSync(), isFalse);
    final allowedErr = allowed.stderr as String;
    expect(allowedErr, contains('may not be reproducible'));
    expect(allowedErr, contains('rules_dart_snapshot.'));
    expect(
      FileSystemEntity.typeSync(snapshot.constantTrainDir, followLinks: false),
      FileSystemEntityType.notFound,
      reason: 'constant directory still deleted',
    );
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('racy claim at the constant training path fails closed', () {
    // Another local user creating the training directory in the
    // delete-to-create window must not hand us a directory they own: the
    // atomic mkdir claim sees EEXIST, and the action fails instead of
    // training in a directory they own, where a swapped binary would run as
    // us. Simulated in a staged copy of the tool whose mkdir plants the
    // directory just before the real mkdir runs (the tool exits on failure,
    // so it runs in a subprocess: an in-process exit would kill this test
    // runner).
    final String tool = stagePatchedTool(
      'int Function(String path, int mode) mkdirExclusive = _libcMkdir;',
      'int Function(String path, int mode) mkdirExclusive = (path, mode) {\n'
          '  final planted = Directory(path)..createSync();\n'
          '  File("\${planted.path}/sentinel").writeAsStringSync("theirs");\n'
          '  return _libcMkdir(path, mode);\n'
          '};',
    );
    final String dill = compileDill(
      'void main(List<String> args) {\n  print(10000);\n}\n',
      'race_train',
    );
    final trainDir = '${tmp.path}/race_jit';
    final Map<String, String> trainEnv = {
      'RULES_DART_JIT_TRAIN_DIR': trainDir,
      'RULES_DART_JIT_TRAIN_LOCK': snapshot.constantTrainLock,
    };
    List<String> toolArgs(String snapshotOut, {bool fallback = false}) => [
      tool,
      '--dart=${Platform.resolvedExecutable}',
      '--snapshot=$snapshotOut',
      if (fallback) '--fallback-allowed',
      '--copy=input.dill=$dill',
      '--',
      'input.dill',
    ];
    final outJit = '${tmp.path}/race_claim/app.jit';
    final ProcessResult denied = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(outJit),
      environment: trainEnv,
    );
    expect(denied.exitCode, isNot(0), reason: 'raced claim must fail');
    expect(File(outJit).existsSync(), isFalse);
    final err = denied.stderr as String;
    expect(err, contains('cannot train in $trainDir'));
    expect(err, contains('cannot be claimed'));
    expect(
      Directory(trainDir)
          .listSync()
          .map((e) => e.path.split('/').last)
          .toList(),
      ['sentinel'],
      reason: 'VM copy never staged into the raced directory',
    );
    expect(
      File('$trainDir/sentinel').readAsStringSync(),
      'theirs',
      reason: 'raced directory untouched',
    );

    final allowedOut = '${tmp.path}/race_allowed/app.jit';
    final ProcessResult allowed = Process.runSync(
      Platform.resolvedExecutable,
      toolArgs(allowedOut, fallback: true),
      environment: trainEnv,
    );
    expect(allowed.exitCode, 0, reason: '${allowed.stderr}');
    expect(File(allowedOut).existsSync(), isTrue);
  }, skip: Platform.isWindows ? posixOnlyReason : false);

  test('buildChildEnvironment on Windows preserves SystemRoot and valid names while isolating home and cache directories', () {
    const privateHome = r'C:\b\tmp\private_home';
    final Map<String, String> env = snapshot.buildChildEnvironment(
      homeDir: privateHome,
      parentEnv: const {
        'SYSTEMROOT': r'D:\Windows',
        'ComSpec': r'D:\Windows\System32\cmd.exe',
        'PATHEXT': '.COM;.EXE;.BAT;.CMD',
        'Path': r'D:\Windows\System32;C:\HostTools\bin',
        'USERPROFILE': r'C:\Users\host',
        'LOCALAPPDATA': r'C:\Users\host\AppData\Local',
        'APPDATA': r'C:\Users\host\AppData\Roaming',
        'HOME': r'C:\Users\host',
        'PUB_CACHE': r'C:\Users\host\Pub\Cache',
        'TEMP': r'C:\Users\host\Temp',
        'TMP': r'C:\Users\host\Temp',
        'HOST_SECRET': 'leaked',
        '': 'empty-key',
        '=C:': r'C:\Users\host',
        'BAD=NAME': 'value',
      },
      overrides: const {
        'DART_TEST_CONFIG': 'none/DartTest.yaml',
        '': 'ignored',
        'INVALID=KEY': 'ignored',
      },
      isWindows: true,
    );

    expect(env['SystemRoot'], r'D:\Windows');
    expect(env['WINDIR'], r'D:\Windows');
    expect(env['SystemDrive'], 'D:');
    expect(env['COMSPEC'], r'D:\Windows\System32\cmd.exe');
    expect(env['PATHEXT'], '.COM;.EXE;.BAT;.CMD');
    expect(env['USERPROFILE'], privateHome);
    expect(env['LOCALAPPDATA'], privateHome);
    expect(env['APPDATA'], privateHome);
    expect(env['HOME'], privateHome);
    expect(env['PUB_CACHE'], privateHome);
    expect(env['TEMP'], privateHome);
    expect(env['TMP'], privateHome);
    expect(env['TMPDIR'], privateHome);
    expect(env['DART_TEST_CONFIG'], 'none/DartTest.yaml');
    expect(env.containsKey('HOST_SECRET'), isFalse);

    for (final String key in env.keys) {
      expect(key, isNotEmpty);
      expect(key.contains('='), isFalse, reason: 'invalid key $key');
      expect(key.contains('\x00'), isFalse, reason: 'null byte in key $key');
    }

    final Map<String, String> fallbackEnv = snapshot.buildChildEnvironment(
      homeDir: privateHome,
      parentEnv: const {},
      isWindows: true,
      includeParent: false,
    );
    expect(fallbackEnv['SystemRoot'], r'C:\Windows');
    expect(fallbackEnv['USERPROFILE'], privateHome);
    expect(fallbackEnv['LOCALAPPDATA'], privateHome);
    expect(fallbackEnv['APPDATA'], privateHome);
    expect(fallbackEnv['HOME'], privateHome);
    expect(fallbackEnv['PUB_CACHE'], privateHome);
    expect(fallbackEnv['TEMP'], privateHome);
    expect(fallbackEnv['TMP'], privateHome);
    for (final String key in fallbackEnv.keys) {
      expect(key, isNotEmpty);
      expect(key.contains('='), isFalse, reason: 'invalid key $key');
    }
  });

  test(
    '--gen-kernel refuses a file: import in any spelling without compiling',
    () {
      final ws = Directory('${tmp.path}/file_ws')..createSync(recursive: true);
      final main = File('${ws.path}/main.dart')
        ..writeAsStringSync(
          "import 'file:///proc/self/cwd/pkg/lib/secret.dart';\n"
          'void main() => print(secretValue);\n',
        );
      final conditional = File('${ws.path}/cond.dart')
        ..writeAsStringSync(
          "import 'dart:async' if (dart.library.io) 'FILE:///secret.dart';\n"
          'Future<void> f() async {}\n',
        );
      // The shared check classifies exactly what the planner classifies.
      expect(
        guard.findDisallowedDirectives({
          main.path: main.readAsStringSync(),
          conditional.path: conditional.readAsStringSync(),
        }, tool: 'app_jit_snapshot'),
        [
          "app_jit_snapshot: ${conditional.path} import 'FILE:///secret.dart' "
              'is not a declared input.',
          "app_jit_snapshot: ${main.path} import "
              "'file:///proc/self/cwd/pkg/lib/secret.dart' is not a declared input.",
        ],
      );
      // End to end: the wrapper fails before running gen_kernel (which is never
      // reached, so no SDK snapshot is needed).
      final String toolPath = stageTool();
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        '--input-source=${main.path}',
        '--input-source=${conditional.path}',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains(
          "import 'file:///proc/self/cwd/pkg/lib/secret.dart' "
          'is not a declared input',
        ),
      );
      expect(
        res.stderr as String,
        contains("import 'FILE:///secret.dart' is not a declared input"),
      );
    },
  );

  test(
    '--gen-kernel refuses a vm:ffi:native-assets import without a manifest',
    () {
      final ws = Directory('${tmp.path}/vm_ws')..createSync(recursive: true);
      final main = File('${ws.path}/main.dart')
        ..writeAsStringSync(
          "import 'vm:ffi:native-assets';\n"
          'void main() => print("unreachable");\n',
        );
      // The classifier refuses the asset-library URI as an other-scheme
      // import: user sources can never name it, manifest or not.
      expect(
        guard.findDisallowedDirectives({
          main.path: main.readAsStringSync(),
        }, tool: 'app_jit_snapshot'),
        [
          "app_jit_snapshot: ${main.path} import 'vm:ffi:native-assets' "
              'is not a declared input.',
        ],
      );
      // End to end: the wrapper fails before running gen_kernel (which is
      // never reached, so no SDK snapshot is needed).
      final String toolPath = stageTool();
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        '--input-source=${main.path}',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains("import 'vm:ffi:native-assets' is not a declared input"),
      );
    },
  );

  test('--gen-kernel refuses a climbing relative import without compiling', () {
    final ws = Directory('${tmp.path}/rel_ws')..createSync(recursive: true);
    final main = File('${ws.path}/main.dart')
      ..writeAsStringSync(
        "import '../secret.dart';\n"
        'void main() => print(secretValue);\n',
      );
    final sibling = File('${ws.path}/sibling.dart')
      ..writeAsStringSync(
        "import 'main.dart';\n"
        'void helper() {}\n',
      );
    // End to end: the wrapper fails before running gen_kernel (which is never
    // reached, so no SDK snapshot is needed).
    final String toolPath = args.isNotEmpty
        ? Runfiles.create().rlocation(args[0])
        : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      '--input-source=${main.path}',
      '--input-source=${sibling.path}',
    ]);
    expect(res.exitCode, isNonZero);
    expect(
      res.stderr as String,
      contains("import '../secret.dart' is not a declared input"),
    );
    // Exactly one diagnostic: the sibling's import stays inside the declared
    // inputs, so the guard refuses nothing for it.
    expect(
      'is not a declared input'.allMatches(res.stderr as String),
      hasLength(1),
    );
  });

  test('--gen-kernel refuses sources it cannot scan without compiling', () {
    // Each source hides an escaping directive past a syntax error, so the
    // scanner gives up: the wrapper refuses the file instead of calling it
    // clean, before gen_kernel (which is never reached, so no SDK snapshot
    // is needed) runs.
    final ws = Directory('${tmp.path}/scan_ws')..createSync(recursive: true);
    final sources = [
      "import 'dart:core' if (dart.library.io) ;\n"
          "import '../../host/secret.dart';\n",
      "library a.;\nimport 'file:///etc/hosts';\n",
      "import 'a.dart;\nimport 'file:///etc/hosts';\n",
      "export lib.dart;\nimport '../../host/secret.dart';\n",
      "part foo;\nimport 'file:///etc/hosts';\n",
    ];
    final paths = <String>[];
    for (var i = 0; i < sources.length; i++) {
      final file = File('${ws.path}/bad$i.dart')..writeAsStringSync(sources[i]);
      paths.add(file.path);
    }
    final String toolPath = stageTool();
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      for (final path in paths) '--input-source=$path',
    ]);
    expect(res.exitCode, isNonZero);
    for (final path in paths) {
      expect(res.stderr as String, contains(path));
    }
    expect(res.stderr as String, contains('could not be checked'));
    expect(res.stderr as String, contains('syntax error'));
  });

  test(
    '--gen-kernel does not refuse functions named with directive keywords',
    () {
      // Each source declares a function named with a directive keyword after a
      // valid directive: the prologue scan ends there, so the input check stays
      // silent and the wrapper runs past it (it then fails for the missing
      // output option, which proves the check passed).
      final ws = Directory('${tmp.path}/kw_ws')..createSync(recursive: true);
      File('${ws.path}/a.dart').writeAsStringSync('const a = 1;\n');
      final paths = <String>[];
      for (final keyword in ['library', 'import', 'export', 'part']) {
        final file = File('${ws.path}/$keyword.dart')
          ..writeAsStringSync("import 'a.dart';\n$keyword() => 1;\n");
        paths.add(file.path);
      }
      final String toolPath = stageTool();
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        for (final path in paths) '--input-source=$path',
        '--input-source=${ws.path}/a.dart',
      ]);
      expect(res.stderr as String, isNot(contains('could not be checked')));
      expect(res.stderr as String, contains('-o/--output is required'));
    },
  );

  test('--gen-kernel refuses a triple-quoted import without compiling', () {
    // The front end drops a whitespace-only first line of a multi-line
    // string, so it reads `/secret/s.dart` where the pre-guard sees a
    // relative declared path. The wrapper refuses every spelling before
    // running gen_kernel (which is never reached, so no SDK snapshot is
    // needed), and refuses a relative target with no staged file too.
    final ws = Directory('${tmp.path}/tq_ws')..createSync(recursive: true);
    File('${ws.path}/ok.dart').writeAsStringSync('const ok = 1;\n');
    final main = File('${ws.path}/main.dart')
      ..writeAsStringSync(
        "import '''   \n/secret/s.dart''';\n"
        'void main() => print(hostSecret);\n',
      );
    File('${ws.path}/raw.dart').writeAsStringSync(
      "import r'''\t\n/secret/s.dart''';\n"
      'const raw = 1;\n',
    );
    File('${ws.path}/dq.dart').writeAsStringSync(
      'import """   \n/secret/s.dart""";\n'
      'const dq = 1;\n',
    );
    File('${ws.path}/exp.dart')
        .writeAsStringSync("export '''   \n/secret/s.dart''';\n");
    File('${ws.path}/missing.dart').writeAsStringSync(
      "import 'nosuch.dart';\n"
      'const missing = 1;\n',
    );
    final String toolPath = args.isNotEmpty
        ? Runfiles.create().rlocation(args[0])
        : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      '--input-source=${main.path}',
      '--input-source=${ws.path}/raw.dart',
      '--input-source=${ws.path}/dq.dart',
      '--input-source=${ws.path}/exp.dart',
      '--input-source=${ws.path}/missing.dart',
      '--input-source=${ws.path}/ok.dart',
    ]);
    expect(res.exitCode, isNonZero);
    expect(
      res.stderr as String,
      contains("import '   \n/secret/s.dart' is not a declared input"),
    );
    expect(
      res.stderr as String,
      contains("import '\t\n/secret/s.dart' is not a declared input"),
    );
    expect(
      res.stderr as String,
      contains("export '   \n/secret/s.dart' is not a declared input"),
    );
    expect(
      res.stderr as String,
      contains("import 'nosuch.dart' is not a declared input"),
    );
  });

  test(
    '--gen-kernel refuses an absolute empty path segment without compiling',
    () {
      final ws = Directory('${tmp.path}/empty_ws')..createSync(recursive: true);
      final main = File('${ws.path}/main.dart')
        ..writeAsStringSync(
          "import 'package:pkg//helper.dart';\n"
          'void main() => print(helperValue);\n',
        );
      // End to end: the wrapper fails before running gen_kernel (which is never
      // reached, so no SDK snapshot is needed): an empty segment directly after
      // the package name makes the front end read a host file.
      final String toolPath = args.isNotEmpty
          ? Runfiles.create().rlocation(args[0])
          : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        '--input-source=${main.path}',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains("import 'package:pkg//helper.dart' is not a declared input"),
      );
    },
  );

  test(
    '--gen-kernel refuses dot segments that collapse to an empty segment',
    () {
      final ws = Directory('${tmp.path}/dot_empty_ws')
        ..createSync(recursive: true);
      final main = File('${ws.path}/main.dart')
        ..writeAsStringSync(
          "import 'package:pkg/.//helper.dart';\n"
          'void main() => print(helperValue);\n',
        );
      final String toolPath = args.isNotEmpty
          ? Runfiles.create().rlocation(args[0])
          : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        '--input-source=${main.path}',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains("import 'package:pkg/.//helper.dart' is not a declared input"),
      );
    },
  );

  test('--gen-kernel refuses a dot segment before the package name', () {
    final ws = Directory('${tmp.path}/dot_name_ws')
      ..createSync(recursive: true);
    final main = File('${ws.path}/main.dart')
      ..writeAsStringSync(
        "import 'package:./pkg//helper.dart';\n"
        'void main() => print(helperValue);\n',
      );
    final String toolPath = args.isNotEmpty
        ? Runfiles.create().rlocation(args[0])
        : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      '--input-source=${main.path}',
    ]);
    expect(res.exitCode, isNonZero);
    expect(
      res.stderr as String,
      contains("import 'package:./pkg//helper.dart' is not a declared input"),
    );
  });

  test('--gen-kernel passes the guard for a relative doubled slash', () {
    final ws = Directory('${tmp.path}/empty_rel_ws')
      ..createSync(recursive: true);
    final main = File('${ws.path}/main.dart')
      ..writeAsStringSync(
        "import 'sibling//helper.dart';\n"
        'void main() => print(helperValue);\n',
      );
    File('${ws.path}/sibling/helper.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('const helperValue = 1;\n');
    final String toolPath = args.isNotEmpty
        ? Runfiles.create().rlocation(args[0])
        : File.fromUri(Platform.script.resolve('app_jit_snapshot.dart')).path;
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      '--input-source=${main.path}',
      '--input-source=${ws.path}/sibling/helper.dart',
    ]);
    expect(res.stderr as String, isNot(contains('is not a declared input')));
  });

  test('--gen-kernel with comma define and pristine snapshot fails loudly', () {
    final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
    final exeSuffix = Platform.isWindows ? '.exe' : '';
    final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
    final genKernel =
        '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot';
    final platformDill = '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';

    final pkgConfig = File('${tmp.path}/loud_package_config.json')
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    final mainDart = File('${tmp.path}/loud_main.dart')
      ..writeAsStringSync(
        'void main() {\n'
        "  print(const String.fromEnvironment('COMMA_VAL', defaultValue: 'UNSET'));\n"
        '}\n',
      );
    final outDill = File('${tmp.path}/loud_out.dill');

    // The wrapper fails before running gen_kernel (which is never reached),
    // so the pristine snapshot is enough to prove the fail-closed check.
    final String toolPath = stageTool();
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      dartaotruntime,
      genKernel,
      '--platform',
      platformDill,
      '--packages',
      pkgConfig.path,
      '-DCOMMA_VAL=a,b',
      '-o',
      outDill.path,
      mainDart.path,
    ]);
    expect(res.exitCode, 1);
    expect('${res.stdout}\n${res.stderr}', contains('comma'));
    expect(outDill.existsSync(), isFalse);
  });

  /// Runs `--gen-kernel` with TMPDIR set to a directory only this run owns
  /// (the planted cache files live there, never in the host's shared temp,
  /// which concurrent test processes also write to), checks the tool left the
  /// plants untouched, and returns the cache-looking entries left in that
  /// directory besides the plants. [whileRunning] fires just before the tool
  /// starts, with the run's private temp directory.
  Set<String> genKernelLeftovers({
    void Function(Directory runTmp)? whileRunning,
  }) {
    final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
    final exe = Platform.isWindows ? '.exe' : '';
    final String genKernel = patchSnapshot(
      '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot',
      'gen_kernel',
    );
    final runTmp = Directory('${tmp.path}/gen_kernel_tmp')..createSync();
    final plants = <String, String>{
      'kernel_worker_nocomma.snapshot': 'planted',
      'kernel_worker_nocomma.snapshot.version': 'planted',
      'gen_kernel_nocomma.snapshot': 'planted',
      'gen_kernel_nocomma.snapshot.version': 'planted',
    };
    for (final MapEntry<String, String> entry in plants.entries) {
      File('${runTmp.path}/${entry.key}').writeAsStringSync(entry.value);
    }
    final vmBin = File('${runTmp.path}/rules_dart_vm-planted/bin_dart$exe')
      ..createSync(recursive: true)
      ..writeAsStringSync('planted');
    final pkgConfig = File('${tmp.path}/plant_package_config.json')
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    final mainDart = File('${tmp.path}/plant_main.dart')
      ..writeAsStringSync(
        'void main() {\n'
        "  print(const String.fromEnvironment('COMMA_VAL', defaultValue: 'UNSET'));\n"
        '}\n',
      );
    final outDill = File('${tmp.path}/plant_out.dill');
    whileRunning?.call(runTmp);
    final ProcessResult res = Process.runSync(
      Platform.resolvedExecutable,
      [
        stageTool(),
        '--gen-kernel',
        '${sdkDir.path}/bin/dartaotruntime$exe',
        '--comma-patched-snapshot',
        '--input-source=${mainDart.path}',
        genKernel,
        '--platform',
        '${sdkDir.path}/lib/_internal/vm_platform_strong.dill',
        '--packages',
        pkgConfig.path,
        '-DCOMMA_VAL=a,b',
        '-o',
        outDill.path,
        mainDart.path,
      ],
      environment: {
        'TMPDIR': runTmp.path,
        'TMP': runTmp.path,
        'TEMP': runTmp.path,
      },
    );
    expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
    expect(outDill.existsSync(), isTrue);
    for (final MapEntry<String, String> entry in plants.entries) {
      expect(
        File('${runTmp.path}/${entry.key}').readAsStringSync(),
        entry.value,
      );
    }
    expect(vmBin.readAsStringSync(), 'planted');
    return {
      for (final FileSystemEntity e in runTmp.listSync())
        if (e.path.split(Platform.pathSeparator).last case final String base
            when (base.contains('nocomma.snapshot') ||
                    base.startsWith('rules_dart_vm-')) &&
                !plants.containsKey(base) &&
                base != 'rules_dart_vm-planted')
          base,
    };
  }

  test('--gen-kernel ignores planted shared-temp files', () {
    expect(genKernelLeftovers(), isEmpty);
  });

  test('--gen-kernel check ignores entries other processes add to the host '
      'shared temp', () {
    final unrelated = Directory(
      '${Directory.systemTemp.path}/rules_dart_vm-unrelated.${tmp.path.hashCode}',
    );
    try {
      expect(
        genKernelLeftovers(whileRunning: (_) => unrelated.createSync()),
        isEmpty,
      );
    } finally {
      if (unrelated.existsSync()) unrelated.deleteSync(recursive: true);
    }
  });

  test('--gen-kernel leftover check reports an entry left in its temp', () {
    final Set<String> leftovers = genKernelLeftovers(
      whileRunning: (runTmp) =>
          File('${runTmp.path}/gen_kernel_nocomma.snapshot.leak')
              .writeAsStringSync('x'),
    );
    expect(leftovers, {'gen_kernel_nocomma.snapshot.leak'});
  });

  test('--aot leaves scratch TMPDIR empty', () {
    final Directory sdkDir = File(Platform.resolvedExecutable).parent.parent;
    final exeSuffix = Platform.isWindows ? '.exe' : '';
    final dartBin = '${sdkDir.path}/bin/dart$exeSuffix';
    final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
    final genKernel =
        '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot';
    final productPlatform =
        '${sdkDir.path}/lib/_internal/vm_platform_product.dill';
    final strongPlatform =
        '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';
    final platformDill = File(productPlatform).existsSync()
        ? productPlatform
        : strongPlatform;

    final pkgConfig = File('${tmp.path}/aot_package_config.json')
      ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
    final mainDart = File('${tmp.path}/aot_main.dart')
      ..writeAsStringSync('void main() {}\n');
    final inDill = File('${tmp.path}/aot_main.dill');
    final ProcessResult gkRes = Process.runSync(dartaotruntime, [
      genKernel,
      '--platform=$platformDill',
      '--packages=${pkgConfig.path}',
      '--aot',
      '--tfa',
      '--no-embed-sources',
      '-o',
      inDill.path,
      mainDart.path,
    ]);
    expect(gkRes.exitCode, 0, reason: '${gkRes.stdout}\n${gkRes.stderr}');

    final scratch = Directory('${tmp.path}/aot-scratch')..createSync();
    final home = Directory('${tmp.path}/aot-home')..createSync();
    final outExe = File('${tmp.path}/aot-scratch-out/tool$exeSuffix');
    final String toolPath = stageTool();
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--aot',
      '--dart=$dartBin',
      '--mode=exe',
      '-o',
      outExe.path,
      inDill.path,
    ], environment: scratchEnv(scratch.path, home.path));
    expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
    expect(outExe.existsSync(), isTrue);
    expect(
      outExe.parent.listSync().map((e) => e.uri.pathSegments.last).toList(),
      ['tool$exeSuffix'],
    );
    expect(scratch.listSync(recursive: true).toList(), isEmpty);
  });

  test('--gen-kernel refuses a schemeless authority without compiling', () {
    final ws = Directory('${tmp.path}/auth_ws')..createSync(recursive: true);
    final main = File('${ws.path}/main.dart')
      ..writeAsStringSync(
        "import '//host/evil.dart';\n"
        'void main() => print(secretValue);\n',
      );
    // Four source backslashes: the scanner unescapes `\\` pairs, so the
    // extracted URI leads with `\\`, which fails as the `//` authority.
    const bs = '\\';
    final authSource = '${bs * 4}host${bs * 2}evil.dart';
    final authExtracted = '${bs * 2}host${bs}evil.dart';
    final conditional = File('${ws.path}/cond.dart')
      ..writeAsStringSync(
        "import 'dart:async' if (dart.library.io) '$authSource';\n"
        'Future<void> f() async {}\n',
      );
    // End to end: the wrapper fails before running gen_kernel (which is never
    // reached, so no SDK snapshot is needed).
    final String toolPath = stageTool();
    final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--gen-kernel',
      'never-reached-runtime',
      '--input-source=${main.path}',
      '--input-source=${conditional.path}',
    ]);
    expect(res.exitCode, isNonZero);
    expect(
      res.stderr as String,
      contains("import '//host/evil.dart' is not a declared input"),
    );
    expect(
      res.stderr as String,
      contains("import '$authExtracted' is not a declared input"),
    );
    expect(
      'is not a declared input'.allMatches(res.stderr as String),
      hasLength(2),
    );
  });

  test(
    '--gen-kernel scans files with malformed UTF-8 instead of skipping them',
    () {
      final ws = Directory('${tmp.path}/malformed_ws')
        ..createSync(recursive: true);
      File('${ws.path}/b.dart').writeAsStringSync('class B {}\n');
      // An invalid byte mid-file: gen_kernel still accepts the file, so the
      // guard scans what it can (with U+FFFD) instead of skipping it.
      File('${ws.path}/main.dart').writeAsBytesSync([
        ...utf8.encode("import 'b.dart';\n// "),
        0xff,
        ...utf8.encode("\nimport '../../evil.dart';\nvoid main() {}\n"),
      ]);
      // End to end: the wrapper fails before running gen_kernel (which is
      // never reached, so no SDK snapshot is needed).
      final String toolPath = stageTool();
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        'never-reached-runtime',
        '--input-source=${ws.path}/main.dart',
        '--input-source=${ws.path}/b.dart',
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr as String,
        contains("import '../../evil.dart' is not a declared input"),
      );
      // Exactly one diagnostic: the declared sibling import is clean, and the
      // malformed file itself was scanned, not skipped.
      expect(
        'is not a declared input'.allMatches(res.stderr as String),
        hasLength(1),
      );
    },
  );

  group('verifyGenKernelReads', () {
    const prefix = 'org-dartlang-root:///';

    List<String> verify(
      String name,
      Uint8List bytes, {
      Set<String> declaredKeys = const {'app/main.dart'},
      List<String> fsRoots = const ['.'],
      Map<String, String> packageKeyPrefixes = const {},
      bool hasNativeAssetsManifest = false,
    }) {
      final out = File('${tmp.path}/$name')..writeAsBytesSync(bytes);
      return snapshot.verifyGenKernelReads(
        outputPath: out.path,
        declaredKeys: declaredKeys,
        multiRootPrefix: prefix,
        fsRoots: fsRoots,
        packageKeyPrefixes: packageKeyPrefixes,
        hasNativeAssetsManifest: hasNativeAssetsManifest,
      );
    }

    test('a clean kernel verifies', () {
      expect(
        verify(
          'clean.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: [(0, '${prefix}app/main.dart')],
          ),
        ),
        isEmpty,
      );
    });

    test('an undeclared file read fails closed and names the file', () {
      final List<String> errors = verify(
        'dirty.dill',
        verifyDill(
          sources: [
            ('${prefix}app/main.dart', '${prefix}app/main.dart'),
            ('file:///host/evil.dart', 'file:///host/evil.dart'),
          ],
          libraries: [(0, '${prefix}app/main.dart')],
        ),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('reads file:///host/evil.dart'));
    });

    test('an undefined import spelling fails closed', () {
      final List<String> errors = verify(
        'evil_import.dill',
        verifyDill(
          sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
          libraries: [(0, 'package:pkg//evil.dart')],
        ),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('references package:pkg//evil.dart'));
    });

    test('a smuggled canonical root fails closed', () {
      final List<String> errors = verify(
        'evil_root.dill',
        verifyDill(
          sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
          libraries: [(0, '${prefix}app/main.dart')],
          extraRoots: ['file:///host/evil.dart'],
        ),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('references file:///host/evil.dart'));
    });

    test('an unreadable library table fails closed', () {
      final Uint8List clean = verifyDill(
        sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
        libraries: [(0, '${prefix}app/main.dart')],
      );
      // One library node: the trailing index holds 13 fields (nine fixed
      // offsets, two library offsets, the node count, the end marker), so the
      // first library offset sits 16 bytes before the end. Clobbering it
      // leaves the source table and the name tables readable while the library
      // table no longer parses.
      final patched = Uint8List.fromList(clean);
      ByteData.sublistView(patched).setUint32(patched.length - 16, 0xffffffff);
      expect(dillSourceUris(patched), isNotNull);
      expect(dillLibraryReferences(patched), isNull);
      final List<String> errors = verify('evil_libraries.dill', patched);
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('cannot read the libraries'));
      expect(errors.join('\n'), contains('evil_libraries.dill'));
    });

    test('an unreadable canonical-name table fails closed', () {
      final Uint8List clean = verifyDill(
        sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
        libraries: [(0, '${prefix}app/main.dart')],
      );
      // The string-table offset is the seventh fixed index field: clobbering
      // it leaves the source table readable while the name tables (and so the
      // canonical roots) no longer parse.
      final patched = Uint8List.fromList(clean);
      ByteData.sublistView(patched)
          .setUint32(patched.length - 13 * 4 + 24, 0xffffffff);
      expect(dillSourceUris(patched), isNotNull);
      expect(dillCanonicalRoots(patched), isNull);
      final List<String> errors = verify('evil_roots.dill', patched);
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('cannot read the canonical names'));
      expect(errors.join('\n'), contains('evil_roots.dill'));
    });

    test('an empty component verifies through its source table', () {
      // No library nodes means no library references: the name tables are
      // legitimately absent, not unparsable, and the source-table verdict
      // stands alone.
      expect(
        verify(
          'empty.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: const [],
          ),
        ),
        isEmpty,
      );
    });

    test('a package spelling of a declared input verifies', () {
      expect(
        verify(
          'package.dill',
          verifyDill(
            sources: [('${prefix}pkg/lib/a.dart', 'package:pkg/a.dart')],
            libraries: [(0, 'package:pkg/a.dart')],
          ),
          declaredKeys: const {'pkg/lib/a.dart'},
          packageKeyPrefixes: const {'pkg': 'pkg/lib'},
        ),
        isEmpty,
      );
    });

    test('an unparsable kernel fails closed and a missing output passes', () {
      expect(verify('garbage.dill', Uint8List.fromList([1, 2, 3])), isNotEmpty);
      expect(
        snapshot.verifyGenKernelReads(
          outputPath: '${tmp.path}/absent.dill',
          declaredKeys: const {'app/main.dart'},
          multiRootPrefix: prefix,
          fsRoots: const ['.'],
          packageKeyPrefixes: const {},
          hasNativeAssetsManifest: false,
        ),
        isEmpty,
      );
    });

    test('a malformed source-table URI fails closed', () {
      final Uint8List clean = verifyDill(
        sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
        libraries: [(0, '${prefix}app/main.dart')],
      );
      // The first recording of the URI is the source entry's file URI:
      // corrupting it leaves every length prefix intact while the entry no
      // longer decodes.
      final Uint8List patched = corruptRecordedUri(
        clean,
        '${prefix}app/main.dart',
        0,
      );
      expect(dillSourceUris(patched), isNull);
      final List<String> errors = verify('evil_uri.dill', patched);
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('cannot read the sources'));
    });

    test('a malformed source-table import URI fails closed', () {
      final Uint8List clean = verifyDill(
        sources: [('${prefix}app/other.dart', '${prefix}app/main.dart')],
        libraries: [(0, '${prefix}app/main.dart')],
      );
      // Distinct spellings record the import URI separately from the file URI,
      // so the first recording of the import spelling is the entry's import
      // URI. The source-reader skips import bytes without decoding them, so
      // the source table still parses; the library-reader decodes them, so
      // the library table no longer parses.
      final Uint8List patched = corruptRecordedUri(
        clean,
        '${prefix}app/main.dart',
        0,
      );
      expect(dillSourceUris(patched), isNotNull);
      expect(dillLibraryReferences(patched), isNull);
      final List<String> errors = verify(
        'evil_import_uri.dill',
        patched,
        declaredKeys: const {'app/other.dart'},
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('cannot read the libraries'));
    });

    test('a malformed string-table entry degrades to an empty reference', () {
      final Uint8List clean = verifyDill(
        sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
        libraries: [(0, '${prefix}app/main.dart')],
      );
      // The last recording of the URI is the string table's copy: corrupting
      // it leaves the source table readable while the canonical name no longer
      // decodes, degrading to the empty reference the check accepts.
      final Uint8List patched = corruptRecordedUri(
        clean,
        '${prefix}app/main.dart',
        2,
      );
      expect(dillSourceUris(patched), isNotNull);
      expect(dillCanonicalRoots(patched), equals(['']));
      expect(verify('degraded.dill', patched), isEmpty);
    });

    test('an unparsable recorded file URI fails closed', () {
      const evil = 'file://[::1/host/evil.dart';
      final List<String> errors = verify(
        'evil_file_uri.dill',
        verifyDill(sources: [(evil, evil)], libraries: const []),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('reads $evil'));
    });

    // The exact shape the front end emits for a `--native-assets` manifest:
    // a `dummy` source-table entry, a node with the `dummy` source, no import
    // URI, and the `vm:ffi:native-assets` canonical name (which is also its
    // own root). With a manifest the whole triple verifies; without one every
    // piece is refused.
    Uint8List nativeAssetsDill() => verifyDill(
      sources: [
        ('${prefix}app/main.dart', '${prefix}app/main.dart'),
        ('dummy', ''),
      ],
      libraries: [(0, '${prefix}app/main.dart'), (1, 'vm:ffi:native-assets')],
    );

    test('a manifest-synthesized native-assets library verifies', () {
      expect(
        verify(
          'native_assets.dill',
          nativeAssetsDill(),
          hasNativeAssetsManifest: true,
        ),
        isEmpty,
      );
    });

    test('synthetic native-assets entries are refused without a manifest', () {
      final List<String> errors = verify(
        'native_assets_no_manifest.dill',
        nativeAssetsDill(),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('reads dummy'));
      expect(errors.join('\n'), contains('references vm:ffi:native-assets'));
    });

    test('a near-miss native-assets shape is refused with a manifest', () {
      // A real file behind the asset-library name still fails: the node must
      // name the `dummy` placeholder, not a workspace file.
      final List<String> errors = verify(
        'native_assets_miss.dill',
        verifyDill(
          sources: [
            ('${prefix}app/main.dart', '${prefix}app/main.dart'),
            ('${prefix}app/dummy.dart', '${prefix}app/dummy.dart'),
          ],
          libraries: [
            (0, '${prefix}app/main.dart'),
            (1, 'vm:ffi:native-assets'),
          ],
        ),
        declaredKeys: const {'app/main.dart', 'app/dummy.dart'},
        hasNativeAssetsManifest: true,
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('references vm:ffi:native-assets'));
    });

    test('a user file literally named dummy is refused with a manifest', () {
      final List<String> errors = verify(
        'user_dummy.dill',
        verifyDill(
          sources: [
            ('${prefix}app/main.dart', '${prefix}app/main.dart'),
            ('${prefix}dummy', '${prefix}dummy'),
          ],
          libraries: [(0, '${prefix}app/main.dart')],
        ),
        hasNativeAssetsManifest: true,
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('reads ${prefix}dummy'));
    });

    test('a smuggled vm: root is refused without a manifest', () {
      final List<String> errors = verify(
        'vm_root.dill',
        verifyDill(
          sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
          libraries: [(0, '${prefix}app/main.dart')],
          extraRoots: ['vm:ffi:native-assets'],
        ),
      );
      expect(errors, isNotEmpty);
      expect(errors.join('\n'), contains('references vm:ffi:native-assets'));
    });

    test(
      'multi-root references accept declared files and refuse undeclared ones',
      () {
        expect(
          verify(
            'mr_ok.dill',
            verifyDill(
              sources: [
                ('${prefix}app/main.dart', '${prefix}app/main.dart'),
                ('${prefix}app/gen.dart', '${prefix}app/gen.dart'),
              ],
              libraries: [
                (0, '${prefix}app/main.dart'),
                (1, '${prefix}app/gen.dart'),
              ],
            ),
            declaredKeys: const {'app/main.dart', 'app/gen.dart'},
            fsRoots: const ['.', 'bazel-out/k8-fastbuild/bin'],
          ),
          isEmpty,
        );

        final List<String> badLib = verify(
          'mr_bad_lib.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: [(0, '${prefix}app/undeclared.dart')],
          ),
        );
        expect(
          badLib.join('\n'),
          contains('references ${prefix}app/undeclared.dart'),
        );

        final List<String> badRoot = verify(
          'mr_bad_root.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: [(0, '${prefix}app/main.dart')],
            extraRoots: ['${prefix}app/../host/evil.dart'],
          ),
        );
        expect(
          badRoot.join('\n'),
          contains('references ${prefix}app/../host/evil.dart'),
        );
      },
    );

    test(
      'package references accept declared files and refuse undeclared ones',
      () {
        expect(
          verify(
            'pkg_ok.dill',
            verifyDill(
              sources: [
                ('${prefix}pkg/lib/a.dart', 'package:pkg/a.dart'),
                ('${prefix}app/main.dart', 'package:root_pkg/app/main.dart'),
              ],
              libraries: [
                (0, 'package:pkg/a.dart'),
                (1, 'package:root_pkg/app/main.dart'),
              ],
            ),
            declaredKeys: const {'pkg/lib/a.dart', 'app/main.dart'},
            packageKeyPrefixes: const {'pkg': 'pkg/lib', 'root_pkg': ''},
          ),
          isEmpty,
        );

        for (final badUri in [
          'package:pkg/missing.dart',
          'package:other/a.dart',
          'package:pkg/../evil.dart',
        ]) {
          final List<String> errors = verify(
            'pkg_bad_${badUri.hashCode}.dill',
            verifyDill(
              sources: [('${prefix}pkg/lib/a.dart', 'package:pkg/a.dart')],
              libraries: [(0, badUri)],
            ),
            declaredKeys: const {'pkg/lib/a.dart'},
            packageKeyPrefixes: const {'pkg': 'pkg/lib'},
          );
          expect(
            errors.join('\n'),
            contains('references $badUri'),
            reason: badUri,
          );
        }

        final List<String> smuggled = verify(
          'pkg_smuggled.dill',
          verifyDill(
            sources: [('${prefix}pkg/lib/a.dart', 'package:pkg/a.dart')],
            libraries: [(0, 'package:pkg/a.dart')],
            extraRoots: ['package:pkg/missing.dart'],
          ),
          declaredKeys: const {'pkg/lib/a.dart'},
          packageKeyPrefixes: const {'pkg': 'pkg/lib'},
        );
        expect(
          smuggled.join('\n'),
          contains('references package:pkg/missing.dart'),
        );
      },
    );

    test('relative and file references are classified cleanly', () {
      final String cwdUri = Uri.directory(Directory.current.path)
          .toString()
          .replaceFirst(RegExp(r'/+$'), '');
      expect(
        verify(
          'file_ok.dill',
          verifyDill(
            sources: [
              (
                '$cwdUri/bazel-out/k8-fastbuild/bin/app/gen.dart',
                '${prefix}app/gen.dart',
              ),
            ],
            libraries: [(0, '$cwdUri/bazel-out/k8-fastbuild/bin/app/gen.dart')],
          ),
          declaredKeys: const {'app/gen.dart'},
          fsRoots: const ['.', 'bazel-out/k8-fastbuild/bin'],
        ),
        isEmpty,
      );

      final List<String> undeclaredFile = verify(
        'file_bad.dill',
        verifyDill(
          sources: [('$cwdUri/app/main.dart', '${prefix}app/main.dart')],
          libraries: [(0, '$cwdUri/app/undeclared.dart')],
        ),
      );
      expect(
        undeclaredFile.join('\n'),
        contains('references $cwdUri/app/undeclared.dart'),
      );

      // A bare identifier (no `/` or `:`) names no file, whereas a schemeless
      // relative path with `/` cannot resolve in a kernel table and fails.
      expect(
        verify(
          'bare_id_ok.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: [(0, 'main')],
          ),
        ),
        isEmpty,
      );
      for (final relRef in [
        'app/main.dart',
        './app/main.dart',
        '../evil.dart',
      ]) {
        final List<String> relErr = verify(
          'rel_bad_${relRef.hashCode}.dill',
          verifyDill(
            sources: [('${prefix}app/main.dart', '${prefix}app/main.dart')],
            libraries: [(0, relRef)],
          ),
        );
        expect(
          relErr.join('\n'),
          contains('references $relRef'),
          reason: relRef,
        );
      }
    });

    test('percent-encoded multi-root and package filenames decode once', () {
      // A file literally named `app/a%20b.dart` is recorded in URI syntax as
      // `a%2520b.dart`; raw `a%20b.dart` names `app/a b.dart` (undeclared).
      expect(
        verify(
          'pct_mr_ok.dill',
          verifyDill(
            sources: [
              ('${prefix}app/a%2520b.dart', '${prefix}app/a%2520b.dart'),
            ],
            libraries: [(0, '${prefix}app/a%2520b.dart')],
          ),
          declaredKeys: const {'app/a%20b.dart'},
        ),
        isEmpty,
      );
      final List<String> pctMrRaw = verify(
        'pct_mr_raw.dill',
        verifyDill(
          sources: [('${prefix}app/a%20b.dart', '${prefix}app/a%20b.dart')],
          libraries: [(0, '${prefix}app/a%20b.dart')],
        ),
        declaredKeys: const {'app/a%20b.dart'},
      );
      expect(pctMrRaw.join('\n'), contains('reads ${prefix}app/a%20b.dart'));
      expect(
        pctMrRaw.join('\n'),
        contains('references ${prefix}app/a%20b.dart'),
      );

      // A file with a space in its name decodes `%20` to `' '`.
      expect(
        verify(
          'space_mr_ok.dill',
          verifyDill(
            sources: [('${prefix}app/a%20b.dart', '${prefix}app/a%20b.dart')],
            libraries: [(0, '${prefix}app/a%20b.dart')],
          ),
          declaredKeys: const {'app/a b.dart'},
        ),
        isEmpty,
      );

      // Package URIs decode percent-escapes once like multi-root URIs.
      expect(
        verify(
          'pct_pkg_ok.dill',
          verifyDill(
            sources: [
              ('${prefix}pkg/lib/a%2520b.dart', 'package:pkg/a%2520b.dart'),
            ],
            libraries: [(0, 'package:pkg/a%2520b.dart')],
          ),
          declaredKeys: const {'pkg/lib/a%20b.dart'},
          packageKeyPrefixes: const {'pkg': 'pkg/lib'},
        ),
        isEmpty,
      );
      final List<String> pctPkgRaw = verify(
        'pct_pkg_raw.dill',
        verifyDill(
          sources: [
            ('${prefix}pkg/lib/a%2520b.dart', 'package:pkg/a%20b.dart'),
          ],
          libraries: [(0, 'package:pkg/a%20b.dart')],
        ),
        declaredKeys: const {'pkg/lib/a%20b.dart'},
        packageKeyPrefixes: const {'pkg': 'pkg/lib'},
      );
      expect(
        pctPkgRaw.join('\n'),
        contains('references package:pkg/a%20b.dart'),
      );

      expect(
        verify(
          'space_pkg_ok.dill',
          verifyDill(
            sources: [
              ('${prefix}pkg/lib/a%20b.dart', 'package:pkg/a%20b.dart'),
            ],
            libraries: [(0, 'package:pkg/a%20b.dart')],
          ),
          declaredKeys: const {'pkg/lib/a b.dart'},
          packageKeyPrefixes: const {'pkg': 'pkg/lib'},
        ),
        isEmpty,
      );
    });

    test('does not iterate declaredKeys or packageKeyPrefixes to build a spelling set', () {
      final rawKeys = <String>{
        for (var i = 0; i < 300; i++)
          for (var j = 0; j < 10; j++) 'pkg_$i/lib/f_$j.dart',
      };
      final rawPackages = <String, String>{
        for (var i = 0; i < 300; i++) 'pkg_$i': 'pkg_$i/lib',
      };
      final keys = _LookupOnlySet(rawKeys);
      final pkgs = _LookupOnlyMap(rawPackages);

      final List<String> okErrors = verify(
        'no_set_ok.dill',
        verifyDill(
          sources: [
            ('${prefix}pkg_0/lib/f_0.dart', '${prefix}pkg_0/lib/f_0.dart'),
            ('${prefix}pkg_1/lib/f_0.dart', 'package:pkg_1/f_0.dart'),
          ],
          libraries: [
            (0, '${prefix}pkg_0/lib/f_0.dart'),
            (1, 'package:pkg_1/f_0.dart'),
          ],
        ),
        declaredKeys: keys,
        packageKeyPrefixes: pkgs,
      );
      expect(okErrors, isEmpty);
      expect(keys.iterations, 0);
      expect(pkgs.keyIterations, 0);

      final List<String> badErrors = verify(
        'no_set_bad.dill',
        verifyDill(
          sources: [
            ('${prefix}pkg_0/lib/f_0.dart', '${prefix}pkg_0/lib/f_0.dart'),
          ],
          libraries: [(0, 'package:pkg_1/missing.dart')],
        ),
        declaredKeys: keys,
        packageKeyPrefixes: pkgs,
      );
      expect(
        badErrors.join('\n'),
        contains('references package:pkg_1/missing.dart'),
      );
      expect(keys.iterations, 0);
      expect(pkgs.keyIterations, 0);
    });

    test('scanGenKernelDirectives handles overlapping, dot-prefixed, and changing fsRoots', () {
      final ws = Directory('${tmp.path}/roots_ws')..createSync(recursive: true);
      final Directory prevCwd = Directory.current;
      Directory.current = ws;
      try {
        Directory('app').createSync();
        Directory('bazel-out/k8-fastbuild/bin/app').createSync(recursive: true);
        Directory('bazel-out/k8-fastbuild/bin/sub/pkg')
            .createSync(recursive: true);
        final main = File('app/main.dart')
          ..writeAsStringSync("import 'gen.dart';\n");
        final gen = File('bazel-out/k8-fastbuild/bin/app/gen.dart')
          ..writeAsStringSync('void gen() {}\n');
        final sub = File('bazel-out/k8-fastbuild/bin/sub/pkg/a.dart')
          ..writeAsStringSync("import '../../app/gen.dart';\n");

        final roots1 = <String>[
          '.',
          './',
          r'./bazel-out\k8-fastbuild/bin/',
          'bazel-out/k8-fastbuild/bin/sub',
        ];
        expect(
          snapshot.scanGenKernelDirectives([main.path, gen.path], roots1),
          isEmpty,
        );

        // Mutate the same list instance in-place to confirm the root cache
        // does not return stale prefixes from the earlier list contents.
        roots1[2] = 'other-out/bin';
        final List<String> afterMutate = snapshot.scanGenKernelDirectives([
          main.path,
          gen.path,
        ], roots1);
        expect(
          afterMutate.join('\n'),
          contains("import 'gen.dart' is not a declared input"),
        );

        // Overlapping root `sub` strips longest root (`pkg/a.dart`), so `../../`
        // climbs past `pkg` and resolves to `app/gen.dart` in multi-root space.
        final roots2 = <String>[
          '.',
          'bazel-out/k8-fastbuild/bin',
          'bazel-out/k8-fastbuild/bin/sub',
        ];
        expect(
          snapshot.scanGenKernelDirectives([
            main.path,
            gen.path,
            sub.path,
          ], roots2),
          isEmpty,
        );
      } finally {
        Directory.current = prevCwd;
      }
    });
  });

  group('genKernelPackageKeyPrefixes', () {
    test('scheme, relative, and file roots map to key prefixes', () {
      final dir = Directory('${tmp.path}/cfg/sub')..createSync(recursive: true);
      File('${dir.path}/package_config.json').writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'a',
              'rootUri': 'org-dartlang-root:///pkg/a',
              'packageUri': 'lib/',
            },
            {'name': 'b', 'rootUri': '../src/b', 'packageUri': 'lib/'},
            {'name': 'c', 'rootUri': 'file:///tmp/abs/c', 'packageUri': 'lib/'},
            {
              'name': 'other',
              'rootUri': 'weird-scheme:///x',
              'packageUri': 'lib/',
            },
            {'name': '', 'rootUri': 'org-dartlang-root:///pkg/a'},
          ],
        }),
      );
      expect(
        snapshot.genKernelPackageKeyPrefixes(
          packagesPath: '${dir.path}/package_config.json',
          multiRootPrefix: 'org-dartlang-root:///',
          fsRoots: const ['.'],
        ),
        {
          'a': 'pkg/a/lib',
          'b': '${tmp.path.replaceAll(r'\', '/')}/cfg/src/b/lib',
          'c': '/tmp/abs/c/lib',
        },
      );
    });

    test('a relative root above the exec root maps to nothing', () {
      final Directory prevCwd = Directory.current;
      Directory.current = tmp;
      try {
        Directory('cfg').createSync();
        File('cfg/package_config.json').writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {'name': 'in', 'rootUri': 'sub/pkg', 'packageUri': 'lib/'},
              {'name': 'out', 'rootUri': '../../outside', 'packageUri': 'lib/'},
            ],
          }),
        );
        expect(
          snapshot.genKernelPackageKeyPrefixes(
            packagesPath: 'cfg/package_config.json',
            multiRootPrefix: 'org-dartlang-root:///',
            fsRoots: const ['.'],
          ),
          {'in': 'cfg/sub/pkg/lib'},
        );
      } finally {
        Directory.current = prevCwd;
      }
    });

    test('a missing or malformed config maps every package to nothing', () {
      File('${tmp.path}/broken.json').writeAsStringSync('{nope');
      for (final path in [
        '${tmp.path}/absent.json',
        '${tmp.path}/broken.json',
      ]) {
        expect(
          snapshot.genKernelPackageKeyPrefixes(
            packagesPath: path,
            multiRootPrefix: 'org-dartlang-root:///',
            fsRoots: const ['.'],
          ),
          isEmpty,
        );
      }
    });

    test('an unparsable file root maps to nothing', () {
      File('${tmp.path}/evil_root.json').writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'evil',
              'rootUri': 'file://[::1/pkg',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
      expect(
        snapshot.genKernelPackageKeyPrefixes(
          packagesPath: '${tmp.path}/evil_root.json',
          multiRootPrefix: 'org-dartlang-root:///',
          fsRoots: const ['.'],
        ),
        isEmpty,
      );
    });
  });

  test(
    '--gen-kernel deletes an output whose read set names an undeclared file',
    () {
      final ws = Directory('${tmp.path}/readset_ws')
        ..createSync(recursive: true);
      final main = File('${ws.path}/main.dart')
        ..writeAsStringSync('void main() {}\n');
      final pkgConfig = File('${ws.path}/package_config.json')
        ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
      // Whatever the front end would have read, the bytes below name a host
      // file no declared input covers.
      File('${ws.path}/dirty.dill').writeAsBytesSync(
        verifyDill(
          sources: [('file:///host/evil.dart', 'file:///host/evil.dart')],
          libraries: const [],
        ),
      );
      // A stand-in for the runtime: it "compiles" by copying the dirty bytes to
      // the `-o` output and exiting successfully, so only the read-set check
      // can still refuse the action.
      final runtime = File('${ws.path}/fake_runtime.sh')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'out=""\n'
          'prev=""\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in\n'
          '    -o=*|--output=*) out="\${a#*=}";;\n'
          '    -o|--output) prev="out";;\n'
          '    *) if [ "\$prev" = "out" ]; then out="\$a"; fi; prev="";;\n'
          '  esac\n'
          'done\n'
          '/bin/cp \'${ws.path}/dirty.dill\' "\$out"\n',
        );
      snapshot.chmodFile(runtime.path, 0x1ed);
      final outDill = File('${ws.path}/out.dill');

      final String toolPath = stageTool();
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        toolPath,
        '--gen-kernel',
        runtime.path,
        '--input-source=${main.path}',
        'fake-gen-kernel-snapshot',
        '--platform',
        'fake-platform.dill',
        '--packages',
        pkgConfig.path,
        '-o',
        outDill.path,
        main.path,
      ]);
      expect(res.exitCode, 1, reason: '${res.stdout}\n${res.stderr}');
      expect(res.stderr as String, contains('reads file:///host/evil.dart'));
      expect(
        outDill.existsSync(),
        isFalse,
        reason: 'the dirty output is deleted',
      );
    },
    skip: Platform.isWindows ? _windowsSkip : false,
  );

  test('--aot with a .exe SDK runs gen_snapshot.exe directly for aot-snapshot '
      'and delegates exe to dart.exe', () {
    final sdkBin = Directory('${tmp.path}/win_sdk/bin')
      ..createSync(recursive: true);
    final gsDir = Directory('${sdkBin.path}/utils')
      ..createSync(recursive: true);
    final dartLog = File('${tmp.path}/dart_exe.log');
    final gsLog = File('${tmp.path}/gen_snapshot_exe.log');

    final dartExe = File('${sdkBin.path}/dart.exe')
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'printf "%s\\n" "\$*" >> \'${dartLog.path}\'\n'
        'out=""\n'
        'prev=""\n'
        'for a in "\$@"; do\n'
        '  if [ "\$prev" = "-o" ]; then out="\$a"; fi\n'
        '  prev="\$a"\n'
        'done\n'
        'mkdir -p "\$(dirname "\$out")"\n'
        'printf "delegated-exe" > "\$out"\n',
      );
    snapshot.chmodFile(dartExe.path, 0x1ed);

    // Non-ELF (MZ PE) runtime, matching Windows dartaotruntime.exe.
    File('${sdkBin.path}/dartaotruntime.exe')
        .writeAsBytesSync([0x4d, 0x5a, 0x90, 0x00]);

    final gsExe = File('${gsDir.path}/gen_snapshot.exe')
      ..writeAsStringSync(
        '#!/bin/sh\n'
        'printf "%s\\n" "\$*" >> \'${gsLog.path}\'\n'
        'out=""\n'
        'for a in "\$@"; do\n'
        '  case "\$a" in\n'
        '    --elf=*|--macho=*) out="\${a#*=}";;\n'
        '  esac\n'
        'done\n'
        'mkdir -p "\$(dirname "\$out")"\n'
        'printf "direct-aot" > "\$out"\n',
      );
    snapshot.chmodFile(gsExe.path, 0x1ed);

    final inDill = File('${tmp.path}/input.dill')..writeAsBytesSync([1, 2, 3]);
    final scratch = Directory('${tmp.path}/win_scratch')..createSync();
    final home = Directory('${tmp.path}/win_home')..createSync();
    final String toolPath = stageTool();

    final outAot = File('${tmp.path}/out/app.aot');
    final ProcessResult aotRes = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--aot',
      '--dart=${dartExe.path}',
      '--mode=aot-snapshot',
      '-o',
      outAot.path,
      inDill.path,
    ], environment: scratchEnv(scratch.path, home.path));
    expect(aotRes.exitCode, 0, reason: '${aotRes.stdout}\n${aotRes.stderr}');
    expect(
      dartLog.existsSync(),
      isFalse,
      reason: 'aot-snapshot must skip dart.exe compile',
    );
    expect(gsLog.existsSync(), isTrue);
    final String gsArgs = gsLog.readAsStringSync();
    final expectedKind = Platform.isMacOS
        ? 'app-aot-macho-dylib'
        : 'app-aot-elf';
    final expectedOutFlag = Platform.isMacOS
        ? '--macho=${outAot.path}'
        : '--elf=${outAot.path}';
    expect(gsArgs, contains('--deterministic'));
    expect(gsArgs, contains('--snapshot_kind=$expectedKind'));
    expect(gsArgs, contains(expectedOutFlag));
    expect(outAot.readAsStringSync(), 'direct-aot');

    final outExe = File('${tmp.path}/out/app.exe');
    final ProcessResult exeRes = Process.runSync(Platform.resolvedExecutable, [
      toolPath,
      '--aot',
      '--dart=${dartExe.path}',
      '--mode=exe',
      '-o',
      outExe.path,
      inDill.path,
    ], environment: scratchEnv(scratch.path, home.path));
    expect(exeRes.exitCode, 0, reason: '${exeRes.stdout}\n${exeRes.stderr}');
    expect(dartLog.existsSync(), isTrue);
    expect(dartLog.readAsStringSync(), contains('compile exe'));
    expect(outExe.readAsStringSync(), 'delegated-exe');
    expect(scratch.listSync(recursive: true), isEmpty);
  }, skip: Platform.isWindows ? _windowsSkip : false);

  group('aotDelegatesToDartCompile', () {
    Uint8List minimalPeBytes() {
      const peOffset = 0x80;
      const optSize = 112;
      const int table = peOffset + 24 + optSize;
      final buf = Uint8List(1024);
      buf[0] = 0x4d;
      buf[1] = 0x5a;
      final bd = ByteData.sublistView(buf)
        ..setUint32(0x3c, peOffset, Endian.little)
        ..setUint32(peOffset, 0x00004550, Endian.little)
        ..setUint16(peOffset + 4 + 2, 1, Endian.little)
        ..setUint16(peOffset + 4 + 16, optSize, Endian.little)
        ..setUint16(peOffset + 24, 0x20b, Endian.little)
        ..setUint32(peOffset + 24 + 32, 4096, Endian.little)
        ..setUint32(peOffset + 24 + 36, 512, Endian.little)
        ..setUint32(peOffset + 24 + 56, 8192, Endian.little)
        ..setUint32(peOffset + 24 + 60, 512, Endian.little);
      buf.setAll(table, '.text'.codeUnits);
      bd
        ..setUint32(table + 8, 128, Endian.little)
        ..setUint32(table + 12, 0x1000, Endian.little)
        ..setUint32(table + 16, 512, Endian.little)
        ..setUint32(table + 20, 512, Endian.little);
      return buf;
    }

    test('skips dart compile for aot-snapshot and valid PE/ELF exe', () {
      final peRt = File('${tmp.path}/dartaotruntime.exe')
        ..writeAsBytesSync(minimalPeBytes());
      final elfRt = File('${tmp.path}/dartaotruntime')
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0, 0, 0, 0]);

      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'aot-snapshot',
          isCross: false,
          targetDartaotruntime: peRt.path,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: peRt.path,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'aot-snapshot',
          isCross: false,
          targetDartaotruntime: elfRt.path,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: elfRt.path,
        ),
        isFalse,
      );
    });

    test('delegates exe on non-ELF non-PE runtimes, jit-snapshot always, '
        'and never cross', () {
      final unknownRt = File('${tmp.path}/unknown_rt')
        ..writeAsBytesSync([0x4d, 0x5a, 0x90, 0x00]);
      final peRt = File('${tmp.path}/pe_rt.exe')
        ..writeAsBytesSync(minimalPeBytes());

      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: unknownRt.path,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: '/sdk/bin/dart',
          mode: 'exe',
          isCross: false,
          targetDartaotruntime: unknownRt.path,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'jit-snapshot',
          isCross: false,
          targetDartaotruntime: peRt.path,
        ),
        isTrue,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'exe',
          isCross: true,
          targetDartaotruntime: unknownRt.path,
        ),
        isFalse,
      );
      expect(
        snapshot.aotDelegatesToDartCompile(
          dart: r'C:\sdk\bin\dart.exe',
          mode: 'aot-snapshot',
          isCross: true,
          targetDartaotruntime: peRt.path,
        ),
        isFalse,
      );
    });
  });

  test(
    '--aot aot-snapshot runs on host SDK and leaves scratch TMPDIR empty',
    () {
      final String dartBin = Platform.resolvedExecutable;
      final Directory sdkDir = File(dartBin).parent.parent;
      final exeSuffix = Platform.isWindows ? '.exe' : '';
      final dartaotruntime = '${sdkDir.path}/bin/dartaotruntime$exeSuffix';
      final genKernel =
          '${sdkDir.path}/bin/snapshots/gen_kernel_aot.dart.snapshot';
      final productPlatform =
          '${sdkDir.path}/lib/_internal/vm_platform_product.dill';
      final strongPlatform =
          '${sdkDir.path}/lib/_internal/vm_platform_strong.dill';
      final platformDill = File(productPlatform).existsSync()
          ? productPlatform
          : strongPlatform;

      final pkgConfig = File('${tmp.path}/aot_snap_pkg.json')
        ..writeAsStringSync('{"configVersion": 2, "packages": []}\n');
      final mainDart = File('${tmp.path}/aot_snap_main.dart')
        ..writeAsStringSync("void main() => print('aot_snap_ok');\n");
      final inDill = File('${tmp.path}/aot_snap_main.dill');
      final ProcessResult gkRes = Process.runSync(dartaotruntime, [
        genKernel,
        '--platform=$platformDill',
        '--packages=${pkgConfig.path}',
        '--aot',
        '--tfa',
        '--no-embed-sources',
        '-o',
        inDill.path,
        mainDart.path,
      ], environment: scratchEnv(tmp.path, tmp.path));
      expect(gkRes.exitCode, 0, reason: '${gkRes.stdout}\n${gkRes.stderr}');

      final scratch = Directory('${tmp.path}/aot_snap_scratch')..createSync();
      final home = Directory('${tmp.path}/aot_snap_home')..createSync();
      final outAot = File('${tmp.path}/aot_snap_out/app.aot');
      final ProcessResult res = Process.runSync(dartBin, [
        stageTool(),
        '--aot',
        '--dart=$dartBin',
        '--mode=aot-snapshot',
        '-o',
        outAot.path,
        inDill.path,
      ], environment: scratchEnv(scratch.path, home.path));
      expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
      expect(outAot.existsSync(), isTrue);
      expect(scratch.listSync(recursive: true), isEmpty);

      final ProcessResult runRes = Process.runSync(dartaotruntime, [
        outAot.path,
      ], environment: scratchEnv(scratch.path, home.path));
      expect(runRes.exitCode, 0, reason: '${runRes.stdout}\n${runRes.stderr}');
      expect((runRes.stdout as String).trim(), 'aot_snap_ok');
    },
  );

  test(
    '--aot with a .exe SDK and PE dartaotruntime.exe skips dart.exe for exe',
    () {
      // Minimal valid PE32+ header + 1 section (.text at offset 512, size 512).
      const peOffset = 0x80;
      const optSize = 112;
      const int table = peOffset + 24 + optSize;
      final rt = Uint8List(1024);
      rt[0] = 0x4d;
      rt[1] = 0x5a;
      final bd = ByteData.sublistView(rt)
        ..setUint32(0x3c, peOffset, Endian.little)
        ..setUint32(peOffset, 0x00004550, Endian.little)
        ..setUint16(peOffset + 4 + 2, 1, Endian.little)
        ..setUint16(peOffset + 4 + 16, optSize, Endian.little)
        ..setUint16(peOffset + 24, 0x20b, Endian.little)
        ..setUint32(peOffset + 24 + 32, 4096, Endian.little)
        ..setUint32(peOffset + 24 + 36, 512, Endian.little)
        ..setUint32(peOffset + 24 + 56, 8192, Endian.little)
        ..setUint32(peOffset + 24 + 60, 512, Endian.little);
      rt.setAll(table, '.text'.codeUnits);
      bd
        ..setUint32(table + 8, 128, Endian.little)
        ..setUint32(table + 12, 0x1000, Endian.little)
        ..setUint32(table + 16, 512, Endian.little)
        ..setUint32(table + 20, 512, Endian.little);

      final sdkBin = Directory('${tmp.path}/pe_sdk/bin')
        ..createSync(recursive: true);
      final gsDir = Directory('${sdkBin.path}/utils')
        ..createSync(recursive: true);
      final dartLog = File('${tmp.path}/pe_dart_exe.log');
      final gsLog = File('${tmp.path}/pe_gs_exe.log');

      final dartExe = File('${sdkBin.path}/dart.exe')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'printf "%s\\n" "\$*" >> \'${dartLog.path}\'\n'
          'exit 42\n',
        );
      snapshot.chmodFile(dartExe.path, 0x1ed);
      File('${sdkBin.path}/dartaotruntime.exe').writeAsBytesSync(rt);
      final gsExe = File('${gsDir.path}/gen_snapshot.exe')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'printf "%s\\n" "\$*" >> \'${gsLog.path}\'\n'
          'elf=""\n'
          'for a in "\$@"; do\n'
          '  case "\$a" in\n'
          '    --elf=*) elf="\${a#--elf=}";;\n'
          '  esac\n'
          'done\n'
          'mkdir -p "\$(dirname "\$elf")"\n'
          'printf "pe-snap-bytes" > "\$elf"\n',
        );
      snapshot.chmodFile(gsExe.path, 0x1ed);

      final inDill = File('${tmp.path}/pe_input.dill')
        ..writeAsBytesSync([1, 2, 3]);
      final scratch = Directory('${tmp.path}/pe_scratch')..createSync();
      final home = Directory('${tmp.path}/pe_home')..createSync();
      final outExe = File('${tmp.path}/pe_out/app.exe');
      final ProcessResult res = Process.runSync(Platform.resolvedExecutable, [
        stageTool(),
        '--aot',
        '--dart=${dartExe.path}',
        '--mode=exe',
        '-o',
        outExe.path,
        inDill.path,
      ], environment: scratchEnv(scratch.path, home.path));
      expect(res.exitCode, 0, reason: '${res.stdout}\n${res.stderr}');
      expect(
        dartLog.existsSync(),
        isFalse,
        reason: 'PE exe must skip dart.exe compile',
      );
      expect(gsLog.existsSync(), isTrue);
      expect(outExe.existsSync(), isTrue);
      // Verify the subprocess wrote a valid PE with the appended snapshot section.
      expect(snapshot.isPeExeRuntime(outExe), isTrue);
      final Uint8List outBytes = outExe.readAsBytesSync();
      final outBd = ByteData.sublistView(outBytes);
      expect(outBd.getUint16(peOffset + 4 + 2, Endian.little), 2);
      const int snapEntry = table + 40;
      expect(
        String.fromCharCodes(outBytes.sublist(snapEntry, snapEntry + 8)),
        'snapshot',
      );
      final int snapRawOff = outBd.getUint32(snapEntry + 20, Endian.little);
      final int snapVirtSize = outBd.getUint32(snapEntry + 8, Endian.little);
      expect(
        String.fromCharCodes(
          outBytes.sublist(snapRawOff, snapRawOff + snapVirtSize),
        ),
        'pe-snap-bytes',
      );
      expect(scratch.listSync(recursive: true), isEmpty);
    },
    skip: Platform.isWindows ? _windowsSkip : false,
  );

  group('PE exe writer and runtime detection', () {
    int alignUp(int size, int base) =>
        size % base == 0 ? size : size + base - size % base;

    Uint8List buildSyntheticPe({
      int peOffset = 0x80,
      int magic = 0x20b,
      int optSize = 112,
      int sectionAlign = 4096,
      int fileAlign = 512,
      List<
        ({
          String name,
          int virtualSize,
          int virtualAddress,
          int rawSize,
          int rawOffset,
          int fillSeed,
        })
      >
      sections = const [
        (
          name: '.text',
          virtualSize: 300,
          virtualAddress: 0x1000,
          rawSize: 512,
          rawOffset: 512,
          fillSeed: 7,
        ),
      ],
      int? headersSizeOverride,
      int overlayBytes = 0,
      int peSignature = 0x00004550,
    }) {
      final int table = peOffset + 24 + optSize;
      final int oldHeadersSize =
          headersSizeOverride ??
          alignUp(table + 40 * sections.length, fileAlign);
      var offsetEnd = oldHeadersSize;
      var addressEnd = sectionAlign;
      for (final s in sections) {
        if (s.rawOffset + s.rawSize > offsetEnd) {
          offsetEnd = s.rawOffset + s.rawSize;
        }
        if (s.virtualAddress + s.virtualSize > addressEnd) {
          addressEnd = s.virtualAddress + s.virtualSize;
        }
      }
      final image = Uint8List(offsetEnd + overlayBytes);
      image[0] = 0x4d;
      image[1] = 0x5a;
      final bd = ByteData.sublistView(image)
        ..setUint32(0x3c, peOffset, Endian.little)
        ..setUint32(peOffset, peSignature, Endian.little)
        ..setUint16(peOffset + 4 + 2, sections.length, Endian.little)
        ..setUint16(peOffset + 4 + 16, optSize, Endian.little)
        ..setUint16(peOffset + 24, magic, Endian.little)
        ..setUint32(peOffset + 24 + 32, sectionAlign, Endian.little)
        ..setUint32(peOffset + 24 + 36, fileAlign, Endian.little)
        ..setUint32(
          peOffset + 24 + 56,
          alignUp(addressEnd, sectionAlign),
          Endian.little,
        )
        ..setUint32(peOffset + 24 + 60, oldHeadersSize, Endian.little);
      for (var i = 0; i < sections.length; i++) {
        final ({
          String name,
          int virtualSize,
          int virtualAddress,
          int rawSize,
          int rawOffset,
          int fillSeed,
        })
        s = sections[i];
        final int e = table + 40 * i;
        image.setAll(e, s.name.codeUnits.take(8));
        bd
          ..setUint32(e + 8, s.virtualSize, Endian.little)
          ..setUint32(e + 12, s.virtualAddress, Endian.little)
          ..setUint32(e + 16, s.rawSize, Endian.little)
          ..setUint32(e + 20, s.rawOffset, Endian.little)
          ..setUint32(e + 36, 0x60000020, Endian.little);
        for (var j = 0; j < s.rawSize; j++) {
          image[s.rawOffset + j] = (j * s.fillSeed + i + 1) & 0xff;
        }
      }
      for (var j = 0; j < overlayBytes; j++) {
        image[offsetEnd + j] = 0xee;
      }
      return image;
    }

    test(
      'writeAppAotPeExe appends discardable snapshot section, aligns output, '
      'updates SizeOfImage, and drops overlay',
      () {
        final Uint8List rtBytes = buildSyntheticPe(
          sections: const [
            (
              name: '.text',
              virtualSize: 300,
              virtualAddress: 0x1000,
              rawSize: 512,
              rawOffset: 512,
              fillSeed: 7,
            ),
            (
              name: '.rdata',
              virtualSize: 450,
              virtualAddress: 0x2000,
              rawSize: 300, // unaligned raw size to test fileAlign padding before snapshot
              rawOffset: 1024,
              fillSeed: 13,
            ),
          ],
          overlayBytes: 64,
        );
        final runtime = File('${tmp.path}/dartaotruntime.exe')
          ..writeAsBytesSync(rtBytes);
        snapshot.chmodFile(runtime.path, 0x124); // read-only input

        final snapBytes = Uint8List.fromList([
          for (var i = 0; i < 300; i++) (i * 19 + 3) & 0xff,
        ]);
        final snapFile = File('${tmp.path}/snap.elf')
          ..writeAsBytesSync(snapBytes);
        final outExe = File('${tmp.path}/out/win_tool.exe')
          ..createSync(recursive: true)
          ..writeAsBytesSync([9, 9, 9]);
        snapshot.chmodFile(outExe.path, 0x124); // pre-existing read-only output

        snapshot.writeAppAotPeExe(
          dartaotruntime: runtime,
          snapshotElf: snapFile,
          output: outExe,
        );

        expect(outExe.existsSync(), isTrue);
        if (!Platform.isWindows) {
          expect(outExe.statSync().mode & 0x1ff, 0x1ed);
        }

        final Uint8List written = outExe.readAsBytesSync();
        // offsetEnd = 1024 + 300 = 1324; aligned snapshotOffset = 1536; padded snap = 512.
        expect(written.length, 1536 + 512);
        final bd = ByteData.sublistView(written);
        const int coff = 0x80 + 4;
        const int opt = coff + 20;
        const int table = opt + 112;
        expect(bd.getUint16(coff + 2, Endian.little), 3);
        expect(
          bd.getUint32(opt + 60, Endian.little),
          512,
        ); // headers fit in 512
        expect(
          bd.getUint32(opt + 56, Endian.little),
          0x4000,
        ); // 0x3000 + 300 -> 0x4000

        // Existing sections kept unchanged.
        expect(written.sublist(512, 1324), rtBytes.sublist(512, 1324));
        // Gap before aligned snapshot is zeroed.
        expect(written.sublist(1324, 1536), everyElement(0));
        // Snapshot section header at index 2.
        const int snapEntry = table + 40 * 2;
        expect(
          String.fromCharCodes(written.sublist(snapEntry, snapEntry + 8)),
          'snapshot',
        );
        expect(bd.getUint32(snapEntry + 8, Endian.little), 300);
        expect(bd.getUint32(snapEntry + 12, Endian.little), 0x3000);
        expect(bd.getUint32(snapEntry + 16, Endian.little), 512);
        expect(bd.getUint32(snapEntry + 20, Endian.little), 1536);
        expect(bd.getUint32(snapEntry + 36, Endian.little), 0x02000000);
        // Snapshot bytes and trailing alignment zeros.
        expect(written.sublist(1536, 1536 + 300), snapBytes);
        expect(written.sublist(1536 + 300, 1536 + 512), everyElement(0));
      },
    );

    test('writeAppAotPeExe handles PE32 (0x10b) images', () {
      final Uint8List rtBytes = buildSyntheticPe(magic: 0x10b, optSize: 96);
      final runtime = File('${tmp.path}/pe32.exe')..writeAsBytesSync(rtBytes);
      final snap = File('${tmp.path}/pe32.elf')..writeAsBytesSync([1, 2, 3, 4]);
      final out = File('${tmp.path}/pe32_out.exe');

      snapshot.writeAppAotPeExe(
        dartaotruntime: runtime,
        snapshotElf: snap,
        output: out,
      );

      final Uint8List written = out.readAsBytesSync();
      final bd = ByteData.sublistView(written);
      expect(bd.getUint16(0x80 + 4 + 2, Endian.little), 2);
      expect(written.sublist(1024, 1028), [1, 2, 3, 4]);
    });

    test('writeAppAotPeExe shifts section raw offsets when headers grow, '
        'keeping virtual addresses and zero rawOffset intact', () {
      // table = 0x118 + 24 + 112 = 416. 2 sections -> 496 <= 512 (oldHeadersSize = 512).
      // Adding snapshot -> 536 -> new headersSize = 1024 (shift = +512).
      final Uint8List rtValid = buildSyntheticPe(
        peOffset: 0x118,
        sections: const [
          (
            name: '.text',
            virtualSize: 200,
            virtualAddress: 0x1000,
            rawSize: 512,
            rawOffset: 512,
            fillSeed: 11,
          ),
          (
            name: '.bss',
            virtualSize: 64,
            virtualAddress: 0x2000,
            rawSize: 0,
            rawOffset: 0,
            fillSeed: 0,
          ),
        ],
      );
      final runtime = File('${tmp.path}/grow.exe')..writeAsBytesSync(rtValid);
      final snapBytes = Uint8List.fromList([42, 43, 44, 45, 46]);
      final snap = File('${tmp.path}/grow.elf')..writeAsBytesSync(snapBytes);
      final out = File('${tmp.path}/grow_out.exe');

      snapshot.writeAppAotPeExe(
        dartaotruntime: runtime,
        snapshotElf: snap,
        output: out,
      );

      final Uint8List written = out.readAsBytesSync();
      final bd = ByteData.sublistView(written);
      const int coff = 0x118 + 4;
      const int opt = coff + 20;
      const int table = opt + 112;
      expect(bd.getUint16(coff + 2, Endian.little), 3);
      expect(bd.getUint32(opt + 60, Endian.little), 1024); // shifted from 512
      expect(bd.getUint32(opt + 56, Endian.little), 0x4000);

      // .text shifted rawOffset 512 -> 1024, VA stayed 0x1000; bytes moved intact.
      expect(bd.getUint32(table + 12, Endian.little), 0x1000);
      expect(bd.getUint32(table + 20, Endian.little), 1024);
      expect(written.sublist(1024, 1536), rtValid.sublist(512, 1024));

      // .bss rawOffset stayed 0, VA stayed 0x2000.
      expect(bd.getUint32(table + 40 + 12, Endian.little), 0x2000);
      expect(bd.getUint32(table + 40 + 20, Endian.little), 0);

      // snapshot section placed at 1024 + 512 = 1536.
      expect(
        String.fromCharCodes(written.sublist(table + 80, table + 88)),
        'snapshot',
      );
      expect(bd.getUint32(table + 80 + 12, Endian.little), 0x3000);
      expect(bd.getUint32(table + 80 + 20, Endian.little), 1536);
      expect(written.sublist(1536, 1541), snapBytes);
      expect(written.length, 2048);
    });

    test('writeAppAotPeExe throws StateError when headers cross sectionAlign '
        'and FormatException on invalid PE inputs', () {
      // sectionAlign == fileAlign == 512, oldHeadersSize == 512 -> growing to 1024
      // crosses sectionAlign boundary and would invalidate VAs.
      final Uint8List tightVa = buildSyntheticPe(
        peOffset: 0x140,
        sectionAlign: 512,
      );
      final tightFile = File('${tmp.path}/tight.exe')
        ..writeAsBytesSync(tightVa);
      final snap = File('${tmp.path}/err.elf')..writeAsBytesSync([1, 2, 3]);
      final out = File('${tmp.path}/err_out.exe');

      expect(
        () => snapshot.writeAppAotPeExe(
          dartaotruntime: tightFile,
          snapshotElf: snap,
          output: out,
        ),
        throwsStateError,
      );

      final badPeSig = File('${tmp.path}/bad_sig.exe')
        ..writeAsBytesSync(buildSyntheticPe(peSignature: 0xdeadbeef));
      final badMagic = File('${tmp.path}/bad_magic.exe')
        ..writeAsBytesSync(buildSyntheticPe(magic: 0x107));
      final notMz = File('${tmp.path}/not_mz.exe')
        ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46]);

      for (final f in [badPeSig, badMagic, notMz]) {
        expect(
          () => snapshot.writeAppAotPeExe(
            dartaotruntime: f,
            snapshotElf: snap,
            output: out,
          ),
          throwsFormatException,
          reason: f.path,
        );
      }
    });

    test(
      'isPeExeRuntime detects valid PE32/PE32+ and rejects invalid/non-PE',
      () {
        final pe64 = File('${tmp.path}/valid64.exe')
          ..writeAsBytesSync(buildSyntheticPe());
        snapshot.chmodFile(pe64.path, 0x124);
        final pe32 = File('${tmp.path}/valid32.exe')
          ..writeAsBytesSync(buildSyntheticPe(magic: 0x10b, optSize: 96));

        expect(snapshot.isPeExeRuntime(pe64), isTrue);
        expect(snapshot.isPeExeRuntime(pe32), isTrue);

        final elf = File('${tmp.path}/elf_bin')
          ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0, 0, 0, 0]);
        final shortMz = File('${tmp.path}/short_mz.exe')
          ..writeAsBytesSync([0x4d, 0x5a, 0x90, 0x00]);
        final badSig = File('${tmp.path}/bad_pe_sig.exe')
          ..writeAsBytesSync(buildSyntheticPe(peSignature: 0x12345678));
        final badMagic = File('${tmp.path}/bad_opt_magic.exe')
          ..writeAsBytesSync(buildSyntheticPe(magic: 0x0100));
        final missing = File('${tmp.path}/does_not_exist.exe');

        for (final f in [elf, shortMz, badSig, badMagic, missing]) {
          expect(snapshot.isPeExeRuntime(f), isFalse, reason: f.path);
        }
      },
    );
  });
}

final class _LookupOnlySet extends SetBase<String> {
  _LookupOnlySet(this._inner);

  final Set<String> _inner;
  int iterations = 0;

  @override
  bool contains(Object? element) => _inner.contains(element);

  @override
  Iterator<String> get iterator {
    iterations++;
    return _inner.iterator;
  }

  @override
  int get length => _inner.length;

  @override
  String? lookup(Object? element) => _inner.lookup(element);

  @override
  bool add(String value) => throw UnsupportedError('read-only');

  @override
  bool remove(Object? value) => throw UnsupportedError('read-only');

  @override
  Set<String> toSet() => Set<String>.of(_inner);
}

final class _LookupOnlyMap extends MapBase<String, String> {
  _LookupOnlyMap(this._inner);

  final Map<String, String> _inner;
  int keyIterations = 0;

  @override
  String? operator [](Object? key) => _inner[key];

  @override
  Iterable<String> get keys {
    keyIterations++;
    return _inner.keys;
  }

  @override
  void operator []=(String key, String value) =>
      throw UnsupportedError('read-only');

  @override
  void clear() => throw UnsupportedError('read-only');

  @override
  String? remove(Object? key) => throw UnsupportedError('read-only');
}
