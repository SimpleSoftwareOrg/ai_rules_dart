import 'dart:convert';
import 'dart:io';

Directory _findRunfilesRoot() {
  for (final key in ['TEST_SRCDIR', 'RUNFILES_DIR', 'JAVA_RUNFILES']) {
    final val = Platform.environment[key];
    if (val != null && val.isNotEmpty) {
      final dir = Directory(val);
      if (dir.existsSync()) return dir;
    }
  }
  return Directory.current;
}

Map<String, File> _findSoByAbi(Directory root) {
  final found = <String, File>{};
  for (final entity in root.listSync(recursive: true, followLinks: true)) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.isEmpty
        ? ''
        : entity.uri.pathSegments.last;
    if (name != 'libgreeter.so') continue;
    final parent = entity.parent.uri.pathSegments
        .where((s) => s.isNotEmpty)
        .lastOrNull ??
        '';
    if (parent.endsWith('_arm64_v8a')) {
      found['arm64-v8a'] = entity;
    } else if (parent.endsWith('_x86_64')) {
      found['x86_64'] = entity;
    }
  }
  return found;
}

void _verifyElf(File so, int expectedMachine, String abi) {
  final bytes = so.readAsBytesSync();
  if (bytes.length < 64 ||
      bytes[0] != 0x7f ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4c ||
      bytes[3] != 0x46) {
    throw StateError('$abi output is not a valid ELF file: ${so.path}');
  }
  final machine = bytes[18] | (bytes[19] << 8);
  if (machine != expectedMachine) {
    throw StateError(
      '$abi expected ELF e_machine $expectedMachine, got $machine in ${so.path}',
    );
  }
  final text = latin1.decode(bytes);
  for (final forbidden in ['execroot/', 'rdf_cmake_']) {
    if (text.contains(forbidden)) {
      throw StateError(
        '$abi leaked build path marker "$forbidden" in ${so.path}',
      );
    }
  }
  if (!text.contains('greeter.cpp')) {
    throw StateError(
      '$abi missing expected source basename greeter.cpp in ${so.path}',
    );
  }
}

void main() {
  final root = _findRunfilesRoot();
  final found = _findSoByAbi(root);
  if (!found.containsKey('arm64-v8a') || !found.containsKey('x86_64')) {
    throw StateError(
      'Expected arm64-v8a and x86_64 libgreeter.so, found: $found',
    );
  }
  _verifyElf(found['arm64-v8a']!, 183, 'arm64-v8a');
  _verifyElf(found['x86_64']!, 62, 'x86_64');
  stdout.writeln('Verified CMake .so outputs for arm64-v8a and x86_64.');
}
