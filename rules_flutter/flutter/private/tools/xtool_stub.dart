/// Minimal Mach-O `MH_EXECUTE` stub generation.
///
/// Builds a tiny unsigned executable from a [StubRunnerSpec]: Mach-O load
/// commands for `__TEXT`/`__LINKEDIT`, dyld, rpath and build version, plus
/// an optional metadata payload.

import 'dart:convert';
import 'dart:typed_data';

import 'macho_constants.dart';
import 'macho_parse.dart'
    show
        LoadCommand,
        buildLcBuildVersion,
        buildLcDysymtab,
        buildLcLoadDylib,
        buildLcRpath,
        buildLcSegment64,
        buildLcSymtab,
        buildLcUuid;
import 'macho_stub.dart' show stampStubUuid;

int _packMachOVersion(String version) {
  final List<String> parts = version.split('.');
  final int major = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? 0) : 0;
  final int minor = parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
  final int patch = parts.length > 2 ? (int.tryParse(parts[2]) ?? 0) : 0;
  return ((major & 0xffff) << 16) | ((minor & 0xff) << 8) | (patch & 0xff);
}

int _machOPlatformConstant(String platform) => switch (platform) {
  'macos' => platformMacos,
  'ios' => platformIos,
  'ios_sim' => platformIosSimulator,
  _ => throw ArgumentError('Unsupported platform: $platform'),
};

({int cpuType, int cpuSubtype, int pageSize}) _stubArchParams(String arch) {
  switch (arch) {
    case 'arm64':
      // CPU_TYPE_ARM64 / CPU_SUBTYPE_ARM64_ALL, 16 KiB pages.
      return (cpuType: 0x0100000c, cpuSubtype: 0, pageSize: 0x4000);
    case 'x86_64':
      // CPU_TYPE_X86_64 / CPU_SUBTYPE_X86_64_ALL, 4 KiB pages.
      return (cpuType: 0x01000007, cpuSubtype: 3, pageSize: 0x1000);
    default:
      throw ArgumentError('Unsupported architecture "$arch".');
  }
}

List<LoadCommand> _stubLoadCommands(
  StubRunnerSpec spec,
  int versionPacked,
  int pageSize,
  int linkeditFileSize,
) {
  final String platform = spec.platform;
  return [
    buildLcBuildVersion(
      platform: _machOPlatformConstant(platform),
      minos: versionPacked,
      sdk: versionPacked,
    ),
    buildLcSegment64((
      segname: '__TEXT',
      vmaddr: 0,
      vmsize: pageSize,
      fileoff: 0,
      filesize: pageSize,
      maxprot: 5,
      initprot: 5,
      nsects: 0,
      flags: 0,
    )),
    buildLcSegment64((
      segname: '__LINKEDIT',
      vmaddr: pageSize,
      vmsize: pageSize,
      fileoff: pageSize,
      filesize: linkeditFileSize,
      maxprot: 1,
      initprot: 1,
      nsects: 0,
      flags: 0,
    )),
    buildLcSymtab(
      symoff: pageSize,
      nsyms: 0,
      stroff: pageSize,
      strsize: linkeditFileSize,
    ),
    buildLcDysymtab(),
    buildLcUuid(Uint8List(16)),
    buildLcRpath('@executable_path/Frameworks'),
    if (platform == 'macos')
      buildLcRpath('@executable_path/../Frameworks'),
    for (final fw in spec.linkedFrameworkNames)
      buildLcLoadDylib('@rpath/$fw.framework/$fw'),
    for (final sdkFw in spec.sdkFrameworks)
      buildLcLoadDylib(
        platform == 'macos'
            ? '/System/Library/Frameworks/$sdkFw.framework/Versions/A/$sdkFw'
            : '/System/Library/Frameworks/$sdkFw.framework/$sdkFw',
      ),
    for (final dylib in spec.sdkDylibs)
      buildLcLoadDylib(
        '/usr/lib/${dylib.startsWith('lib') ? dylib : 'lib$dylib'}.dylib',
      ),
  ];
}

