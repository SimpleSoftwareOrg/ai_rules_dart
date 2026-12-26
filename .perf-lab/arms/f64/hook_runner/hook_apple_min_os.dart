// The lowest OS version of an Apple library a build hook made, kept apart from
// `hook_runner.dart` (on `dart:typed_data` alone) so that a test checks it.

import 'dart:typed_data';

/// The major version of a dotted version (`12.0` -> 12), the only part the
/// hook protocol carries (`MacOSCodeConfig.targetVersion`,
/// `IOSCodeConfig.targetVersion`).
int majorVersion(String dotted) => int.parse(dotted.split('.').first);

/// A dotted version as `[major, minor, patch]`, missing parts 0.
List<int> parseVersion(String dotted) {
  final List<int> parts = dotted.split('.').map(int.parse).toList();
  while (parts.length < 3) {
    parts.add(0);
  }
  return parts.sublist(0, 3);
}

/// Whether version [a] is above version [b].
bool versionAbove(List<int> a, List<int> b) {
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i] > b[i];
  }
  return false;
}

String formatVersion(List<int> v) =>
    v[2] == 0 ? '${v[0]}.${v[1]}' : '${v[0]}.${v[1]}.${v[2]}';

const _lcVersionMinMacosx = 0x24;
const _lcVersionMinIphoneos = 0x25;
const _lcBuildVersion = 0x32;

/// `cputype` of arm64 (and arm64e) slices.
const cpuArm64 = 0x0100000c;

/// `cputype` of x86_64 slices.
const cpuX86_64 = 0x01000007;

/// `LC_BUILD_VERSION` platforms (`<mach-o/loader.h>`).
const platformMacOS = 1;
const platformIOS = 2;
const platformIOSSimulator = 7;

/// One architecture of a Mach-O file: its CPU, its platform and the lowest
/// OS version it names.
class MachOSlice {
  const MachOSlice(this.cpuType, this.platform, this.minimum);

  final int cpuType;

  /// An `LC_BUILD_VERSION` platform; the older `LC_VERSION_MIN_MACOSX` is
  /// [platformMacOS] and `LC_VERSION_MIN_IPHONEOS` [platformIOS].
  final int platform;

  /// `[major, minor, patch]`.
  final List<int> minimum;
}

/// The slices of a Mach-O file that name a lowest OS version
/// (`LC_BUILD_VERSION`, or the older `LC_VERSION_MIN_*`): one for a thin
/// file, one per architecture of a universal one. Empty when [bytes] is no
/// Mach-O file or names none.
List<MachOSlice> machOSlices(Uint8List bytes) {
  if (bytes.length < 8) return const [];
  final data = ByteData.sublistView(bytes);
  final int fatMagic = data.getUint32(0);
  if (fatMagic == 0xcafebabe || fatMagic == 0xcafebabf) {
    // A universal file: big-endian headers, one per architecture. (Java
    // class files share 0xcafebabe; their next word is a version, far above
    // any count of architectures.)
    final int count = data.getUint32(4);
    if (count == 0 || count > 32) return const [];
    final wide = fatMagic == 0xcafebabf;
    final entry = wide ? 32 : 20;
    final slices = <MachOSlice>[];
    for (var i = 0; i < count; i++) {
      final int at = 8 + i * entry;
      if (at + entry > bytes.length) return const [];
      final int offset = wide ? data.getUint64(at + 8) : data.getUint32(at + 8);
      final int size = wide ? data.getUint64(at + 16) : data.getUint32(at + 12);
      if (offset + size > bytes.length) return const [];
      final MachOSlice? slice = _thin(
        Uint8List.sublistView(bytes, offset, offset + size),
      );
      if (slice != null) slices.add(slice);
    }
    return slices;
  }
  final MachOSlice? slice = _thin(bytes);
  return slice == null ? const [] : [slice];
}

