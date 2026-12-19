/// Verifies `flutter_symbols_archive` execution: reproducible archive output,
/// `manifest.json` metadata + ELF build ID, and conflicting-arch failure.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

Map<String, Uint8List> _readZipEntries(Uint8List zip, String path) {
  final data = ByteData.sublistView(zip);
  var eocd = -1;
  for (int i = zip.length - 22; i >= 0; i--) {
    if (data.getUint32(i, Endian.little) == 0x06054b50 &&
        i + 22 + data.getUint16(i + 20, Endian.little) == zip.length) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) {
    throw FormatException('Missing EOCD in $path');
  }
  final int count = data.getUint16(eocd + 10, Endian.little);
  int cursor = data.getUint32(eocd + 16, Endian.little);
  final entries = <String, Uint8List>{};
  for (var i = 0; i < count; i++) {
    final int nameLen = data.getUint16(cursor + 28, Endian.little);
    final String name = utf8.decode(
      zip.sublist(cursor + 46, cursor + 46 + nameLen),
    );
    final int method = data.getUint16(cursor + 10, Endian.little);
    final int compressed = data.getUint32(cursor + 20, Endian.little);
    final int local = data.getUint32(cursor + 42, Endian.little);
    final int start =
        local +
        30 +
        data.getUint16(local + 26, Endian.little) +
        data.getUint16(local + 28, Endian.little);
    final raw = Uint8List.sublistView(zip, start, start + compressed);
    entries[name] = method == 0
        ? raw
        : Uint8List.fromList(ZLibCodec(raw: true).decode(raw));
    cursor +=
        46 +
        nameLen +
        data.getUint16(cursor + 30, Endian.little) +
        data.getUint16(cursor + 32, Endian.little);
  }
  return entries;
}

String _readElfBuildId(Uint8List elf, String path) {
  final is64 = elf[4] == 2;
  final data = ByteData.sublistView(elf);
  int readUint(int off) => is64
      ? data.getUint64(off, Endian.little)
      : data.getUint32(off, Endian.little);
  final int shOff = readUint(is64 ? 0x28 : 0x20);
  final int shEntSize = data.getUint16(is64 ? 0x3a : 0x2e, Endian.little);
  final int shNum = data.getUint16(is64 ? 0x3c : 0x30, Endian.little);
  for (var i = 0; i < shNum; i++) {
    final int hdr = shOff + i * shEntSize;
    if (data.getUint32(hdr + 4, Endian.little) != 7) continue;
    final int secOff = readUint(hdr + (is64 ? 0x18 : 0x10));
    final int secSize = readUint(hdr + (is64 ? 0x20 : 0x14));
    var cursor = secOff;
    final int end = secOff + secSize;
    while (cursor + 12 <= end) {
      final int namesz = data.getUint32(cursor, Endian.little);
      final int descsz = data.getUint32(cursor + 4, Endian.little);
      final int type = data.getUint32(cursor + 8, Endian.little);
      final int nameStart = cursor + 12;
      final int alignedName = (namesz + 3) & ~3;
      final int alignedDesc = (descsz + 3) & ~3;
      if (nameStart + alignedName + alignedDesc > end) break;
      final name = String.fromCharCodes(
        elf.sublist(nameStart, nameStart + namesz),
      );
      if (type == 3 && (name == 'GNU\x00' || name == 'GNU') && descsz > 0) {
        final int descStart = nameStart + alignedName;
        return <String>[
          for (var j = 0; j < descsz; j++)
            elf[descStart + j].toRadixString(16).padLeft(2, '0'),
        ].join();
      }
      cursor = nameStart + alignedName + alignedDesc;
    }
  }
  throw FormatException('Missing .note.gnu.build-id in $path');
}

