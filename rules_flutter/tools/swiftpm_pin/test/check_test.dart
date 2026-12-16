import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:swiftpm_pin/src/check.dart';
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
      decoded['extra_products'] = <String, Object?>{'extra': <Object?>[]};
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
}
