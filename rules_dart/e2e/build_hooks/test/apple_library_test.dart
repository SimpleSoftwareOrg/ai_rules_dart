// The library native_add's build hook links on a Mac: the same file from two
// runs at two output paths (so two sandboxes), named by `@rpath` and not by a
// path of the build machine, and built for the lowest macOS of the app. And
// native_pair's two libraries, one loading the other by the `@loader_path`
// install name its hook chose, which the rules keep.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:native_pair/native_pair.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

final _runfiles = Runfiles.create();

String _rlocation(String path) => _runfiles.rlocation(path);

/// The library [name] in a hook's output directory, or its one library.
File _library(String dir, [String? name]) => Directory(_rlocation(dir))
    .listSync(recursive: true)
    .whereType<File>()
    .singleWhere(
      (f) => name == null
          ? f.path.endsWith('.dylib')
          : f.uri.pathSegments.last == name,
    );

const _lcLoadDylib = 0xc;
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

/// The names of the dylib load commands [cmd] (`LC_ID_DYLIB`, `LC_LOAD_DYLIB`).
List<String> _dylibNames(ByteData data, int cmd) => [
  for (final (c, at) in _commands(data))
    if (c == cmd) _string(data, at + data.getUint32(at + 8, Endian.little)),
];

String _string(ByteData data, int start) {
  final bytes = Uint8List.sublistView(data, start);
  return latin1.decode(bytes.sublist(0, bytes.indexOf(0)));
}

String _installName(ByteData data) =>
    _dylibNames(data, _lcIdDylib).singleOrNull ?? fail('no LC_ID_DYLIB');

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
  final ByteData pairA = ByteData.sublistView(
    _library(args[3], 'libpair_a.dylib').readAsBytesSync(),
  );
  final ByteData pairB = ByteData.sublistView(
    _library(args[3], 'libnative_pair.dylib').readAsBytesSync(),
  );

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

  test('an @loader_path install name the hook chose stays', () {
    expect(_installName(pairA), '@loader_path/libpair_a.dylib');
    expect(
      _dylibNames(pairB, _lcLoadDylib),
      contains('@loader_path/libpair_a.dylib'),
    );
    // A missing one still becomes @rpath.
    expect(_installName(pairB), '@rpath/libnative_pair.dylib');
  });

  test('a library loads the other beside it by @loader_path', () {
    expect(twiceSum(2, 3), 10);
  });
}