void main() {
  test('two builds with different input order produce identical zip bytes', () {
    final runfiles = Runfiles.create();
    final String pathA = runfiles.rlocation(
      Platform.environment['ARCHIVE_A'] ?? '',
    );
    final String pathB = runfiles.rlocation(
      Platform.environment['ARCHIVE_B'] ?? '',
    );
    final Uint8List bytesA = File(pathA).readAsBytesSync();
    final Uint8List bytesB = File(pathB).readAsBytesSync();
    expect(bytesA, equals(bytesB));

    final Map<String, Uint8List> entries = _readZipEntries(bytesA, pathA);
    expect(
      entries.keys.toList(),
      equals(<String>[
        'android-arm/app.android-arm.symbols',
        'android-arm/obfuscation_map.json',
        'android-arm64/app.android-arm64.symbols',
        'android-arm64/obfuscation_map.json',
        'android-x64/app.android-x64.symbols',
        'android-x64/obfuscation_map.json',
        'linux-x64/app.linux-x64.symbols',
        'linux-x64/obfuscation_map.json',
        'manifest.json',
      ]),
    );

    final manifest = jsonDecode(
      utf8.decode(entries['manifest.json']!),
    ) as Map<String, Object?>;
    expect(manifest['app'], 'aot_demo');
    expect(manifest['version'], '3.1.4');
    expect(manifest['build_number'], '77');
    final symbols = manifest['symbols']! as List<Object?>;
    expect(symbols.length, 4);

    final byOsArch = <String, Map<String, Object?>>{
      for (final raw in symbols)
        if (raw is Map<String, Object?>) '${raw['os']}-${raw['arch']}': raw,
    };

    for (final osArch in <String>[
      'android-arm',
      'android-arm64',
      'android-x64',
      'linux-x64',
    ]) {
      final Map<String, Object?> entry = byOsArch[osArch]!;
      expect(entry['file'], '$osArch/app.$osArch.symbols');
      expect(entry['build_id'], matches(RegExp(r'^[0-9a-f]+$')));
      expect(entry['sha256'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(entry['obfuscation_map'], '$osArch/obfuscation_map.json');
    }

    for (final pair in <(String, String)>[
      ('android-arm', 'ANDROID_ARM_SO'),
      ('android-arm64', 'ANDROID_ARM64_SO'),
      ('android-x64', 'ANDROID_X64_SO'),
    ]) {
      final String soPath = runfiles.rlocation(
        Platform.environment[pair.$2] ?? '',
      );
      final String libBuildId = _readElfBuildId(
        File(soPath).readAsBytesSync(),
        soPath,
      );
      expect(byOsArch[pair.$1]!['build_id'], equals(libBuildId));
    }
  });

  test('conflicting inputs for same <os>-<arch> fail naming both labels', () {
    final runfiles = Runfiles.create();
    final String toolPath = runfiles.rlocation(
      Platform.environment['SYMBOLS_ARCHIVE_TOOL'] ?? '',
    );
    final String realSymbolsPath = runfiles.rlocation(
      Platform.environment['REAL_SYMBOLS'] ?? '',
    );
    final Directory tmp = Directory.systemTemp.createTempSync('sym_conflict_');
    try {
      final Uint8List realBytes = File(realSymbolsPath).readAsBytesSync();
      final mutated = Uint8List.fromList(realBytes);
      mutated[mutated.length - 1] ^= 0xff;
      final otherFile = File('${tmp.path}/other.linux-x64.symbols')
        ..writeAsBytesSync(mutated);
      final outZip = '${tmp.path}/out.zip';
      final specFile = File('${tmp.path}/spec.json')
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'target_label': '//flutter/tests:conflict_archive',
            'output': outZip,
            'app': 'demo',
            'version': '',
            'build_number': '',
            'version_file': '',
            'inputs': <Map<String, String>>[
              <String, String>{
                'label': ':first_linux_symbols',
                'path': realSymbolsPath,
                'basename': 'first.linux-x64.symbols',
              },
              <String, String>{
                'label': ':second_linux_symbols',
                'path': otherFile.path,
                'basename': 'second.linux-x64.symbols',
              },
            ],
          }),
        );

      final ProcessResult res = Process.runSync(toolPath, <String>[
        specFile.path,
      ]);
      expect(res.exitCode, isNonZero);
      expect(
        res.stderr.toString(),
        allOf(
          contains('linux-x64'),
          contains(':first_linux_symbols'),
          contains(':second_linux_symbols'),
        ),
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
