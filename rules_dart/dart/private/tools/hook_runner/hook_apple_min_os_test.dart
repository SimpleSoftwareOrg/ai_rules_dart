import 'dart:typed_data';

import 'package:test/test.dart';

import 'hook_apple_min_os.dart';

/// A thin 64-bit Mach-O header with one load command [cmd] naming
/// [version] (`xxxx.yy.zz` in nibbles), after an unrelated command.
Uint8List thin(int cmd, int version) {
  final data = ByteData(32 + 16 + 24);
  data.setUint32(0, 0xfeedfacf, Endian.little);
  data.setUint32(16, 2, Endian.little); // ncmds
  data.setUint32(20, 16 + 24, Endian.little); // sizeofcmds
  // LC_UUID, 24 bytes.
  data.setUint32(32, 0x1b, Endian.little);
  data.setUint32(36, 24, Endian.little);
  const int at = 32 + 24;
  data.setUint32(at, cmd, Endian.little);
  data.setUint32(at + 4, 16, Endian.little);
  if (cmd == 0x32) {
    data.setUint32(at + 8, 1, Endian.little); // platform MACOS
    data.setUint32(at + 12, version, Endian.little);
  } else {
    data.setUint32(at + 8, version, Endian.little);
  }
  return data.buffer.asUint8List();
}

Uint8List fat(List<Uint8List> slices) {
  final int headers = 8 + 20 * slices.length;
  final int total = headers + slices.fold(0, (n, s) => n + s.length);
  final out = Uint8List(total);
  final data = ByteData.sublistView(out);
  data.setUint32(0, 0xcafebabe);
  data.setUint32(4, slices.length);
  var offset = headers;
  for (var i = 0; i < slices.length; i++) {
    data.setUint32(8 + i * 20 + 8, offset);
    data.setUint32(8 + i * 20 + 12, slices[i].length);
    out.setRange(offset, offset + slices[i].length, slices[i]);
    offset += slices[i].length;
  }
  return out;
}

int v(int major, int minor, [int patch = 0]) =>
    major << 16 | minor << 8 | patch;

void main() {
  test('reads LC_BUILD_VERSION', () {
    expect(machOMinimumOs(thin(0x32, v(13, 0))), [13, 0, 0]);
    expect(machOMinimumOs(thin(0x32, v(12, 3, 1))), [12, 3, 1]);
  });

  test('reads LC_VERSION_MIN_MACOSX and LC_VERSION_MIN_IPHONEOS', () {
    expect(machOMinimumOs(thin(0x24, v(10, 15))), [10, 15, 0]);
    expect(machOMinimumOs(thin(0x25, v(15, 0))), [15, 0, 0]);
  });

  test('takes the highest slice of a universal file', () {
    expect(machOMinimumOs(fat([thin(0x32, v(11, 0)), thin(0x32, v(13, 0))])), [
      13,
      0,
      0,
    ]);
  });

  test('is null for other files', () {
    expect(
      machOMinimumOs(Uint8List.fromList('{"assets": []}'.codeUnits)),
      isNull,
    );
    expect(machOMinimumOs(Uint8List(0)), isNull);
    // A Java class file shares the universal magic.
    final cls = ByteData(64)
      ..setUint32(0, 0xcafebabe)
      ..setUint32(4, 0x00000041);
    expect(machOMinimumOs(cls.buffer.asUint8List()), isNull);
  });

  test('the protocol takes the major version', () {
    expect(majorVersion('12.0'), 12);
    expect(majorVersion('13'), 13);
    expect(majorVersion('15.4.1'), 15);
  });

  group('minimumOsWarning', () {
    String? warn(String app, List<int> lib) => minimumOsWarning(
      packageName: 'native_add',
      library: 'libnative_add.dylib',
      os: 'macOS',
      appMinimum: app,
      libraryMinimum: lib,
    );

    test('names the package when the library needs a newer OS', () {
      final String? w = warn('12.0', [13, 0, 0]);
      expect(w, contains('package:native_add'));
      expect(w, contains('libnative_add.dylib'));
      expect(w, contains('macOS 13.0'));
      expect(w, contains('macOS 12.0'));
    });

    test('is silent at or below the app', () {
      expect(warn('12.0', [12, 0, 0]), isNull);
      expect(warn('12.3', [12, 0, 0]), isNull);
      expect(warn('13', [12, 0, 0]), isNull);
    });

    test('compares minor versions', () {
      expect(warn('12.3', [12, 4, 0]), isNotNull);
    });
  });
}