MachOSlice? _thin(Uint8List bytes) {
  if (bytes.length < 28) return null;
  final data = ByteData.sublistView(bytes);
  final int magic = data.getUint32(0, Endian.little);
  final int header;
  if (magic == 0xfeedfacf) {
    header = 32;
  } else if (magic == 0xfeedface) {
    header = 28;
  } else {
    return null;
  }
  final int cpu = data.getUint32(4, Endian.little);
  final int ncmds = data.getUint32(16, Endian.little);
  var at = header;
  for (var i = 0; i < ncmds; i++) {
    if (at + 8 > bytes.length) return null;
    final int cmd = data.getUint32(at, Endian.little);
    final int size = data.getUint32(at + 4, Endian.little);
    if (size < 8 || at + size > bytes.length) return null;
    if (cmd == _lcBuildVersion && size >= 16) {
      return MachOSlice(
        cpu,
        data.getUint32(at + 8, Endian.little),
        _decode(data.getUint32(at + 12, Endian.little)),
      );
    }
    if ((cmd == _lcVersionMinMacosx || cmd == _lcVersionMinIphoneos) &&
        size >= 16) {
      return MachOSlice(
        cpu,
        cmd == _lcVersionMinMacosx ? platformMacOS : platformIOS,
        _decode(data.getUint32(at + 8, Endian.little)),
      );
    }
    at += size;
  }
  return null;
}

/// The lowest OS version Apple's linker writes into a slice, whatever lower
/// version it was asked for, or null when it keeps any.
///
/// Measured with ld-27200 (Xcode 27.3) by linking one C file for each
/// target: `arm64-apple-macos10.9` and `arm64-apple-macos10.15` give
/// `minos 11.0` (no arm64 Mac runs anything older), and
/// `arm64-apple-ios7.0-simulator` and `arm64-apple-ios12.0-simulator` give
/// `minos 14.0` (the first simulator runtime for arm64). `x86_64` macOS
/// (10.4), `arm64` iOS devices (7.0) and the `x86_64` iOS simulator (7.0)
/// keep the version asked for.
List<int>? linkerFloor(MachOSlice slice) {
  if (slice.cpuType != cpuArm64) return null;
  return switch (slice.platform) {
    platformMacOS => const [11, 0, 0],
    platformIOSSimulator => const [14, 0, 0],
    _ => null,
  };
}

/// The highest lowest-OS version of [slices] that the app's minimum does not
/// cover, or null when every slice loads wherever the app does.
///
/// A slice is held against the app's minimum, or its architecture's
/// [linkerFloor] when that is higher: an arm64 Mac runs macOS 11 or later, so
/// an app for macOS 10.15 loads an arm64 library built for 11.0, which is
/// what the linker makes of any request for 10.15.
List<int>? minimumAboveApp(List<MachOSlice> slices, String appMinimum) {
  final List<int> app = parseVersion(appMinimum);
  List<int>? highest;
  for (final slice in slices) {
    final List<int>? floor = linkerFloor(slice);
    final List<int> allowed = floor != null && versionAbove(floor, app)
        ? floor
        : app;
    if (!versionAbove(slice.minimum, allowed)) continue;
    if (highest == null || versionAbove(slice.minimum, highest)) {
      highest = slice.minimum;
    }
  }
  return highest;
}

/// `xxxx.yy.zz` in nibbles, as Mach-O stores a version.
List<int> _decode(int v) => [v >> 16, (v >> 8) & 0xff, v & 0xff];

/// The message for a library a hook gave with a slice whose lowest OS
/// version is above the app's ([minimumAboveApp]), or null when there is none.
///
/// The rules do not rewrite the version in a hook's library: a hook that
/// links gets the app's version in its input, and one that brings a finished
/// library must ship it as it is. Such a library does not load on the app's
/// lowest OS, so the app would crash there at load. With [fail] (the app set
/// its minimum, and the check is on) the build fails; against the default
/// minimum it warns.
String? minimumOsMessage({
  required String packageName,
  required String library,
  required String os,
  required String appMinimum,
  required List<MachOSlice> slices,
  required bool fail,
}) {
  final List<int>? libraryMinimum = minimumAboveApp(slices, appMinimum);
  if (libraryMinimum == null) return null;
  final problem =
      'the build hook of package:$packageName gave $library, whose minimum '
      "$os version is ${formatVersion(libraryMinimum)}, but the app's "
      'minimum $os version is $appMinimum: the library does not load on '
      '$os $appMinimum.';
  final remedy =
      "Raise the app's minimum_os_version to "
      '${formatVersion(libraryMinimum)}, or ask the package for a library '
      'built for $os $appMinimum.';
  if (!fail) return 'WARNING: $problem $remedy';
  return 'ERROR: $problem $remedy To build anyway, turn the check off with '
      '`--features=-$minimumOsFeature` (or `features = '
      '["-$minimumOsFeature"]` on a hand-written dart_library); it then warns.';
}

/// The feature that turns [minimumOsMessage]'s error into a warning.
const minimumOsFeature = 'dart_hook_minimum_os_check';
