/// Verifies the Linux bundle produced by flutter_linux_app has the expected
/// directory structure.
///
/// Runs as a Bazel dart_test with the bundle as data dependency.
library;

// This script's diagnostics are its product: it reports what it found in
// the built artifact to the bazel test log, so `print` is its output
// channel rather than a stray debugging statement.
// ignore_for_file: avoid_print

import 'dart:io';
import 'dart:typed_data';

void main() {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }

  final bundlePath = '$testSrcDir/$testWorkspace/app/app';
  final bundle = Directory(bundlePath);

  if (!bundle.existsSync()) {
    stderr
      ..writeln('Bundle directory not found at $bundlePath')
      ..writeln('Looking for bundle...');
    _listTree(Directory('$testSrcDir/$testWorkspace'), '');
    exit(1);
  }

  var failed = false;

  void check(String description, String path, {bool nonEmpty = false}) {
    final file = File(path);
    final isDir = FileSystemEntity.isDirectorySync(path);
    final exists = isDir || file.existsSync();
    if (!exists) {
      stderr.writeln('FAIL: $description — not found: $path');
      failed = true;
    } else if (nonEmpty && !isDir && file.lengthSync() == 0) {
      stderr.writeln('FAIL: $description — file is empty: $path');
      failed = true;
    } else {
      final size = !isDir ? ' (${file.lengthSync()} bytes)' : '';
      print('OK: $description$size');
    }
  }

  // Runner executable.
  final runnerPath = '$bundlePath/app';
  check('Runner binary', runnerPath, nonEmpty: true);
  if (File(runnerPath).existsSync() && !_verifyRunnerElf(runnerPath)) {
    failed = true;
  }

  // Engine library (runtime shared objects only — no C headers shipped in lib/).
  check(
    'libflutter_linux_gtk.so',
    '$bundlePath/lib/libflutter_linux_gtk.so',
    nonEmpty: true,
  );
  final libDir = Directory('$bundlePath/lib');
  if (libDir.existsSync()) {
    final headerFiles = libDir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.h'))
        .map((f) => f.path)
        .toList();
    if (headerFiles.isNotEmpty) {
      stderr.writeln(
        'FAIL: C headers must not be bundled in lib/: $headerFiles',
      );
      failed = true;
    } else {
      print('OK: no C headers in lib/');
    }
  }

  // In release mode libapp.so exists; in debug mode data/flutter_assets/kernel_blob.bin exists.
  final hasAotLib = File('$bundlePath/lib/libapp.so').existsSync();
  final hasKernelBlob = File('$bundlePath/data/flutter_assets/kernel_blob.bin')
      .existsSync();
  // A release step says so: without its `-c opt` it gets a debug one.
  if (hasKernelBlob && Platform.environment['EXPECTED_MODE'] == 'release') {
    stderr.writeln(
      'FAIL: this step wants the release, but the bundle is a debug one',
    );
    failed = true;
  }
  if (hasAotLib) {
    check(
      'AOT snapshot (release)',
      '$bundlePath/lib/libapp.so',
      nonEmpty: true,
    );
  } else if (hasKernelBlob) {
    check(
      'Kernel blob (debug)',
      '$bundlePath/data/flutter_assets/kernel_blob.bin',
      nonEmpty: true,
    );
  } else {
    stderr.writeln(
      'FAIL: Neither lib/libapp.so nor data/flutter_assets/kernel_blob.bin found',
    );
    failed = true;
  }

  // Flutter assets.
  check('flutter_assets directory', '$bundlePath/data/flutter_assets');
  check(
    'AssetManifest.bin',
    '$bundlePath/data/flutter_assets/AssetManifest.bin',
  );
  check(
    'FontManifest.json',
    '$bundlePath/data/flutter_assets/FontManifest.json',
  );
  check('NOTICES.Z', '$bundlePath/data/flutter_assets/NOTICES.Z');
  // What `flutter build linux` writes beside them: the Material icons the
  // pubspec asks for, the framework's shaders, the native assets manifest and
  // the version file.
  check(
    'MaterialIcons-Regular.otf',
    '$bundlePath/data/flutter_assets/fonts/MaterialIcons-Regular.otf',
  );
  check(
    'shaders/ink_sparkle.frag',
    '$bundlePath/data/flutter_assets/shaders/ink_sparkle.frag',
  );
  check(
    'NativeAssetsManifest.json',
    '$bundlePath/data/flutter_assets/NativeAssetsManifest.json',
  );
  check('version.json', '$bundlePath/data/flutter_assets/version.json');

  // ICU data.
  check('icudtl.dat', '$bundlePath/data/icudtl.dat', nonEmpty: true);

  // Additional contents: single file, directory with subfolders, and helper.
  final licensePath = '$bundlePath/data/LICENSE';
  check('additional license', licensePath, nonEmpty: true);
  if (File(licensePath).existsSync() &&
      !File(licensePath).readAsStringSync().contains('Example MIT License')) {
    stderr.writeln('FAIL: unexpected LICENSE contents at $licensePath');
    failed = true;
  }

  final topExtraPath = '$bundlePath/extras/top_extra.txt';
  final nestedNoticePath = '$bundlePath/extras/notices/third_party.txt';
  check('additional dir top file', topExtraPath, nonEmpty: true);
  check('additional dir subfolder file', nestedNoticePath, nonEmpty: true);
  if (File(nestedNoticePath).existsSync() &&
      !File(nestedNoticePath)
          .readAsStringSync()
          .contains('Third-party notice')) {
    stderr.writeln('FAIL: unexpected notice contents at $nestedNoticePath');
    failed = true;
  }

  final helperPath = '$bundlePath/bin/additional_helper';
  check('additional cc_binary helper', helperPath, nonEmpty: true);
  if (File(helperPath).existsSync()) {
    if ((File(helperPath).statSync().mode & 0x49) == 0) {
      stderr.writeln('FAIL: helper is not executable: $helperPath');
      failed = true;
    } else {
      final result = Process.runSync(helperPath, const <String>[]);
      if (result.exitCode != 0 ||
          !result.stdout.toString().contains('HELPER_OK')) {
        stderr.writeln(
          'FAIL: helper failed (exit=${result.exitCode}): '
          'stdout=${result.stdout}, stderr=${result.stderr}',
        );
        failed = true;
      } else {
        print('OK: additional_helper runs and prints HELPER_OK');
      }
    }
  }

  if (failed) {
    stderr
      ..writeln()
      ..writeln('Actual bundle contents:');
    _listTree(bundle, '');
    exit(1);
  }

  print('');
  print('All Linux bundle verification checks passed.');
}