/// Writes [loadCommands] after the Mach-O header, returning the file offset
/// of the `LC_UUID` payload for later stamping.
int _writeStubCommands(Uint8List out, List<LoadCommand> loadCommands) {
  int offset = mhHeaderSize64;
  var uuidDataOffset = -1;
  for (final lc in loadCommands) {
    if (lc.cmd == lcUuid) uuidDataOffset = offset + 8;
    out.setRange(offset, offset + lc.cmdsize, lc.bytes);
    offset += lc.cmdsize;
  }
  return uuidDataOffset;
}

/// The inputs for synthesizing a stub runner Mach-O binary: target platform
/// and version plus linked frameworks, libraries, and metadata. Grouped so
/// the stub entry points stay small.
class StubRunnerSpec {
  const StubRunnerSpec({
    required this.platform,
    this.arch = 'arm64',
    required this.minimumOsVersion,
    this.linkedFrameworkNames = const [],
    this.sdkFrameworks = const [],
    this.sdkDylibs = const [],
    this.metadataEntries = const [],
  });

  /// The target platform (`ios`, `ios_sim`, or `macos`).
  final String platform;

  /// The target architecture (`arm64` or `x86_64`).
  final String arch;

  /// The minimum-OS version string.
  final String minimumOsVersion;

  /// The embedded frameworks to `LC_LOAD_DYLIB`.
  final List<String> linkedFrameworkNames;

  /// The system frameworks to `LC_LOAD_DYLIB`.
  final List<String> sdkFrameworks;

  /// The `/usr/lib` libraries to `LC_LOAD_DYLIB`.
  final List<String> sdkDylibs;

  /// The metadata lines embedded in `__TEXT`.
  final List<String> metadataEntries;
}

/// Synthesizes a 64-bit Mach-O `MH_EXECUTE` runner binary with
/// `LC_BUILD_VERSION`, `__TEXT` / `__LINKEDIT` segments, `LC_SYMTAB`,
/// `LC_DYSYMTAB`, `LC_UUID`, `LC_RPATH`, and `LC_LOAD_DYLIB` commands.
Uint8List generateStubExecutableMachO(StubRunnerSpec spec) {
  final ({int cpuSubtype, int cpuType, int pageSize}) archParams =
      _stubArchParams(spec.arch);
  final int pageSize = archParams.pageSize;
  const linkeditFileSize = 8;
  final int versionPacked = _packMachOVersion(spec.minimumOsVersion);

  final List<LoadCommand> loadCommands = _stubLoadCommands(
    spec,
    versionPacked,
    pageSize,
    linkeditFileSize,
  );
  final int sizeofcmds = loadCommands.fold<int>(0, (s, c) => s + c.cmdsize);
  final metadataText = spec.metadataEntries.isEmpty
      ? ''
      : '${spec.metadataEntries.join('\n')}\n';
  final Uint8List metadataBytes = utf8.encode(metadataText);

  final int totalSize = pageSize + linkeditFileSize;
  final out = Uint8List(totalSize);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, 0xfeedfacf, Endian.little); // MH_MAGIC_64
  bd.setInt32(4, archParams.cpuType, Endian.little);
  bd.setInt32(8, archParams.cpuSubtype, Endian.little);
  bd.setUint32(12, 0x2, Endian.little); // MH_EXECUTE
  bd.setUint32(16, loadCommands.length, Endian.little);
  bd.setUint32(20, sizeofcmds, Endian.little);
  bd.setUint32(24, 0x00200001, Endian.little); // MH_NOUNDEFS | MH_PIE
  bd.setUint32(28, 0, Endian.little); // reserved

  final int uuidDataOffset = _writeStubCommands(out, loadCommands);

  // Leave 64 bytes of zero padding after load commands before writing metadata
  // inside __TEXT so any subsequent load-command patching has room.
  final int metaStart = 32 + sizeofcmds + 64;
  if (metadataBytes.isNotEmpty &&
      metaStart + metadataBytes.length <= pageSize) {
    out.setRange(metaStart, metaStart + metadataBytes.length, metadataBytes);
  }

  // Standard Mach-O string table in __LINKEDIT begins with " \0".
  out[pageSize] = 0x20;
  out[pageSize + 1] = 0x00;

  stampStubUuid(out, uuidDataOffset);
  return out;
}
