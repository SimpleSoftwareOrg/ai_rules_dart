import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apple_pin/apple_pin.dart';
import 'package:apple_pin/src/app.dart';
import 'package:apple_pin/src/lock.dart';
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

/// Keeps the lines written to `stderr`.
class _Said implements Stdout {
  _Said(this.lines);

  final List<String> lines;

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  void add(List<int> data) {}

  @override
  Future<void> get done => Future.value();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The lock file on a file system that answers a lock with [error].
class _Unlockable implements File, RandomAccessFile {
  _Unlockable(this.path, this.error);

  @override
  final String path;

  final int error;

  @override
  Directory get parent => Directory(p.dirname(path));

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) => this;

  @override
  void lockSync([
    FileLock mode = FileLock.exclusive,
    int start = 0,
    int end = -1,
  ]) => throw FileSystemException('lock failed', path, OSError('', error));

  @override
  void closeSync() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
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
  tearDown(() async {
    // Windows closes the files of an ended process a moment after its exit code is there.
    for (var tries = Platform.isWindows ? 50 : 1; ; tries--) {
      try {
        _root.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        if (tries == 1) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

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
        p.join('ios', 'Podfile'),
        p.join('ios', 'Flutter', 'Debug.xcconfig'),
        p.join('ios', 'Flutter', 'Release.xcconfig'),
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
    }, testOn: '!windows');

    File podfileLock() => File(p.join(_app, 'ios', 'Podfile.lock'));

    File model() => File(p.join(_app, 'apple_model.json'));

    /// Waits until the `bundle` or `docker` of the test runs, and gives it time for its `trap`.
    Future<ProcessSignal> whenCocoaPodsRuns() async {
      final seen = File(p.join(_root.path, 'seen.json'));
      while (!seen.existsSync()) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return ProcessSignal.sigterm;
    }

    test('a stopped pin ends CocoaPods before it puts the files back', () async {
      final String before = writeMixedApp();
      final String modelBefore = model().readAsStringSync();
      final String lockBefore = podfileLock().readAsStringSync();
      final lock = "'${podfileLock().path}'";
      for (final then in [
        // Left alone, it goes on and writes for the list it finds then.
        'sleep 1; echo orphan > $lock',
        // Asked to end, it still writes.
        "trap 'sleep 0.5; echo late > $_app/ios/Podfile.lock; exit 1' TERM; sleep 5 & wait",
      ]) {
        final seen = File(p.join(_root.path, 'seen.json'));
        if (seen.existsSync()) seen.deleteSync();
        await listThePodfileReads(
          then: then,
          exitCode: 1,
          stopSignals: [Stream.fromFuture(whenCocoaPodsRuns())],
        );
        expect(list().readAsStringSync(), before);
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        expect(podfileLock().readAsStringSync(), lockBefore, reason: then);
        expect(model().readAsStringSync(), modelBefore);
      }
    }, testOn: '!windows');

    test('a stopped pin ends its container before it puts the files back', () async {
      final String before = writeMixedApp();
      final String lockBefore = podfileLock().readAsStringSync();
      final String docker = p.join(_root.path, 'bin', 'docker');
      final String killed = p.join(_root.path, 'killed');
      _write(docker, """
#!/bin/bash
case "\$1" in
  kill) echo "\$2" > '$killed' ;;
  rm) echo "\$3" > '$killed.removed' ;;
  run)
    [ "\$3" = --name ] || exit 3
    touch '${_root.path}/seen.json'
    trap '' TERM
    for i in \$(seq 50); do
      if [ -f '$killed' ] && [ "\$(cat '$killed')" = "\$4" ]; then
        sleep 0.5
        echo late > '${podfileLock().path}'
        # The client is gone, the container is not.
        (sleep 1; [ -f '$killed.removed' ] || echo orphan > '${podfileLock().path}') > /dev/null 2>&1 &
        exit 137
      fi
      sleep 0.1
    done
    ;;
esac
""");
      Process.runSync('chmod', ['+x', docker]);
      for (final String file in ['pin.rb', ...imageFiles]) {
        _write(p.join(_root.path, 'tool', file), '');
      }
      expect(
        await applePin(
          ['--docker', '--app', 'app'],
          stopSignals: [Stream.fromFuture(whenCocoaPodsRuns())],
          environment: {
            ..._env,
            'APPLE_PIN_TOOL_DIR': p.join(_root.path, 'tool'),
            'PATH':
                '${p.dirname(docker)}:${Platform.environment['PATH'] ?? '/usr/bin:/bin'}',
            'TMPDIR': _root.path,
          },
        ),
        1,
      );
      expect(File(killed).existsSync(), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(list().readAsStringSync(), before);
      expect(podfileLock().readAsStringSync(), lockBefore);
    }, testOn: '!windows');

    test('a closed terminal stops a pin as Ctrl-C does', () async {
      final String before = writeMixedApp();
      unawaited(
        whenCocoaPodsRuns().then(
          (_) => Process.killPid(pid, ProcessSignal.sighup),
        ),
      );
      await listThePodfileReads(then: 'sleep 5', exitCode: 1);
      expect(list().readAsStringSync(), before);
    }, testOn: '!windows');

    test(
      'signals are caught before the plugin list changes and until it is back',
      () async {
        final String before = writeMixedApp();
        final seen = <String, String>{};
        final signals = StreamController<ProcessSignal>(
          onListen: () => seen['first'] = list().readAsStringSync(),
          onCancel: () => seen['last'] = list().readAsStringSync(),
        );
        await listThePodfileReads(stopSignals: [signals.stream]);
        await signals.close();
        expect(seen, {'first': before, 'last': before});
      },
      testOn: '!windows',
    );

    test('a second pin of the app changes nothing and says who runs', () async {
      final String before = writeMixedApp();
      final String modelBefore = model().readAsStringSync();
      final String lockBefore = podfileLock().readAsStringSync();
      final String held = p.join(_app, '.dart_tool', 'apple_pin.lock');
      _write(held, 'left by a pin that is gone\n');

      // Another process: a file lock is the process's, not the handle's.
      final String holder = p.join(_root.path, 'holder.dart');
      _write(holder, """
import 'dart:io';
void main() {
  File(r'$held').openSync(mode: FileMode.append)
    ..lockSync()
    ..truncateSync(0)
    ..setPositionSync(0)
    ..writeStringSync('\$pid');
  print('held');
  sleep(const Duration(seconds: 60));
}
""");
      final Process other = await Process.start(Platform.resolvedExecutable, [
        holder,
      ]);
      try {
        await other.stdout.first;
        final args = <String>['--local', '--app', 'app'];
        _write(p.join(_root.path, 'tool', 'pin.rb'), '');
        final Map<String, String> env = {
          ..._env,
          'APPLE_PIN_TOOL_DIR': p.join(_root.path, 'tool'),
        };
        final said = <String>[];
        final int code = await IOOverrides.runZoned(
          () => applePin(args, environment: env),
          stderr: () => _Said(said),
        );
        expect(code, 1);
        expect(said.single, contains('another pin of $_app is running'));
        if (!Platform.isWindows) {
          expect(said.single, contains('(process ${other.pid})'));
        }
        expect(list().readAsStringSync(), before);
        expect(podfileLock().readAsStringSync(), lockBefore);
        expect(model().readAsStringSync(), modelBefore);
      } finally {
        other.kill(ProcessSignal.sigkill);
        await other.exitCode;
      }

      // The other one is gone, however it ended: its lock is too.
      if (Platform.isWindows) return;
      await listThePodfileReads();
      expect(File(held).readAsStringSync(), '$pid\n');
    });

    test('a lock file that cannot be written ends the pin with its path and the cause', () async {
      final String before = writeMixedApp();
      _write(p.join(_root.path, 'tool', 'pin.rb'), '');
      final String tool = p.join(_app, '.dart_tool');
      final String held = p.join(tool, 'apple_pin.lock');
      Future<List<String>> pin() async {
        final said = <String>[];
        final int code = await IOOverrides.runZoned(
          () => applePin(
            ['--local', '--app', 'app'],
            environment: {
              ..._env,
              'APPLE_PIN_TOOL_DIR': p.join(_root.path, 'tool'),
            },
          ),
          stderr: () => _Said(said),
        );
        expect(code, 1);
        expect(list().readAsStringSync(), before);
        return said;
      }

      // A directory where the file belongs, and a file where its directory does: refused on every
      // system and to every user, as a read-only `.dart_tool` is to most.
      Directory(held).createSync(recursive: true);
      expect(
        (await pin()).single,
        matches(
          RegExp('cannot lock the app with ${RegExp.escape(held)}: [^.]+'),
        ),
      );
      Directory(tool).deleteSync(recursive: true);
      _write(tool, '');
      expect((await pin()).single, contains('cannot lock the app with $held'));
    });

    test(
      'a file system without locks pins, and says what is missing',
      () async {
        final String before = writeMixedApp();
        Future<List<String>> pin(int error, {int exitCode = 0}) async {
          final said = <String>[];
          await IOOverrides.runZoned(
            () => listThePodfileReads(exitCode: exitCode),
            createFile: (path) => p.basename(path) == 'apple_pin.lock'
                ? _Unlockable(path, error)
                : Zone.root.run(() => File(path)),
            stderr: () => _Said(said),
          );
          expect(list().readAsStringSync(), before);
          return said.where((line) => line.contains('apple_pin.lock')).toList();
        }

        final noLocks = Platform.isMacOS ? 77 : 37;
        expect((await pin(noLocks)).single, contains('has no locks'));
        expect(model().readAsStringSync(), isNot(contains('url_launcher_ios')));

        // EIO: something is wrong, and a pin does not go on.
        expect(
          (await pin(5, exitCode: 1)).single,
          contains('cannot lock the app with'),
        );
      },
      testOn: '!windows',
    );

    test('a pin writes nothing when `flutter pub get` wrote the plugin list beside it', () async {
      final String before = writeMixedApp();
      final String modelBefore = model().readAsStringSync();
      final String lockBefore = podfileLock().readAsStringSync();
      _write(p.join(_root.path, 'other.json'), before);
      await listThePodfileReads(
        then:
            'cp "${p.join(_root.path, 'other.json')}" "$_app/.flutter-plugins-dependencies"; echo wrong > "$_app/ios/Podfile.lock"',
        exitCode: 1,
      );
      expect(model().readAsStringSync(), modelBefore);
      expect(list().readAsStringSync(), before);
      expect(podfileLock().readAsStringSync(), lockBefore);
    }, testOn: '!windows');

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
    }, testOn: '!windows');

    test('the pin knows the plugins that have a Package.swift', () {
      writeMixedApp();
      expect(App(_app).pluginsWithPackageSwift(), ['url_launcher_ios']);
      expect(App(_app).swiftpmPlugins(p.join(_app, 'apple_model.json')), {
        'url_launcher_ios',
      });
    });
  });

  test('the number of a lock error means what it means on that system', () {
    const Map<String, Map<LockRefusal, List<int>>> numbers = {
      'linux': {
        LockRefusal.held: [11, 13],
        LockRefusal.unsupported: [37, 95],
        // 35 is EDEADLK here; 45, 77 and 102 are other errors.
        LockRefusal.other: [5, 9, 28, 35, 45, 77, 102],
      },
      'macos': {
        LockRefusal.held: [13, 35],
        LockRefusal.unsupported: [45, 77, 102],
        // 11 is EDEADLK here.
        LockRefusal.other: [5, 9, 11, 28, 37, 95],
      },
      'windows': {
        LockRefusal.held: [33],
        LockRefusal.unsupported: [50],
        LockRefusal.other: [5, 11, 35, 37],
      },
    };
    numbers.forEach((system, refusals) {
      refusals.forEach((refusal, errors) {
        for (final error in errors) {
          expect(
            lockRefusal(error, system),
            refusal,
            reason: '$error on $system',
          );
        }
      });
    });
    expect(lockRefusal(null, 'linux'), LockRefusal.other);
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
