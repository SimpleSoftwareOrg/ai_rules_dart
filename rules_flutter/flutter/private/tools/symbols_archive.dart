/// Packages Dart symbol files and obfuscation maps into a reproducible zip
/// archive with a `manifest.json` recording per-target ELF build IDs and
/// Mach-O `LC_UUID`s.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'macho_constants.dart';
import 'macho_fat.dart';
import 'sha256.dart';
import 'zip_writer.dart';

const int _elfClass32 = 1;
const int _elfClass64 = 2;
const int _elfDataLsb = 1;
const int _elfDataMsb = 2;
const int _shtNote = 7;
const int _shtNobits = 8;
const int _ptNote = 4;
const int _ntGnuBuildId = 3;

final RegExp _osArchPattern = RegExp(r'^([a-z0-9_]+)-([a-z0-9_]+)$');

/// Kind of symbol artifact accepted by [parseSymbolInputName].
enum SymbolFileKind {
  /// A `.symbols` ELF or Mach-O split debug info file.
  symbols,

  /// A `.obfuscation_map.json` identifier mapping file.
  obfuscationMap,
}

/// Parsed platform metadata from an input filename.
typedef ParsedSymbolName = ({
  SymbolFileKind kind,
  String osArch,
  String os,
  String arch,
});

/// One input file entry read from the Bazel action spec JSON.
typedef SymbolInputSpec = ({
  String label,
  String path,
  String basename,
});

/// Error thrown when symbol archive validation or assembly fails.
class SymbolsArchiveException implements Exception {
  /// Creates an archive validation error with [message].
  const SymbolsArchiveException(this.message);

  /// Human-readable diagnostic suitable for action stderr.
  final String message;

  @override
  String toString() => message;
}

/// Parses `<name>.<os>-<arch>.symbols` or
/// `<name>.<os>-<arch>.obfuscation_map.json`.
ParsedSymbolName parseSymbolInputName(String basename) {
  final SymbolFileKind kind;
  final String stem;
  if (basename.endsWith('.symbols')) {
    kind = SymbolFileKind.symbols;
    stem = basename.substring(0, basename.length - '.symbols'.length);
  } else if (basename.endsWith('.obfuscation_map.json')) {
    kind = SymbolFileKind.obfuscationMap;
    stem = basename.substring(
      0,
      basename.length - '.obfuscation_map.json'.length,
    );
  } else {
    throw SymbolsArchiveException(
      'Unexpected input "$basename": expected <name>.<os>-<arch>.symbols or '
      '<name>.<os>-<arch>.obfuscation_map.json.',
    );
  }

  final int dot = stem.lastIndexOf('.');
  if (dot < 0 || dot + 1 >= stem.length) {
    throw SymbolsArchiveException(
      'Cannot determine <os>-<arch> from "$basename": expected '
      '<name>.<os>-<arch>.${kind == SymbolFileKind.symbols ? 'symbols' : 'obfuscation_map.json'}.',
    );
  }
  final String osArch = stem.substring(dot + 1);
  final RegExpMatch? match = _osArchPattern.firstMatch(osArch);
  if (match == null) {
    throw SymbolsArchiveException(
      'Invalid <os>-<arch> "$osArch" in "$basename": expected <os>-<arch> '
      'such as android-arm64, ios-arm64, darwin-arm64, linux-x64, or windows-x64.',
    );
  }
  return (
    kind: kind,
    osArch: osArch,
    os: match.group(1)!,
    arch: match.group(2)!,
  );
}

