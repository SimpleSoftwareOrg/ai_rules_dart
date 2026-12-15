import 'dart:typed_data';

import 'package:test/test.dart';

import 'hook_apple_min_os.dart';

/// A thin 64-bit Mach-O header for [cpu] with one load command [cmd] naming
/// [version] (`xxxx.yy.zz` in nibbles) for [platform], after an unrelated
/// command.
Uint8List thin(
  int cmd,
  int version, {
  int cpu = cpuArm64,
  int platform = platformMacOS,
}) {
  final data = ByteData(32 + 16 + 24);
  data.setUint32(0, 0xfeedfacf, Endian.little);
  data.setUint32(4, cpu, Endian.little);
  data.setUint32(16, 2, Endian.little); // ncmds
  data.setUint32(20, 16 + 24, Endian.little); // sizeofcmds
  // LC_UUID, 24 bytes.
  data.setUint32(32, 0x1b, Endian.little);
  data.setUint32(36, 24, Endian.little);
  const int at = 32 + 24;
  data.setUint32(at, cmd, Endian.little);
  data.setUint32(at + 4, 16, Endian.little);
  if (cmd == 0x32) {
    data.setUint32(at + 8, platform, Endian.little);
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

List<Object> described(Uint8List bytes) => [
  for (final s in machOSlices(bytes)) [s.cpuType, s.platform, s.minimum],
];

void main() {
  test('reads LC_BUILD_VERSION with its CPU and platform', () {
    expect(described(thin(0x32, v(13, 0))), [
      [
        cpuArm64,
        platformMacOS,
        [13, 0, 0],
      ],
    ]);
    expect(
      machOSlices(thin(0x32, v(14, 0), platform: platformIOSSimulator))
          .single
          .platform,
      platformIOSSimulator,
    );
    expect(machOSlices(thin(0x32, v(12, 3, 1))).single.minimum, [12, 3, 1]);
  });

  test('reads LC_VERSION_MIN_MACOSX and LC_VERSION_MIN_IPHONEOS', () {
    final MachOSlice mac = machOSlices(thin(0x24, v(10, 15), cpu: cpuX86_64))
        .single;
    expect(
      [mac.cpuType, mac.platform, mac.minimum],
      [
        cpuX86_64,
        platformMacOS,
        [10, 15, 0],
      ],
    );
    final MachOSlice ios = machOSlices(thin(0x25, v(9, 0))).single;
    expect(
      [ios.platform, ios.minimum],
      [
        platformIOS,
        [9, 0, 0],
      ],
    );
  });

  test('reads each slice of a universal file', () {
    final List<MachOSlice> slices = machOSlices(
      fat([thin(0x24, v(10, 13), cpu: cpuX86_64), thin(0x32, v(11, 0))]),
    );
    expect(slices.map((s) => s.cpuType), [cpuX86_64, cpuArm64]);
    expect(slices.map((s) => s.minimum), [
      [10, 13, 0],
      [11, 0, 0],
    ]);
  });

  test('is empty for other files', () {
    expect(
      machOSlices(Uint8List.fromList('{"assets": []}'.codeUnits)),
      isEmpty,
    );
    expect(machOSlices(Uint8List(0)), isEmpty);
    // A Java class file shares the universal magic.
    final cls = ByteData(64)
      ..setUint32(0, 0xcafebabe)
      ..setUint32(4, 0x00000041);
    expect(machOSlices(cls.buffer.asUint8List()), isEmpty);
  });

  test('the protocol takes the major version', () {
    expect(majorVersion('12.0'), 12);
    expect(majorVersion('13'), 13);
    expect(majorVersion('15.4.1'), 15);
  });

  group('linker floors', () {
    // What ld-27200 writes for a request below them (see `linkerFloor`).
    test('arm64 macOS is 11.0, the arm64 iOS simulator 14.0', () {
      expect(
        linkerFloor(const MachOSlice(cpuArm64, platformMacOS, [11, 0, 0])),
        [11, 0, 0],
      );
      expect(
        linkerFloor(
          const MachOSlice(cpuArm64, platformIOSSimulator, [14, 0, 0]),
        ),
        [14, 0, 0],
      );
    });

    test('x86_64 and arm64 iOS devices have none', () {
      expect(
        linkerFloor(const MachOSlice(cpuX86_64, platformMacOS, [10, 9, 0])),
        isNull,
      );
      expect(
        linkerFloor(
          const MachOSlice(cpuX86_64, platformIOSSimulator, [12, 0, 0]),
        ),
        isNull,
      );
      expect(
        linkerFloor(const MachOSlice(cpuArm64, platformIOS, [12, 0, 0])),
        isNull,
      );
    });
  });

  group('minimumAboveApp', () {
    test('an arm64 Mac library at 11.0 is fine for a macOS 10.15 app', () {
      // The false failure: the linker makes 11.0 of the hook's 10.15.
      expect(
        minimumAboveApp([
          const MachOSlice(cpuArm64, platformMacOS, [11, 0, 0]),
        ], '10.15'),
        isNull,
      );
    });

    test('an arm64 simulator library at 14.0 is fine for an iOS 12 app', () {
      expect(
        minimumAboveApp([
          const MachOSlice(cpuArm64, platformIOSSimulator, [14, 0, 0]),
        ], '12.0'),
        isNull,
      );
    });

    test('above the floor, the slice is still too new', () {
      expect(
        minimumAboveApp([
          const MachOSlice(cpuArm64, platformMacOS, [12, 0, 0]),
        ], '10.15'),
        [12, 0, 0],
      );
    });

    test('an x86_64 slice has no floor', () {
      expect(
        minimumAboveApp([
          const MachOSlice(cpuX86_64, platformMacOS, [11, 0, 0]),
          const MachOSlice(cpuArm64, platformMacOS, [11, 0, 0]),
        ], '10.15'),
        [11, 0, 0],
      );
    });

    test('an arm64 iOS device slice has no floor', () {
      expect(
        minimumAboveApp([
          const MachOSlice(cpuArm64, platformIOS, [14, 0, 0]),
        ], '12.0'),
        [14, 0, 0],
      );
    });
  });

  group('minimumOsMessage', () {
    String? message(String app, List<int> lib, {bool fail = false}) =>
        minimumOsMessage(
          packageName: 'native_add',
          library: 'libnative_add.dylib',
          os: 'macOS',
          appMinimum: app,
          slices: [MachOSlice(cpuArm64, platformMacOS, lib)],
          fail: fail,
        );

    test('warns, naming the package and both versions', () {
      final String? w = message('13', [14, 0, 0]);
      expect(w, startsWith('WARNING: '));
      expect(w, contains('package:native_add'));
      expect(w, contains('libnative_add.dylib'));
      expect(w, contains('minimum macOS version is 14.0'));
      expect(w, contains("app's minimum macOS version is 13"));
      expect(w, isNot(contains(minimumOsFeature)));
    });

    test('fails, naming the package, both versions and the opt-out', () {
      final String? e = message('12.0', [13, 0, 0], fail: true);
      expect(e, startsWith('ERROR: '));
      expect(e, contains('package:native_add'));
      expect(e, contains('minimum macOS version is 13.0'));
      expect(e, contains("app's minimum macOS version is 12.0"));
      expect(e, contains('--features=-dart_hook_minimum_os_check'));
    });

    test('is silent at or below the app', () {
      for (final fail in [false, true]) {
        expect(message('12.0', [12, 0, 0], fail: fail), isNull);
        expect(message('12.3', [12, 0, 0], fail: fail), isNull);
        expect(message('13', [12, 0, 0], fail: fail), isNull);
      }
    });

    test('is silent for the arm64 floor below an app at 10.15', () {
      expect(message('10.15', [11, 0, 0], fail: true), isNull);
    });

    test('compares minor versions', () {
      expect(message('12.3', [12, 4, 0]), isNotNull);
    });
  });
}