bool _verifyRunnerElf(String runnerPath) {
  final bytes = File(runnerPath).readAsBytesSync();
  if (bytes.length < 64 ||
      bytes[0] != 0x7f ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4c ||
      bytes[3] != 0x46) {
    stderr.writeln('FAIL: runner is not an ELF file: $runnerPath');
    return false;
  }
  if (bytes[4] != 2 || bytes[5] != 1) {
    stderr.writeln('FAIL: runner is not a 64-bit little-endian ELF');
    return false;
  }

  final data = ByteData.sublistView(bytes);
  final elfType = data.getUint16(0x10, Endian.little);
  var failed = false;

  // ET_DYN = 3 (PIE executable); ET_EXEC = 2 (non-PIE).
  if (elfType != 3) {
    stderr.writeln(
      'FAIL: runner ELF e_type is $elfType, expected 3 (ET_DYN / PIE)',
    );
    failed = true;
  } else {
    print('OK: runner ELF type is ET_DYN (PIE)');
  }

  final shOff = data.getUint64(0x28, Endian.little);
  final shEntSize = data.getUint16(0x3a, Endian.little);
  final shNum = data.getUint16(0x3c, Endian.little);
  final shStrNdx = data.getUint16(0x3e, Endian.little);
  if (shOff + shEntSize * shNum > bytes.length || shStrNdx >= shNum) {
    stderr.writeln('FAIL: runner ELF section table out of bounds');
    return false;
  }

  int shField(int index, int offset, {int width = 8}) {
    final at = shOff + shEntSize * index + offset;
    return width == 4
        ? data.getUint32(at, Endian.little)
        : data.getUint64(at, Endian.little);
  }

  final shStrOffset = shField(shStrNdx, 0x18);
  var hasBuildId = false;
  final rpaths = <String>[];
  final runpaths = <String>[];

  for (var i = 0; i < shNum; i++) {
    final name = _cString(bytes, shStrOffset + shField(i, 0, width: 4));
    final shType = shField(i, 4, width: 4);
    final secOffset = shField(i, 0x18);
    final secSize = shField(i, 0x20);

    if (name == '.note.gnu.build-id' && shType == 7) {
      hasBuildId = _hasGnuBuildIdNote(bytes, data, secOffset, secSize);
    } else if (shType == 6) {
      // SHT_DYNAMIC: sh_link points to .dynstr.
      final strSecIdx = shField(i, 0x28, width: 4);
      final strBase = shField(strSecIdx, 0x18);
      final entSize = shField(i, 0x38);
      final stride = entSize > 0 ? entSize : 16;
      for (var off = 0; off + 16 <= secSize; off += stride) {
        final tag = data.getInt64(secOffset + off, Endian.little);
        if (tag == 0) break;
        final val = data.getUint64(secOffset + off + 8, Endian.little);
        if (tag == 15) {
          rpaths.add(_cString(bytes, strBase + val));
        } else if (tag == 29) {
          runpaths.add(_cString(bytes, strBase + val));
        }
      }
    }
  }

  if (!hasBuildId) {
    stderr.writeln(
      'FAIL: runner is missing .note.gnu.build-id (NT_GNU_BUILD_ID)',
    );
    failed = true;
  } else {
    print('OK: runner has .note.gnu.build-id (NT_GNU_BUILD_ID)');
  }

  if (rpaths.isNotEmpty) {
    stderr.writeln('FAIL: runner has unexpected DT_RPATH: $rpaths');
    failed = true;
  }

  if (runpaths.length != 1 || runpaths.single != r'$ORIGIN/lib') {
    stderr.writeln(
      'FAIL: runner DT_RUNPATH is $runpaths, expected [\$ORIGIN/lib]',
    );
    failed = true;
  } else {
    print(r'OK: runner DT_RUNPATH is $ORIGIN/lib');
  }

  return !failed;
}

