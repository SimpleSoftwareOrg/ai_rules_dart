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

/// The highest lowest-OS version of the slices of a Mach-O file
/// (`LC_BUILD_VERSION`, or the older `LC_VERSION_MIN_*`), or null when
/// [bytes] is no Mach-O file or names none.
List<int>? machOMinimumOs(Uint8List bytes) {
  if (bytes.length < 8) return null;
  final data = ByteData.sublistView(bytes);
  final int fatMagic = data.getUint32(0);
  if (fatMagic == 0xcafebabe || fatMagic == 0xcafebabf) {
    // A universal file: big-endian headers, one per architecture. (Java
    // class files share 0xcafebabe; their next word is a version, far above
    // any count of architectures.)
    final int count = data.getUint32(4);
    if (count == 0 || count > 32) return null;
    final wide = fatMagic == 0xcafebabf;
    final entry = wide ? 32 : 20;
    List<int>? highest;
    for (var i = 0; i < count; i++) {
      final int at = 8 + i * entry;
      if (at + entry > bytes.length) return null;
      final int offset = wide ? data.getUint64(at + 8) : data.getUint32(at + 8);
      final int size = wide ? data.getUint64(at + 16) : data.getUint32(at + 12);
      if (offset + size > bytes.length) return null;
      final List<int>? v = _thin(
        Uint8List.sublistView(bytes, offset, offset + size),
      );
      if (v != null && (highest == null || versionAbove(v, highest))) {
        highest = v;
      }
    }
    return highest;
  }
  return _thin(bytes);
}

List<int>? _thin(Uint8List bytes) {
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
  final int ncmds = data.getUint32(16, Endian.little);
  var at = header;
  for (var i = 0; i < ncmds; i++) {
    if (at + 8 > bytes.length) return null;
    final int cmd = data.getUint32(at, Endian.little);
    final int size = data.getUint32(at + 4, Endian.little);
    if (size < 8 || at + size > bytes.length) return null;
    if (cmd == _lcBuildVersion && size >= 16) {
      return _decode(data.getUint32(at + 12, Endian.little));
    }
    if ((cmd == _lcVersionMinMacosx || cmd == _lcVersionMinIphoneos) &&
        size >= 16) {
      return _decode(data.getUint32(at + 8, Endian.little));
    }
    at += size;
  }
  return null;
}

/// `xxxx.yy.zz` in nibbles, as Mach-O stores a version.
List<int> _decode(int v) => [v >> 16, (v >> 8) & 0xff, v & 0xff];

/// The warning for a library a hook gave whose lowest OS version is above the
/// app's, or null when it is not above.
///
/// The rules do not rewrite the version in a hook's library: a hook that
/// links gets the app's version in its input, and one that brings a finished
/// library must ship it as it is. Such a library may still not load on the
/// app's lowest OS, so the build says so and names the package.
String? minimumOsWarning({
  required String packageName,
  required String library,
  required String os,
  required String appMinimum,
  required List<int> libraryMinimum,
}) {
  if (!versionAbove(libraryMinimum, parseVersion(appMinimum))) return null;
  return 'WARNING: the build hook of package:$packageName gave $library, '
      'built for $os ${formatVersion(libraryMinimum)} and later, but the app '
      'runs on $os $appMinimum and later: the library may not load there. '
      "Raise the app's minimum_os_version, or ask the package for a library "
      'built for $appMinimum.';
}
