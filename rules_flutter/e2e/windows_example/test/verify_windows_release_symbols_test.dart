/// Verifies `:app_release_symbols` and forwarded output groups for
/// `flutter_windows_app` built with `obfuscate = True` and
/// `split_debug_info = True`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

bool _hasBytes(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty) return true;
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    var hit = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        hit = false;
        break;
      }
    }
    if (hit) return true;
  }
  return false;
}

String _cString(Uint8List bytes, int offset) {
  final end = bytes.indexOf(0, offset);
  return String.fromCharCodes(bytes.sublist(offset, end < 0 ? null : end));
}

({String? buildId, Set<String> sectionNames}) _inspectElf(
  Uint8List bytes,
  String path,
) {
  if (bytes.length < 64 ||
      bytes[0] != 0x7f ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4c ||
      bytes[3] != 0x46) {
    throw FormatException('$path is not an ELF file (${bytes.length} bytes)');
  }
  if (bytes[4] != 2 || bytes[5] != 1) {
    throw FormatException('$path is not a 64-bit little-endian ELF');
  }

  final data = ByteData.sublistView(bytes);
  final shOff = data.getUint64(0x28, Endian.little);
  final shEntSize = data.getUint16(0x3a, Endian.little);
  final shNum = data.getUint16(0x3c, Endian.little);
  final shStrNdx = data.getUint16(0x3e, Endian.little);
  if (shOff + shEntSize * shNum > bytes.length || shStrNdx >= shNum) {
    throw FormatException('$path ELF section table out of bounds');
  }

  int shField(int index, int offset, {int width = 8}) {
    final at = shOff + shEntSize * index + offset;
    return width == 4
        ? data.getUint32(at, Endian.little)
        : data.getUint64(at, Endian.little);
  }

  final shStrOffset = shField(shStrNdx, 0x18);
  String? buildId;
  final sectionNames = <String>{};

  for (var i = 0; i < shNum; i++) {
    final name = _cString(bytes, shStrOffset + shField(i, 0, width: 4));
    sectionNames.add(name);
    final shType = shField(i, 4, width: 4);
    final secOffset = shField(i, 0x18);
    final secSize = shField(i, 0x20);
    if (shType == 7 && buildId == null && secOffset + secSize <= bytes.length) {
      buildId = _readGnuBuildIdNote(bytes, data, secOffset, secSize);
    }
  }
  return (buildId: buildId, sectionNames: sectionNames);
}

String? _readGnuBuildIdNote(
  Uint8List bytes,
  ByteData data,
  int offset,
  int size,
) {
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
    if (type == 3 && name == 'GNU\x00' && descsz > 0) {
      final descStart = nameStart + alignedNamesz;
      return <String>[
        for (var j = 0; j < descsz; j++)
          bytes[descStart + j].toRadixString(16).padLeft(2, '0'),
      ].join();
    }
    cursor = nameStart + alignedNamesz + alignedDescsz;
  }
  return null;
}

void main() {
  final runfiles = Runfiles.create();
  final bundleRloc = Platform.environment['RELEASE_APP_BUNDLE'] ?? '';
  final bundlePath = runfiles.rlocation(bundleRloc);
  final symRlocs = (Platform.environment['RELEASE_SYMBOLS'] ?? '')
      .split(' ')
      .where((s) => s.isNotEmpty)
      .toList();
  final debugRlocs = (Platform.environment['RELEASE_DEBUG_INFO'] ?? '')
      .split(' ')
      .where((s) => s.isNotEmpty)
      .toList();
  final mapRlocs = (Platform.environment['RELEASE_OBFUSCATION_MAP'] ?? '')
      .split(' ')
      .where((s) => s.isNotEmpty)
      .toList();

  final symRloc = symRlocs.cast<String?>().firstWhere(
    (r) => r!.endsWith('.symbols'),
    orElse: () => null,
  );
  final mapRloc = symRlocs.cast<String?>().firstWhere(
    (r) => r!.endsWith('.obfuscation_map.json'),
    orElse: () => null,
  );
  if (symRloc == null || mapRloc == null) {
    stderr.writeln(
      'FAIL: :app_release_symbols missing expected files: $symRlocs',
    );
    exit(1);
  }
  if (debugRlocs.length != 1 || mapRlocs.length != 1) {
    stderr.writeln(
      'FAIL: forwarded output groups missing: debug=$debugRlocs map=$mapRlocs',
    );
    exit(1);
  }

  final symbolsFile = File(runfiles.rlocation(symRloc));
  final mapFile = File(runfiles.rlocation(mapRloc));
  final aotFile = File('$bundlePath/data/app.so');
  for (final f in <File>[symbolsFile, mapFile, aotFile]) {
    if (!f.existsSync()) {
      stderr.writeln('FAIL: missing expected artifact ${f.path}');
      exit(1);
    }
  }

  final symbolsBytes = symbolsFile.readAsBytesSync();
  final aotBytes = aotFile.readAsBytesSync();
  final symElf = _inspectElf(symbolsBytes, symbolsFile.path);
  final aotElf = _inspectElf(aotBytes, aotFile.path);

  if (symElf.buildId == null ||
      aotElf.buildId == null ||
      symElf.buildId != aotElf.buildId) {
    stderr.writeln(
      'FAIL: build-id mismatch: data/app.so=${aotElf.buildId} vs '
      'symbols=${symElf.buildId}',
    );
    exit(1);
  }
  stdout.writeln('OK: build-id matches (${symElf.buildId})');

  if (!symElf.sectionNames.contains('.debug_info') ||
      !symElf.sectionNames.contains('.debug_line')) {
    stderr.writeln(
      'FAIL: symbols file missing DWARF sections: ${symElf.sectionNames}',
    );
    exit(1);
  }
  stdout.writeln('OK: symbols file carries .debug_info and .debug_line');

  if (_hasBytes(aotBytes, utf8.encode('MyApp'))) {
    stderr.writeln(
      'FAIL: shipped data/app.so still contains unobfuscated MyApp',
    );
    exit(1);
  }
  stdout.writeln('OK: shipped data/app.so hides unobfuscated MyApp');

  final Object? decoded = jsonDecode(mapFile.readAsStringSync());
  if (decoded is! List<Object?> || !decoded.contains('MyApp')) {
    stderr.writeln(
      'FAIL: obfuscation map does not contain MyApp (${decoded.runtimeType})',
    );
    exit(1);
  }
  stdout.writeln(
    'OK: obfuscation map has ${decoded.length} entries including MyApp',
  );
}
