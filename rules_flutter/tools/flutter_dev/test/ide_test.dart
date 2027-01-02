import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/ide.dart';
import 'package:flutter_dev/src/jsonc.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:test/test.dart';

void main() {
  group('mergeVscodeLaunchJson', () {
    test('writes a fresh launch.json with version 0.2.0', () {
      final List<Map<String, Object?>> configs = vscodeLaunchConfigsForTarget(
        const IdeLaunchTarget(
          target: '//:app',
          program: 'lib/main_dev.dart',
          flags: <String>['--bazel-target=//:app'],
          flavor: 'dev',
        ),
      );
      final LaunchMergeResult res = mergeVscodeLaunchJson(null, configs);
      expect(res.valid, isTrue);
      expect(res.changed, isTrue);
      expect(res.content, contains('"flutter_dev run //:app"'));
      expect(res.content, contains('"flutter_dev run //:app (profile)"'));
      expect(res.content, contains('"flutter_dev attach //:app"'));
      expect(res.content, contains('"flutterMode": "profile"'));
      expect(res.content, contains('"program": "lib/main_dev.dart"'));
    });

    test(
      'preserves user configs, comments, and trailing commas byte-for-byte',
      () {
        const existing = '''
{
  // Team launch configurations (keep comments!)
  "version": "0.2.0",
  "configurations": [
    /* User custom entry with URL string // not a comment */
    {
      "name": "Custom Dart CLI",
      "type": "dart",
      "request": "launch",
      "program": "bin/tool.dart",
      "args": ["https://example.com//keep"]
    }, // inline trailing comment
    {
      "name": "flutter_dev run //:stale",
      "type": "dart",
      "request": "launch",
      "program": "lib/old.dart"
    },
    {
      "name": "flutter_dev attach //:stale",
      "type": "dart",
      "request": "attach",
      "program": "lib/old.dart"
    }
  ]
}
''';
        final List<Map<String, Object?>> configs = vscodeLaunchConfigsForTarget(
          const IdeLaunchTarget(
            target: '//:app_prod',
            program: 'lib/main_prod.dart',
            flags: <String>['--bazel-target=//:app_prod'],
            flavor: 'prod',
          ),
        );
        final LaunchMergeResult res = mergeVscodeLaunchJson(existing, configs);
        expect(res.valid, isTrue);
        expect(res.changed, isTrue);
        expect(
          res.content,
          contains('// Team launch configurations (keep comments!)'),
        );
        expect(
          res.content,
          contains('/* User custom entry with URL string // not a comment */'),
        );
        expect(res.content, contains('"args": ["https://example.com//keep"]'));
        expect(res.content, contains('}, // inline trailing comment'));
        expect(res.content, isNot(contains('//:stale')));
        expect(res.content, contains('"flutter_dev run //:app_prod"'));
        expect(
          res.content,
          contains('"flutter_dev run //:app_prod (profile)"'),
        );
        expect(res.content, contains('"flutter_dev attach //:app_prod"'));

        // Valid JSONC after merge & idempotent on second run.
        final LaunchMergeResult second = mergeVscodeLaunchJson(
          res.content,
          configs,
        );
        expect(second.valid, isTrue);
        expect(second.changed, isFalse);
        expect(second.content, res.content);
      },
    );

    test(
      'inserts comma before inline comment on last kept entry when needed',
      () {
        const existing = '''
{
  "version": "0.2.0",
  "configurations": [
    {
      "name": "User Only",
      "type": "dart",
      "request": "launch"
    } // keep comment after object
  ]
}
''';
        final List<Map<String, Object?>> configs = vscodeLaunchConfigsForTarget(
          const IdeLaunchTarget(
            target: '//:app',
            program: 'lib/main.dart',
            flags: <String>['--bazel-target=//:app'],
          ),
        );
        final LaunchMergeResult res = mergeVscodeLaunchJson(existing, configs);
        expect(res.valid, isTrue);
        expect(res.changed, isTrue);
        expect(res.content, contains('}, // keep comment after object'));
        expect(
          mergeVscodeLaunchJson(res.content, configs).changed,
          isFalse,
        );
      },
    );

    test(
      'inserts configurations array when missing from valid launch.json',
      () {
        const existing = '''
{
  // Empty launch file
  "version": "0.2.0" // end comment
}
''';
        final List<Map<String, Object?>> configs = vscodeLaunchConfigsForTarget(
          const IdeLaunchTarget(
            target: '//:app',
            program: 'lib/main.dart',
            flags: <String>['--bazel-target=//:app'],
          ),
        );
        final LaunchMergeResult res = mergeVscodeLaunchJson(existing, configs);
        expect(res.valid, isTrue);
        expect(res.changed, isTrue);
        expect(res.content, contains('"version": "0.2.0", // end comment'));
        expect(res.content, contains('"configurations": ['));
        expect(res.content, contains('"flutter_dev run //:app"'));
      },
    );

    test('merges compact single-line launch.json cleanly', () {
      const existing = '{"configurations":[{"name":"User"}]}';
      final List<Map<String, Object?>> configs = vscodeLaunchConfigsForTarget(
        const IdeLaunchTarget(
          target: '//:app',
          program: 'lib/main.dart',
          flags: <String>['--bazel-target=//:app'],
        ),
      );
      final LaunchMergeResult res = mergeVscodeLaunchJson(existing, configs);
      expect(res.valid, isTrue);
      expect(res.changed, isTrue);
      final decoded = jsonDecode(res.content) as Map<String, Object?>;
      final list = decoded['configurations']! as List<Object?>;
      expect(list.length, 4);
      expect((list.first! as Map<String, Object?>)['name'], 'User');
      final LaunchMergeResult second = mergeVscodeLaunchJson(
        res.content,
        configs,
      );
      expect(second.valid, isTrue);
      expect(second.changed, isFalse);
      expect(second.content, res.content);
    });

    test('rejects malformed launch.json without modifying bytes', () {
      for (final bad in <String>[
        '{ "version": "0.2.0", "configurations": [ ',
        '[]',
        '{"configurations": "not-a-list"}',
        '{"configurations": [123]}',
      ]) {
        final LaunchMergeResult res = mergeVscodeLaunchJson(
          bad,
          const <Map<String, Object?>>[],
        );
        expect(res.valid, isFalse, reason: bad);
        expect(res.changed, isFalse, reason: bad);
        expect(res.content, bad);
      }
    });
  });

  group('mergeVscodeSettingsJson', () {
    test('writes all recommended settings when file is absent', () {
      final SettingsMergeResult res = mergeVscodeSettingsJson(
        null,
        vscodeRecommendedSettings('/path/to/flutter'),
      );
      expect(res.valid, isTrue);
      expect(res.changed, isTrue);
      expect(res.keptKeys, isEmpty);
      expect(res.addedKeys, <String>[
        'dart.runPubGetOnPubspecChanges',
        'dart.flutterSdkPath',
        'files.watcherExclude',
        'search.exclude',
      ]);
      expect(
        res.content,
        contains('"dart.flutterSdkPath": "/path/to/flutter"'),
      );
    });

    test(
      'adds only missing keys and never changes existing keys or comments',
      () {
        const existing = '''
{
  // Keep user SDK path untouched
  "dart.flutterSdkPath": "/user/custom/sdk",
  "editor.tabSize": 2 // keep inline comment
}
''';
        final SettingsMergeResult res = mergeVscodeSettingsJson(
          existing,
          vscodeRecommendedSettings('/bazel/pinned/sdk'),
        );
        expect(res.valid, isTrue);
        expect(res.changed, isTrue);
        expect(res.keptKeys, <String>['dart.flutterSdkPath']);
        expect(res.addedKeys, <String>[
          'dart.runPubGetOnPubspecChanges',
          'files.watcherExclude',
          'search.exclude',
        ]);
        expect(
          res.content,
          contains('"dart.flutterSdkPath": "/user/custom/sdk"'),
        );
        expect(
          res.content,
          contains('"editor.tabSize": 2, // keep inline comment'),
        );
        expect(
          res.content,
          contains('"dart.runPubGetOnPubspecChanges": "never"'),
        );
        expect(res.content, isNot(contains('/bazel/pinned/sdk')));

        // Idempotent rerun.
        final SettingsMergeResult second = mergeVscodeSettingsJson(
          res.content,
          vscodeRecommendedSettings('/bazel/pinned/sdk'),
        );
        expect(second.valid, isTrue);
        expect(second.changed, isFalse);
        expect(second.content, res.content);
      },
    );

    test('merges compact single-line settings.json cleanly', () {
      const existing = '{"editor.tabSize":2}';
      final SettingsMergeResult res = mergeVscodeSettingsJson(
        existing,
        vscodeRecommendedSettings('/bazel/pinned/sdk'),
      );
      expect(res.valid, isTrue);
      expect(res.changed, isTrue);
      final decoded = jsonDecode(res.content) as Map<String, Object?>;
      expect(decoded['editor.tabSize'], 2);
      expect(decoded['dart.flutterSdkPath'], '/bazel/pinned/sdk');
      final SettingsMergeResult second = mergeVscodeSettingsJson(
        res.content,
        vscodeRecommendedSettings('/bazel/pinned/sdk'),
      );
      expect(second.valid, isTrue);
      expect(second.changed, isFalse);
      expect(second.content, res.content);
    });

    test('rejects malformed settings.json without modifying bytes', () {
      const bad = '{ "dart.flutterSdkPath": ';
      final SettingsMergeResult res = mergeVscodeSettingsJson(
        bad,
        vscodeRecommendedSettings('/sdk'),
      );
      expect(res.valid, isFalse);
      expect(res.changed, isFalse);
      expect(res.content, bad);
    });
  });

  group('filterQueriedAppTargets', () {
    test(
      'app target queries take manual apps and match _flutter_application_rule',
      () {
        expect(appTargetsQuery('//...'), isNot(contains('manual')));

        final String fallback = flutterApplicationTargetsQuery('//apps/...');
        expect(
          fallback,
          contains('kind("^_?flutter_application(_rule)? ", //apps/...)'),
        );
        expect(fallback, isNot(contains('manual')));
      },
    );

    test('takes the app of a flutter_ios_device_debug_app, on a Mac', () {
      const kind = '_ios_device_debug_app';
      final String kinds = appTargetsQuery('//...').split('"')[1];
      expect('$kind rule //:app_iphone', matches(RegExp(kinds)));
      for (final (String system, List<String> found)
          in <(String, List<String>)>[
            ('macos', <String>['//:app_device', '//:app_iphone']),
            ('linux', <String>[]),
          ]) {
        expect(
          filterQueriedAppTargets(
            const <({String kind, String label})>[
              (kind: 'ios_application', label: '//:app_device'),
              (kind: kind, label: '//:app_iphone'),
            ],
            operatingSystem: system,
          ),
          found,
        );
      }
    });

    test('drops the apps that flutter_integration_test makes', () {
      expect(
        filterQueriedAppTargets(
          const <({String kind, String label})>[
            (kind: 'ios_application', label: '//it:__login_test_ios'),
            (kind: 'rdf_apk', label: '//it:__login_test_android_apk'),
            (kind: '_flutter_application_rule', label: '//it:__login_test_app'),
            (kind: 'ios_application', label: '//:app_ios'),
          ],
          operatingSystem: 'macos',
        ),
        <String>['//:app_ios'],
      );
    });

    test('drops Android helper APKs, ABI splits when base exists, and other-OS targets', () {
      final skipped = <String>[];
      final List<String> targets = filterQueriedAppTargets(
        const <({String kind, String label})>[
          (kind: 'rdf_apk', label: '//:android_apk_seed'),
          (kind: 'rdf_apk', label: '//:android_base'),
          (kind: 'rdf_apk', label: '//:android_apk_split_ldpi'),
          (kind: 'rdf_apk', label: '//:android_apk_arm64_v8a'),
          (kind: 'rdf_apk', label: '//:android_apk_armeabi_v7a'),
          (kind: 'rdf_apk', label: '//:android_apk_arm64-v8a'),
          (kind: 'rdf_apk', label: '//:android_apk'),
          (kind: 'flutter_linux_bundle_rule', label: '//:app_linux'),
          (kind: 'ios_application', label: '//:app_ios'),
          (kind: 'macos_application', label: '//:app_macos'),
          (kind: 'flutter_windows_bundle_rule', label: '//:app_windows'),
          (kind: 'flutter_web_bundle', label: '//:web'),
        ],
        operatingSystem: 'linux',
        log: skipped.add,
      );
      expect(targets, <String>['//:android_apk', '//:app_linux', '//:web']);
      expect(skipped.length, 3);
    });
  });

  group('appTargets', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('app_targets_test');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    /// The targets found on [os] in a workspace whose platform apps are [platformApps] and whose
    /// `flutter_application` targets are [applications], as `bazel query` prints them.
    Future<List<String>> find(
      String os, {
      required List<String> platformApps,
      required List<String> applications,
    }) {
      final bazel = File('${tmp.path}/bazel')
        ..writeAsStringSync('''
#!/bin/sh
case "\$3" in
  *flutter_application*) cat <<'END'
${applications.join('\n')}
END
  ;;
  *) cat <<'END'
${platformApps.join('\n')}
END
  ;;
esac
''');
      Process.runSync('chmod', <String>['+x', bazel.path]);
      return Bazel(
        executable: bazel.path,
        workspace: tmp.path,
        mode: Mode.debug,
        extraArgs: const <String>[],
        terminal: false,
        environment: Platform.environment,
        scratch: tmp.path,
        tool: '/none',
      ).appTargets('//...', operatingSystem: os);
    }

    test('takes the platform apps that this system can build', () async {
      expect(
        await find(
          'linux',
          platformApps: <String>[
            'ios_application rule //:myapp_ios',
            'flutter_linux_bundle_rule rule //:myapp_linux',
          ],
          applications: <String>[
            '_flutter_application_rule rule //:myapp_application',
          ],
        ),
        <String>['//:myapp_linux'],
      );
    });

    for (final kind in <String>['ios_application', 'macos_application']) {
      test(
        'takes the flutter_application when the only app is $kind',
        () async {
          final platformApps = <String>['$kind rule //:myapp_apple'];
          final applications = <String>[
            '_flutter_application_rule rule //:myapp_application',
          ];
          expect(
            await find(
              'linux',
              platformApps: platformApps,
              applications: applications,
            ),
            <String>['//:myapp_application'],
          );
          expect(
            await find(
              'macos',
              platformApps: platformApps,
              applications: applications,
            ),
            <String>['//:myapp_apple'],
          );
        },
      );
    }

    test(
      'takes the flutter_application when only flutter_integration_test makes apps',
      () async {
        expect(
          await find(
            'linux',
            platformApps: <String>[
              'rdf_apk rule //:__login_test_android_apk',
              'ios_application rule //:__login_test_ios',
            ],
            applications: <String>[
              '_flutter_application_rule rule //:__login_test_app',
              '_flutter_application_rule rule //:myapp_application',
            ],
          ),
          <String>['//:myapp_application'],
        );
      },
    );
  }, skip: Platform.isWindows ? 'needs a POSIX script as Bazel' : false);
}
