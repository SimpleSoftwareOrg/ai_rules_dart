import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fixture.dart';

void main() {
  late Fixture f;
  setUp(() => f = Fixture());
  tearDown(() => f.dispose());

  test(
    'writing the fixture package gives the checked-in model byte for byte',
    () async {
      final RunResult r = await f.run([]);
      expect(r.code, 0, reason: r.err);
      final String written = File(f.model).readAsStringSync();
      final String? update = Platform.environment['UPDATE_GOLDEN'];
      if (update != null) File(update).writeAsStringSync(written);
      expect(
        written,
        File(p.join(testdata(), 'swiftpm_model.golden')).readAsStringSync(),
      );
    },
  );

  test(
    'writing twice, and from an empty cache, gives identical bytes',
    () async {
      expect((await f.run([])).code, 0);
      final String first = File(f.model).readAsStringSync();
      final RunResult r = await f.run([]);
      expect(r.out, contains('unchanged'));
      expect(File(f.model).readAsStringSync(), first);
      Directory(f.cache).deleteSync(recursive: true);
      Directory(p.join(f.root.path, 'cache2')).createSync();
      expect(
        (await f.run(['--cache-dir', p.join(f.root.path, 'cache2')])).code,
        0,
      );
      expect(File(f.model).readAsStringSync(), first);
    },
  );

  test('no value starts with / and no path of this machine occurs', () async {
    expect((await f.run([])).code, 0);
    final String text = File(f.model).readAsStringSync();
    final stack = <Object?>[jsonDecode(text)];
    while (stack.isNotEmpty) {
      final Object? node = stack.removeLast();
      if (node is String) expect(node, isNot(startsWith('/')));
      if (node is Map) {
        for (final MapEntry<Object?, Object?> e in node.entries) {
          expect(e.key! as String, isNot(startsWith('/')));
          stack.add(e.value);
        }
      }
      if (node is List) stack.addAll(node);
    }
    for (final String path in [
      f.root.path,
      f.app,
      f.cache,
      Platform.environment['HOME'] ?? '/nonexistent-home',
    ]) {
      expect(text, isNot(contains(path)), reason: path);
    }
  });

  test('the model records what each tool supplied', () async {
    expect((await f.run([])).code, 0);
    final model =
        jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
    final packages = model['packages']! as Map<String, Object?>;
    expect(packages.keys, ['liba', 'libb']);
    final liba =
        (packages['liba']! as Map<String, Object?>)['targets']!
            as Map<String, Object?>;
    final libA = liba['LibA']! as Map<String, Object?>;
    // Only what the plugin reaches: LibA and LibACore, not the test target.
    expect(liba.keys, unorderedEquals(['LibA', 'LibACore']));
    expect(libA['sources'], ['a.m', 'b.m']);
    expect(libA['public_header_files'], ['Extra/Other.h', 'LibA.h']);
    expect(libA['module_map'], {'umbrella': 'include/LibA.h'});
    expect((model['toolchain']! as Map)['manifest_choice'], {
      'liba': 'Package@swift-6.2.swift',
    });
    expect(((packages['liba']! as Map)['source'] as Map)['version'], '1.2.3');
    expect((packages['liba']! as Map)['traits'], ['Extra']);
    expect(((packages['libb']! as Map)['targets'] as Map)['LibBBinary'], {
      'kind': 'binary',
      'url': 'https://example.com/LibB.xcframework.zip',
      'checksum': '0123456789abcdef',
    });
  });

  test(
    'the own target of a plugin with resources is its `own` package',
    () async {
      expect((await f.run([])).code, 0);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      final plugin =
          (model['plugins']! as Map<String, Object?>)['fake_plugin']!
              as Map<String, Object?>;
      final own = plugin['own']! as Map<String, Object?>;
      expect(own['name'], 'fake-plugin');
      final target =
          (own['targets']! as Map<String, Object?>)['fake_plugin']!
              as Map<String, Object?>;
      expect(target['resources'], [
        {'path': 'Resources/PrivacyInfo.xcprivacy', 'rule': 'process'},
      ]);
      // The plugin's code stays on the Apple model: no dependencies in `own`.
      expect(target['deps'], isEmpty);
    },
  );

  test('packages are evaluated in parallel', () async {
    expect(
      (await f.run(['--jobs', '4'], env: {'STUB_MEET': 'package'})).code,
      0,
    );
    final List<String> par = [
      for (final String l in File('${f.log}.par').readAsLinesSync())
        if (l.contains('/checkouts/')) l.split(' ').first,
    ];
    expect(par, [
      'start',
      'start',
      'end',
      'end',
    ], reason: 'the two packages overlap');
  });

  test('pinning twice evaluates 0 packages the second time; one change evaluates 1', () async {
    expect((await f.run([])).code, 0);
    expect(f.packageEvaluations(), hasLength(2));
    File(f.log).writeAsStringSync('');
    final RunResult r = await f.run([]);
    expect(r.code, 0, reason: r.err);
    expect(f.packageEvaluations(), isEmpty);
    expect(
      f.calls('dump-package'),
      isEmpty,
      reason: 'the plugin manifest is cached too',
    );
    expect(f.calls('describe'), isEmpty);
    expect(f.calls('curl'), isEmpty, reason: 'no archive is downloaded again');
    expect(r.err, contains('evaluated 0'));

    // One package's manifest changes: only that package is evaluated again.
    final manifest = File(
      p.join(f.cache, 'scratch/checkouts/LibB/Package.swift'),
    );
    manifest.writeAsStringSync('${manifest.readAsStringSync()}// changed\n');
    File(f.log).writeAsStringSync('');
    expect((await f.run([])).code, 0);
    final List<String> again = f.packageEvaluations();
    expect(again, hasLength(1));
    expect(again.single, contains('LibB'));
    expect(f.calls('describe'), hasLength(1));
  });

  test('a changed revision evaluates that package again', () async {
    expect((await f.run([])).code, 0);
    File(f.log).writeAsStringSync('');
    final resolved = File(f.resolved);
    resolved.writeAsStringSync(
      resolved.readAsStringSync().replaceAll('bbbbbbbb', 'cccccccc'),
    );
    expect((await f.run([])).code, 0);
    expect(f.packageEvaluations(), hasLength(1));
    expect(File(f.model).readAsStringSync(), contains('cccccccc'));
  });

  test(
    'the same revision from another URL evaluates again, with its archive',
    () async {
      expect((await f.run([])).code, 0);
      final String before = File(f.model).readAsStringSync();
      File(f.log).writeAsStringSync('');
      final resolved = File(f.resolved);
      resolved.writeAsStringSync(
        resolved.readAsStringSync().replaceAll(
          'https://github.com/example/LibB',
          'https://github.com/fork/LibB',
        ),
      );
      expect((await f.run([])).code, 0);
      expect(f.packageEvaluations(), hasLength(1));
      final String after = File(f.model).readAsStringSync();
      expect(after, contains('https://github.com/fork/LibB/archive/'));
      expect(
        after,
        isNot(contains('https://github.com/example/LibB/archive/')),
      );
      expect(after, isNot(equals(before)));
    },
  );

  test('a declared host input is hashed into the model and recorded', () async {
    File(p.join(f.app, 'ios/Host.txt')).createSync(recursive: true);
    File(p.join(f.app, 'ios/Host.txt')).writeAsStringSync('one');
    final RunResult r = await f.run([
      '--host-input',
      'app:ios/Host.txt',
      '--host-env',
      'PERMISSION_X',
    ]);
    expect(r.code, 0, reason: r.err);
    final model =
        jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
    final inputs = model['inputs']! as Map<String, Object?>;
    final host = inputs['host_inputs']! as Map<String, Object?>;
    expect(host['env'], ['PERMISSION_X']);
    expect((host['files']! as Map<String, Object?>).keys, [
      'app:ios/Host.txt',
    ]);
  });

  test(
    'a changed host file or variable evaluates again; no change evaluates 0',
    () async {
      final host = File(p.join(f.app, 'ios/Host.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('one');
      final args = ['--host-input', 'app:ios/Host.txt', '--host-env', 'HOST_X'];
      Future<void> pin(Map<String, String> env) async {
        File(f.log).writeAsStringSync('');
        final RunResult r = await f.run(args, env: env);
        expect(r.code, 0, reason: r.err);
        expect(r.err, isNot(contains('secret')));
      }

      await pin({'HOST_X': 'secret-1'});
      expect(f.packageEvaluations(), hasLength(2));

      await pin({'HOST_X': 'secret-1'});
      expect(f.packageEvaluations(), isEmpty);
      expect(f.calls('dump-package'), isEmpty);

      host.writeAsStringSync('two');
      await pin({'HOST_X': 'secret-1'});
      expect(
        f.packageEvaluations(),
        hasLength(2),
        reason: 'a host file changed',
      );
      expect(f.calls('dump-package'), hasLength(3), reason: 'the plugin too');

      await pin({'HOST_X': 'secret-2'});
      expect(
        f.packageEvaluations(),
        hasLength(2),
        reason: 'a variable changed',
      );
      expect(f.calls('dump-package'), hasLength(3), reason: 'the plugin too');

      await pin({});
      expect(f.packageEvaluations(), hasLength(2), reason: 'a variable unset');
      expect(File(f.model).readAsStringSync(), isNot(contains('secret')));
    },
  );

  test('a host input outside its root, or missing, is refused', () async {
    final RunResult r = await f.run(['--host-input', 'app:../x']);
    expect(r.code, 1);
    expect(r.err, contains('stay inside its root'));
    final RunResult m = await f.run(['--host-input', 'app:ios/Missing.txt']);
    expect(m.code, 1);
    expect(m.err, contains('does not exist'));
  });

  test('a condition the schema cannot hold is an error, not a guess', () async {
    final dump = File(p.join(f.root.path, 'data/liba.dump.json'));
    // The stub reads the shared testdata; this one is read from a copy.
    Directory(dump.parent.path).createSync(recursive: true);
    for (final File e in Directory(testdata()).listSync().whereType<File>()) {
      e.copySync(p.join(dump.parent.path, p.basename(e.path)));
    }
    final decoded = jsonDecode(dump.readAsStringSync()) as Map<String, Object?>;
    final targets = decoded['targets']! as List<Object?>;
    final settings =
        (targets.first! as Map<String, Object?>)['settings']! as List<Object?>;
    (settings.first! as Map<String, Object?>)['condition'] = {
      'config': 'debug',
    };
    dump.writeAsStringSync(jsonEncode(decoded));
    final out = StringBuffer();
    final err = StringBuffer();
    final Map<String, String> env = f.environment()
      ..['STUB_DATA'] = dump.parent.path;
    final int code = await runWith(f, env, out, err);
    expect(code, 1);
    expect('$err', contains('build-configuration condition'));
    expect(File(f.model).existsSync(), isFalse);
  });

  test(
    'a resource in the package but outside its target keeps a relative path',
    () async {
      // `sentry-cocoa`'s test targets read `Tests/Resources`: not under the target, still the package.
      final describe = File(p.join(f.root.path, 'data/liba.describe.json'));
      Directory(describe.parent.path).createSync(recursive: true);
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(describe.parent.path, p.basename(e.path)));
      }
      final String text = describe.readAsStringSync();
      const anchor =
          '"path": "@CHECKOUT@/Sources/LibA/Resources/PrivacyInfo.xcprivacy"';
      expect(text, contains(anchor));
      describe.writeAsStringSync(
        text.replaceFirst(
          anchor,
          '"path": "@CHECKOUT@/Tests/Shared/data.json"',
        ),
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final Map<String, String> env = f.environment()
        ..['STUB_DATA'] = describe.parent.path;
      final int code = await runWith(f, env, out, err);
      expect(code, 0, reason: '$err');
      expect(
        File(f.model).readAsStringSync(),
        contains('"path": "../../Tests/Shared/data.json"'),
      );
    },
  );

  test('a public header that is a symlink to a file is listed', () async {
    // `nanopb` publishes `spm_headers/nanopb/pb.h` as a link to the real header.
    Link(
      p.join(f.checkouts, 'LibA/Sources/LibA/include/Linked/Sym.h'),
    ).createSync('../LibA.h', recursive: true);
    final RunResult r = await f.run([]);
    expect(r.code, 0, reason: r.err);
    final model =
        jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
    final liba =
        ((model['packages']! as Map)['liba']! as Map)['targets']!
            as Map<String, Object?>;
    expect((liba['LibA']! as Map)['public_header_files'], [
      'Extra/Other.h',
      'LibA.h',
      'Linked/Sym.h',
    ]);
  });

  test('a plugin that depends on another plugin by path is pinned', () async {
    // `firebase_messaging` depends on `firebase_core` by path: that package is the other plugin, an
    // app dependency of its own, and not one of the model's packages.
    final Map<String, String> env = f.environment()
      ..['STUB_DATA'] = _addOtherPlugin(f);
    final out = StringBuffer();
    final err = StringBuffer();
    expect(await runWith(f, env, out, err), 0, reason: '$err');
    final model =
        jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
    expect((model['packages']! as Map).keys, ['liba', 'libb']);
    expect((model['plugins']! as Map).keys, ['fake_plugin', 'other_plugin']);
    // `other_plugin` is a `path:` dependency in the lock: no version, `fake_plugin` is hosted.
    final all = model['plugins']! as Map<String, Object?>;
    expect((all['fake_plugin']! as Map)['version'], '2.3.4');
    expect((all['other_plugin']! as Map).containsKey('version'), isFalse);
  });

  test('plugin manifests are evaluated in parallel', () async {
    final Map<String, String> env = f.environment()
      ..['STUB_DATA'] = _addOtherPlugin(f)
      ..['STUB_MEET'] = 'plugin';
    final err = StringBuffer();
    expect(await runWith(f, env, StringBuffer(), err), 0, reason: '$err');
    final List<String> par = [
      for (final String l in File('${f.log}.par').readAsLinesSync())
        if (!l.contains('/checkouts/')) l.split(' ').first,
    ];
    expect(par, [
      'start',
      'start',
      'end',
      'end',
    ], reason: 'the two plugin manifests overlap');
  });

  test(
    'a hosted plugin carries its locked version, a plugin not in the lock none',
    () async {
      expect((await f.run([])).code, 0);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      final plugin =
          (model['plugins']! as Map<String, Object?>)['fake_plugin']!
              as Map<String, Object?>;
      expect(plugin['version'], '2.3.4');
    },
  );

  test(
    'skips pods-only iOS plugins with a message naming apple_model and apple_pin',
    () async {
      final RunResult withPod = await f.run([]);
      expect(withPod.code, 0, reason: withPod.err);
      expect(withPod.err, contains('pod_plugin'));
      expect(withPod.err, contains('apple_model.pin(swiftpm_model = ...)'));
      expect(withPod.err, contains('bazel run //:apple_pin'));

      final pluginsFile = File(p.join(f.app, '.flutter-plugins-dependencies'));
      final decoded =
          jsonDecode(pluginsFile.readAsStringSync()) as Map<String, Object?>;
      ((decoded['plugins']! as Map)['ios']! as List).removeWhere(
        (Object? e) => e is Map && e['name'] == 'pod_plugin',
      );
      pluginsFile.writeAsStringSync(jsonEncode(decoded));
      final RunResult withoutPod = await f.run([]);
      expect(withoutPod.code, 0, reason: withoutPod.err);
      expect(withoutPod.err, isNot(contains('skipped iOS plugins')));
    },
  );

  test(
    'adjacent apple_model.json records http pods in overlap_unchecked and warns',
    () async {
      File(p.join(f.app, 'apple_model.json')).writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'pods': {
            'Flutter': {
              'source': {'path': 'app:ios/Flutter'},
            },
            'GoogleMaps': {
              'source': {
                'http': 'https://dl.google.com/dl/cpdc/GoogleMaps-9.4.0.tar.gz',
                'sha256': 'a' * 64,
              },
            },
            'Google-Maps-iOS-Utils': {
              'source': {
                'git':
                    'https://github.com/googlemaps/google-maps-ios-utils.git',
                'commit': '0' * 40,
              },
            },
          },
        }),
      );
      final RunResult r = await f.run([]);
      expect(r.code, 0, reason: r.err);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      expect(model['overlap_unchecked'], ['GoogleMaps']);
      expect(r.err, contains('WARNING:'));
      expect(r.err, contains('GoogleMaps'));
      expect(r.err, isNot(contains('Google-Maps-iOS-Utils')));
    },
  );

  test(
    'a plugin that was a pod until now is pinned, and the pods are to be pinned again',
    () async {
      Map<String, Object?> pod(
        Map<String, Object?> source,
        List<String> deps,
      ) => {'source': source, 'dependencies': deps};
      final Map<String, Object?> pods = {
        'LibA': pod({'git': 'https://github.com/example/LibA'}, []),
        'fake_plugin': pod({'path': 'pub:fake_plugin/ios'}, ['LibA']),
        'pod_plugin': pod({'path': 'pub:pod_plugin/ios'}, []),
      };
      void write() => File(p.join(f.app, 'apple_model.json')).writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'pub_packages': {
            'fake_plugin': <String, Object?>{},
            'pod_plugin': <String, Object?>{},
          },
          'pods': pods,
        }),
      );
      write();
      final RunResult moved = await f.run([]);
      expect(moved.code, 0, reason: moved.err);
      expect(moved.err, contains('still has pods of fake_plugin'));
      expect(moved.err, contains('bazel run //:apple_pin'));

      // Another plugin that needs the same SDK as a pod is still refused, by its name.
      pods['pod_plugin'] = pod({'path': 'pub:pod_plugin/ios'}, ['LibA']);
      write();
      final RunResult twice = await f.run([]);
      expect(twice.code, 1);
      expect(twice.err, contains('needed by `pod_plugin`.'));
      expect(twice.err, contains('enable-swift-package-manager: false'));
    },
  );

  test(
    'adjacent apple_model.json with matching git source fails early',
    () async {
      File(p.join(f.app, 'apple_model.json')).writeAsStringSync(
        jsonEncode({
          'schema': 1,
          'pods': {
            'LibAPod': {
              'source': {
                'git': 'https://GITHUB.COM/example/LibA',
                'commit': '0' * 40,
              },
            },
          },
        }),
      );
      final RunResult r = await f.run([]);
      expect(r.code, 1);
      expect(r.err, contains('one SDK is linked through both models'));
      expect(r.err, contains('pod `LibAPod`'));
      expect(r.err, contains('package `liba`'));
      expect(File(f.model).existsSync(), isFalse);
    },
  );

  test(
    'populates sdk_aliases for known packages and catches sdk_aliases overlap early',
    () async {
      final data = Directory(p.join(f.root.path, 'data'))
        ..createSync(recursive: true);
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(data.path, p.basename(e.path)));
      }
      // Rename `libb` (`LibB`) to `nanopb` so it matches an entry in `knownSdkAliases`.
      File(p.join(data.path, 'nanopb.dump.json')).writeAsStringSync(
        File(p.join(data.path, 'libb.dump.json')).readAsStringSync(),
      );
      File(p.join(data.path, 'nanopb.describe.json')).writeAsStringSync(
        File(p.join(data.path, 'libb.describe.json')).readAsStringSync(),
      );
      for (final name in <String>[
        'deps.json',
        'liba.dump.json',
        'nanopb.dump.json',
        'nanopb.describe.json',
      ]) {
        final file = File(p.join(data.path, name));
        file.writeAsStringSync(
          file
              .readAsStringSync()
              .replaceAll('"libb"', '"nanopb"')
              .replaceAll('"LibB"', '"nanopb"'),
        );
      }
      File(p.join(f.resolved)).writeAsStringSync(
        File(
          p.join(f.resolved),
        ).readAsStringSync().replaceAll('"libb"', '"nanopb"'),
      );
      Directory(
        p.join(f.checkouts, 'nanopb'),
      ).createSync(recursive: true);
      File(
        p.join(f.checkouts, 'nanopb/Package.swift'),
      ).writeAsStringSync('// nanopb\n');
      File(p.join(data.path, 'deps.json')).writeAsStringSync(
        File(
          p.join(data.path, 'deps.json'),
        ).readAsStringSync().replaceAll('checkouts/LibB', 'checkouts/nanopb'),
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final Map<String, String> env = f.environment()
        ..['STUB_DATA'] = data.path;
      expect(await runWith(f, env, out, err), 0, reason: '$err');
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      expect(model['sdk_aliases'], <String, Object?>{
        'nanopb': <String>['nanopb'],
      });
      expect(model['overlap_unchecked'], isEmpty);

      // Adjacent `apple_model.json` with a pod `nanopb` from a different git URL fails via sdk_aliases.
      File(p.join(f.app, 'apple_model.json')).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'schema': 1,
          'pods': <String, Object?>{
            'nanopb': <String, Object?>{
              'source': <String, Object?>{
                'git': 'https://github.com/nanopb/nanopb.git',
                'commit': '0' * 40,
              },
            },
          },
        }),
      );
      final out2 = StringBuffer();
      final err2 = StringBuffer();
      expect(await runWith(f, env, out2, err2), 1);
      expect('$err2', contains('one SDK is linked through both models'));
      expect('$err2', contains('pod `nanopb`'));
      expect('$err2', contains('package `nanopb`'));
      expect('$err2', contains('sdk_aliases'));
    },
  );

  test(
    'adjacent apple_model.json with malformed or non-object JSON fails with PinException',
    () async {
      final appleModel = File(p.join(f.app, 'apple_model.json'));
      appleModel.writeAsStringSync('{not valid json');
      final RunResult malformed = await f.run([]);
      expect(malformed.code, 1);
      expect(malformed.err, contains('apple_model.json is not JSON'));
      expect(File(f.model).existsSync(), isFalse);

      appleModel.writeAsStringSync('[]');
      final RunResult nonObject = await f.run([]);
      expect(nonObject.code, 1);
      expect(nonObject.err, contains('apple_model.json is not a JSON object'));
      expect(File(f.model).existsSync(), isFalse);
    },
  );

  test(
    'pins local-only SwiftPM plugins cleanly when Package.resolved is absent',
    () async {
      final data = Directory(p.join(f.root.path, 'data'))
        ..createSync(recursive: true);
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(data.path, p.basename(e.path)));
      }
      File(p.join(data.path, 'deps.json')).writeAsStringSync(
        jsonEncode({
          'identity': 'flutterGeneratedPluginSwiftPackage',
          'name': 'FlutterGeneratedPluginSwiftPackage',
          'url': '@APP@/ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
          'version': 'unspecified',
          'path': '@APP@/ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
          'dependencies': [
            {
              'identity': 'fake_plugin',
              'name': 'fake-plugin',
              'url': '@APP@/plugin',
              'version': 'unspecified',
              'path': '@APP@/plugin/ios/fake_plugin',
              'dependencies': <Object?>[],
            },
          ],
        }),
      );
      File(p.join(data.path, 'fake_plugin.dump.json')).writeAsStringSync(
        jsonEncode({
          'name': 'fake-plugin',
          'toolsVersion': {'_version': '5.9.0'},
          'targets': [
            {
              'name': 'fake_plugin',
              'type': 'regular',
              'path': 'Sources/fake_plugin',
              'dependencies': [
                {
                  'product': [
                    'FlutterFramework',
                    'FlutterFramework',
                    null,
                    null,
                  ],
                },
              ],
              'settings': <Object?>[],
              'resources': <Object?>[],
            },
          ],
          'products': [
            {
              'name': 'fake-plugin',
              'targets': ['fake_plugin'],
              'type': {
                'library': ['automatic'],
              },
            },
          ],
        }),
      );
      File(f.resolved).deleteSync();
      // A leftover root Package.resolved must be removed when app has none.
      final staleRoot = File(
        p.join(
          f.app,
          'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.resolved',
        ),
      )..writeAsStringSync('stale');

      final out = StringBuffer();
      final err = StringBuffer();
      final Map<String, String> env = f.environment()
        ..['STUB_DATA'] = data.path;
      expect(await runWith(f, env, out, err), 0, reason: '$err');
      expect(staleRoot.existsSync(), isFalse);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      expect((model['inputs']! as Map)['Package.resolved'], '');
      expect(model['packages'], isEmpty);
      expect(
        ((model['plugins']! as Map)['fake_plugin']! as Map)['products'],
        isEmpty,
      );

      final RunResult checked = await f.run(['--check'], swift: false);
      expect(checked.code, 0, reason: checked.err);
    },
  );

  test(
    'fails when remote SwiftPM packages exist without Package.resolved or --resolved is missing',
    () async {
      File(f.resolved).deleteSync();
      final RunResult noResolved = await f.run([]);
      expect(noResolved.code, 1);
      expect(noResolved.err, contains('does not exist. Xcode writes it'));
      expect(File(f.model).existsSync(), isFalse);

      final RunResult badFlag = await f.run([
        '--resolved',
        'ios/Missing.resolved',
      ]);
      expect(badFlag.code, 1);
      expect(badFlag.err, contains('does not exist (--resolved)'));
    },
  );

  test(
    'without .flutter-plugins-dependencies and without stock Flutter, stops naming fetch command',
    () async {
      File(p.join(f.app, '.flutter-plugins-dependencies')).deleteSync();
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runWith(
        f,
        {
          'BUILD_WORKSPACE_DIRECTORY': f.root.path,
          'HOME': f.root.path,
          'XDG_CACHE_HOME': p.join(f.root.path, 'empty_cache'),
          'PATH': '',
        },
        out,
        err,
      );
      expect(code, 1);
      expect(
        err.toString(),
        contains('bazel run @rules_flutter//flutter:flutter -- --version'),
      );
    },
  );

  test(
    'ignores native_build: false iOS plugins without CocoaPods-only skipped messages',
    () async {
      final pluginsFile = File(p.join(f.app, '.flutter-plugins-dependencies'));
      final decoded =
          jsonDecode(pluginsFile.readAsStringSync()) as Map<String, Object?>;
      final ios = (decoded['plugins']! as Map)['ios']! as List<Object?>;
      ios.add({
        'name': 'ffi_plugin',
        'path': p.join(f.root.path, 'app/ffi_plugin/'),
        'native_build': false,
      });
      pluginsFile.writeAsStringSync(jsonEncode(decoded));

      final RunResult withPod = await f.run([]);
      expect(withPod.code, 0, reason: withPod.err);
      expect(withPod.err, contains('pod_plugin'));
      expect(withPod.err, isNot(contains('ffi_plugin')));

      ios.removeWhere((Object? e) => e is Map && e['name'] == 'pod_plugin');
      pluginsFile.writeAsStringSync(jsonEncode(decoded));

      final RunResult onlyFfi = await f.run([]);
      expect(onlyFfi.code, 0, reason: onlyFfi.err);
      expect(onlyFfi.err, isNot(contains('ffi_plugin')));
      expect(onlyFfi.err, isNot(contains('skipped iOS plugins')));
    },
  );

  test(
    '--platform macos pins macOS plugins, reads macOS paths, ignores apple_model.json, and writes swiftpm_model_macos.json',
    () async {
      // Remove ios plugin Package.swift and wire macos plugin alongside an apple_model.json that
      // would overlap on iOS.
      File(
        p.join(f.app, 'apple_model.json'),
      ).writeAsStringSync(
        '{"pods": {"LibA": {"source": {"git": "https://example.com/lib-a"}}}}',
      );
      Directory(p.join(f.root.path, 'app/mac_plugin/macos/mac_plugin'))
          .createSync(
            recursive: true,
          );
      File(
        p.join(f.root.path, 'app/mac_plugin/macos/mac_plugin/Package.swift'),
      ).writeAsStringSync(
        '// swift-tools-version: 5.9\nimport PackageDescription\n',
      );
      Directory(p.join(f.root.path, 'app/mac_pod_plugin/macos')).createSync(
        recursive: true,
      );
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
              {
                'name': 'mac_pod_plugin',
                'path': p.join(f.root.path, 'app/mac_pod_plugin/'),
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
    version: "1.4.0"
''');
      Directory(
        p.join(
          f.app,
          'macos/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
        ),
      ).createSync(recursive: true);
      File(
        p.join(
          f.app,
          'macos/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift',
        ),
      ).writeAsStringSync('// generated macos\n');
      final String macResolved = p.join(
        f.app,
        'macos/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved',
      );
      Directory(p.dirname(macResolved)).createSync(recursive: true);
      File(f.resolved).copySync(macResolved);

      final stubData = Directory(p.join(f.root.path, 'stub_data'))
        ..createSync(recursive: true);
      for (final FileSystemEntity entity in Directory(testdata()).listSync()) {
        if (entity is File) {
          entity.copySync(p.join(stubData.path, p.basename(entity.path)));
        }
      }
      File(p.join(stubData.path, 'mac_plugin.dump.json')).writeAsStringSync(
        jsonEncode({
          'name': 'mac_plugin',
          'toolsVersion': {'_version': '5.9.0'},
          'targets': [
            {
              'name': 'mac_plugin',
              'type': 'regular',
              'path': 'Sources/mac_plugin',
              'dependencies': [
                {
                  'product': [
                    'LibA',
                    'LibA',
                    null,
                    {
                      'platformNames': ['macos'],
                    },
                  ],
                },
              ],
              'settings': <Object?>[],
              'resources': <Object?>[],
            },
          ],
          'products': [
            {
              'name': 'mac-plugin',
              'targets': ['mac_plugin'],
              'type': {
                'library': ['automatic'],
              },
            },
          ],
        }),
      );
      File(p.join(stubData.path, 'mac_plugin.describe.json')).writeAsStringSync(
        jsonEncode({
          'name': 'mac_plugin',
          'targets': <Object?>[],
        }),
      );
      final RunResult run = await f.run(
        ['--platform', 'macos'],
        env: {'STUB_DATA': stubData.path},
      );
      expect(run.code, 0, reason: run.err);
      expect(
        run.err,
        contains(
          'skipped macOS plugins without Package.swift: mac_pod_plugin.',
        ),
      );
      expect(run.err, isNot(contains('apple_pin')));
      final String macOut = p.join(f.app, 'swiftpm_model_macos.json');
      expect(File(macOut).existsSync(), isTrue);
      final decoded =
          jsonDecode(File(macOut).readAsStringSync()) as Map<String, Object?>;
      expect(
        (decoded['roots']! as Map)['flutter_pub:mac_plugin'],
        'macos/mac_plugin',
      );
      final RunResult checked = await f.run(
        ['--platform', 'macos', '--check'],
        swift: false,
      );
      expect(checked.code, 0, reason: checked.err);
    },
  );

  test(
    '--extra-product resolves extra products from plugin packages and records extra_products',
    () async {
      final RunResult r = await f.run([
        '--extra-product',
        'liba:Unused',
        '--extra-product',
        'liba:Unused',
      ]);
      expect(r.code, 0, reason: r.err);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      expect(model['extra_products'], {
        'liba': ['Unused'],
      });
      final liba =
          (model['packages']! as Map<String, Object?>)['liba']!
              as Map<String, Object?>;
      expect(
        (liba['products']! as Map<String, Object?>).keys,
        containsAll(['LibA', 'Unused']),
      );
    },
  );

  group("packages of the app's own Xcode project", () {
    late String data;

    /// The app's project has the package LibC, which no plugin brings in.
    void addAppPackage({required bool plugins}) {
      data = p.join(f.root.path, 'data');
      Directory(data).createSync();
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(data, p.basename(e.path)));
      }
      for (final kind in ['describe', 'dump']) {
        final String text = File(
          p.join(data, 'libb.$kind.json'),
        ).readAsStringSync();
        File(p.join(data, 'libc.$kind.json')).writeAsStringSync(
          text.replaceAll('LibB', 'LibC').replaceAll('libb', 'libc'),
        );
      }
      File(p.join(f.checkouts, 'LibC', 'Package.swift'))
        ..createSync(recursive: true)
        ..writeAsStringSync('// LibC\n');
      final resolved = jsonDecode(
        File(f.resolved).readAsStringSync(),
      ) as Map<String, Object?>;
      (resolved['pins']! as List<Object?>).add({
        'identity': 'libc',
        'kind': 'remoteSourceControl',
        'location': 'https://github.com/example/LibC.git',
        'state': {'revision': 'c' * 40, 'version': '2.0.0'},
      });
      File(f.resolved).writeAsStringSync(jsonEncode(resolved));
      final tree = jsonDecode(
        File(p.join(data, 'deps.json')).readAsStringSync(),
      ) as Map<String, Object?>;
      File(p.join(data, 'app_deps.json')).writeAsStringSync(
        jsonEncode({
          'identity': 'app_packages',
          'path': '/app_packages',
          'dependencies': [
            if (plugins) tree,
            {
              'identity': 'libc',
              'name': 'LibC',
              'url': 'https://github.com/example/LibC.git',
              'version': '2.0.0',
              'path': '@SCRATCH@/checkouts/LibC',
              'traits': ['default'],
              'dependencies': <Object?>[],
            },
          ],
        }),
      );
    }

    Future<Map<String, Object?>> pin() async {
      final RunResult r = await f.run(
        ['--extra-product', 'libc:LibC'],
        env: {'STUB_DATA': data},
      );
      expect(r.code, 0, reason: r.err);
      return jsonDecode(File(f.model).readAsStringSync())
          as Map<String, Object?>;
    }

    String manifest() =>
        File(p.join(f.cache, 'app_packages', 'Package.swift'))
            .readAsStringSync();

    test(
      "--extra-product takes a package of the app's Package.resolved",
      () async {
        addAppPackage(plugins: true);
        final Map<String, Object?> model = await pin();
        final packages = model['packages']! as Map<String, Object?>;
        expect(packages.keys, ['liba', 'libb', 'libc']);
        final source =
            (packages['libc']! as Map<String, Object?>)['source']!
                as Map<String, Object?>;
        expect(source['version'], '2.0.0');
        expect(source['revision'], 'c' * 40);
        expect((model['plugins']! as Map).keys, ['fake_plugin']);
        expect(manifest(), contains('FlutterGeneratedPluginSwiftPackage'));
        expect(
          manifest(),
          contains(
            '.package(url: "https://github.com/example/LibC.git", exact: "2.0.0")',
          ),
        );
      },
    );

    test('with SwiftPM off the plugins are pods and only the app packages are pinned', () async {
      addAppPackage(plugins: false);
      File(p.join(f.app, 'pubspec.yaml')).writeAsStringSync(
        'name: app\nflutter:\n  config:\n    enable-swift-package-manager: false\n',
      );
      final Map<String, Object?> model = await pin();
      expect((model['packages']! as Map).keys, ['libc']);
      expect(model['plugins'], isEmpty);
      expect(manifest(), isNot(contains('FlutterGenerated')));

      final RunResult check = await f.run([
        '--check',
        '--extra-product',
        'libc:LibC',
      ], swift: false);
      expect(check.code, 0, reason: check.err);
      // With SwiftPM on again the plugin belongs in the model.
      File(p.join(f.app, 'pubspec.yaml')).writeAsStringSync('name: app\n');
      final RunResult stale = await f.run([
        '--check',
        '--extra-product',
        'libc:LibC',
      ], swift: false);
      expect(stale.code, 1);
      expect(stale.err, contains('plugin fake_plugin has a Package.swift'));
    });
  });

  test(
    '--extra-product fails with known products or packages when unknown, or on bad syntax',
    () async {
      final RunResult unknownProduct = await f.run([
        '--extra-product',
        'liba:NoSuchProduct',
      ]);
      expect(unknownProduct.code, 1);
      expect(unknownProduct.err, contains('NoSuchProduct'));
      expect(unknownProduct.err, contains('known products: LibA, Unused'));

      final RunResult unknownPackage = await f.run([
        '--extra-product',
        'no-such-pkg:Prod',
      ]);
      expect(unknownPackage.code, 1);
      expect(unknownPackage.err, contains('no plugin of this app brings in'));
      expect(unknownPackage.err, contains('liba'));

      final RunResult badSyntax = await f.run([
        '--extra-product',
        'missing_colon',
      ]);
      expect(badSyntax.code, 1);
      expect(
        badSyntax.err,
        contains('expected <package-identity>:<product>'),
      );
    },
  );

  test(
    'own.binary_targets records url+checksum and path: binary targets, skipping test-only binaries',
    () async {
      final data = Directory(p.join(f.root.path, 'data'))
        ..createSync(recursive: true);
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(data.path, p.basename(e.path)));
      }
      File(p.join(data.path, 'fake_plugin.dump.json')).writeAsStringSync(
        jsonEncode({
          'name': 'fake-plugin',
          'toolsVersion': {'_version': '5.9.0'},
          'targets': [
            {
              'name': 'fake_plugin',
              'type': 'regular',
              'path': 'Sources/fake_plugin',
              'dependencies': [
                {
                  'product': ['LibA', 'LibA', null, null],
                },
                {
                  'byName': ['RemoteSDK', null],
                },
                {
                  'target': ['LocalSDK', null],
                },
              ],
              'settings': <Object?>[],
              'resources': <Object?>[],
            },
            {
              'name': 'RemoteSDK',
              'type': 'binary',
              'url': 'https://example.com/RemoteSDK.xcframework.zip',
              'checksum': 'deadbeef' * 8,
            },
            {
              'name': 'LocalSDK',
              'type': 'binary',
              'path': './Frameworks/LocalSDK.xcframework',
            },
            {
              'name': 'TestOnlySDK',
              'type': 'binary',
              'url': 'https://example.com/TestOnly.zip',
              'checksum': '0000' * 16,
            },
            {
              'name': 'fake_pluginTests',
              'type': 'test',
              'dependencies': [
                {
                  'target': ['TestOnlySDK', null],
                },
              ],
            },
          ],
          'products': [
            {
              'name': 'fake-plugin',
              'targets': ['fake_plugin'],
              'type': {
                'library': ['automatic'],
              },
            },
          ],
        }),
      );
      File(
        p.join(f.root.path, 'app/plugin/ios/fake_plugin/Package.swift'),
      ).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "fake-plugin",
    products: [.library(name: "fake-plugin", targets: ["fake_plugin"])],
    targets: [
        .target(name: "fake_plugin", dependencies: ["RemoteSDK", "LocalSDK"]),
        .binaryTarget(name: "RemoteSDK", url: "https://example.com/RemoteSDK.xcframework.zip", checksum: "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"),
        .binaryTarget(name: "LocalSDK", path: "./Frameworks/LocalSDK.xcframework"),
    ]
)
''');
      final Map<String, String> env = f.environment()
        ..['STUB_DATA'] = data.path;
      expect(await runWith(f, env, StringBuffer(), StringBuffer()), 0);
      final model =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      expect(model['schema'], 2);
      final own =
          ((model['plugins']! as Map)['fake_plugin']! as Map)['own']!
              as Map<String, Object?>;
      // Both regular targets with resources and reached binary targets are kept.
      expect(own['targets'], contains('fake_plugin'));
      expect(own['binary_targets'], {
        'LocalSDK': {'path': 'Frameworks/LocalSDK.xcframework'},
        'RemoteSDK': {
          'url': 'https://example.com/RemoteSDK.xcframework.zip',
          'checksum': 'deadbeef' * 8,
        },
      });

      // Even when a plugin has NO targets with resources, binary_targets still produces `own`.
      File(p.join(data.path, 'fake_plugin.describe.json')).writeAsStringSync(
        jsonEncode({
          'name': 'fake-plugin',
          'tools_version': '5.9',
          'path': '@CHECKOUT@',
          'targets': [
            {
              'name': 'fake_plugin',
              'c99name': 'fake_plugin',
              'module_type': 'SwiftTarget',
              'path': '@CHECKOUT@/Sources/fake_plugin',
              'sources': ['FakePlugin.swift'],
              'resources': <Object?>[],
            },
          ],
        }),
      );
      File(
        p.join(f.root.path, 'app/plugin/ios/fake_plugin/Package.swift'),
      ).writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "fake-plugin",
    products: [.library(name: "fake-plugin", targets: ["fake_plugin"])],
    targets: [
        .target(name: "fake_plugin", dependencies: ["RemoteSDK", "LocalSDK"]),
        .binaryTarget(name: "RemoteSDK", url: "https://example.com/RemoteSDK.xcframework.zip", checksum: "deadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef"),
        .binaryTarget(name: "LocalSDK", path: "./Frameworks/LocalSDK.xcframework"),
    ]
) // no-res
''');
      expect(await runWith(f, env, StringBuffer(), StringBuffer()), 0);
      final noResModel =
          jsonDecode(File(f.model).readAsStringSync()) as Map<String, Object?>;
      final noResOwn =
          ((noResModel['plugins']! as Map)['fake_plugin']! as Map)['own']!
              as Map<String, Object?>;
      expect(noResOwn['targets'], isEmpty);
      expect(noResOwn['binary_targets'], {
        'LocalSDK': {'path': 'Frameworks/LocalSDK.xcframework'},
        'RemoteSDK': {
          'url': 'https://example.com/RemoteSDK.xcframework.zip',
          'checksum': 'deadbeef' * 8,
        },
      });
    },
  );

  test(
    'refuses plugin binaryTarget computing url or checksum with #if or environment values',
    () async {
      final data = Directory(p.join(f.root.path, 'data'))
        ..createSync(recursive: true);
      for (final File e in Directory(testdata()).listSync().whereType<File>()) {
        e.copySync(p.join(data.path, p.basename(e.path)));
      }
      File(p.join(data.path, 'fake_plugin.dump.json')).writeAsStringSync(
        jsonEncode({
          'name': 'fake-plugin',
          'toolsVersion': {'_version': '5.9.0'},
          'targets': [
            {
              'name': 'fake_plugin',
              'type': 'regular',
              'path': 'Sources/fake_plugin',
              'dependencies': [
                {
                  'product': ['LibA', 'LibA', null, null],
                },
                {
                  'byName': ['DynBin', null],
                },
              ],
              'settings': <Object?>[],
              'resources': <Object?>[],
            },
            {
              'name': 'DynBin',
              'type': 'binary',
              'url': 'https://example.com/DynBin.zip',
              'checksum': 'a' * 64,
            },
          ],
          'products': [
            {
              'name': 'fake-plugin',
              'targets': ['fake_plugin'],
              'type': {
                'library': ['automatic'],
              },
            },
          ],
        }),
      );
      final manifestFile = File(
        p.join(f.root.path, 'app/plugin/ios/fake_plugin/Package.swift'),
      );
      final Map<String, String> env = f.environment()
        ..['STUB_DATA'] = data.path;

      // Case 1: #if computing url/checksum.
      manifestFile.writeAsStringSync('''
// swift-tools-version: 5.9
import PackageDescription
#if DEBUG
let url = "https://example.com/debug.zip"
#else
let url = "https://example.com/release.zip"
#endif
let package = Package(
    name: "fake-plugin",
    targets: [
        .target(name: "fake_plugin", dependencies: ["DynBin"]),
        .binaryTarget(name: "DynBin", url: url, checksum: "${'a' * 64}"),
    ]
)
''');
      final errIf = StringBuffer();
      expect(await runWith(f, env, StringBuffer(), errIf), 1);
      expect('$errIf', contains('#if'));
      expect(File(f.model).existsSync(), isFalse);

      // Case 2: environment values computing checksum.
      manifestFile.writeAsStringSync('''
// swift-tools-version: 5.9
import Foundation
import PackageDescription
let sum = ProcessInfo.processInfo.environment["DYN_SUM"] ?? "${'a' * 64}"
let package = Package(
    name: "fake-plugin",
    targets: [
        .target(name: "fake_plugin", dependencies: ["DynBin"]),
        .binaryTarget(name: "DynBin", url: "https://example.com/DynBin.zip", checksum: sum),
    ]
)
''');
      final errEnv = StringBuffer();
      expect(await runWith(f, env, StringBuffer(), errEnv), 1);
      expect('$errEnv', contains('environment'));
      expect(File(f.model).existsSync(), isFalse);

      // Case 3: escaping path: binary target is refused.
      File(p.join(data.path, 'fake_plugin.dump.json')).writeAsStringSync(
        jsonEncode({
          'name': 'fake-plugin',
          'toolsVersion': {'_version': '5.9.0'},
          'targets': [
            {
              'name': 'fake_plugin',
              'type': 'regular',
              'path': 'Sources/fake_plugin',
              'dependencies': [
                {
                  'product': ['LibA', 'LibA', null, null],
                },
                {
                  'byName': ['DynBin', null],
                },
              ],
              'settings': <Object?>[],
              'resources': <Object?>[],
            },
            {
              'name': 'DynBin',
              'type': 'binary',
              'path': '../../outside/DynBin.xcframework',
            },
          ],
          'products': [
            {
              'name': 'fake-plugin',
              'targets': ['fake_plugin'],
              'type': {
                'library': ['automatic'],
              },
            },
          ],
        }),
      );
      manifestFile.writeAsStringSync('// swift-tools-version: 5.9\n');
      final errPath = StringBuffer();
      expect(await runWith(f, env, StringBuffer(), errPath), 1);
      expect('$errPath', contains('leaves'));
    },
  );
}

/// Adds `other_plugin`, a `path:` plugin whose manifest depends on `fake_plugin`'s package, to
/// [f]'s app. Returns the stub's data directory, with the dumps of both plugins.
String _addOtherPlugin(Fixture f) {
  final data = Directory(p.join(f.root.path, 'data'))
    ..createSync(recursive: true);
  for (final File e in Directory(testdata()).listSync().whereType<File>()) {
    e.copySync(p.join(data.path, p.basename(e.path)));
  }
  File(p.join(data.path, 'other_plugin.dump.json')).writeAsStringSync(
    jsonEncode({
      'name': 'other-plugin',
      'toolsVersion': {'_version': '5.9.0'},
      'targets': [
        {
          'name': 'other_plugin',
          'type': 'regular',
          'path': 'Sources/other_plugin',
          'dependencies': [
            {
              'product': ['LibA', 'LibA', null, null],
            },
            {
              'product': ['fake-plugin', 'fake-plugin', null, null],
            },
          ],
          'settings': <Object?>[],
          'resources': <Object?>[],
        },
      ],
      'products': [
        {
          'name': 'other-plugin',
          'targets': ['other_plugin'],
          'type': {
            'library': ['automatic'],
          },
        },
      ],
    }),
  );
  File(p.join(data.path, 'other_plugin.describe.json')).writeAsStringSync(
    jsonEncode({
      'name': 'other-plugin',
      'tools_version': '5.9',
      'path': '@CHECKOUT@',
      'targets': [
        {
          'name': 'other_plugin',
          'c99name': 'other_plugin',
          'module_type': 'SwiftTarget',
          'path': '@CHECKOUT@/Sources/other_plugin',
          'sources': ['OtherPlugin.swift'],
        },
      ],
    }),
  );
  final String other = p.join(f.root.path, 'app/other/ios/other_plugin');
  Directory(other).createSync(recursive: true);
  File(p.join(other, 'Package.swift')).writeAsStringSync(
    '// swift-tools-version: 5.9\nimport PackageDescription\n',
  );
  final plugins = File(p.join(f.app, '.flutter-plugins-dependencies'));
  final decoded =
      jsonDecode(plugins.readAsStringSync()) as Map<String, Object?>;
  ((decoded['plugins']! as Map)['ios']! as List).add({
    'name': 'other_plugin',
    'path': p.join(f.root.path, 'app/other/'),
  });
  plugins.writeAsStringSync(jsonEncode(decoded));
  return data.path;
}
