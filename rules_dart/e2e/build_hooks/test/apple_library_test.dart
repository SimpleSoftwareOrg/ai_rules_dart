// The library native_add's build hook links on a Mac: the same file from two
// runs at two output paths (so two sandboxes), named by `@rpath` and not by a
// path of the build machine, and built for the lowest macOS of the app.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

String _rlocation(String path) {
  final dir = Platform.environment['RUNFILES_DIR'];
  return dir == null ? path : '$dir/$path';
}

/// The one library in a hook's output directory.
File _library(String dir) =>
    Directory(_rlocation(dir))
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((f) => f.path.endsWith('.dylib'));

const _lcIdDylib = 0xd;
const _lcBuildVersion = 0x32;

/// The load commands of a thin 64-bit Mach-O file: `(cmd, offset)`.
Iterable<(int, int)> _commands(ByteData data) sync* {
  expect(data.getUint32(0, Endian.little), 0xfeedfacf);
  final int count = data.getUint32(16, Endian.little);
  var at = 32;
  for (var i = 0; i < count; i++) {
    yield (data.getUint32(at, Endian.little), at);
    at += data.getUint32(at + 4, Endian.little);
  }
}

String _installName(ByteData data) {
  for (final (cmd, at) in _commands(data)) {
    if (cmd != _lcIdDylib) continue;
    final int start = at + data.getUint32(at + 8, Endian.little);
    final bytes = Uint8List.sublistView(data, start);
    return latin1.decode(bytes.sublist(0, bytes.indexOf(0)));
  }
  fail('no LC_ID_DYLIB');
}

String _minimumOs(ByteData data) {
  for (final (cmd, at) in _commands(data)) {
    if (cmd != _lcBuildVersion) continue;
    final int v = data.getUint32(at + 12, Endian.little);
    return '${v >> 16}.${(v >> 8) & 0xff}';
  }
  fail('no LC_BUILD_VERSION');
}

void main(List<String> args) {
  final Uint8List first = _library(args[0]).readAsBytesSync();
  final Uint8List second = _library(args[1]).readAsBytesSync();
  final Uint8List macos12 = _library(args[2]).readAsBytesSync();

  test('two runs give the same library', () {
    // Byte for byte, so the same SHA-256.
    expect(second, orderedEquals(first));
  });

  test('the library names itself by @rpath', () {
    expect(
      _installName(ByteData.sublistView(first)),
      '@rpath/libnative_add.dylib',
    );
  });

  test('no path of the build machine is in the library', () {
    final String text = latin1.decode(first);
    for (final marker in ['/execroot/', '/sandbox/', 'bazel-out/', '/Users/']) {
      expect(text, isNot(contains(marker)));
    }
  });

  test('the library is built for the lowest macOS of the app', () {
    expect(_minimumOs(ByteData.sublistView(macos12)), '12.0');
  });
}
