import 'dart:convert';
import 'dart:io';

import 'package:apple_pin/apple_pin.dart';
import 'package:apple_pin/src/app.dart';
import 'package:apple_pin/src/run.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const String _podfile = "platform :ios, '13.0'\n";

late Directory _root;
late String _app;
late String _pubCache;
late String _flutter;

void _write(String path, String text) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
}

/// A Flutter app after `flutter pub get` and a pin: one plugin with an iOS side.
void _writeApp({String pluginVersion = '6.4.2'}) {
  _write(p.join(_app, 'pubspec.yaml'), '''
name: app
flutter:
  config:
    enable-swift-package-manager: false
''');
  _write(p.join(_app, 'pubspec.lock'), '''
packages:
  url_launcher_ios:
    dependency: transitive
    description:
      name: url_launcher_ios
      sha256: "8faa"
      url: "https://pub.dev"
    source: hosted
    version: "$pluginVersion"
''');
  final String plugin = p.join(
    _pubCache,
    'hosted',
    'pub.dev',
    'url_launcher_ios-6.4.2',
  );
  _write(
    p.join(_app, '.flutter-plugins-dependencies'),
    jsonEncode({
      'plugins': {
        'ios': [
          {'name': 'url_launcher_ios', 'path': '$plugin/'},
        ],
      },
    }),
  );
  Directory(p.join(_app, 'ios', 'Runner.xcodeproj'))
      .createSync(recursive: true);
  _write(p.join(_app, 'ios', 'Flutter', 'Generated.xcconfig'), '''
// This is a generated file; do not edit or check into version control.
FLUTTER_ROOT=$_flutter
FLUTTER_APPLICATION_PATH=$_app
''');
  _write(
    p.join(_app, 'ios', 'Flutter', 'Debug.xcconfig'),
    '#include "Generated.xcconfig"\n',
  );
  _write(
    p.join(_app, 'ios', 'Flutter', 'Release.xcconfig'),
    '#include "Generated.xcconfig"\n',
  );
  _write(p.join(_app, 'ios', 'Podfile'), _podfile);
  _write(p.join(_app, 'ios', 'Podfile.lock'), '''
PODS:
  - Flutter (1.0.0)
  - url_launcher_ios (0.0.1):
    - Flutter

PODFILE CHECKSUM: ${sha1.convert(utf8.encode(_podfile))}
''');
  _write(
    p.join(_app, 'apple_model.json'),
    jsonEncode({
      'schema': 1,
      'podfile': {'checksum': sha1.convert(utf8.encode(_podfile)).toString()},
      'pub_packages': {
        'url_launcher_ios': {'version': '6.4.2'},
      },
      'pods': {
        'Flutter': {
          'version': '1.0.0',
          'specs': ['Flutter'],
        },
        'url_launcher_ios': {
          'version': '0.0.1',
          'specs': ['url_launcher_ios'],
        },
      },
    }),
  );
}

Map<String, String> get _env => {'BUILD_WORKSPACE_DIRECTORY': _root.path};

