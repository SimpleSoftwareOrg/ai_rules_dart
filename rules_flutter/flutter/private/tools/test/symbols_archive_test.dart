/// Unit tests for pure-Dart build ID reading and reproducible symbol archive
/// assembly in `symbols_archive.dart`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../macho_constants.dart';
import '../macho_fat.dart';
import '../sha256.dart';
import '../symbols_archive.dart';
import '../zip_reader.dart';
import '../zip_writer.dart';

Uint8List _buildGnuBuildIdNote(List<int> buildIdBytes, Endian endian) {
  const name = <int>[0x47, 0x4e, 0x55, 0x00]; // "GNU\0"
  final int alignedDesc = (buildIdBytes.length + 3) & ~3;
  final buf = Uint8List(12 + 4 + alignedDesc);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, name.length, endian);
  bd.setUint32(4, buildIdBytes.length, endian);
  bd.setUint32(8, 3, endian); // NT_GNU_BUILD_ID
  buf.setRange(12, 16, name);
  buf.setRange(16, 16 + buildIdBytes.length, buildIdBytes);
  return buf;
}

void _writeElfUint(
  ByteData bd,
  int offset,
  int value,
  Endian endian,
  bool is64,
) {
  if (!is64) {
    bd.setUint32(offset, value, endian);
    return;
  }
  if (endian == Endian.little) {
    bd.setUint32(offset, value & 0xffffffff, Endian.little);
    bd.setUint32(
      offset + 4,
      (value ~/ 0x100000000) & 0xffffffff,
      Endian.little,
    );
  } else {
    bd.setUint32(offset, (value ~/ 0x100000000) & 0xffffffff);
    bd.setUint32(offset + 4, value & 0xffffffff);
  }
}

Uint8List _buildMinimalElf({
  required bool is64,
  required Endian endian,
  required List<int>? buildIdBytes,
  bool sectionlessPtNoteOnly = false,
}) {
  final ehdrSize = is64 ? 64 : 52;
  final phSize = is64 ? 56 : 32;
  final shSize = is64 ? 64 : 40;
  final Uint8List note = buildIdBytes != null
      ? _buildGnuBuildIdNote(buildIdBytes, endian)
      : Uint8List(0);
  final shstrtab = Uint8List.fromList(
    utf8.encode('\x00.shstrtab\x00.note.gnu.build-id\x00'),
  );

  final phOff = sectionlessPtNoteOnly ? ehdrSize : 0;
  final int noteOff = sectionlessPtNoteOnly ? ehdrSize + phSize : ehdrSize;
  final int shstrOff = noteOff + note.length;
  final int shOff = sectionlessPtNoteOnly ? 0 : shstrOff + shstrtab.length;
  final shNum = sectionlessPtNoteOnly ? 0 : (buildIdBytes != null ? 3 : 2);
  final int totalSize = sectionlessPtNoteOnly
      ? noteOff + note.length
      : shOff + shNum * shSize;

  final buf = Uint8List(totalSize);
  final bd = ByteData.sublistView(buf);
  buf[0] = 0x7f;
  buf[1] = 0x45;
  buf[2] = 0x4c;
  buf[3] = 0x46;
  buf[4] = is64 ? 2 : 1;
  buf[5] = endian == Endian.little ? 1 : 2;
  buf[6] = 1; // EV_CURRENT

  bd.setUint16(16, 3, endian); // ET_DYN
  bd.setUint16(18, is64 ? 0xb7 : 0x28, endian);
  bd.setUint32(20, 1, endian);
  _writeElfUint(bd, is64 ? 0x20 : 0x1c, phOff, endian, is64);
  _writeElfUint(bd, is64 ? 0x28 : 0x20, shOff, endian, is64);
  bd.setUint16(is64 ? 0x34 : 0x28, ehdrSize, endian);
  bd.setUint16(is64 ? 0x36 : 0x2a, sectionlessPtNoteOnly ? phSize : 0, endian);
  bd.setUint16(is64 ? 0x38 : 0x2c, sectionlessPtNoteOnly ? 1 : 0, endian);
  bd.setUint16(is64 ? 0x3a : 0x2e, sectionlessPtNoteOnly ? 0 : shSize, endian);
  bd.setUint16(is64 ? 0x3c : 0x30, shNum, endian);
  bd.setUint16(is64 ? 0x3e : 0x32, sectionlessPtNoteOnly ? 0 : 1, endian);

  if (note.isNotEmpty) {
    buf.setRange(noteOff, noteOff + note.length, note);
  }

  if (sectionlessPtNoteOnly) {
    bd.setUint32(phOff, 4, endian); // PT_NOTE
    _writeElfUint(bd, phOff + (is64 ? 8 : 4), noteOff, endian, is64);
    _writeElfUint(bd, phOff + (is64 ? 32 : 16), note.length, endian, is64);
    _writeElfUint(bd, phOff + (is64 ? 40 : 20), note.length, endian, is64);
    return buf;
  }

  buf.setRange(shstrOff, shstrOff + shstrtab.length, shstrtab);

  // Section 1: .shstrtab
  final int sh1 = shOff + shSize;
  bd.setUint32(sh1, 1, endian);
  bd.setUint32(sh1 + 4, 3, endian); // SHT_STRTAB
  _writeElfUint(bd, sh1 + (is64 ? 0x18 : 0x10), shstrOff, endian, is64);
  _writeElfUint(bd, sh1 + (is64 ? 0x20 : 0x14), shstrtab.length, endian, is64);

  if (buildIdBytes != null) {
    // Section 2: .note.gnu.build-id
    final int sh2 = shOff + 2 * shSize;
    bd.setUint32(sh2, 11, endian);
    bd.setUint32(sh2 + 4, 7, endian); // SHT_NOTE
    _writeElfUint(bd, sh2 + (is64 ? 0x18 : 0x10), noteOff, endian, is64);
    _writeElfUint(bd, sh2 + (is64 ? 0x20 : 0x14), note.length, endian, is64);
  }
  return buf;
}

