import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:swiftpm_pin/src/check.dart';
import 'package:swiftpm_pin/src/util.dart';
import 'package:test/test.dart';

import 'fixture.dart';

void main() {
  late Fixture f;
  setUp(() async {
    f = Fixture();
    File(p.join(f.app, 'ios/Host.txt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('one');
    final RunResult r = await f.run(['--host-input', 'app:ios/Host.txt']);
    expect(r.code, 0, reason: r.err);
    File(f.log).writeAsStringSync('');
  });
  tearDown(() => f.dispose());

  const manifestKey = 'flutter_pub:fake_plugin/ios/fake_plugin/Package.swift';

  test(
    '--check passes on a clean model, on Linux without Swift, running nothing',
    () async {
      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 0, reason: r.err);
      expect(r.out, contains('is current'));
      expect(r.out, contains('Swift 6.4.2'));
      expect(
        File(f.log).readAsStringSync(),
        isEmpty,
        reason: 'no swift, no curl',
      );

      final RunResult strict = await f.run([
        '--check',
        '--swift-version-check=error',
      ], swift: false);
      expect(strict.code, 0, reason: strict.err);
      expect(strict.out, contains('is current'));
    },
  );

  test('--check names the first stale file after one byte of a Package.swift changes', () async {
    final manifest = File(f.pluginManifest);
    manifest.writeAsStringSync('${manifest.readAsStringSync()} ');
    final RunResult r = await f.run(['--check'], swift: false);
    expect(r.code, 1);
    expect(r.err, contains('swiftpm_model.json is stale'));
    expect(
      r.err.split('\n').firstWhere((l) => l.startsWith('  ')),
      contains(manifestKey),
    );
    expect(r.err, contains('bazel run //:swiftpm_pin'));
  });

  test('--check names Package.resolved when it changes', () async {
    File(f.resolved)
        .writeAsStringSync('${File(f.resolved).readAsStringSync()} ');
    final RunResult r = await f.run(['--check'], swift: false);
    expect(r.code, 1);
    expect(r.err, contains('Package.resolved has changed'));
  });

  test(
    'a new Package@swift-*.swift beside a pinned manifest is stale',
    () async {
      File(p.join(p.dirname(f.pluginManifest), 'Package@swift-6.2.swift'))
          .writeAsStringSync('//');
      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 1);
      expect(
        r.err,
        contains(
          'Package@swift-6.2.swift is a manifest the model was not pinned from',
        ),
      );
    },
  );

  test(
    'a declared host input is hashed: changing it makes --check stale',
    () async {
      File(p.join(f.app, 'ios/Host.txt')).writeAsStringSync('two');
      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 1);
      expect(r.err, contains('host input app:ios/Host.txt has changed'));
    },
  );

  test(
    '--check names a plugin whose locked version is not the pinned one',
    () async {
      final lock = File(p.join(f.app, 'pubspec.lock'));
      lock.writeAsStringSync(
        lock.readAsStringSync().replaceFirst('2.3.4', '2.4.0'),
      );
      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 1);
      expect(
        r.err,
        contains(
          'plugin fake_plugin was pinned with 2.3.4, pubspec.lock has 2.4.0',
        ),
      );
    },
  );

  test('a plugin that gains a Package.swift is stale', () async {
    File(p.join(f.app, 'pod_plugin/ios/pod_plugin/Package.swift'))
      ..createSync(recursive: true)
      ..writeAsStringSync('//');
    final RunResult r = await f.run(['--check'], swift: false);
    expect(r.code, 1);
    expect(
      r.err,
      contains('plugin pod_plugin has a Package.swift and is not in the model'),
    );
  });

  test(
    'an unknown schema, a missing model and a missing pub get are refused',
    () async {
      File(f.model).writeAsStringSync(
        File(f.model)
            .readAsStringSync()
            .replaceFirst('"schema": 2', '"schema": 9'),
      );
      RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 1);
      expect(r.err, contains('has schema 9'));
      final String good = File(
        f.model,
      ).readAsStringSync().replaceFirst('"schema": 9', '"schema": 2');
      File(f.model).deleteSync();
      r = await f.run(['--check'], swift: false);
      expect(r.err, contains('does not exist'));
      File(f.model).writeAsStringSync(good);
      File(p.join(f.app, '.flutter-plugins-dependencies')).deleteSync();
      r = await f.run(['--check'], swift: false);
      expect(r.err, contains('flutter pub get'));
    },
  );

  test(
    '--check ignores unknown optional keys in a schema 2 model',
    () async {
      final decoded =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      decoded['future_extra'] = <String, Object?>{'extra': <Object?>[]};
      decoded['future_top'] = 'v1';
      (decoded['inputs']! as Map<String, Object?>)['future_inputs'] = 'x';
      final plugin =
          (decoded['plugins']! as Map<String, Object?>)['fake_plugin']!
              as Map<String, Object?>;
      plugin['macos_products'] = <Object?>[];
      (plugin['own']! as Map<String, Object?>)['binary_targets'] =
          <String, Object?>{};
      File(f.model).writeAsStringSync(jsonEncode(decoded));

      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 0, reason: r.err);
      expect(r.out, contains('is current'));
    },
  );

  test(
    '--check passes without false staleness when sdk_aliases, overlap_unchecked, and apple_model.json exist',
    () async {
      final decoded =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      decoded['sdk_aliases'] = <String, Object?>{
        'libb': <String>['LibBPod'],
      };
      decoded['overlap_unchecked'] = <String>['GoogleMaps'];
      File(f.model).writeAsStringSync(jsonEncode(decoded));
      File(p.join(f.app, 'apple_model.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schema': 1,
          'pods': <String, Object?>{
            'GoogleMaps': <String, Object?>{
              'source': <String, Object?>{
                'http': 'https://dl.google.com/dl/cpdc/GoogleMaps-9.4.0.tar.gz',
              },
            },
          },
        }),
      );
      final RunResult r = await f.run(['--check'], swift: false);
      expect(r.code, 0, reason: r.err);
      expect(r.out, contains('is current'));
    },
  );

  test('frozen 1.0 swiftpm_model.json passes schemaProblem', () {
    final String rel = Platform.environment['FROZEN_1_0_MODEL'] ?? '';
    final String? base =
        Platform.environment['RUNFILES_DIR'] ??
        Platform.environment['TEST_SRCDIR'];
    final String path = base != null && !p.isAbsolute(rel)
        ? p.join(base, rel)
        : rel;
    final Object? decoded = jsonDecode(File(path).readAsStringSync());
    expect(schemaProblem(decoded), isNull);
  });

  test(
    '--check passes without warning when host Swift matches toolchain.swift',
    () async {
      final RunResult r = await f.run(['--check']);
      expect(r.code, 0, reason: r.err);
      expect(r.err, isEmpty);
      expect(r.out, contains('is current'));
      expect(r.out, contains('6.4.2'));
      expect(
        File(f.log).readAsLinesSync(),
        ['--version'],
        reason: 'only --version runs; no manifest evaluation',
      );
    },
  );

  test(
    '--check warns when host Swift differs from toolchain.swift, and --swift-version-check=error fails',
    () async {
      final otherSwift = File(p.join(f.root.path, 'bin/swift_633'))
        ..writeAsStringSync(
          '#!/bin/bash\n'
          r'echo "$*" >> "$STUB_LOG"'
          '\n'
          'echo "Apple Swift version 6.3.3 (swiftlang-6.3.3.1.1 clang-1900.0.0.1)"\n',
        );
      Process.runSync('chmod', ['+x', otherSwift.path]);

      final RunResult warn = await f.run([
        '--check',
        '--swift',
        otherSwift.path,
      ]);
      expect(warn.code, 0, reason: warn.err);
      expect(warn.err, contains('WARNING:'));
      expect(warn.err, contains('Swift 6.4.2'));
      expect(warn.err, contains('Swift 6.3.3'));
      expect(warn.err, contains('bazel run //:swiftpm_pin'));
      expect(warn.out, contains('is current'));

      final RunResult strict = await f.run([
        '--check',
        '--swift',
        otherSwift.path,
        '--swift-version-check=error',
      ]);
      expect(strict.code, 1);
      expect(strict.err, contains('Swift 6.4.2'));
      expect(strict.err, contains('Swift 6.3.3'));
      expect(strict.err, contains('bazel run //:swiftpm_pin'));

      File(f.log).writeAsStringSync('');
      final RunResult off = await f.run([
        '--check',
        '--swift',
        otherSwift.path,
        '--swift-version-check=off',
      ]);
      expect(off.code, 0, reason: off.err);
      expect(off.err, isEmpty);
      expect(File(f.log).readAsStringSync(), isEmpty);
    },
  );

  test(
    '--check warns without failing when swift --version exits non-zero',
    () async {
      final brokenSwift = File(p.join(f.root.path, 'bin/swift_broken'))
        ..writeAsStringSync(
          '#!/bin/bash\n'
          'echo "xcode-select: error: tool \'swift\' requires Xcode" >&2\n'
          'exit 1\n',
        );
      Process.runSync('chmod', ['+x', brokenSwift.path]);

      final RunResult r = await f.run([
        '--check',
        '--swift',
        brokenSwift.path,
      ]);
      expect(r.code, 0, reason: r.err);
      expect(r.err, contains('WARNING:'));
      expect(r.err, contains('could not read host Swift'));
      expect(r.out, contains('is current'));

      final RunResult strict = await f.run([
        '--check',
        '--swift',
        brokenSwift.path,
        '--swift-version-check=error',
      ]);
      expect(strict.code, 0, reason: strict.err);
      expect(strict.err, contains('WARNING:'));
      expect(strict.err, contains('could not read host Swift'));
      expect(strict.out, contains('is current'));
    },
  );

  test(
    '--check passes for a model pinned without Package.resolved, and flags if Package.resolved later appears',
    () async {
      final decoded =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      (decoded['inputs']! as Map<String, Object?>)['Package.resolved'] = '';
      File(f.model).writeAsStringSync(jsonEncode(decoded));

      final RunResult staleAppeared = await f.run(['--check'], swift: false);
      expect(staleAppeared.code, 1);
      expect(
        staleAppeared.err,
        contains('appeared; the model was pinned without one'),
      );

      File(f.resolved).deleteSync();
      final RunResult cleanAbsent = await f.run(['--check'], swift: false);
      expect(cleanAbsent.code, 0, reason: cleanAbsent.err);
      expect(cleanAbsent.out, contains('is current'));
    },
  );

  test(
    '--platform macos --check detects stale plugin version and changed Package.resolved on Linux',
    () async {
      Directory(p.join(f.root.path, 'app/mac_plugin/darwin/mac_plugin'))
          .createSync(
            recursive: true,
          );
      final macManifest = File(
        p.join(f.root.path, 'app/mac_plugin/darwin/mac_plugin/Package.swift'),
      )..writeAsStringSync('// swift-tools-version: 5.9\n');
      final String macResolved = p.join(
        f.app,
        'macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved',
      );
      Directory(p.dirname(macResolved)).createSync(recursive: true);
      File(f.resolved).copySync(macResolved);
      File(p.join(f.app, '.flutter-plugins-dependencies')).writeAsStringSync(
        jsonEncode({
          'plugins': {
            'ios': [
              {
                'name': 'fake_plugin',
                'path': p.join(f.root.path, 'app/plugin/'),
              },
            ],
            'macos': [
              {
                'name': 'mac_plugin',
                'path': p.join(f.root.path, 'app/mac_plugin/'),
              },
            ],
          },
        }),
      );
      File(p.join(f.app, 'pubspec.lock')).writeAsStringSync('''
packages:
  mac_plugin:
    dependency: "direct main"
    description:
      name: mac_plugin
      url: "https://pub.dev"
    source: hosted
    version: "1.0.0"
''');
      final String macModelPath = p.join(f.app, 'swiftpm_model_macos.json');
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      model['inputs'] = {
        'Package.resolved': fileSha(macResolved),
        'manifests': {
          'flutter_pub:mac_plugin/darwin/mac_plugin/Package.swift': fileSha(
            macManifest.path,
          ),
        },
        'host_inputs': {'env': <Object?>[], 'files': <String, Object?>{}},
      };
      model['roots'] = {'flutter_pub:mac_plugin': 'darwin/mac_plugin'};
      model['plugins'] = {
        'mac_plugin': {'products': <Object?>[], 'version': '1.0.0'},
      };
      File(macModelPath).writeAsStringSync(canonicalJson(model));

      final RunResult clean = await f.run(
        ['--platform', 'macos', '--check'],
        swift: false,
      );
      expect(clean.code, 0, reason: clean.err);
      expect(clean.out, contains('swiftpm_model_macos.json is current'));

      File(p.join(f.app, 'pubspec.lock')).writeAsStringSync('''
packages:
  mac_plugin:
    dependency: "direct main"
    description:
      name: mac_plugin
      url: "https://pub.dev"
    source: hosted
    version: "1.2.0"
''');
      final RunResult staleLock = await f.run(
        ['--platform', 'macos', '--check'],
        swift: false,
      );
      expect(staleLock.code, 1);
      expect(
        staleLock.err,
        contains(
          'plugin mac_plugin was pinned with 1.0.0, pubspec.lock has 1.2.0',
        ),
      );
      expect(staleLock.err, contains('bazel run //:swiftpm_pin_macos'));
    },
  );

  test(
    '--check detects added, removed, or changed --extra-product values',
    () async {
      // Model pinned without extra_products fails when --extra-product is passed.
      final RunResult added = await f.run([
        '--check',
        '--extra-product',
        'liba:Unused',
      ], swift: false);
      expect(added.code, 1);
      expect(added.err, contains('swiftpm_model.json is stale'));
      expect(added.err, contains('extra_products for liba has changed'));
      expect(added.err, contains('[Unused]'));

      // Re-pin with --extra-product liba:Unused -> --check passes with the same flag.
      final RunResult pinned = await f.run(['--extra-product', 'liba:Unused']);
      expect(pinned.code, 0, reason: pinned.err);
      final RunResult current = await f.run([
        '--check',
        '--extra-product',
        'liba:Unused',
      ], swift: false);
      expect(current.code, 0, reason: current.err);
      expect(current.out, contains('is current'));

      // Removing or changing --extra-product makes --check fail.
      final RunResult removed = await f.run(['--check'], swift: false);
      expect(removed.code, 1);
      expect(removed.err, contains('extra_products for liba has changed'));

      final RunResult changed = await f.run([
        '--check',
        '--extra-product',
        'liba:LibA',
      ], swift: false);
      expect(changed.code, 1);
      expect(changed.err, contains('extra_products for liba has changed'));
      expect(changed.err, contains('[LibA]'));
    },
  );

  test(
    '--check passes with own.binary_targets and with older schema-2 pins lacking own.binary_targets',
    () async {
      final decoded =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      final plugin =
          (decoded['plugins']! as Map<String, Object?>)['fake_plugin']!
              as Map<String, Object?>;
      final own = plugin['own']! as Map<String, Object?>;
      // Old schema-2 model without `own.binary_targets` passes `--check`.
      expect(own.containsKey('binary_targets'), isFalse);
      final RunResult oldPin = await f.run(['--check'], swift: false);
      expect(oldPin.code, 0, reason: oldPin.err);

      // Model with `own.binary_targets` (`url:`+`checksum:` and `path:`) also passes `--check`.
      own['binary_targets'] = <String, Object?>{
        'RemoteSDK': <String, Object?>{
          'url': 'https://example.com/RemoteSDK.zip',
          'checksum': 'a' * 64,
        },
        'LocalSDK': <String, Object?>{
          'path': 'Frameworks/LocalSDK.xcframework',
        },
      };
      File(f.model).writeAsStringSync(jsonEncode(decoded));
      final RunResult withBinaries = await f.run(['--check'], swift: false);
      expect(withBinaries.code, 0, reason: withBinaries.err);
      expect(withBinaries.out, contains('is current'));
    },
  );
}