void main() {
  setUp(() {
    _root = Directory.systemTemp.createTempSync('apple_pin_test');
    _app = p.join(_root.path, 'app');
    _pubCache = p.join(_root.path, 'pub-cache');
    _flutter = p.join(_root.path, 'flutter');
    _writeApp();
  });
  tearDown(() => _root.deleteSync(recursive: true));

  test('the app names its Flutter SDK, pub cache and plugins', () {
    final app = App(_app);
    expect(app.flutterRoot(), _flutter);
    expect(app.pubCache(), _pubCache);
    expect(app.iosPlugins().map((plugin) => plugin.name), ['url_launcher_ios']);
    expect(app.lockedVersions(['url_launcher_ios', 'nothing']), {
      'url_launcher_ios': '6.4.2',
      'nothing': null,
    });
    expect(app.swiftPackageManagerOff(), isTrue);
  });

  test('a missing Podfile is written from the SDK template, as flutter build ios does', () {
    File(p.join(_app, 'ios', 'Podfile')).deleteSync();
    _write(
      p.join(
        _flutter,
        'packages',
        'flutter_tools',
        'templates',
        'cocoapods',
        'Podfile-ios',
      ),
      '# the template\n',
    );
    final app = App(_app);
    expect(
      app.setUpPodfile(_flutter).map((path) => p.relative(path, from: _app)),
      [
        'ios/Podfile',
        'ios/Flutter/Debug.xcconfig',
        'ios/Flutter/Release.xcconfig',
      ],
    );
    expect(File(app.podfile).readAsStringSync(), '# the template\n');
    expect(
      File(p.join(_app, 'ios', 'Flutter', 'Debug.xcconfig')).readAsStringSync(),
      '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"\n'
      '#include "Generated.xcconfig"\n',
    );
    // A second run finds everything in place.
    expect(app.setUpPodfile(_flutter), isEmpty);
  });

  test('without flutter pub get the pin says to run it', () {
    File(p.join(_app, '.flutter-plugins-dependencies')).deleteSync();
    expect(
      () => App(_app).requirePinnable(),
      throwsA(
        isA<PinException>().having(
          (e) => e.message,
          'message',
          startsWith('run `flutter pub get` in $_app first'),
        ),
      ),
    );
  });

  test('--check passes on a current model and fails on a stale one', () async {
    final args = <String>[
      '--check',
      '--app',
      'app',
      '--target',
      '//app:apple_pin',
    ];
    expect(await applePin(args, environment: _env), 0);

    _writeApp(pluginVersion: '6.4.1');
    expect(await applePin(args, environment: _env), 1);

    _writeApp();
    _write(p.join(_app, 'ios', 'Podfile'), "platform :ios, '15.0'\n");
    expect(await applePin(args, environment: _env), 1);
  });

  group('an app with a swiftpm_model.json (pods and packages)', () {
    /// The app on a host without Xcode: `flutter pub get` wrote that Swift Package Manager is off.
    String writeMixedApp({String config = ''}) {
      _write(p.join(_app, 'pubspec.yaml'), 'name: app\n$config');
      final String plugin = p.join(
        _pubCache,
        'hosted',
        'pub.dev',
        'url_launcher_ios-6.4.2',
      );
      _write(
        p.join(plugin, 'ios', 'url_launcher_ios', 'Package.swift'),
        '// swift-tools-version: 5.9\n',
      );
      _write(
        p.join(_app, 'swiftpm_model.json'),
        jsonEncode({
          'schema': 2,
          'plugins': {
            'url_launcher_ios': {'products': <Object?>[]},
          },
        }),
      );
      final String list = jsonEncode({
        'plugins': {
          'ios': [
            {'name': 'url_launcher_ios', 'path': '$plugin/'},
          ],
        },
        'swift_package_manager_enabled': {'ios': false, 'macos': false},
      });
      _write(p.join(_app, '.flutter-plugins-dependencies'), list);
      return list;
    }

    /// Pins with a `bundle` that keeps the plugin list CocoaPods would read, then runs [then].
    Future<Map<String, Object?>> listThePodfileReads({
      String then = '',
      int exitCode = 0,
      List<Stream<ProcessSignal>>? stopSignals,
    }) async {
      for (final dir in ['ios', 'ios-release']) {
        Directory(
          p.join(
            _flutter,
            'bin',
            'cache',
            'artifacts',
            'engine',
            dir,
            'Flutter.xcframework',
          ),
        ).createSync(recursive: true);
      }
      final String seen = p.join(_root.path, 'seen.json');
      final String bundle = p.join(_root.path, 'bin', 'bundle');
      _write(bundle, '''
#!/bin/bash
[ "\$1" = exec ] || exit 0
cp "$_app/.flutter-plugins-dependencies" "$seen"
$then
while [ \$# -gt 0 ]; do
  case "\$1" in --out | --lock-out) echo '{}' > "\$2" ;; esac
  shift
done
''');
      Process.runSync('chmod', ['+x', bundle]);
      _write(p.join(_root.path, 'tool', 'pin.rb'), '');
      final int code = await applePin(
        ['--local', '--app', 'app'],
        stopSignals: stopSignals,
        environment: {
          ..._env,
          'APPLE_PIN_TOOL_DIR': p.join(_root.path, 'tool'),
          'PATH':
              '${p.dirname(bundle)}:${Platform.environment['PATH'] ?? '/usr/bin:/bin'}',
          'TMPDIR': _root.path,
        },
      );
      expect(code, exitCode);
      return jsonDecode(File(seen).readAsStringSync()) as Map<String, Object?>;
    }

    File list() => File(p.join(_app, '.flutter-plugins-dependencies'));

    test('the pin leaves the plugins with a Package.swift to SwiftPM on every host', () async {
      final String before = writeMixedApp();
      expect((await listThePodfileReads())['swift_package_manager_enabled'], {
        'ios': true,
        'macos': false,
      });
      // What `flutter pub get` wrote is back.
      expect(list().readAsStringSync(), before);
    });

    test('a pin that is stopped puts the plugin list back', () async {
      final String before = writeMixedApp();
      final String model = File(
        p.join(_app, 'apple_model.json'),
      ).readAsStringSync();
      final seen = File(p.join(_root.path, 'seen.json'));
      Future<ProcessSignal> stopWhenCocoaPodsRuns() async {
        while (!seen.existsSync()) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        return ProcessSignal.sigterm;
      }

      await listThePodfileReads(
        then: 'sleep 2',
        exitCode: 1,
        stopSignals: [Stream.fromFuture(stopWhenCocoaPodsRuns())],
      );
      expect(list().readAsStringSync(), before);
      expect(
        File(p.join(_app, 'apple_model.json')).readAsStringSync(),
        model,
      );
    });

    test('a pin writes nothing when another one changed the plugin list beside it', () async {
      final String before = writeMixedApp();
      final String model = File(
        p.join(_app, 'apple_model.json'),
      ).readAsStringSync();
      _write(p.join(_root.path, 'other.json'), before);
      final lock = File(p.join(_app, 'ios', 'Podfile.lock'));
      final String lockBefore = lock.readAsStringSync();
      await listThePodfileReads(
        then:
            'cp "${p.join(_root.path, 'other.json')}" "$_app/.flutter-plugins-dependencies"; echo other > "$_app/ios/Podfile.lock"',
        exitCode: 1,
      );
      expect(
        File(p.join(_app, 'apple_model.json')).readAsStringSync(),
        model,
      );
      expect(list().readAsStringSync(), before);
      expect(lock.readAsStringSync(), lockBefore);
    });

    test('without the file, or with SwiftPM off in the pubspec, every plugin stays a pod', () async {
      const off = {'ios': false, 'macos': false};
      writeMixedApp(
        config:
            'flutter:\n  config:\n    enable-swift-package-manager: false\n',
      );
      expect(
        (await listThePodfileReads())['swift_package_manager_enabled'],
        off,
      );
      writeMixedApp();
      File(p.join(_app, 'swiftpm_model.json')).deleteSync();
      expect(
        (await listThePodfileReads())['swift_package_manager_enabled'],
        off,
      );
    });

    test('the pin knows the plugins that have a Package.swift', () {
      writeMixedApp();
      expect(App(_app).pluginsWithPackageSwift(), ['url_launcher_ios']);
      expect(App(_app).swiftpmPlugins(p.join(_app, 'apple_model.json')), {
        'url_launcher_ios',
      });
    });
  });

  test('--check refuses a model of another schema', () async {
    _write(p.join(_app, 'apple_model.json'), jsonEncode({'schema': 2}));
    expect(await applePin(['--check', '--app', 'app'], environment: _env), 1);
  });

  test('outside bazel run the tool says so', () async {
    expect(await applePin(['--check'], environment: const {}), 1);
  });

  test(
    'pubCache finds the cache for git-only plugins, including path: and dependency_overrides',
    () {
      const sha = '56f97d516e642f41dd628107d95f87a3c05e0678';
      final String gitPubCache = p.join(_root.path, 'git', 'custom-pub-cache');
      final String monoRoot = p.join(gitPubCache, 'git', 'mono-$sha');
      final String rootPlugin = p.join(gitPubCache, 'git', 'root_plugin-$sha');
      final String pathPlugin = p.join(_app, 'plugins', 'git', 'local_hosted');

      _write(p.join(_app, 'pubspec.lock'), '''
packages:
  mono_a:
    dependency: "direct main"
    description:
      path: "pkgs/git/mono_a"
      ref: main
      resolved-ref: "$sha"
      url: "https://github.com/example/mono.git"
    source: git
    version: "0.2.0"
  mono_b:
    dependency: "direct overridden"
    description:
      path: "pkgs/mono_b"
      ref: main
      resolved-ref: "$sha"
      url: "https://github.com/example/mono.git"
    source: git
    version: "0.3.0"
  root_plugin:
    dependency: transitive
    description:
      ref: HEAD
      resolved-ref: "$sha"
      url: "https://github.com/example/root_plugin.git"
    source: git
    version: "1.0.0"
  local_plugin:
    dependency: "direct main"
    description:
      path: "plugins/git/local_hosted"
      relative: true
    source: path
    version: "0.1.0"
''');

      // A `path:` plugin whose path happens to contain `git` does not fool pubCache().
      _write(
        p.join(_app, '.flutter-plugins-dependencies'),
        jsonEncode({
          'plugins': {
            'ios': [
              {'name': 'local_plugin', 'path': '$pathPlugin/'},
              {
                'name': 'mono_a',
                'path': '${p.join(monoRoot, 'pkgs', 'git', 'mono_a')}/',
              },
              {'name': 'mono_b', 'path': p.join(monoRoot, 'pkgs', 'mono_b')},
              {'name': 'root_plugin', 'path': '$rootPlugin/'},
            ],
          },
        }),
      );

      final app = App(_app);
      expect(app.pubCache(), gitPubCache);
      expect(app.lockedVersions(['mono_a', 'mono_b', 'root_plugin']), {
        'mono_a': '0.2.0',
        'mono_b': '0.3.0',
        'root_plugin': '1.0.0',
      });
      expect(
        app.lockedGitRefs(['mono_a', 'mono_b', 'root_plugin', 'local_plugin']),
        {
          'mono_a': sha,
          'mono_b': sha,
          'root_plugin': sha,
        },
      );

      // PinRun passes the discovered pubCache through without local machine paths.
      final run = PinRun(
        app: app,
        toolDir: _root.path,
        cacheDir: null,
        flutterRoot: _flutter,
        pubCache: app.pubCache(),
        verbose: false,
        environment: const {},
      );
      expect(run.pubCache, gitPubCache);
    },
  );

  test(
    '--check passes for git plugins (with dependency_overrides) and fails when resolved-ref changes',
    () async {
      const shaA = '56f97d516e642f41dd628107d95f87a3c05e0678';
      const shaB = '0123456789abcdef0123456789abcdef01234567';

      void writeGitApp({required String refA, required String refB}) {
        _write(p.join(_app, 'pubspec.lock'), '''
packages:
  mono_a:
    dependency: "direct main"
    description:
      path: "pkgs/mono_a"
      ref: main
      resolved-ref: "$refA"
      url: "https://github.com/example/mono.git"
    source: git
    version: "0.2.0"
  mono_b:
    dependency: "direct overridden"
    description:
      path: "pkgs/mono_b"
      ref: feature
      resolved-ref: "$refB"
      url: "https://github.com/example/mono.git"
    source: git
    version: "0.3.0"
''');
        _write(
          p.join(_app, '.flutter-plugins-dependencies'),
          jsonEncode({
            'plugins': {
              'ios': [
                {
                  'name': 'mono_a',
                  'path':
                      '${p.join(_pubCache, 'git', 'mono-$refA', 'pkgs', 'mono_a')}/',
                },
                {
                  'name': 'mono_b',
                  'path':
                      '${p.join(_pubCache, 'git', 'mono-$refB', 'pkgs', 'mono_b')}/',
                },
              ],
            },
          }),
        );
        _write(p.join(_app, 'ios', 'Podfile.lock'), '''
PODS:
  - Flutter (1.0.0)
  - mono_a (0.2.0):
    - Flutter
  - mono_b (0.3.0):
    - Flutter

PODFILE CHECKSUM: ${sha1.convert(utf8.encode(_podfile))}
''');
        _write(
          p.join(_app, 'apple_model.json'),
          jsonEncode({
            'schema': 1,
            'podfile': {
              'checksum': sha1.convert(utf8.encode(_podfile)).toString(),
            },
            'pub_packages': {
              'mono_a': {
                'dir': 'pub:git/mono-$shaA/pkgs/mono_a',
                'path': 'pkgs/mono_a',
                'resolved-ref': shaA,
                'source': 'git',
                'url': 'https://github.com/example/mono.git',
                'version': '0.2.0',
              },
              'mono_b': {
                'dir': 'pub:git/mono-$shaA/pkgs/mono_b',
                'path': 'pkgs/mono_b',
                'resolved-ref': shaA,
                'source': 'git',
                'url': 'https://github.com/example/mono.git',
                'version': '0.3.0',
              },
            },
            'pods': {
              'Flutter': {
                'version': '1.0.0',
                'specs': ['Flutter'],
              },
              'mono_a': {
                'version': '0.2.0',
                'specs': ['mono_a'],
              },
              'mono_b': {
                'version': '0.3.0',
                'specs': ['mono_b'],
              },
            },
          }),
        );
      }

      final args = <String>[
        '--check',
        '--app',
        'app',
        '--target',
        '//app:apple_pin',
      ];
      writeGitApp(refA: shaA, refB: shaA);
      expect(await applePin(args, environment: _env), 0);

      // Bumping resolved-ref in pubspec.lock without changing version must fail --check.
      writeGitApp(refA: shaA, refB: shaB);
      expect(await applePin(args, environment: _env), 1);
    },
  );
}