bool _hasGnuBuildIdNote(Uint8List bytes, ByteData data, int offset, int size) {
  var cursor = offset;
  final end = offset + size;
  while (cursor + 12 <= end) {
    final namesz = data.getUint32(cursor, Endian.little);
    final descsz = data.getUint32(cursor + 4, Endian.little);
    final type = data.getUint32(cursor + 8, Endian.little);
    final nameStart = cursor + 12;
    final alignedNamesz = (namesz + 3) & ~3;
    final alignedDescsz = (descsz + 3) & ~3;
    if (nameStart + alignedNamesz + alignedDescsz > end) break;
    final name = String.fromCharCodes(
      bytes.sublist(nameStart, nameStart + namesz),
    );
    // NT_GNU_BUILD_ID = 3, owner "GNU\0", 20-byte SHA-1 digest.
    if (type == 3 && name == 'GNU\x00' && descsz == 20) {
      return true;
    }
    cursor = nameStart + alignedNamesz + alignedDescsz;
  }
  return false;
}

String _cString(Uint8List bytes, int offset) {
  final end = bytes.indexOf(0, offset);
  return String.fromCharCodes(bytes.sublist(offset, end < 0 ? null : end));
}

void _listTree(Directory dir, String indent) {
  if (!dir.existsSync()) return;
  final entries = dir.listSync()..sort((a, b) => a.path.compareTo(b.path));
  for (final entry in entries) {
    final name = entry.path.split('/').last;
    if (entry is Directory) {
      stderr.writeln('$indent$name/');
      _listTree(entry, '$indent  ');
    } else if (entry is File) {
      stderr.writeln('$indent$name (${entry.lengthSync()} bytes)');
    }
  }
}
