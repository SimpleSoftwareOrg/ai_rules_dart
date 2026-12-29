/// Unit tests for the launch of a real app: `app.yaml`'s `launch`, the
/// pictures of a screen, and when a launch is skipped.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:e2e_runner/staging.dart';
import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/build.dart';
import 'package:real_apps/launch.dart';
import 'package:real_apps/screen.dart';
import 'package:runfiles/runfiles.dart';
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

/// What `simctl list -j runtimes` says of one runtime with one iPhone.
const String _runtimes =
    '{"runtimes": [{"identifier": "r", "version": "27.0", "platform": "iOS", '
    '"isAvailable": true, "supportedDeviceTypes": [{"identifier": "t", '
    '"name": "iPhone 18", "productFamily": "iPhone"}]}]}';

/// An app that starts in the iOS simulator.
RealApp _demo(String directory) => RealApp(
  name: 'demo',
  directory: directory,
  repository: 'https://github.com/example/app',
  commit: '0123456789abcdef0123456789abcdef01234567',
  licence: 'MIT',
  version: '1.0.0',
  flutter: '3.47.7',
  hosts: const ['linux', 'macos'],
  pubGet: const [],
  knownFailures: const [],
  launch: const [
    LaunchTarget(
      device: 'ios_simulator',
      target: '//:ios',
      flags: [],
      id: 'x',
    ),
  ],
);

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
        failures: [
          StepFailure(
            command: 'apk',
            knownIssue: 'https://github.com/o/r/issues/667',
          ),
        ],
      );
      expect(
        skipReason(launch, build),
        contains(
          'as known failure #667 (https://github.com/o/r/issues/667)',
        ),
      );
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

  group('launchSummary', () {
    test('names each launch, and the issue of a skipped one', () {
      final String summary = launchSummary('zulip', 'linux', const [
        LaunchResult(
          device: 'android_emulator',
          status: LaunchStatus.skipped,
          message: 'not built:\n"apk" failed',
          knownIssue: 'https://github.com/o/r/issues/667',
        ),
        LaunchResult(
          device: 'ios_simulator',
          status: LaunchStatus.failed,
          message: 'no first screen',
        ),
      ]);
      expect(summary, startsWith('### Launch of zulip on linux\n'));
      expect(
        summary,
        contains(
          '- `android_emulator`: skipped: known failure #667. '
          'not built: "apk" failed\n',
        ),
      );
      expect(summary, contains('- `ios_simulator`: **failed**.'));
    });

    test('issueName', () {
      expect(issueName('https://github.com/o/r/issues/430'), '#430');
      expect(issueName('https://example.com/x'), 'https://example.com/x');
    });
  });

  test('an app with no launch on the host fails', () async {
    await expectLater(
      launchRealApp(
        LaunchOptions(
          app: _demo(tmp.path),
          workDir: tmp.path,
          keepRoot: tmp.path,
          host: 'linux',
          shotsDir: p.join(tmp.path, 'shots'),
        ),
      ),
      throwsA(
        isA<RealAppException>().having(
          (e) => e.message,
          'message',
          contains('has no launch on linux'),
        ),
      ),
    );
  });

  group('device outputs', () {
    test('runningBoardRole', () {
      expect(
        runningBoardRole(
          '2026-12-15 23:44:01.304 Df runningboardd[60652:5a5e494] '
          '[com.apple.runningboard:monitor] Calculated state for '
          'app<com.apple.mobilecal((null))>: running-active (role: '
          'UserInteractiveFocal) (endowments: {(',
        ),
        (app: 'com.apple.mobilecal', role: focalRole),
      );
      expect(
        runningBoardRole(
          'Calculated state for app<org.zulip.Zulip(501)>: running-active '
          '(role: Background) (endowments',
        ),
        (app: 'org.zulip.Zulip', role: 'Background'),
      );
      expect(runningBoardRole('Calculated state for extension<x>'), isNull);
    });

    test('vmServiceUri', () {
      expect(
        vmServiceUri(
          'Runner[1:2] flutter: The Dart VM service is listening on '
          'http://127.0.0.1:50300/AbCd=/',
        ),
        Uri.parse('http://127.0.0.1:50300/AbCd=/'),
      );
      expect(
        vmServiceUri('Dart VM service is listening on http://[::1]:1/t'),
        Uri.parse('http://[::1]:1/t/'),
      );
      expect(vmServiceUri('flutter: hello'), isNull);
    });

    group('androidForeground', () {
      const id = 'com.example.app';
      const front =
          '  topResumedActivity=ActivityRecord{1a2b u0 '
          'com.example.app/.MainActivity t12}\n';
      const focus =
          '  mCurrentFocus=Window{3c4d u0 '
          'com.example.app/com.example.app.MainActivity}\n';

      test('the app in front', () {
        expect(androidForeground(front, focus, id), isNull);
        // Older releases name it mResumedActivity.
        expect(
          androidForeground(
            front.replaceFirst('topResumedActivity', 'mResumedActivity'),
            focus,
            id,
          ),
          isNull,
        );
        // Android 10+ reports ResumedActivity and puts mCurrentFocus under
        // `dumpsys window displays`.
        expect(
          androidForeground(
            '  ResumedActivity: ActivityRecord{738d6a0 u0 '
                'com.example.app/.MainActivity t5}\n',
            'WINDOW MANAGER DISPLAY CONTENTS (dumpsys window displays)\n'
                '  Display: mDisplayId=0\n'
                '    mCurrentFocus=Window{3c4d u0 '
                'com.example.app/com.example.app.MainActivity}\n',
            id,
          ),
          isNull,
        );
        expect(
          androidForeground(
            '  ResumedActivity: ActivityRecord{738d6a0 u0 '
                'com.example.app/.MainActivity t5}\n',
            'WINDOW MANAGER WINDOWS (dumpsys window windows)\n',
            id,
          ),
          'resumed activity: ActivityRecord{738d6a0 u0 '
          'com.example.app/.MainActivity t5}; focus: none',
        );
      });

      test('the launcher in front', () {
        expect(
          androidForeground(
            '  topResumedActivity=ActivityRecord{9 u0 '
                'com.android.launcher3/.uioverrides.QuickstepLauncher t1}\n',
            '  mCurrentFocus=Window{8 u0 com.android.launcher3/x}\n',
            id,
          ),
          contains('com.android.launcher3'),
        );
      });

      test('a system dialog over the app', () {
        expect(
          androidForeground(
            front,
            '  mCurrentFocus=Window{5 u0 Application Not Responding: '
            'com.example.app}\n',
            id,
          ),
          contains('Application Not Responding'),
        );
        expect(
          androidForeground(front, '  mCurrentFocus=null\n', id),
          isNotNull,
        );
      });

      test('another app whose id starts the same', () {
        expect(
          androidForeground(
            front.replaceAll(id, '$id.debug'),
            focus.replaceAll(id, '$id.debug'),
            id,
          ),
          isNotNull,
        );
      });
    });
  });

  group('screenChange', () {
    test('the same screen, and one with a new clock, do not change', () {
      final Screen a = _screen(480, 800, paint: _pattern);
      expect(screenChange(a, _screen(480, 800, paint: _pattern)), 0);
      // The status bar is left out.
      final Screen clock = _screen(
        480,
        800,
        paint: (rgba) {
          _pattern(rgba);
          for (var i = 0; i < 480 * 40; i++) {
            rgba[i * 4] ^= 0xff;
          }
        },
      );
      expect(screenChange(a, clock), 0);
    });

    test('a new page changes', () {
      final Screen a = _screen(480, 800, paint: _pattern);
      final Screen b = _screen(
        480,
        800,
        color: 0x204060,
        paint: (rgba) {
          _pattern(rgba);
          for (int i = 480 * 200; i < 480 * 600; i++) {
            rgba[i * 4 + 2] ^= 0x80;
          }
        },
      );
      expect(screenChange(a, b), greaterThan(0.4));
      expect(screenChange(a, _screen(10, 10)), 1);
    });
  });

  group('watchLaunch', () {
    const launch = LaunchTarget(
      device: 'android_emulator',
      target: '//:apk',
      flags: [],
      id: 'com.example.app',
    );

    Future<LaunchResult> watch(_FakeDevice device) => watchLaunch(
      launch,
      device,
      p.join(tmp.path, 'shot.png'),
      budget: const Duration(milliseconds: 400),
      poll: const Duration(milliseconds: 1),
      settle: Duration.zero,
      after: const Duration(milliseconds: 1),
      gone: const Duration(milliseconds: 100),
      slow: const Duration(milliseconds: 60),
      patience: const Duration(milliseconds: 200),
    );

    final Screen page = _screen(480, 800, paint: _pattern);
    final Screen splash = _screen(480, 800, color: 0x0f62fe);

    test('a stable drawn screen of the app in front counts', () async {
      final device = _FakeDevice(screens: [splash, splash, page, page, page]);
      final LaunchResult r = await watch(device);
      expect(r.status, LaunchStatus.started, reason: r.message);
      expect(r.message, contains('in front, stable'));
      expect(device.pictures, 1);
    });

    test('a splash, however long, never counts', () async {
      final LaunchResult r = await watch(_FakeDevice(screens: [splash]));
      expect(r.status, LaunchStatus.failed);
      expect(r.message, contains('the screen is blank'));
    });

    test('a screen that keeps changing never counts', () async {
      final Screen other = _screen(
        480,
        800,
        paint: (rgba) {
          _pattern(rgba);
          for (int i = 480 * 100; i < 480 * 700; i++) {
            rgba[i * 4 + 1] ^= 0x80;
          }
        },
      );
      final LaunchResult r = await watch(
        _FakeDevice(
          screens: [
            for (var i = 0; i < 5000; i++)
              if (i.isEven) page else other,
          ],
        ),
      );
      expect(r.status, LaunchStatus.failed);
      expect(r.message, contains('the screen still changes'));
    });

    test(
      'a drawn screen of something in front of the app does not count',
      () async {
        final LaunchResult r = await watch(
          _FakeDevice(screens: [page], front: 'focus: a system dialog'),
        );
        expect(r.status, LaunchStatus.failed);
        expect(r.message, contains('not in front: focus: a system dialog'));
      },
    );

    test('before the first frame nothing counts', () async {
      final LaunchResult r = await watch(
        _FakeDevice(screens: [page], frame: 'no first frame'),
      );
      expect(r.status, LaunchStatus.failed);
      expect(r.message, contains('no first frame'));
    });

    test('an app that started again fails', () async {
      final LaunchResult r = await watch(
        _FakeDevice(screens: [page], pids: [100, 101]),
      );
      expect(r.status, LaunchStatus.failed);
      expect(r.message, 'the app started again (process 100, then 101)');
    });

    test('an app that ends after its first screen fails', () async {
      // Two looks at the screen, then the app is gone.
      final device = _FakeDevice(screens: [page], pids: [100, 100])
        ..pidsThen = null;
      final LaunchResult r = await watch(device);
      expect(r.status, LaunchStatus.failed);
      expect(r.message, 'the app ended after its first screen');
    });

    test(
      'transient screencap FormatException retries until stable screen',
      () async {
        final device = _FakeDevice(
          screens: [
            const FormatException('screencap: shorter than its header'),
            const FormatException('screencap: shorter than its header'),
            page,
            page,
          ],
        );
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.started, reason: r.message);
        expect(r.message, contains('in front, stable'));
        expect(device.pictures, 1);
        expect(device.logs, 1);
      },
    );

    test(
      'transient RealAppException retries until stable screen',
      () async {
        final device = _FakeDevice(
          screens: [
            const RealAppException('simctl io screenshot failed'),
            page,
            page,
          ],
        );
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.started, reason: r.message);
        expect(r.message, contains('in front, stable'));
        expect(device.pictures, 1);
        expect(device.logs, 1);
      },
    );

    test(
      'screen capture failure resets previous frame before comparing again',
      () async {
        final device = _FakeDevice(
          screens: [
            page,
            const FormatException('screencap: shorter than its header'),
            page,
          ],
        );
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.started, reason: r.message);
        expect(device.screenCalls, 4);
      },
    );

    test(
      'persistent screencap FormatException fails after budget and still '
      'captures picture and logs',
      () async {
        final device = _FakeDevice(
          screens: [
            const FormatException('screencap: shorter than its header'),
          ],
        );
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.failed);
        expect(r.message, contains('screen capture failed'));
        expect(device.pictures, 1);
        expect(device.logs, 1);
      },
    );

    test(
      'persistent RealAppException from screen fails after budget and still '
      'captures picture and logs',
      () async {
        final device = _FakeDevice(
          screens: [
            const RealAppException('simctl io screenshot failed'),
          ],
        );
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.failed);
        expect(r.message, contains('screen capture failed'));
        expect(device.pictures, 1);
        expect(device.logs, 1);
      },
    );

    test('a slow start takes nothing from the time of the screen', () async {
      final LaunchResult r = await watch(
        _FakeDevice(
          screens: [page],
          startTakes: const Duration(milliseconds: 500),
        ),
      );
      expect(r.status, LaunchStatus.started, reason: r.message);
    });

    group('silence', () {
      const silent = DeviceSilentException('no answer in 120s');
      void after(int milliseconds, void Function() then) =>
          Timer(Duration(milliseconds: milliseconds), then);
      final Matcher isSilent = throwsA(isA<DeviceSilentException>());

      test('is waited out', () async {
        for (final device in [
          _FakeDevice(screens: [silent, page]),
          _FakeDevice(screens: [page], pids: [silent, silent, 100]),
        ]) {
          final LaunchResult r = await watch(device);
          expect(r.status, LaunchStatus.started, reason: r.message);
        }
      });

      test('to the end is the fault of the device', () async {
        await expectLater(watch(_FakeDevice(screens: [silent])), isSilent);
        await expectLater(
          watch(_FakeDevice(screens: [page], pids: [silent])),
          isSilent,
        );
        // The app had said nothing: it may never have been started.
        await expectLater(
          watch(
            _FakeDevice(
              screens: [page],
              pids: [silent],
              frame: 'no VM service',
              spoke: false,
            ),
          ),
          isSilent,
        );
      });

      test('names the last seen of the app', () async {
        await expectLater(
          watch(_FakeDevice(screens: [page, silent])),
          throwsA(
            isA<DeviceSilentException>().having(
              (e) => e.message,
              'message',
              'no answer in 120s; last seen of the app: one picture of the '
                  'screen so far',
            ),
          ),
        );
      });

      test('after the first screen is the fault of the device', () async {
        await expectLater(
          watch(_FakeDevice(screens: [page], pids: [100, 100, silent])),
          isSilent,
        );
      });

      Future<void> isTheApps(_FakeDevice device, String fault) async {
        final LaunchResult r = await watch(device);
        expect(r.status, LaunchStatus.failed);
        expect(r.message, contains('$fault; then no answer in 120s'));
      }

      test('after a blank screen is not', () async {
        await isTheApps(
          _FakeDevice(screens: [splash, silent]),
          '1 colors)',
        );
        await isTheApps(
          _FakeDevice(screens: [splash], pids: [100, silent]),
          '1 colors)',
        );
      });

      test('of the pictures while the app ended is not', () async {
        final screens = <Object>[];
        final device = _FakeDevice(screens: screens);
        // The last picture: the time is up when it fails.
        screens.add(
          _Slow(silent, () async {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            device.pidsThen = null;
          }),
        );
        await isTheApps(device, 'the app ended');
      });

      test('after the app was seen to have ended is not', () async {
        await isTheApps(
          _FakeDevice(screens: [page], pids: [null, silent]),
          'the app does not run (it ended, or never started)',
        );
      });

      test('of an app that lacks something for two minutes is not', () async {
        await isTheApps(
          _FakeDevice(screens: [page], pids: [silent], frame: 'no first frame'),
          'no first frame',
        );
        await isTheApps(
          _FakeDevice(screens: [page], pids: [silent], front: 'a dialog'),
          'the app is not in front: a dialog',
        );
      });

      test('of a machine that stalls is not blamed on the app', () async {
        // The app was late when the device fell silent. Asked again and again
        // it has drawn, then come to the front.
        final device = _FakeDevice(
          screens: [page],
          frame: 'no first frame',
          front: 'a dialog',
        );
        after(200, () => device.pidsThen = silent);
        var asked = 0;
        device.onFrame = () {
          if (device.pidsThen != silent) return;
          asked++;
          if (asked == 2) device.frame = null;
          if (asked == 3) device.front = null;
        };
        await expectLater(watch(device), isSilent);
      });

      test('of an app that never spoke: late is what was seen', () async {
        // After [slow], 60 ms, or before it.
        for (final (int at, bool failed) in [(200, true), (20, false)]) {
          for (final (String? frame, String? front, String fault) in [
            ('no first frame', null, 'no first frame'),
            (null, 'a dialog', 'the app is not in front: a dialog'),
          ]) {
            final device = _FakeDevice(
              screens: [page],
              frame: frame,
              front: front,
              spoke: false,
            );
            after(at, () => device.pidsThen = silent);
            await (failed
                ? isTheApps(device, fault)
                : expectLater(watch(device), isSilent));
          }
        }
      });

      test('after the first screen: the app is asked too', () async {
        final device = _FakeDevice(
          screens: [page],
          pids: [100, 100, silent],
        );
        // It was drawn twice, then its Dart VM service is gone.
        device.onPicture = () {
          if (device.screenCalls == 2) device.frame = 'no VM service';
        };
        await isTheApps(device, 'after its first screen: no VM service');
      });
    });

    test('the logs decide nothing', () async {
      final device = _FakeDevice(screens: [page], logsFail: true);
      final LaunchResult r = await watch(device);
      expect(r.status, LaunchStatus.started, reason: r.message);
      expect(device.logs, 1);
    });
  });

  group('commands', () {
    /// A shell script that runs [body], as the command `simctl` asks.
    String script(String name, String body) {
      final file = File(p.join(tmp.path, name))
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      expect(Process.runSync('chmod', ['+x', file.path]).exitCode, 0);
      return file.path;
    }

    const soon = Duration(milliseconds: 300);

    test('an error is not silence', () async {
      await expectLater(
        simctl(
          ['install', 'x'],
          xcrun: script('xcrun', 'echo "Unable to Install" >&2; exit 22'),
        ),
        throwsA(
          isA<RealAppException>()
              .having((e) => e, 'type', isNot(isA<DeviceSilentException>()))
              .having((e) => e.message, 'message', contains('exit 22')),
        ),
      );
    });

    test('no answer is silence, also with half a character', () async {
      await expectLater(
        simctl(
          ['list'],
          xcrun: script('xcrun', r"printf '\342\200' >&2; exec sleep 30"),
          timeout: soon,
        ),
        throwsA(isA<DeviceSilentException>()),
      );
    });

    test('half a character in an error is no error of the tool', () async {
      final CommandResult r = await runCommand(
        script('half', r"printf '\342\200' >&2; exit 3"),
        [],
      );
      expect(r.code, 3);
      expect(r.err, isNotEmpty);
    });

    test('a killed command leaves no open pipe', () async {
      final wrote = File(p.join(tmp.path, 'wrote'));
      // The child outlives the kill. Its write fails once nobody reads.
      final String path = script(
        'parent',
        '(sleep 1; echo late && echo x > "${wrote.path}") &\nexec sleep 30',
      );
      expect((await runCommand(path, [], timeout: soon)).code, -1);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(wrote.existsSync(), isFalse);
    });

    test('the state of the machine needs none of its programs', () async {
      // Linux has no vm_stat, macOS has it.
      expect(await machineState(), contains(RegExp('vm_stat|Pages free')));
    });

    /// Launches an app with scripts in place of Bazel, `unzip` and `xcrun`.
    /// [xcrun] holds the cases of `simctl` that differ. Returns the result
    /// and the commands.
    Future<({LaunchResult result, List<String> did})> launch(
      String xcrun,
    ) async {
      final events = File(p.join(tmp.path, 'events'));
      final tools = Directory(p.join(tmp.path, 'tools'))..createSync();
      final log = '>> "${events.path}"';
      script(
        'tools/unzip',
        'echo unzip $log; mkdir -p "\$4/Payload/Demo.app"',
      );
      script('tools/xcrun', '''
echo "\$1 \$2" $log
case "\$2" in
$xcrun
  list) echo '$_runtimes' ;;
  create) echo UDID ;;
esac''');
      final String bazel = script('bazel', '''
echo "bazel \$2" $log
case "\$2" in
  info) echo /execroot ;;
  cquery) echo bin/app.ipa ;;
esac''');
      final String work = p.join(tmp.path, 'work');
      Directory(
        p.join(keptDirFor(tmp.path, p.join(work, 'app')), 'ws'),
      ).createSync(recursive: true);
      final List<LaunchResult> results = await launchRealApp(
        LaunchOptions(
          app: _demo(tmp.path),
          workDir: work,
          keepRoot: tmp.path,
          host: 'macos',
          shotsDir: p.join(tmp.path, 'shots'),
          bazel: bazel,
          tools: tools.path,
          answersIn: const Duration(seconds: 2),
        ),
      );
      return (result: results.single, did: events.readAsLinesSync());
    }

    const denied = '  install) echo "Unable to Install" >&2; exit 22 ;;';

    test('a failed install ends the launch, after Bazel ended', () async {
      final ({LaunchResult result, List<String> did}) r = await launch(denied);
      expect(r.result.status, LaunchStatus.failed);
      expect(r.result.message, contains('Unable to Install'));
      expect(r.did, [
        'bazel info',
        'bazel build',
        'bazel cquery',
        'unzip',
        'bazel shutdown',
        'simctl list',
        'simctl create',
        'simctl boot',
        'simctl bootstatus',
        'simctl install',
        'simctl shutdown',
        'simctl delete',
      ]);
    });

    test('a silent shutdown ends in time, and delete follows', () async {
      final clock = Stopwatch()..start();
      final ({LaunchResult result, List<String> did}) r = await launch(
        '$denied\n  shutdown) exec sleep 60 ;;',
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 30)));
      expect(r.result.message, contains('Unable to Install'));
      expect(r.did.last, 'simctl delete');
    });

    test('an xcrun that is gone at the end decides nothing', () async {
      final String xcrun = p.join(tmp.path, 'tools', 'xcrun');
      final ({LaunchResult result, List<String> did}) r = await launch(
        '  install) rm "$xcrun"; echo "Unable to Install" >&2; exit 22 ;;',
      );
      expect(r.result.status, LaunchStatus.failed);
      expect(r.result.message, contains('Unable to Install'));
      expect(r.did.last, 'simctl install');
    });

    test('the log stream leaves nothing that holds the tool', () async {
      String wrote(String name) => p.join(tmp.path, name);
      // It ignores a polite end, and its children have its pipes.
      final ({LaunchResult result, List<String> did}) r = await launch('''
  spawn)
    trap '' TERM
    echo Filtering
    (sleep 3; echo late && echo x > "${wrote('out')}") &
    (sleep 3; echo late >&2 && echo x > "${wrote('err')}") &
    sleep 3
    echo x > "${wrote('alive')}" ;;
  launch) echo denied >&2; exit 4 ;;''');
      expect(r.result.message, contains('denied'));
      await Future<void>.delayed(const Duration(seconds: 4));
      for (final name in ['out', 'err', 'alive']) {
        expect(File(wrote(name)).existsSync(), isFalse, reason: name);
      }
    });
  }, testOn: '!windows');

  group('unpackIpa', () {
    test('unpacks with a 5 minute timeout and returns the app', () async {
      final String dir = p.join(tmp.path, 'ipa');
      Duration? seenTimeout;
      List<String>? seenArgs;
      String? seenExe;
      final String app = await unpackIpa(
        '/tmp/demo.ipa',
        dir,
        run: (exe, args, {timeout = const Duration(seconds: 60)}) async {
          seenExe = exe;
          seenArgs = args;
          seenTimeout = timeout;
          Directory(
            p.join(dir, 'Payload', 'Demo.app'),
          ).createSync(recursive: true);
          return '';
        },
      );
      expect(seenExe, 'unzip');
      expect(seenArgs, ['-q', '/tmp/demo.ipa', '-d', dir]);
      expect(seenTimeout, const Duration(minutes: 5));
      expect(app, p.join(dir, 'Payload', 'Demo.app'));
    });
  });

  group('launchOn', () {
    const launch = LaunchTarget(
      device: 'ios_simulator',
      target: '//:ios',
      flags: [],
      id: 'com.example.app',
    );
    const silent = DeviceSilentException('no answer in 60s');
    const crash = RealAppException('the app ran and ended');

    /// Launches on devices whose boot or start fails with [boots] and
    /// [starts], one entry a device. Returns what happened to them.
    Future<({LaunchResult result, List<String> events})> run({
      List<Exception?> boots = const [null, null],
      List<Exception?> starts = const [null, null],
      LaunchStatus status = LaunchStatus.started,
      bool cleanUpFails = false,
    }) async {
      final events = <String>[];
      final LaunchResult result = await launchOn(
        launch,
        'app.ipa',
        (name) {
          final int n = events.where((e) => e.startsWith('boot')).length;
          return _FakeDevice(
            screens: const [],
            name: name,
            events: events,
            bootError: boots[n],
            startError: starts[n],
            logsFail: cleanUpFails,
            disposeFails: cleanUpFails,
          );
        },
        (name) => '$name.png',
        'zulip',
        watch: (launch, device, picture) async {
          await device.start(launch.id);
          return LaunchResult(
            device: launch.device,
            status: status,
            message: 'seen',
            screenshot: picture,
          );
        },
      );
      return (result: result, events: events);
    }

    const both = [
      'boot zulip',
      'logs zulip',
      'dispose zulip',
      'boot zulip-2',
      'dispose zulip-2',
    ];

    test('an app that starts needs one device', () async {
      final ({LaunchResult result, List<String> events}) r = await run();
      expect(r.events, ['boot zulip', 'dispose zulip']);
      expect(r.result.message, 'seen');
    });

    test('a silent device is removed before a second one boots', () async {
      for (final ({LaunchResult result, List<String> events}) r in [
        await run(boots: [silent, null]),
        await run(starts: [silent, null]),
      ]) {
        expect(r.events, both);
        expect(r.result.status, LaunchStatus.started);
        expect(
          r.result.message,
          'on a second device (no answer in 60s); seen',
        );
        expect(r.result.screenshot, 'zulip-2.png');
      }
    });

    test('a clean-up that fails decides nothing', () async {
      final ({LaunchResult result, List<String> events}) r = await run(
        starts: [silent, null],
        cleanUpFails: true,
      );
      expect(r.events, both);
      expect(r.result.status, LaunchStatus.started);
    });

    test('two silent devices fail, without a third', () async {
      final ({LaunchResult result, List<String> events}) r = await run(
        starts: [silent, silent],
      );
      expect(r.events, [...both.take(4), 'logs zulip-2', both.last]);
      expect(r.result.status, LaunchStatus.failed);
    });

    test('an app that fails is not started again', () async {
      for (final ({LaunchResult result, List<String> events}) r in [
        await run(starts: [crash, null]),
        await run(boots: [crash, null]),
        await run(status: LaunchStatus.failed),
      ]) {
        expect(r.events, ['boot zulip', 'dispose zulip']);
        expect(r.result.status, LaunchStatus.failed);
      }
    });

    test('an app that fails on the second device fails', () async {
      final ({LaunchResult result, List<String> events}) r = await run(
        starts: [silent, crash],
      );
      expect(r.events, both);
      expect(r.result.status, LaunchStatus.failed);
      expect(r.result.message, contains('the app ran and ended'));
    });
  });

  group('startSimulatorApp', () {
    const silent = DeviceSilentException('no answer in 60s');
    Future<({int pid, String? note})> start(
      String? answer, {
      Object? running,
      bool ran = false,
      String? frame,
    }) => startSimulatorApp(
      'a.b',
      launch: () async => answer ?? (throw silent),
      pid: () async => running is Exception ? throw running : running as int?,
      ran: () => ran,
      missing: () async => frame,
    );

    test('an answer in time is a start without a note', () async {
      expect(await start('a.b: 12\n'), (pid: 12, note: null));
    });

    test('an app that runs has started', () async {
      final ({int pid, String? note}) app = await start(null, running: 7);
      expect(app.pid, 7);
      expect(app.note, contains('but the app runs'));
    });

    test('an app that never ran is the fault of the simulator', () async {
      await expectLater(
        start(null),
        throwsA(isA<DeviceSilentException>()),
      );
    });

    test('neither launch nor pid answers: the app itself is asked', () async {
      final Matcher silence = throwsA(isA<DeviceSilentException>());
      await expectLater(start(null, running: silent), silence);
      await expectLater(start(null, running: silent, ran: true), silence);
      await expectLater(
        start(null, running: silent, ran: true, frame: 'no first frame'),
        throwsA(
          isA<RealAppException>()
              .having((e) => e, 'type', isNot(isA<DeviceSilentException>()))
              .having((e) => e.message, 'message', contains('no first frame')),
        ),
      );
    });

    test('an app that ran and ended is a failure of the app', () async {
      await expectLater(
        start(null, ran: true),
        throwsA(
          isA<RealAppException>()
              .having((e) => e, 'type', isNot(isA<DeviceSilentException>()))
              .having((e) => e.message, 'message', contains('ran and ended')),
        ),
      );
    });
  });

  group('SimulatorLog', () {
    test('reads what is in front and where the VM service is', () async {
      final stream = StreamController<List<int>>();
      final file = File(p.join(tmp.path, 'shots', 'log.txt'));
      final log = SimulatorLog(
        stream.stream,
        const Stream.empty(),
        file.path,
      );
      stream.add(
        utf8.encode(
          'Calculated state for app<a.b((null))>: running-active '
          '(role: UserInteractiveFocal)\n'
          'The Dart VM service is listening on http://127.0.0.1:1/x=/\n',
        ),
      );
      await log.started;
      await pumpEventQueue();
      expect(log.front, 'a.b');
      expect(log.vmService, Uri.parse('http://127.0.0.1:1/x=/'));
      await log.close();
      await stream.close();
      expect(file.readAsStringSync(), startsWith('The Dart VM service'));
    });

    test('a line after the end is left out, not an error', () async {
      final stream = StreamController<List<int>>();
      final file = File(p.join(tmp.path, 'log.txt'));
      final log = SimulatorLog(
        stream.stream,
        const Stream.empty(),
        file.path,
      );
      stream.add(utf8.encode('first\n'));
      await log.started;
      final Future<void> closed = log.close();
      stream.add(utf8.encode('second\n'));
      await closed;
      stream.add(utf8.encode('third\n'));
      await pumpEventQueue();
      await stream.close();
      expect(file.readAsStringSync(), 'first\n');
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
    // Windows has no runfiles tree, only their manifest.
    final String launcher = File(
      Runfiles.create().rlocation(
        '${Platform.environment['TEST_WORKSPACE']}/flutter/private/tools/'
        'flutter_integration_test_android.dart',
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

/// Colors that change from row to row and column to column: a drawn page.
void _pattern(Uint8List rgba) {
  for (var i = 0; i < rgba.length ~/ 4; i++) {
    final int y = i ~/ 480;
    rgba[i * 4] = y ~/ 4 & 0xff;
    rgba[i * 4 + 1] = (i % 480) ~/ 2 & 0xff;
  }
}

/// A device that shows [screens] one after the other (the last one stays),
/// whose app runs as [pids] say (then as [pidsThen]), with [front] and
/// [frame] as its answers.
class _FakeDevice implements LaunchDevice {
  _FakeDevice({
    required this.screens,
    this.pids = const [100],
    this.front,
    this.frame,
    this.name = '',
    this.events,
    this.bootError,
    this.startError,
    this.startTakes = Duration.zero,
    this.spoke = true,
    this.logsFail = false,
    this.disposeFails = false,
  }) : pidsThen = pids.last;

  final List<Object> screens;
  final String name;
  final List<String>? events;
  final Exception? bootError;
  final Exception? startError;
  final Duration startTakes;
  @override
  final bool spoke;
  final List<Object?> pids;
  Object? pidsThen;
  String? front;
  String? frame;
  final bool logsFail;
  final bool disposeFails;
  void Function()? onPicture;
  void Function()? onFrame;
  var _screen = 0;
  var _pid = 0;
  int pictures = 0;
  int logs = 0;
  int screenCalls = 0;

  @override
  Future<void> boot() async {
    events?.add('boot $name');
    if (bootError case final Exception error) throw error;
  }

  @override
  Future<void> install(String built) async {}
  @override
  Future<int> start(String id) async {
    if (startError case final Exception error) throw error;
    await Future<void>.delayed(startTakes);
    return 100;
  }

  @override
  String? startNote;
  @override
  Future<int?> pid(String id) async {
    final Object? next = _pid < pids.length ? pids[_pid++] : pidsThen;
    if (next is Exception) throw next;
    return next as int?;
  }

  @override
  Future<String?> foreground(String id) async => front;
  @override
  Future<String?> firstFrame(String id) async {
    onFrame?.call();
    return frame;
  }

  @override
  Future<Screen> screen() async {
    screenCalls++;
    onPicture?.call();
    final Object next =
        screens[_screen < screens.length ? _screen++ : screens.length - 1];
    if (next is _Slow) await next.then();
    final Object seen = next is _Slow ? next.error : next;
    if (seen is Exception) throw seen;
    return seen as Screen;
  }

  @override
  Future<void> picture(String path) async => pictures++;
  @override
  Future<void> collectLogs() async {
    logs++;
    events?.add('logs $name');
    if (logsFail) throw const FileSystemException('no space');
  }

  @override
  Future<void> dispose() async {
    events?.add('dispose $name');
    if (disposeFails) throw const ProcessException('xcrun', []);
  }
}

/// A picture that fails with [error] after [then].
class _Slow {
  const _Slow(this.error, this.then);
  final Exception error;
  final Future<void> Function() then;
}
