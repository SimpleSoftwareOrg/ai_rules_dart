/// Verifies the Linux bundle built with `libsecret-1` and
/// `ayatana-appindicator3-0.1` links dynamically without bundling `.so`s.
library;

// This test prints verification diagnostics to the test log.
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

  final bundlePath =
      '$testSrcDir/$testWorkspace/pkg_config_probe/probe_linux_app/probe_linux_app';
  final runnerPath = '$bundlePath/probe_linux_app';
  final libDir = Directory('$bundlePath/lib');
  if (!File(runnerPath).existsSync() || !libDir.existsSync()) {
    stderr.writeln('Missing bundle runner or lib dir under $bundlePath');
    exit(1);
  }

  final elf = _inspectElf(runnerPath);
  var failed = false;

  for (final expectedNeeded in const <String>[
    'libsecret-1.so.0',
    'libayatana-appindicator3.so.1',
  ]) {
    if (!elf.needed.contains(expectedNeeded)) {
      stderr.writeln(
        'FAIL: DT_NEEDED missing $expectedNeeded (got ${elf.needed})',
      );
      failed = true;
    } else {
      print('OK: DT_NEEDED contains $expectedNeeded');
    }
  }

  if (elf.runpaths.length != 1 || elf.runpaths.single != r'$ORIGIN/lib') {
    stderr.writeln(
      'FAIL: DT_RUNPATH is ${elf.runpaths}, expected [\$ORIGIN/lib]',
    );
    failed = true;
  } else {
    print(r'OK: DT_RUNPATH is $ORIGIN/lib');
  }

  final bundledSoNames =
      libDir.listSync().map((e) => e.path.split('/').last).toList()..sort();
  for (final forbiddenPrefix in const <String>[
    'libsecret-1',
    'libayatana-appindicator3',
    'libayatana-indicator3',
    'libdbusmenu-glib',
  ]) {
    if (bundledSoNames.any((n) => n.startsWith(forbiddenPrefix))) {
      stderr.writeln(
        'FAIL: system library $forbiddenPrefix* was copied into bundle lib/: '
        '$bundledSoNames',
      );
      failed = true;
    }
  }
  if (!failed) {
    print('OK: bundle lib/ does not copy system .so files ($bundledSoNames)');
  } else {
    exit(1);
  }
}

({List<String> needed, List<String> runpaths}) _inspectElf(String path) {
  final bytes = File(path).readAsBytesSync();
  final data = ByteData.sublistView(bytes);
  final shOff = data.getUint64(0x28, Endian.little);
  final shEntSize = data.getUint16(0x3a, Endian.little);
  final shNum = data.getUint16(0x3c, Endian.little);

  int shField(int index, int offset, {int width = 8}) {
    final at = shOff + shEntSize * index + offset;
    return width == 4
        ? data.getUint32(at, Endian.little)
        : data.getUint64(at, Endian.little);
  }

  final needed = <String>[];
  final runpaths = <String>[];
  for (var i = 0; i < shNum; i++) {
    final shType = shField(i, 4, width: 4);
    if (shType != 6) continue;
    final secOffset = shField(i, 0x18);
    final secSize = shField(i, 0x20);
    final strSecIdx = shField(i, 0x28, width: 4);
    final strBase = shField(strSecIdx, 0x18);
    final entSize = shField(i, 0x38);
    final stride = entSize > 0 ? entSize : 16;
    for (var off = 0; off + 16 <= secSize; off += stride) {
      final tag = data.getInt64(secOffset + off, Endian.little);
      if (tag == 0) break;
      final val = data.getUint64(secOffset + off + 8, Endian.little);
      if (tag == 1) {
        needed.add(_cString(bytes, strBase + val));
      } else if (tag == 29) {
        runpaths.add(_cString(bytes, strBase + val));
      }
    }
  }
  return (needed: needed, runpaths: runpaths);
}

String _cString(Uint8List bytes, int offset) {
  final end = bytes.indexOf(0, offset);
  return String.fromCharCodes(bytes.sublist(offset, end < 0 ? null : end));
}
