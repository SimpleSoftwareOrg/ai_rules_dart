/// Verifies `flutter_symbols_archive` on a multi-ABI Android release bundle:
///
/// * one `.symbols` file and `.obfuscation_map.json` per ABI (`android-arm`,
///   `android-arm64`, `android-x64`);
/// * each `build_id` in `manifest.json` equals the `.note.gnu.build-id` of the
///   shipped `base/lib/<abi>/libapp.so` inside the app bundle.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'android_artifact_reader.dart';

String _readElfBuildId(Uint8List elf, String path) {
  if (elf.length < 52 ||
      elf[0] != 0x7f ||
      elf[1] != 0x45 ||
      elf[2] != 0x4c ||
      elf[3] != 0x46) {
    throw FormatException('$path is not an ELF file');
  }
  final is64 = elf[4] == 2;
  if (!is64 && elf[4] != 1) {
    throw FormatException('$path has unsupported ELF class ${elf[4]}');
  }
  if (elf[5] != 1) {
    throw FormatException('$path is not little-endian ELF');
  }
  final data = ByteData.sublistView(elf);
  int readUint(int off) => is64
      ? data.getUint64(off, Endian.little)
      : data.getUint32(off, Endian.little);

  final shOff = readUint(is64 ? 0x28 : 0x20);
  final shEntSize = data.getUint16(is64 ? 0x3a : 0x2e, Endian.little);
  final shNum = data.getUint16(is64 ? 0x3c : 0x30, Endian.little);
  for (var i = 0; i < shNum; i++) {
    final hdr = shOff + i * shEntSize;
    final shType = data.getUint32(hdr + 4, Endian.little);
    if (shType != 7) continue;
    final secOff = readUint(hdr + (is64 ? 0x18 : 0x10));
    final secSize = readUint(hdr + (is64 ? 0x20 : 0x14));
    var cursor = secOff;
    final end = secOff + secSize;
    while (cursor + 12 <= end) {
      final namesz = data.getUint32(cursor, Endian.little);
      final descsz = data.getUint32(cursor + 4, Endian.little);
      final type = data.getUint32(cursor + 8, Endian.little);
      final nameStart = cursor + 12;
      final alignedName = (namesz + 3) & ~3;
      final alignedDesc = (descsz + 3) & ~3;
      if (nameStart + alignedName + alignedDesc > end) break;
      final name = String.fromCharCodes(
        elf.sublist(nameStart, nameStart + namesz),
      );
      if (type == 3 && (name == 'GNU\x00' || name == 'GNU') && descsz > 0) {
        final descStart = nameStart + alignedName;
        return [
          for (var j = 0; j < descsz; j++)
            elf[descStart + j].toRadixString(16).padLeft(2, '0'),
        ].join();
      }
      cursor = nameStart + alignedName + alignedDesc;
    }
  }
  throw FormatException('$path lacks .note.gnu.build-id');
}

void main() {
  final srcDir = Platform.environment['TEST_SRCDIR'];
  final workspace = Platform.environment['TEST_WORKSPACE'];
  if (srcDir == null || workspace == null) {
    stderr.writeln('FAIL: missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final root = '$srcDir/$workspace';

  final archiveFile = File('$root/app_release_symbols_archive.zip');
  final aabFile = File('$root/app_release_multi_bundle.aab');
  final archiveEntries = readZipEntries(
    archiveFile.readAsBytesSync(),
    archiveFile.path,
  );
  final aabEntries = readZipEntries(aabFile.readAsBytesSync(), aabFile.path);

  final manifestRaw = archiveEntries['manifest.json'];
  if (manifestRaw == null) {
    stderr.writeln('FAIL: archive missing manifest.json');
    exit(1);
  }
  final manifest = jsonDecode(utf8.decode(manifestRaw));
  if (manifest is! Map<String, Object?>) {
    stderr.writeln(
      'FAIL: manifest.json is not a JSON object: ${manifest.runtimeType}',
    );
    exit(1);
  }
  if (manifest['app'] != 'android_example') {
    stderr.writeln('FAIL: unexpected manifest app: ${manifest['app']}');
    exit(1);
  }

  final symbols = manifest['symbols'];
  if (symbols is! List<Object?>) {
    stderr.writeln(
      'FAIL: manifest symbols is not a list: ${symbols.runtimeType}',
    );
    exit(1);
  }
  if (symbols.length != 3) {
    stderr.writeln('FAIL: expected 3 ABI entries, found ${symbols.length}');
    exit(1);
  }

  const abiToLib = <String, String>{
    'android-arm': 'base/lib/armeabi-v7a/libapp.so',
    'android-arm64': 'base/lib/arm64-v8a/libapp.so',
    'android-x64': 'base/lib/x86_64/libapp.so',
  };

  for (final rawEntry in symbols) {
    if (rawEntry is! Map<String, Object?>) {
      stderr.writeln(
        'FAIL: manifest symbol entry is not a JSON object: $rawEntry',
      );
      exit(1);
    }
    final entry = rawEntry;
    final osArch = '${entry['os']}-${entry['arch']}';
    final expectedPath = '$osArch/app.$osArch.symbols';
    final expectedMap = '$osArch/obfuscation_map.json';
    if (entry['file'] != expectedPath ||
        !archiveEntries.containsKey(expectedPath) ||
        !archiveEntries.containsKey(expectedMap)) {
      stderr.writeln('FAIL: incomplete archive layout for $osArch: $entry');
      exit(1);
    }

    final aabLibPath = abiToLib[osArch];
    if (aabLibPath == null) {
      stderr.writeln('FAIL: unexpected os-arch in manifest: $osArch');
      exit(1);
    }
    final aabLibBytes = aabEntries[aabLibPath];
    if (aabLibBytes == null) {
      stderr.writeln('FAIL: missing $aabLibPath in ${aabFile.path}');
      exit(1);
    }
    final libBuildId = _readElfBuildId(aabLibBytes, aabLibPath);
    if (entry['build_id'] != libBuildId) {
      stderr.writeln(
        'FAIL: $osArch build_id mismatch: manifest=${entry['build_id']} vs '
        '$aabLibPath=$libBuildId',
      );
      exit(1);
    }
    stdout.writeln('OK: $osArch matches $aabLibPath build_id=$libBuildId');
  }

  stdout.writeln(
    'PASS: multi-ABI symbols archive matches all 3 Android libapp.so build IDs',
  );
}