Uint8List _buildMinimalMachO({
  required bool is64,
  required Endian endian,
  required List<int>? uuidBytes,
  int cpuType = cpuTypeArm64,
}) {
  final headerSize = is64 ? 32 : 28;
  final cmdSize = uuidBytes != null ? 24 : 0;
  final buf = Uint8List(headerSize + cmdSize);
  final bd = ByteData.sublistView(buf);
  bd.setUint32(0, is64 ? mhMagic64 : mhMagic32, endian);
  bd.setUint32(4, cpuType, endian);
  bd.setUint32(8, 0, endian);
  bd.setUint32(12, mhDylib, endian);
  bd.setUint32(16, uuidBytes != null ? 1 : 0, endian);
  bd.setUint32(20, cmdSize, endian);
  bd.setUint32(24, 0, endian);
  if (uuidBytes != null) {
    bd.setUint32(headerSize, lcUuid, endian);
    bd.setUint32(headerSize + 4, 24, endian);
    buf.setRange(headerSize + 8, headerSize + 24, uuidBytes);
  }
  return buf;
}

void main() {
  group('readBuildId ELF', () {
    const sampleId = <int>[
      0x01,
      0x23,
      0x45,
      0x67,
      0x89,
      0xab,
      0xcd,
      0xef,
      0x10,
      0x20,
      0x30,
      0x40,
      0x50,
      0x60,
      0x70,
      0x80,
    ];
    const expectedHex = '0123456789abcdef1020304050607080';

    test('parses 64-bit little-endian ELF .note.gnu.build-id', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: sampleId,
      );
      expect(readBuildId(bytes, 'test.linux-x64.symbols'), expectedHex);
    });

    test('parses 64-bit big-endian ELF .note.gnu.build-id', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: true,
        endian: Endian.big,
        buildIdBytes: sampleId,
      );
      expect(readBuildId(bytes, 'test.elf64be'), expectedHex);
    });

    test('parses 32-bit little-endian ELF .note.gnu.build-id', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: false,
        endian: Endian.little,
        buildIdBytes: sampleId,
      );
      expect(readBuildId(bytes, 'test.android-arm.symbols'), expectedHex);
    });

    test('parses 32-bit big-endian ELF .note.gnu.build-id', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: false,
        endian: Endian.big,
        buildIdBytes: sampleId,
      );
      expect(readBuildId(bytes, 'test.elf32be'), expectedHex);
    });

    test('falls back to PT_NOTE when section headers are absent', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: sampleId,
        sectionlessPtNoteOnly: true,
      );
      expect(readBuildId(bytes, 'stripped.symbols'), expectedHex);
    });

    test('fails cleanly when ELF lacks .note.gnu.build-id', () {
      final Uint8List bytes = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: null,
      );
      expect(
        () => readBuildId(bytes, 'missing_note.symbols'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('missing_note.symbols'),
              contains('.note.gnu.build-id'),
            ),
          ),
        ),
      );
    });
  });

  group('readBuildId Mach-O', () {
    const sampleUuid = <int>[
      0xaa,
      0xbb,
      0xcc,
      0xdd,
      0x11,
      0x22,
      0x33,
      0x44,
      0x55,
      0x66,
      0x77,
      0x88,
      0x99,
      0x00,
      0xee,
      0xff,
    ];
    const expectedUuidHex = 'aabbccdd11223344556677889900eeff';

    test('parses 64-bit little-endian Mach-O LC_UUID', () {
      final Uint8List bytes = _buildMinimalMachO(
        is64: true,
        endian: Endian.little,
        uuidBytes: sampleUuid,
      );
      expect(readBuildId(bytes, 'app.ios-arm64.symbols'), expectedUuidHex);
    });

    test('parses 64-bit big-endian Mach-O LC_UUID', () {
      final Uint8List bytes = _buildMinimalMachO(
        is64: true,
        endian: Endian.big,
        uuidBytes: sampleUuid,
      );
      expect(readBuildId(bytes, 'app.macho64be'), expectedUuidHex);
    });

    test('parses 32-bit little-endian and big-endian Mach-O LC_UUID', () {
      final Uint8List le = _buildMinimalMachO(
        is64: false,
        endian: Endian.little,
        uuidBytes: sampleUuid,
      );
      final Uint8List be = _buildMinimalMachO(
        is64: false,
        endian: Endian.big,
        uuidBytes: sampleUuid,
      );
      expect(readBuildId(le, 'app.ios-armv7.symbols'), expectedUuidHex);
      expect(readBuildId(be, 'app.macho32be'), expectedUuidHex);
    });

    test('extracts matching slice LC_UUID from universal fat Mach-O', () {
      const armUuid = <int>[
        0x11,
        0x11,
        0x11,
        0x11,
        0x22,
        0x22,
        0x33,
        0x33,
        0x44,
        0x44,
        0x55,
        0x55,
        0x66,
        0x66,
        0x77,
        0x77,
      ];
      const x64Uuid = <int>[
        0x99,
        0x99,
        0x99,
        0x99,
        0x88,
        0x88,
        0x77,
        0x77,
        0x66,
        0x66,
        0x55,
        0x55,
        0x44,
        0x44,
        0x33,
        0x33,
      ];
      final Uint8List armSlice = _buildMinimalMachO(
        is64: true,
        endian: Endian.little,
        uuidBytes: armUuid,
      );
      final Uint8List x64Slice = _buildMinimalMachO(
        is64: true,
        endian: Endian.little,
        uuidBytes: x64Uuid,
        cpuType: cpuTypeX86_64,
      );
      final Uint8List fat = buildFatMachO([
        FatSlice(
          cputype: cpuTypeArm64,
          cpusubtype: cpuSubtypeArm64All,
          bytes: armSlice,
        ),
        FatSlice(
          cputype: cpuTypeX86_64,
          cpusubtype: cpuSubtypeX86_64All,
          bytes: x64Slice,
        ),
      ]);
      expect(
        readBuildId(fat, 'universal.symbols', expectedArch: 'x86_64'),
        toHex(x64Uuid),
      );
      expect(
        readBuildId(fat, 'universal.symbols', expectedArch: 'arm64'),
        toHex(armUuid),
      );
    });

    test('fails cleanly when Mach-O lacks LC_UUID', () {
      final Uint8List bytes = _buildMinimalMachO(
        is64: true,
        endian: Endian.little,
        uuidBytes: null,
      );
      expect(
        () => readBuildId(bytes, 'no_uuid.symbols'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('no_uuid.symbols'), contains('LC_UUID')),
          ),
        ),
      );
    });

    test('detects format by magic bytes regardless of filename', () {
      final Uint8List elf = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final Uint8List macho = _buildMinimalMachO(
        is64: true,
        endian: Endian.little,
        uuidBytes: sampleUuid,
      );
      expect(readBuildId(elf, 'weird.ios-arm64.symbols'), '01020304');
      expect(readBuildId(macho, 'weird.linux-x64.symbols'), expectedUuidHex);
    });

    test('rejects unrecognized binary magic', () {
      expect(
        () => readBuildId(Uint8List.fromList(<int>[1, 2, 3, 4, 5]), 'bad.bin'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('bad.bin'),
          ),
        ),
      );
    });
  });

  group('parseSymbolInputName', () {
    test('parses symbols and obfuscation maps including dotted app names', () {
      final ParsedSymbolName sym = parseSymbolInputName(
        'my.app.release.android-arm64.symbols',
      );
      expect(sym.kind, SymbolFileKind.symbols);
      expect(sym.osArch, 'android-arm64');
      expect(sym.os, 'android');
      expect(sym.arch, 'arm64');

      final ParsedSymbolName map = parseSymbolInputName(
        'app_flutter.darwin-x86_64.obfuscation_map.json',
      );
      expect(map.kind, SymbolFileKind.obfuscationMap);
      expect(map.osArch, 'darwin-x86_64');
      expect(map.os, 'darwin');
      expect(map.arch, 'x86_64');
    });
  });

  group('buildSymbolsArchive', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('symbols_archive_test_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    File writeTemp(String name, List<int> bytes) {
      final file = File('${tempDir.path}/$name');
      file.writeAsBytesSync(bytes);
      return file;
    }

    test(
      'writes reproducible archive with ELF + Mach-O build IDs and maps',
      () {
        final Uint8List androidArmBytes = _buildMinimalElf(
          is64: false,
          endian: Endian.little,
          buildIdBytes: const <int>[0x10, 0x20, 0x30, 0x40],
        );
        final Uint8List androidArm64Bytes = _buildMinimalElf(
          is64: true,
          endian: Endian.little,
          buildIdBytes: const <int>[0xaa, 0xbb, 0xcc, 0xdd],
        );
        final Uint8List iosArm64Bytes = _buildMinimalMachO(
          is64: true,
          endian: Endian.little,
          uuidBytes: const <int>[
            0,
            1,
            2,
            3,
            4,
            5,
            6,
            7,
            8,
            9,
            10,
            11,
            12,
            13,
            14,
            15,
          ],
        );
        final mapBytes = Uint8List.fromList(utf8.encode('["MyApp"]'));

        final File fArm = writeTemp(
          'app_flutter.android-arm.symbols',
          androidArmBytes,
        );
        final File fArm64 = writeTemp(
          'app_flutter.android-arm64.symbols',
          androidArm64Bytes,
        );
        final File fMapArm64 = writeTemp(
          'app_flutter.android-arm64.obfuscation_map.json',
          mapBytes,
        );
        final File fIos = writeTemp('app_ios.ios-arm64.symbols', iosArm64Bytes);

        final inputsForward = <SymbolInputSpec>[
          (
            label: ':android_symbols',
            path: fArm.path,
            basename: 'app_flutter.android-arm.symbols',
          ),
          (
            label: ':android_symbols',
            path: fArm64.path,
            basename: 'app_flutter.android-arm64.symbols',
          ),
          (
            label: ':android_symbols',
            path: fMapArm64.path,
            basename: 'app_flutter.android-arm64.obfuscation_map.json',
          ),
          (
            label: ':ios_symbols',
            path: fIos.path,
            basename: 'app_ios.ios-arm64.symbols',
          ),
        ];
        final List<SymbolInputSpec> inputsReversed = inputsForward.reversed
            .toList();

        final Uint8List zipA = buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: inputsForward,
          app: 'my_app',
          version: '1.2.3',
          buildNumber: '45',
        );
        final Uint8List zipB = buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: inputsReversed,
          app: 'my_app',
          version: '1.2.3',
          buildNumber: '45',
        );
        expect(sha256(zipA), sha256(zipB));

        final List<ZipEntry> entries = readZipEntries(zipA);
        expect(
          entries.map((ZipEntry e) => e.path).toList(),
          <String>[
            'android-arm/app.android-arm.symbols',
            'android-arm64/app.android-arm64.symbols',
            'android-arm64/obfuscation_map.json',
            'ios-arm64/app.ios-arm64.symbols',
            'manifest.json',
          ],
        );

        final ZipEntry manifestEntry = entries.last;
        final manifest = jsonDecode(
          utf8.decode(manifestEntry.data),
        ) as Map<String, Object?>;
        expect(manifest['app'], 'my_app');
        expect(manifest['version'], '1.2.3');
        expect(manifest['build_number'], '45');
        final symbols = manifest['symbols']! as List<Object?>;
        expect(symbols.length, 3);

        final e0 = symbols[0]! as Map<String, Object?>;
        expect(e0['file'], 'android-arm/app.android-arm.symbols');
        expect(e0['os'], 'android');
        expect(e0['arch'], 'arm');
        expect(e0['build_id'], '10203040');
        expect(e0['sha256'], toHex(sha256(androidArmBytes)));
        expect(e0.containsKey('obfuscation_map'), isFalse);

        final e1 = symbols[1]! as Map<String, Object?>;
        expect(e1['file'], 'android-arm64/app.android-arm64.symbols');
        expect(e1['os'], 'android');
        expect(e1['arch'], 'arm64');
        expect(e1['build_id'], 'aabbccdd');
        expect(e1['sha256'], toHex(sha256(androidArm64Bytes)));
        expect(e1['obfuscation_map'], 'android-arm64/obfuscation_map.json');
        expect(e1['obfuscation_map_sha256'], toHex(sha256(mapBytes)));

        final e2 = symbols[2]! as Map<String, Object?>;
        expect(e2['file'], 'ios-arm64/app.ios-arm64.symbols');
        expect(e2['os'], 'ios');
        expect(e2['arch'], 'arm64');
        expect(e2['build_id'], '000102030405060708090a0b0c0d0e0f');
        expect(e2['sha256'], toHex(sha256(iosArm64Bytes)));
      },
    );

    test('deduplicates identical files for same <os>-<arch>', () {
      final Uint8List elf = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final File a = writeTemp('a.linux-x64.symbols', elf);
      final File b = writeTemp('b.linux-x64.symbols', elf);

      final Uint8List zip = buildSymbolsArchive(
        targetLabel: '//:symbols',
        inputs: <SymbolInputSpec>[
          (
            label: ':app_a_symbols',
            path: a.path,
            basename: 'a.linux-x64.symbols',
          ),
          (
            label: ':app_b_symbols',
            path: b.path,
            basename: 'b.linux-x64.symbols',
          ),
        ],
      );
      final List<ZipEntry> entries = readZipEntries(zip);
      expect(entries.length, 2);
    });

    test('fails naming both labels on conflicting <os>-<arch> symbols', () {
      final Uint8List elfA = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final Uint8List elfB = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[5, 6, 7, 8],
      );
      final File a = writeTemp('a.linux-x64.symbols', elfA);
      final File b = writeTemp('b.linux-x64.symbols', elfB);

      expect(
        () => buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: <SymbolInputSpec>[
            (
              label: ':linux_a_symbols',
              path: a.path,
              basename: 'a.linux-x64.symbols',
            ),
            (
              label: ':linux_b_symbols',
              path: b.path,
              basename: 'b.linux-x64.symbols',
            ),
          ],
        ),
        throwsA(
          isA<SymbolsArchiveException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('linux-x64'),
              contains(':linux_a_symbols'),
              contains(':linux_b_symbols'),
            ),
          ),
        ),
      );
    });

    test('fails naming both labels on conflicting obfuscation maps', () {
      final Uint8List elf = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final File sym = writeTemp('a.linux-x64.symbols', elf);
      final File mapA = writeTemp(
        'a.linux-x64.obfuscation_map.json',
        utf8.encode('["A"]'),
      );
      final File mapB = writeTemp(
        'b.linux-x64.obfuscation_map.json',
        utf8.encode('["B"]'),
      );

      expect(
        () => buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: <SymbolInputSpec>[
            (
              label: ':linux_a_symbols',
              path: sym.path,
              basename: 'a.linux-x64.symbols',
            ),
            (
              label: ':linux_a_symbols',
              path: mapA.path,
              basename: 'a.linux-x64.obfuscation_map.json',
            ),
            (
              label: ':linux_b_symbols',
              path: mapB.path,
              basename: 'b.linux-x64.obfuscation_map.json',
            ),
          ],
        ),
        throwsA(
          isA<SymbolsArchiveException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('linux-x64'),
              contains(':linux_a_symbols'),
              contains(':linux_b_symbols'),
            ),
          ),
        ),
      );
    });

    test('CLI run reads version_file when explicit version is empty', () {
      final Uint8List elf = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[0xde, 0xad, 0xbe, 0xef],
      );
      final File sym = writeTemp('app.linux-x64.symbols', elf);
      final File versionFile = writeTemp(
        'version.json',
        utf8.encode('{"build_name": "2.4.0", "build_number": "99"}'),
      );
      final outPath = '${tempDir.path}/out.zip';
      final File spec = writeTemp(
        'spec.json',
        utf8.encode(
          jsonEncode(<String, Object?>{
            'target_label': '//:symbols',
            'output': outPath,
            'app': 'demo',
            'version': '',
            'build_number': '',
            'version_file': versionFile.path,
            'inputs': <Map<String, String>>[
              <String, String>{
                'label': ':linux_symbols',
                'path': sym.path,
                'basename': 'app.linux-x64.symbols',
              },
            ],
          }),
        ),
      );

      expect(run(<String>[spec.path]), 0);
      final List<ZipEntry> entries = readZipEntries(
        File(outPath).readAsBytesSync(),
      );
      final manifest = jsonDecode(
        utf8.decode(
          entries.singleWhere((ZipEntry e) => e.path == 'manifest.json').data,
        ),
      ) as Map<String, Object?>;
      expect(manifest['app'], 'demo');
      expect(manifest['version'], '2.4.0');
      expect(manifest['build_number'], '99');
    });

    test('rejects overflowed ELF64 section and program headers cleanly', () {
      // High bit set on e_shoff (0x8000000000000040) must throw FormatException
      // rather than wrapping negative and triggering RangeError.
      final Uint8List highShOff = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final bd1 = ByteData.sublistView(highShOff);
      bd1.setUint32(0x28, 0x40, Endian.little);
      bd1.setUint32(0x2c, 0x80000000, Endian.little);
      expect(
        () => readBuildId(highShOff, 'bad_shoff.symbols'),
        throwsA(isA<FormatException>()),
      );

      // Large sh_offset + sh_size wrapping signed 64-bit integer.
      final Uint8List wrapNote = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final bd2 = ByteData.sublistView(wrapNote);
      final int shOff = bd2.getUint32(0x28, Endian.little);
      final int noteHdr = shOff + 2 * 64;
      bd2.setUint32(noteHdr + 0x18, 0xffffffff, Endian.little);
      bd2.setUint32(noteHdr + 0x1c, 0x7fffffff, Endian.little);
      bd2.setUint32(noteHdr + 0x20, 0x20, Endian.little);
      bd2.setUint32(noteHdr + 0x24, 0, Endian.little);
      expect(
        () => readBuildId(wrapNote, 'wrap_note.symbols'),
        throwsA(isA<FormatException>()),
      );

      // High bit set on e_phoff in sectionless ELF.
      final Uint8List highPhOff = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
        sectionlessPtNoteOnly: true,
      );
      final bd3 = ByteData.sublistView(highPhOff);
      bd3.setUint32(0x20, 0x40, Endian.little);
      bd3.setUint32(0x24, 0x80000000, Endian.little);
      expect(
        () => readBuildId(highPhOff, 'bad_phoff.symbols'),
        throwsA(isA<FormatException>()),
      );

      // Overflowing note count sh_size when e_shnum == 0.
      final Uint8List overflowShNum = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final bd4 = ByteData.sublistView(overflowShNum);
      final int shOff4 = bd4.getUint32(0x28, Endian.little);
      bd4.setUint16(0x3c, 0, Endian.little);
      bd4.setUint32(shOff4 + 0x20, 0x04000000, Endian.little);
      bd4.setUint32(shOff4 + 0x24, 0x08000000, Endian.little);
      expect(
        () => readBuildId(overflowShNum, 'huge_shnum.symbols'),
        throwsA(isA<FormatException>()),
      );
    });

    test('rejects overflowed Fat64 slice offset and size cleanly', () {
      final bytes = Uint8List(64);
      final bd = ByteData.sublistView(bytes);
      bd.setUint32(0, fatMagic64);
      bd.setUint32(4, 1);
      bd.setUint32(8, cpuTypeArm64);
      bd.setUint32(12, 0);
      // High bit set on 64-bit sliceOffset -> negative signed int in VM.
      bd.setUint32(16, 0x80000000);
      bd.setUint32(20, 40);
      bd.setUint32(24, 0);
      bd.setUint32(28, 16);
      expect(() => extractFatSlices(bytes), throwsA(isA<FormatException>()));

      // sliceSize wraps signed-64 sum (0x7ffffffffffffff0).
      bd.setUint32(16, 0);
      bd.setUint32(20, 40);
      bd.setUint32(24, 0x7fffffff);
      bd.setUint32(28, 0xfffffff0);
      expect(() => extractFatSlices(bytes), throwsA(isA<FormatException>()));
    });

    test('rejects orphan obfuscation map and malformed version_file JSON', () {
      final File orphanMap = writeTemp(
        'app.android-arm64.obfuscation_map.json',
        utf8.encode('["a"]'),
      );
      expect(
        () => buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: <SymbolInputSpec>[
            (
              label: ':orphan_map',
              path: orphanMap.path,
              basename: 'app.android-arm64.obfuscation_map.json',
            ),
          ],
        ),
        throwsA(isA<SymbolsArchiveException>()),
      );

      final Uint8List elf = _buildMinimalElf(
        is64: true,
        endian: Endian.little,
        buildIdBytes: const <int>[1, 2, 3, 4],
      );
      final File sym = writeTemp('app.linux-x64.symbols', elf);
      final File mapOnly = writeTemp(
        'app.android-arm64.obfuscation_map.json',
        utf8.encode('["a"]'),
      );
      expect(
        () => buildSymbolsArchive(
          targetLabel: '//:symbols',
          inputs: <SymbolInputSpec>[
            (
              label: ':linux_sym',
              path: sym.path,
              basename: 'app.linux-x64.symbols',
            ),
            (
              label: ':android_map',
              path: mapOnly.path,
              basename: 'app.android-arm64.obfuscation_map.json',
            ),
          ],
        ),
        throwsA(
          isA<SymbolsArchiveException>().having(
            (e) => e.message,
            'message',
            allOf(contains('android-arm64'), contains('no matching .symbols')),
          ),
        ),
      );

      final File badVersion = writeTemp(
        'bad_version.json',
        utf8.encode('{bad'),
      );
      final File spec = writeTemp(
        'bad_spec.json',
        utf8.encode(
          jsonEncode(<String, Object?>{
            'target_label': '//:symbols',
            'output': '${tempDir.path}/unused.zip',
            'version_file': badVersion.path,
            'inputs': <Map<String, String>>[
              <String, String>{
                'label': ':linux_sym',
                'path': sym.path,
                'basename': 'app.linux-x64.symbols',
              },
            ],
          }),
        ),
      );
      expect(run(<String>[spec.path]), isNonZero);
    });
  });
}