/// Formats [bytes] as lowercase hex.
String toHex(List<int> bytes) {
  final buf = StringBuffer();
  for (final b in bytes) {
    buf.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return buf.toString();
}

/// Compares two byte buffers for exact equality.
bool bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Extracts the lowercase hex build ID from an ELF (`.note.gnu.build-id`) or
/// Mach-O (`LC_UUID`) binary by inspecting its magic bytes.
///
/// Supports 32-bit and 64-bit ELF in both little-endian and big-endian,
/// thin 32-bit/64-bit Mach-O in both endiannesses, and universal (fat) Mach-O
/// binaries (preferring the slice matching [expectedArch] when present).
String readBuildId(
  Uint8List bytes,
  String sourceName, {
  String? expectedArch,
}) {
  if (bytes.length < 4) {
    throw FormatException(
      'Symbol file too short to identify format: $sourceName',
    );
  }
  if (bytes[0] == 0x7f &&
      bytes[1] == 0x45 &&
      bytes[2] == 0x4c &&
      bytes[3] == 0x46) {
    return _readElfBuildId(bytes, sourceName);
  }
  if (isFatMachO(bytes)) {
    return _readFatMachOUuid(bytes, sourceName, expectedArch: expectedArch);
  }
  if (_isThinMachOMagic(bytes)) {
    return _readThinMachOUuid(bytes, sourceName);
  }
  throw FormatException(
    'Unrecognized symbol file format (expected ELF or Mach-O): $sourceName',
  );
}

bool _isThinMachOMagic(Uint8List bytes) {
  if (bytes.length < 4) return false;
  final bd = ByteData.sublistView(bytes);
  final int le = bd.getUint32(0, Endian.little);
  final int be = bd.getUint32(0);
  return le == mhMagic32 ||
      be == mhMagic32 ||
      le == mhMagic64 ||
      be == mhMagic64;
}

bool _rangeInBounds(int offset, int size, int length) =>
    offset >= 0 && size >= 0 && offset <= length && size <= length - offset;

bool _tableInBounds(int offset, int entSize, int count, int length) =>
    offset >= 0 &&
    entSize > 0 &&
    count >= 0 &&
    offset <= length &&
    count <= (length - offset) ~/ entSize;

int _readElfUint(
  ByteData bd,
  int offset,
  Endian endian,
  bool is64,
  String sourceName,
) {
  if (!is64) return bd.getUint32(offset, endian);
  // Uses two 32-bit reads instead of getUint64 so dart2js-style checks and
  // big-endian/little-endian reads stay uniform; reject high-bit values so
  // signed 64-bit multiplication never wraps negative.
  final int w0 = bd.getUint32(offset, endian);
  final int w1 = bd.getUint32(offset + 4, endian);
  final hi = endian == Endian.little ? w1 : w0;
  final lo = endian == Endian.little ? w0 : w1;
  if (hi >= 0x80000000) {
    throw FormatException(
      '64-bit ELF field at offset $offset overflows signed int in $sourceName',
    );
  }
  return hi * 0x100000000 + lo;
}

String _readCString(Uint8List bytes, int offset) {
  if (offset < 0 || offset >= bytes.length) return '';
  final int end = bytes.indexOf(0, offset);
  return String.fromCharCodes(
    bytes.sublist(offset, end < 0 ? bytes.length : end),
  );
}

String? _parseNoteForGnuBuildId(
  Uint8List bytes,
  ByteData bd,
  Endian endian,
  int offset,
  int size,
) {
  if (size <= 0 || !_rangeInBounds(offset, size, bytes.length)) return null;
  var cursor = offset;
  final int end = offset + size;
  while (end - cursor >= 12) {
    final int namesz = bd.getUint32(cursor, endian);
    final int descsz = bd.getUint32(cursor + 4, endian);
    final int type = bd.getUint32(cursor + 8, endian);
    final int nameStart = cursor + 12;
    final int alignedNamesz = (namesz + 3) & ~3;
    final int alignedDescsz = (descsz + 3) & ~3;
    final int rem = end - nameStart;
    if (alignedNamesz < namesz ||
        alignedDescsz < descsz ||
        alignedNamesz > rem ||
        alignedDescsz > rem - alignedNamesz) {
      break;
    }
    final int next = nameStart + alignedNamesz + alignedDescsz;
    final name = String.fromCharCodes(
      bytes.sublist(nameStart, nameStart + namesz),
    );
    if (type == _ntGnuBuildId &&
        (name == 'GNU\x00' || name == 'GNU') &&
        descsz > 0) {
      final int descStart = nameStart + alignedNamesz;
      return toHex(bytes.sublist(descStart, descStart + descsz));
    }
    cursor = next;
  }
  return null;
}

String _readElfBuildId(Uint8List bytes, String sourceName) {
  if (bytes.length < 52) {
    throw FormatException('Truncated ELF header in $sourceName');
  }
  final int eiClass = bytes[4];
  final bool is64;
  if (eiClass == _elfClass32) {
    is64 = false;
  } else if (eiClass == _elfClass64) {
    is64 = true;
    if (bytes.length < 64) {
      throw FormatException('Truncated 64-bit ELF header in $sourceName');
    }
  } else {
    throw FormatException('Unsupported ELF class $eiClass in $sourceName');
  }

  final int eiData = bytes[5];
  final Endian endian;
  if (eiData == _elfDataLsb) {
    endian = Endian.little;
  } else if (eiData == _elfDataMsb) {
    endian = Endian.big;
  } else {
    throw FormatException('Unsupported ELF endianness $eiData in $sourceName');
  }

  final bd = ByteData.sublistView(bytes);
  final int shOff = _readElfUint(
    bd,
    is64 ? 0x28 : 0x20,
    endian,
    is64,
    sourceName,
  );
  final int shEntSize = bd.getUint16(is64 ? 0x3a : 0x2e, endian);
  int shNum = bd.getUint16(is64 ? 0x3c : 0x30, endian);
  int shStrNdx = bd.getUint16(is64 ? 0x3e : 0x32, endian);

  final minShEntSize = is64 ? 64 : 40;
  if (shOff > 0 && shEntSize >= minShEntSize) {
    if (shNum == 0 && _rangeInBounds(shOff, shEntSize, bytes.length)) {
      shNum = _readElfUint(
        bd,
        shOff + (is64 ? 0x20 : 0x14),
        endian,
        is64,
        sourceName,
      );
    }
    if (shNum > 0 && _tableInBounds(shOff, shEntSize, shNum, bytes.length)) {
      if (shStrNdx == 0xffff &&
          _rangeInBounds(shOff, shEntSize, bytes.length)) {
        shStrNdx = bd.getUint32(shOff + (is64 ? 0x2c : 0x1c), endian);
      }
      int? shStrOffset;
      if (shStrNdx < shNum) {
        final int strTabHdr = shOff + shEntSize * shStrNdx;
        final int strType = bd.getUint32(strTabHdr + 4, endian);
        if (strType != _shtNobits) {
          shStrOffset = _readElfUint(
            bd,
            strTabHdr + (is64 ? 0x18 : 0x10),
            endian,
            is64,
            sourceName,
          );
        }
      }

      String? fallbackNoteBuildId;
      for (var i = 0; i < shNum; i++) {
        final int hdr = shOff + shEntSize * i;
        final int shType = bd.getUint32(hdr + 4, endian);
        if (shType != _shtNote) continue;
        final int secOffset = _readElfUint(
          bd,
          hdr + (is64 ? 0x18 : 0x10),
          endian,
          is64,
          sourceName,
        );
        final int secSize = _readElfUint(
          bd,
          hdr + (is64 ? 0x20 : 0x14),
          endian,
          is64,
          sourceName,
        );
        final String? buildId = _parseNoteForGnuBuildId(
          bytes,
          bd,
          endian,
          secOffset,
          secSize,
        );
        if (buildId == null) continue;
        if (shStrOffset != null) {
          final int shName = bd.getUint32(hdr, endian);
          if (shStrOffset <= bytes.length &&
              shName <= bytes.length - shStrOffset &&
              _readCString(bytes, shStrOffset + shName) ==
                  '.note.gnu.build-id') {
            return buildId;
          }
        }
        fallbackNoteBuildId ??= buildId;
      }
      if (fallbackNoteBuildId != null) {
        return fallbackNoteBuildId;
      }
    }
  }

  // Fallback for section-headerless ELFs: check PT_NOTE program headers.
  final int phOff = _readElfUint(
    bd,
    is64 ? 0x20 : 0x1c,
    endian,
    is64,
    sourceName,
  );
  final int phEntSize = bd.getUint16(is64 ? 0x36 : 0x2a, endian);
  final int phNum = bd.getUint16(is64 ? 0x38 : 0x2c, endian);
  final minPhEntSize = is64 ? 56 : 32;
  if (phOff > 0 &&
      phNum > 0 &&
      phEntSize >= minPhEntSize &&
      _tableInBounds(phOff, phEntSize, phNum, bytes.length)) {
    for (var i = 0; i < phNum; i++) {
      final int hdr = phOff + phEntSize * i;
      if (bd.getUint32(hdr, endian) != _ptNote) continue;
      final int pOffset = _readElfUint(
        bd,
        hdr + (is64 ? 8 : 4),
        endian,
        is64,
        sourceName,
      );
      final int pFilesz = _readElfUint(
        bd,
        hdr + (is64 ? 32 : 16),
        endian,
        is64,
        sourceName,
      );
      final String? buildId = _parseNoteForGnuBuildId(
        bytes,
        bd,
        endian,
        pOffset,
        pFilesz,
      );
      if (buildId != null) return buildId;
    }
  }

  throw FormatException(
    'Missing .note.gnu.build-id in ELF file: $sourceName',
  );
}

String _readFatMachOUuid(
  Uint8List bytes,
  String sourceName, {
  String? expectedArch,
}) {
  final List<FatSlice> slices = extractFatSlices(bytes);
  if (slices.length == 1) {
    return _readThinMachOUuid(slices.single.bytes, sourceName);
  }
  final int? targetCpu = switch (expectedArch) {
    'arm64' => cpuTypeArm64,
    'x86_64' || 'x64' => cpuTypeX86_64,
    'armv7' || 'arm' => cpuTypeArm,
    _ => null,
  };
  if (targetCpu != null) {
    final List<FatSlice> matching = slices
        .where((FatSlice s) => s.cputype == targetCpu)
        .toList();
    if (matching.length == 1) {
      return _readThinMachOUuid(matching.single.bytes, sourceName);
    }
  }
  // If slices share no arch hint or all slices hold identical UUIDs, check
  // whether they agree; otherwise fail clearly rather than guessing.
  final uuids = <String>{
    for (final s in slices) _readThinMachOUuid(s.bytes, sourceName),
  };
  if (uuids.length == 1) {
    return uuids.single;
  }
  throw FormatException(
    'Universal Mach-O has multiple slices with distinct LC_UUID values '
    'and no matching architecture ($expectedArch): $sourceName',
  );
}

String _readThinMachOUuid(Uint8List bytes, String sourceName) {
  if (bytes.length < 28) {
    throw FormatException('Truncated Mach-O header in $sourceName');
  }
  final bd = ByteData.sublistView(bytes);
  final int magicLE = bd.getUint32(0, Endian.little);
  final int magicBE = bd.getUint32(0);

  final Endian endian;
  final int headerSize;
  if (magicLE == mhMagic64) {
    endian = Endian.little;
    headerSize = 32;
  } else if (magicBE == mhMagic64) {
    endian = Endian.big;
    headerSize = 32;
  } else if (magicLE == mhMagic32) {
    endian = Endian.little;
    headerSize = 28;
  } else if (magicBE == mhMagic32) {
    endian = Endian.big;
    headerSize = 28;
  } else {
    throw FormatException('Not a thin Mach-O binary: $sourceName');
  }

  if (bytes.length < headerSize) {
    throw FormatException('Truncated Mach-O header in $sourceName');
  }
  final int ncmds = bd.getUint32(16, endian);
  final int sizeofcmds = bd.getUint32(20, endian);
  if (headerSize + sizeofcmds > bytes.length) {
    throw FormatException('Truncated Mach-O load commands in $sourceName');
  }

  var offset = headerSize;
  final int cmdsEnd = headerSize + sizeofcmds;
  for (var i = 0; i < ncmds; i++) {
    if (offset + 8 > cmdsEnd) {
      throw FormatException(
        'Truncated Mach-O load command $i in $sourceName',
      );
    }
    final int cmd = bd.getUint32(offset, endian);
    final int cmdsize = bd.getUint32(offset + 4, endian);
    if (cmdsize < 8 || offset + cmdsize > cmdsEnd) {
      throw FormatException(
        'Invalid Mach-O load command $i size ($cmdsize) in $sourceName',
      );
    }
    if (cmd == lcUuid) {
      if (cmdsize < 24) {
        throw FormatException(
          'Mach-O LC_UUID load command too short ($cmdsize) in $sourceName',
        );
      }
      return toHex(bytes.sublist(offset + 8, offset + 24));
    }
    offset += cmdsize;
  }

  throw FormatException('Missing LC_UUID in Mach-O file: $sourceName');
}

typedef _RecordedSymbol = ({
  String label,
  String path,
  String basename,
  String os,
  String arch,
  String osArch,
  String buildId,
  String sha256Hex,
  Uint8List bytes,
});

typedef _RecordedMap = ({
  String label,
  String path,
  String basename,
  String osArch,
  String sha256Hex,
  Uint8List bytes,
});

/// Builds a deterministic zip archive and `manifest.json` from [inputs].
///
/// Validates build IDs directly from binary headers, rejects conflicting
/// files for the same `<os>-<arch>` (naming both target labels) while allowing
/// byte-identical duplicates, and returns deterministic zip bytes.
Uint8List buildSymbolsArchive({
  required String targetLabel,
  required List<SymbolInputSpec> inputs,
  String app = '',
  String version = '',
  String buildNumber = '',
}) {
  final symbolsByArch = <String, _RecordedSymbol>{};
  final mapsByArch = <String, _RecordedMap>{};

  for (final input in inputs) {
    final ParsedSymbolName meta = parseSymbolInputName(input.basename);
    final Uint8List bytes = File(input.path).readAsBytesSync();
    final String digest = toHex(sha256(bytes));

    if (meta.kind == SymbolFileKind.symbols) {
      final _RecordedSymbol? existing = symbolsByArch[meta.osArch];
      if (existing != null) {
        if (existing.sha256Hex == digest && bytesEqual(existing.bytes, bytes)) {
          continue;
        }
        throw SymbolsArchiveException(
          '$targetLabel: conflicting symbols for ${meta.osArch} from '
          '${existing.label} (${existing.basename}) and '
          '${input.label} (${input.basename}).',
        );
      }
      final String buildId;
      try {
        buildId = readBuildId(
          bytes,
          '${input.label} (${input.basename})',
          expectedArch: meta.arch,
        );
      } on FormatException catch (e) {
        throw SymbolsArchiveException('$targetLabel: ${e.message}');
      }
      symbolsByArch[meta.osArch] = (
        label: input.label,
        path: input.path,
        basename: input.basename,
        os: meta.os,
        arch: meta.arch,
        osArch: meta.osArch,
        buildId: buildId,
        sha256Hex: digest,
        bytes: bytes,
      );
    } else {
      final _RecordedMap? existing = mapsByArch[meta.osArch];
      if (existing != null) {
        if (existing.sha256Hex == digest && bytesEqual(existing.bytes, bytes)) {
          continue;
        }
        throw SymbolsArchiveException(
          '$targetLabel: conflicting obfuscation_map.json for ${meta.osArch} '
          'from ${existing.label} (${existing.basename}) and '
          '${input.label} (${input.basename}).',
        );
      }
      mapsByArch[meta.osArch] = (
        label: input.label,
        path: input.path,
        basename: input.basename,
        osArch: meta.osArch,
        sha256Hex: digest,
        bytes: bytes,
      );
    }
  }

  if (symbolsByArch.isEmpty) {
    throw SymbolsArchiveException(
      '$targetLabel: no .symbols files were produced by symbols= inputs. '
      'Build in release or profile mode (-c opt) with split_debug_info = True.',
    );
  }

  final List<String> sortedSymbolArchs = symbolsByArch.keys.toList()..sort();
  final List<String> sortedMapArchs = mapsByArch.keys.toList()..sort();
  final entries = <ZipEntry>[];
  final manifestSymbols = <Map<String, Object?>>[];

  for (final osArch in sortedSymbolArchs) {
    final _RecordedSymbol sym = symbolsByArch[osArch]!;
    final archivePath = '$osArch/app.$osArch.symbols';
    entries.add(ZipEntry(path: archivePath, data: sym.bytes));

    final manifestEntry = <String, Object?>{
      'file': archivePath,
      'os': sym.os,
      'arch': sym.arch,
      'build_id': sym.buildId,
      'sha256': sym.sha256Hex,
    };

    final _RecordedMap? map = mapsByArch[osArch];
    if (map != null) {
      final mapArchivePath = '$osArch/obfuscation_map.json';
      manifestEntry['obfuscation_map'] = mapArchivePath;
      manifestEntry['obfuscation_map_sha256'] = map.sha256Hex;
    }
    manifestSymbols.add(manifestEntry);
  }

  for (final osArch in sortedMapArchs) {
    final _RecordedMap map = mapsByArch[osArch]!;
    if (!symbolsByArch.containsKey(osArch)) {
      throw SymbolsArchiveException(
        '$targetLabel: obfuscation_map.json for $osArch from '
        '${map.label} (${map.basename}) has no matching .symbols file.',
      );
    }
    entries.add(
      ZipEntry(path: '$osArch/obfuscation_map.json', data: map.bytes),
    );
  }

  final manifest = <String, Object?>{
    'app': app,
    'version': version,
    'build_number': buildNumber,
    'symbols': manifestSymbols,
  };
  final manifestJson =
      '${const JsonEncoder.withIndent('  ').convert(manifest)}\n';
  entries.add(
    ZipEntry(
      path: 'manifest.json',
      data: Uint8List.fromList(utf8.encode(manifestJson)),
    ),
  );

  entries.sort((ZipEntry a, ZipEntry b) => a.path.compareTo(b.path));
  return encodeDeterministicZip(entries);
}

({String version, String buildNumber}) _readVersionJson(String path) {
  final Object? decoded;
  try {
    decoded = jsonDecode(File(path).readAsStringSync());
  } on FormatException catch (e) {
    throw SymbolsArchiveException(
      'Invalid version JSON in $path: ${e.message}',
    );
  }
  if (decoded is! Map<String, Object?>) {
    throw SymbolsArchiveException(
      'Invalid version JSON in $path: expected JSON object.',
    );
  }
  final String version = switch ((decoded['build_name'], decoded['version'])) {
    (final String s, _) when s.isNotEmpty => s,
    (_, final String s) when s.isNotEmpty => s,
    _ => '',
  };
  final String buildNumber = switch (decoded['build_number']) {
    final String s => s,
    final int n => '$n',
    _ => '',
  };
  return (version: version, buildNumber: buildNumber);
}

/// Runs the CLI from a Bazel-generated JSON spec file at `args[0]`.
int run(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('usage: symbols_archive <spec.json>');
    return 2;
  }
  final Object? raw = jsonDecode(File(args.single).readAsStringSync());
  if (raw is! Map<String, Object?>) {
    stderr.writeln('Invalid symbols archive spec: expected JSON object.');
    return 2;
  }
  final String targetLabel = raw['target_label'] as String? ?? 'symbols';
  final outputPath = raw['output']! as String;
  final String app = raw['app'] as String? ?? '';
  String version = raw['version'] as String? ?? '';
  String buildNumber = raw['build_number'] as String? ?? '';
  final versionFilePath = raw['version_file'] as String?;

  try {
    if (versionFilePath != null &&
        versionFilePath.isNotEmpty &&
        (version.isEmpty || buildNumber.isEmpty)) {
      final ({String version, String buildNumber}) fromFile = _readVersionJson(
        versionFilePath,
      );
      if (version.isEmpty) version = fromFile.version;
      if (buildNumber.isEmpty) buildNumber = fromFile.buildNumber;
    }

    final List<Object?> rawInputs =
        raw['inputs'] as List<Object?>? ?? const <Object?>[];
    final inputs = <SymbolInputSpec>[
      for (final item in rawInputs)
        if (item is Map<String, Object?>)
          (
            label: item['label']! as String,
            path: item['path']! as String,
            basename: item['basename']! as String,
          ),
    ];

    final Uint8List zipBytes = buildSymbolsArchive(
      targetLabel: targetLabel,
      inputs: inputs,
      app: app,
      version: version,
      buildNumber: buildNumber,
    );
    File(outputPath).writeAsBytesSync(zipBytes);
    return 0;
  } on SymbolsArchiveException catch (e) {
    stderr.writeln(e.message);
    return 1;
  }
}

void main(List<String> args) {
  exitCode = run(args);
}
