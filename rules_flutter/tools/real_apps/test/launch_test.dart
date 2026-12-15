/// Unit tests for the launch of a real app: `app.yaml`'s `launch`, the
/// pictures of a screen, and when a launch is skipped.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/build.dart';
import 'package:real_apps/launch.dart';
import 'package:real_apps/screen.dart';
import 'package:test/test.dart';

/// A screen of [width] x [height] in one color, with [paint] applied.
Screen _screen(
  int width,
  int height, {
  int color = 0xffffff,
  void Function(Uint8List rgba)? paint,
}) {
  final rgba = Uint8List(width * height * 4);
  for (var i = 0; i < width * height; i++) {
    rgba[i * 4] = color >> 16 & 0xff;
    rgba[i * 4 + 1] = color >> 8 & 0xff;
    rgba[i * 4 + 2] = color & 0xff;
    rgba[i * 4 + 3] = 255;
  }
  paint?.call(rgba);
  return Screen(width, height, rgba);
}

/// Entry point.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('launch_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('judgeScreen', () {
    test('one color is blank', () {
      final ScreenVerdict v = judgeScreen(_screen(480, 800));
      expect(v.blank, isTrue);
      expect(v.dominantShare, 1.0);
    });

    test('a status bar on a blank screen is still blank', () {
      // Icons in the top 8%, which is left out.
      final Screen s = _screen(
        480,
        800,
        paint: (rgba) {
          for (var i = 0; i < 480 * 50; i++) {
            rgba[i * 4] = i * 7 & 0xff;
            rgba[i * 4 + 1] = i * 13 & 0xff;
          }
        },
      );
      expect(judgeScreen(s).blank, isTrue);
    });

    test('a small logo on one color is blank', () {
      // A splash: 2% of the screen in a few colors.
      final Screen s = _screen(
        480,
        800,
        paint: (rgba) {
          for (var y = 380; y < 420; y++) {
            for (var x = 220; x < 260; x++) {
              final int i = (y * 480 + x) * 4;
              rgba[i] = x * 5 & 0xff;
              rgba[i + 1] = y * 3 & 0xff;
            }
          }
        },
      );
      expect(judgeScreen(s).blank, isTrue);
    });

    test('a drawn screen is not blank', () {
      final Screen s = _screen(
        480,
        800,
        paint: (rgba) {
          for (var i = 0; i < 480 * 800; i++) {
            final int y = i ~/ 480;
            rgba[i * 4] = y ~/ 4 & 0xff;
            rgba[i * 4 + 1] = (i % 480) ~/ 2 & 0xff;
          }
        },
      );
      final ScreenVerdict v = judgeScreen(s);
      expect(v.blank, isFalse, reason: '$v');
      expect(v.colors, greaterThan(8));
    });
  });

  group('decodeAndroidScreencap', () {
    Uint8List raw(int width, int height, {required bool colorSpace}) {
      final b = BytesBuilder()
        ..add(_le32(width))
        ..add(_le32(height))
        ..add(_le32(1));
      if (colorSpace) b.add(_le32(0));
      for (var i = 0; i < width * height; i++) {
        b.add([i & 0xff, 2, 3, 255]);
      }
      return b.takeBytes();
    }

    for (final colorSpace in [false, true]) {
      test('reads a header of ${colorSpace ? 16 : 12} bytes', () {
        final Screen s = decodeAndroidScreencap(
          raw(3, 2, colorSpace: colorSpace),
        );
        expect([s.width, s.height], [3, 2]);
        expect(s.rgb(1, 1), 4 << 16 | 2 << 8 | 3);
      });
    }

    test('refuses another pixel format', () {
      final Uint8List bytes = raw(1, 1, colorSpace: false);
      bytes[8] = 4;
      expect(
        () => decodeAndroidScreencap(bytes),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('decodeBmp', () {
    Uint8List bmp(int width, int height, int bits, {required bool topDown}) {
      final int stride = ((width * bits + 31) ~/ 32) * 4;
      final b = BytesBuilder()
        ..add([0x42, 0x4d])
        ..add(_le32(54 + stride * height))
        ..add(_le32(0))
        ..add(_le32(54))
        ..add(_le32(40))
        ..add(_le32(width))
        ..add(_le32(topDown ? -height : height))
        ..add([1, 0, bits, 0])
        ..add(_le32(0))
        ..add(List<int>.filled(20, 0));
      for (var row = 0; row < height; row++) {
        // The row of the picture this stored row holds.
        final int y = topDown ? row : height - 1 - row;
        final line = <int>[];
        for (var x = 0; x < width; x++) {
          line.addAll([x, y, 200]); // blue, green, red
          if (bits == 32) line.add(255);
        }
        while (line.length < stride) {
          line.add(0);
        }
        b.add(line);
      }
      return b.takeBytes();
    }

    for (final bits in [24, 32]) {
      for (final topDown in [false, true]) {
        test('reads $bits bits, ${topDown ? 'top down' : 'bottom up'}', () {
          final Screen s = decodeBmp(bmp(3, 2, bits, topDown: topDown));
          expect([s.width, s.height], [3, 2]);
          expect(s.rgb(2, 1), 200 << 16 | 1 << 8 | 2);
          expect(s.rgb(0, 0), 200 << 16);
        });
      }
    }
  });

  group('app.yaml launch', () {
    void makeApp(String launch, {String hosts = '[linux, macos]'}) {
      final String dir = p.join(tmp.path, 'apps', 'demo');
      File(p.join(dir, 'app.yaml'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('''
schema: real-app/1
repository: https://github.com/example/app
commit: 0123456789abcdef0123456789abcdef01234567
licence: MIT
version: 1.2.3+4
flutter: 3.47.7
hosts: $hosts
known_failures: []
$launch''');
      File(p.join(dir, 'overlay', 'MODULE.bazel'))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('module()');
      File(p.join(dir, 'e2e.yaml')).writeAsStringSync(
        'schema: mivr-e2e-spec/1\ncommands:\n'
        '  - name: apk\n    run: bazel build //:apk\n',
      );
    }

    Matcher refusal(String text) => throwsA(
      isA<RealAppException>().having(
        (e) => e.message,
        'message',
        contains(text),
      ),
    );

    RealApp load() => loadRealApp(p.join(tmp.path, 'apps'), 'demo');

    test('reads the launches', () {
      makeApp('''
launch:
  - device: android_emulator
    target: //:apk
    flags: [--config=android]
    id: com.example.app
    built_by: apk
  - device: ios_simulator
    target: //:ios
    flags: [-c, dbg, --ios_multi_cpus=sim_arm64]
    id: com.example.app
''');
      final List<LaunchTarget> launch = load().launch;
      expect(launch.map((l) => l.host), ['linux', 'macos']);
      expect(launch.first.flags, ['--config=android']);
      expect(launch.first.builtBy, 'apk');
      expect(launch.last.flags, ['-c', 'dbg', '--ios_multi_cpus=sim_arm64']);
      expect(launch.last.builtBy, isNull);
    });

    test('an app without launch starts nowhere', () {
      makeApp('');
      expect(load().launch, isEmpty);
    });

    test('refuses an unknown device', () {
      makeApp('launch:\n  - {device: phone, target: //:a, id: x}\n');
      expect(load, refusal('device must be one of'));
    });

    test('refuses a device whose host the app does not build on', () {
      makeApp(
        'launch:\n  - {device: ios_simulator, target: //:a, id: x}\n',
        hosts: '[linux]',
      );
      expect(load, refusal('needs the host macos'));
    });

    test('refuses built_by of a command e2e.yaml does not have', () {
      makeApp(
        'launch:\n  - {device: android_emulator, target: //:a, id: x, built_by: b}\n',
      );
      expect(load, refusal('built_by "b" is no command'));
    });

    test('refuses a device twice and a target that is not //...', () {
      makeApp(
        'launch:\n  - {device: android_emulator, target: //:a, id: x}\n'
        '  - {device: android_emulator, target: //:b, id: x}\n',
      );
      expect(load, refusal('android_emulator twice'));
      makeApp('launch:\n  - {device: android_emulator, target: :a, id: x}\n');
      expect(load, refusal('is not //...'));
    });
  });

  group('skipReason', () {
    const launch = LaunchTarget(
      device: 'android_emulator',
      target: '//:apk',
      flags: [],
      id: 'x',
      builtBy: 'apk',
    );

    test('a build without a failure of its command starts the app', () {
      expect(skipReason(launch, null), isNull);
      const build = BuildResult(
        app: 'demo',
        host: 'linux',
        failures: [StepFailure(command: 'other')],
      );
      expect(skipReason(launch, build), isNull);
    });

    test('a known failure of its command skips it, naming the issue', () {
      const build = BuildResult(
        app: 'demo',
        host: 'linux',
        failures: [StepFailure(command: 'apk', knownIssue: 'https://x/667')],
      );
      expect(skipReason(launch, build), contains('as known (https://x/667)'));
    });

    test('another failure of its command skips it too', () {
      const build = BuildResult(
        app: 'demo',
        host: 'linux',
        failures: [StepFailure(command: 'apk')],
      );
      expect(
        skipReason(launch, build),
        contains('"apk" failed (see the build)'),
      );
    });

    test('a launch that no command builds is never skipped', () {
      const own = LaunchTarget(
        device: 'ios_simulator',
        target: '//:ios',
        flags: [],
        id: 'x',
      );
      const build = BuildResult(
        app: 'demo',
        host: 'macos',
        failures: [StepFailure(command: 'apk')],
      );
      expect(skipReason(own, build), isNull);
    });
  });

  group('pickSimulator', () {
    Map<String, Object?> runtime(
      String id,
      String version,
      List<String> phones, {
      bool available = true,
      String platform = 'iOS',
    }) => {
      'identifier': id,
      'name': 'iOS $version',
      'version': version,
      'platform': platform,
      'isAvailable': available,
      'supportedDeviceTypes': [
        for (final name in phones)
          {'identifier': 'type.$name', 'name': name, 'productFamily': 'iPhone'},
        {
          'identifier': 'type.iPad',
          'name': 'iPad Pro',
          'productFamily': 'iPad',
        },
      ],
    };

    test('takes the newest runtime and its newest plain iPhone', () {
      final SimulatorChoice c = pickSimulator({
        'runtimes': [
          runtime('ios-26-10', '26.10', ['iPhone 16 Pro', 'iPhone 16']),
          runtime('ios-26-5', '26.5', ['iPhone 15']),
          // One device only, of the same version: not this one.
          runtime('ios-26-10-duo', '26.10', ['iPhone Duo']),
          runtime('ios-27', '27.0', ['iPhone 18'], available: false),
          runtime('tvos-27', '27.0', ['iPhone 18'], platform: 'tvOS'),
        ],
      });
      expect(c.runtime, 'ios-26-10');
      expect(c.deviceName, 'iPhone 16');
    });

    test('of the iPhones, the plain one with the highest number', () {
      final SimulatorChoice c = pickSimulator({
        'runtimes': [
          runtime('ios-27-2', '27.2', [
            'iPhone 18 Pro',
            'iPhone Air',
            'iPhone 17',
            'iPhone 16',
            'iPhone SE (3rd generation)',
            'iPhone 11',
          ]),
        ],
      });
      expect(c.deviceType, 'type.iPhone 17');
    });

    test('without a plain one, the first iPhone', () {
      final SimulatorChoice c = pickSimulator({
        'runtimes': [
          runtime('ios', '27.2', ['iPhone Duo', 'iPhone Air']),
        ],
      });
      expect(c.deviceName, 'iPhone Duo');
    });

    test('refuses a listing without an iOS runtime with an iPhone', () {
      expect(
        () => pickSimulator({'runtimes': <Object?>[]}),
        throwsA(isA<RealAppException>()),
      );
    });
  });

  test('the AVD is the one of flutter_integration_test', () {
    final String srcdir = Platform.environment['TEST_SRCDIR']!;
    final String workspace = Platform.environment['TEST_WORKSPACE']!;
    final String launcher = File(
      p.join(
        srcdir,
        workspace,
        'flutter/private/tools/flutter_integration_test_android.dart',
      ),
    ).readAsStringSync();
    final String body = RegExp(
      r'String buildAndroidAvdConfigContent\(\{.*?\}\) =>\n(.*?);\n',
      dotAll: true,
    ).firstMatch(launcher)!.group(1)!;
    final String expected = RegExp("'([^']*)'")
        .allMatches(body)
        .map((m) => m.group(1)!)
        .join()
        .replaceAll(r'\n', '\n')
        .replaceAll(r'$avdName', 'test')
        .replaceAll(r'$apiLevel', '35');
    expect(launcherAvdConfig, expected);
  });
}

List<int> _le32(int v) =>
    (ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List();
