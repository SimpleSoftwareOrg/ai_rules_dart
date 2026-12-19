/// Verifies a release `flutter_application` with `obfuscate` and
/// `split_debug_info` emits `<app>.linux-<arch>.symbols` and
/// `<app>.linux-<arch>.obfuscation_map.json`.
library;

import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

String _linuxPlatformArch() {
  return switch (Abi.current()) {
    Abi.linuxX64 => 'linux-x64',
    Abi.linuxArm64 => 'linux-arm64',
    final other => throw UnsupportedError('Unexpected Linux ABI: $other'),
  };
}

void main() {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }

  final platformArch = _linuxPlatformArch();
  final symbolsName = 'app_flutter_release.$platformArch.symbols';
  final mapName = 'app_flutter_release.$platformArch.obfuscation_map.json';
  final root = '$testSrcDir/$testWorkspace';

  final symbolsFile = File('$root/$symbolsName');
  if (!symbolsFile.existsSync()) {
    stderr.writeln('FAIL: missing split debug info at ${symbolsFile.path}');
    exit(1);
  }
  final symbolsBytes = symbolsFile.readAsBytesSync();
  if (symbolsBytes.length <= 4 ||
      symbolsBytes[0] != 0x7f ||
      symbolsBytes[1] != 0x45 ||
      symbolsBytes[2] != 0x4c ||
      symbolsBytes[3] != 0x46) {
    stderr.writeln(
      'FAIL: ${symbolsFile.path} is not an ELF file '
      '(${symbolsBytes.length} bytes)',
    );
    exit(1);
  }
  stdout.writeln(
    'OK: $symbolsName is an ELF symbols file (${symbolsBytes.length} bytes)',
  );

  final mapFile = File('$root/$mapName');
  if (!mapFile.existsSync()) {
    stderr.writeln('FAIL: missing obfuscation map at ${mapFile.path}');
    exit(1);
  }
  final Object? decoded = jsonDecode(mapFile.readAsStringSync());
  if (decoded is! List<Object?> || !decoded.contains('MyApp')) {
    stderr.writeln(
      'FAIL: $mapName does not contain MyApp (${decoded.runtimeType})',
    );
    exit(1);
  }
  stdout.writeln(
    'OK: $mapName is an obfuscation map with ${decoded.length} entries',
  );
}
