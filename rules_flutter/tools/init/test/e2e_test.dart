import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/e2e.dart';
import 'package:test/test.dart';

const String _sdkLines = '''
"""The lines."""

FLUTTER_SDK_LINES = {
    "3.50": struct(
        icon_tree_shaker = "recorded_uses",
    ),
    "3.47": struct(
        icon_tree_shaker = "const_finder",
    ),
    "3.44": struct(
        icon_tree_shaker = "const_finder",
    ),
}

def flutter_sdk_line_name(version):
    return "3.47"
''';

const String _versions = '''
FLUTTER_VERSIONS = {
    "3.50.3": struct(
        framework_revision = "a",
    ),
    "3.50.1": struct(
        framework_revision = "b",
    ),
    "3.47.9": struct(
        framework_revision = "c",
    ),
    "3.47.7": struct(
        framework_revision = "d",
    ),
    "3.44.8": struct(
        framework_revision = "e",
    ),
}
''';

/// [path] as this system writes it: on Windows, one without a drive is on the current drive.
String _host(String path) => p.normalize(p.absolute(path));

void main() {
  test('resolves each line from the SDK tables to its highest patch', () {
    final List<FlutterLineRelease> releases = parseFlutterLineReleases(
      _sdkLines,
      _versions,
    );
    expect(
      releases.map((FlutterLineRelease r) => r.toJson()).toList(),
      <Map<String, String>>[
        <String, String>{'line': '3.44', 'version': '3.44.8'},
        <String, String>{'line': '3.47', 'version': '3.47.9'},
        <String, String>{'line': '3.50', 'version': '3.50.3'},
      ],
    );
    expect(flutterVersionForLine(releases, '3.47'), '3.47.9');
    expect(
      () => flutterVersionForLine(releases, '3.99'),
      throwsFormatException,
    );
    expect(
      jsonDecode(renderMatrixJson(releases)),
      <String, Object>{
        'include': <Map<String, String>>[
          <String, String>{'line': '3.44', 'version': '3.44.8'},
          <String, String>{'line': '3.47', 'version': '3.47.9'},
          <String, String>{'line': '3.50', 'version': '3.50.3'},
        ],
      },
    );
  });

  test('reads the dart floor and the project package name', () {
    const module = '''
module(name = "ai_rules_flutter")
bazel_dep(name = "platforms", version = "1.1.0")
bazel_dep(name = "ai_rules_dart", version = "1.3.0", repo_name = "rules_dart")
''';
    expect(readRulesDartFloor(module), '1.3.0');
    expect(
      () => readRulesDartFloor('bazel_dep(name = "x", version = "1")'),
      throwsFormatException,
    );
    expect(readPubspecName('name: init_e2e\nversion: 1.0.0\n'), 'init_e2e');
    expect(
      () => readPubspecName('version: 1.0.0\n'),
      throwsFormatException,
    );
  });

  test('writes the README quick-start MODULE.bazel with local overrides', () {
    final String module = renderProjectModuleBazel(
      flutterVersion: '3.47.9',
      rulesFlutterPath: '/checkout/rules_flutter',
      rulesDartPath: '/checkout/rules_dart',
      rulesDartVersion: '1.3.0',
    );
    expect(
      module,
      'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")\n'
      'bazel_dep(name = "ai_rules_dart", version = "1.3.0", repo_name = "rules_dart")\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_flutter",\n'
      '    path = "/checkout/rules_flutter",\n'
      ')\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_dart",\n'
      '    path = "/checkout/rules_dart",\n'
      ')\n'
      '\n'
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
      'flutter.toolchain(flutter_version = "3.47.9")\n'
      'use_repo(flutter, "flutter_toolchains")\n'
      'register_toolchains("@flutter_toolchains//:all")\n',
    );
    expect(module, isNot(contains('archive_override')));
    expect(module, isNot(contains('module(name')));
    expect(module, isNot(contains('flutter.pub')));
    expect(module, isNot(contains('"deps"')));

    final String bootstrap = renderBootstrapModuleBazel(
      flutterVersion: '3.50.3',
      rulesFlutterPath: '/checkout/rules_flutter',
      rulesDartPath: '/checkout/rules_dart',
      rulesDartVersion: '1.3.0',
    );
    expect(bootstrap, contains('flutter_version = "3.50.3"'));
    expect(bootstrap, contains('path = "/checkout/rules_flutter"'));
    expect(bootstrap, contains('path = "/checkout/rules_dart"'));
    expect(bootstrap, isNot(contains('archive_override')));
    expect(bootstrap, isNot(contains('flutter.pub')));
  });

  test('reads the additions and next commands init printed', () {
    const output = '''
Warning: Linux: could not read APPLICATION_ID; added TODO.

Created BUILD.bazel
Created .bazelversion

Existing file left unchanged: MODULE.bazel (Add missing declarations (gazelle, flutter_web_sdk).)
Add to MODULE.bazel:
---
bazel_dep(name = "gazelle", version = "0.54.0")
use_repo(flutter, "deps", "flutter_toolchains", "flutter_web_sdk")
bazel_dep(name = "rules_kotlin", version = "2.4.20")
---
Existing file left unchanged: .gitignore (Ignore Bazel convenience symlinks.)
Add to .gitignore:
---
/bazel-*
---
Existing file left unchanged: analysis_options.yaml (Exclude Bazel output symlinks.)
Add to analysis_options.yaml:
---
analyzer:
  exclude:
    - "bazel-*/**"
---

Next commands:
  # Apply the snippets above to: MODULE.bazel, .gitignore, analysis_options.yaml
  flutter pub get  # writes .flutter-plugins-dependencies for pins
  bazel run //:android_pin
  bazel run //:gazelle
  bazel build //:init_e2e_android
  bazel build -c dbg //:init_e2e_linux
  bazel build -c dbg //:init_e2e_web
  bazel test //...
  # Release builds, only when you want one: each compiles the whole app
  bazel build //:init_e2e_android_release
  bazel build -c opt //:init_e2e_linux
  bazel build -c opt //:init_e2e_web
''';
    final InitOutput parsed = parseInitOutput(output);
    expect(parsed.additions.keys.toList(), <String>[
      'MODULE.bazel',
      '.gitignore',
      'analysis_options.yaml',
    ]);
    expect(
      parsed.additions['MODULE.bazel']!.snippet,
      'bazel_dep(name = "gazelle", version = "0.54.0")\n'
      'use_repo(flutter, "deps", "flutter_toolchains", "flutter_web_sdk")\n'
      'bazel_dep(name = "rules_kotlin", version = "2.4.20")',
    );
    expect(parsed.additions['.gitignore']!.snippet, '/bazel-*');
    expect(
      parsed.additions['analysis_options.yaml']!.snippet,
      'analyzer:\n  exclude:\n    - "bazel-*/**"',
    );
    expect(parsed.commands.map((InitCommand c) => c.raw).toList(), <String>[
      'flutter pub get',
      'bazel run //:android_pin',
      'bazel run //:gazelle',
      'bazel build //:init_e2e_android',
      'bazel build -c dbg //:init_e2e_linux',
      'bazel build -c dbg //:init_e2e_web',
      'bazel test //...',
      'bazel build //:init_e2e_android_release',
      'bazel build -c opt //:init_e2e_linux',
      'bazel build -c opt //:init_e2e_web',
    ]);
    expect(parsed.commands.first.tokens, <String>['flutter', 'pub', 'get']);
    expect(parsed.commands.first.isFlutterCommand, isTrue);
    expect(parsed.commands[1].isBazelRun, isTrue);
    expect(parsed.commands[3].isBazelBuild, isTrue);
    expect(parsed.commands[6].isBazelTest, isTrue);

    final InitRunPlan plan = planInitRun(parsed);
    expect(
      plan.preparation.map((InitCommand c) => c.raw).toList(),
      <String>[
        'flutter pub get',
        'bazel run //:android_pin',
        'bazel run //:gazelle',
      ],
    );
    expect(
      plan.tests.map((InitCommand c) => c.raw).toList(),
      <String>['bazel test //...'],
    );
    expect(
      plan.builds.map((InitCommand c) => c.raw).toList(),
      <String>[
        'bazel build //:init_e2e_android',
        'bazel build -c dbg //:init_e2e_linux',
        'bazel build -c dbg //:init_e2e_web',
        'bazel build //:init_e2e_android_release',
        'bazel build -c opt //:init_e2e_linux',
        'bazel build -c opt //:init_e2e_web',
      ],
    );
    expect(missingInitBuildPlatforms(plan.builds), isEmpty);
    expect(
      missingInitBuildPlatforms(plan.builds.sublist(0, 2)),
      <String>['web'],
    );
  });

  test('keeps `-c dbg` together when it adds flags to a printed command', () {
    expect(
      withRepoEnv(
        <String>['build', '-c', 'dbg', '//:init_e2e_linux'],
        <String>['--repo_env=ANDROID_HOME=/sdk'],
      ),
      <String>[
        'build',
        '--repo_env=ANDROID_HOME=/sdk',
        '-c',
        'dbg',
        '//:init_e2e_linux',
      ],
    );
  });

  test('takes the Flutter targets out of a BUILD file and leaves the rest', () {
    expect(
      withoutFlutterTargets('''
load("@gazelle//:def.bzl", "gazelle")
load("@rules_flutter//flutter:defs.bzl", "flutter_application")

flutter_application(
    name = "a",
    deps = [":b"],
)

flutter_android_pin(name = "pin")

gazelle(
    name = "gazelle",
)
'''),
      '''
load("@gazelle//:def.bzl", "gazelle")

gazelle(
    name = "gazelle",
)
''',
    );
  });

  test('accepts a printed build check when init has no tests', () {
    const output = '''
Next commands:
  bazel run //:android_pin
  bazel build //:init_e2e_android
  bazel build //...
''';
    final InitOutput parsed = parseInitOutput(output);
    final InitRunPlan plan = planInitRun(parsed);
    expect(plan.tests, isEmpty);
    expect(
      plan.builds.map((InitCommand c) => c.raw).toList(),
      <String>[
        'bazel build //:init_e2e_android',
        'bazel build //...',
      ],
    );
    expect(plan.builds.last.isBazelBuild, isTrue);
    // The printed build check already runs with the other builds.
    expect(initFallbackCheckArgs(plan), isNull);

    // If init printed no wildcard build, e2e falls back to a build check.
    final InitRunPlan noWildcard = planInitRun(
      parseInitOutput('''
Next commands:
  bazel build //:init_e2e_android
'''),
    );
    expect(initFallbackCheckArgs(noWildcard), <String>['build', '//...']);

    // A plan with test commands never gets a build fallback.
    final InitRunPlan withTests = planInitRun(
      parseInitOutput('''
Next commands:
  bazel test //...
'''),
    );
    expect(initFallbackCheckArgs(withTests), isNull);
  });

  test('applies only the MODULE.bazel addition and skips other files', () {
    final Directory dir = Directory.systemTemp.createTempSync(
      'init_e2e_apply_',
    );
    addTearDown(() => dir.deleteSync(recursive: true));
    final module = File(p.join(dir.path, 'MODULE.bazel'))
      ..writeAsStringSync(
        'module(name = "init_e2e")\n'
        'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n',
      );
    const initialAnalysis = 'analyzer:\n  exclude:\n    - "build/**"\n';
    final analysis = File(p.join(dir.path, 'analysis_options.yaml'))
      ..writeAsStringSync(initialAnalysis);
    const output = '''
Existing file left unchanged: MODULE.bazel (Add missing declarations (gazelle, flutter.pub, use_repo (deps, flutter_web_sdk), rules_kotlin, android_model).)
Add to MODULE.bazel:
---
bazel_dep(name = "gazelle", version = "0.54.0")
use_repo(flutter, "deps", "flutter_web_sdk")
bazel_dep(name = "rules_kotlin", version = "2.4.20")
---
Existing file left unchanged: analysis_options.yaml (Exclude Bazel output symlinks from the Dart analyzer under `analyzer: exclude:`.)
Add to analysis_options.yaml:
---
analyzer:
  exclude:
    - "bazel-*/**"
---
''';
    final InitOutput parsed = parseInitOutput(output);
    final out = StringBuffer();
    applyInitAdditions(
      initOutput: parsed,
      projectDir: dir.path,
      out: out,
    );
    applyInitAdditions(
      initOutput: parsed,
      projectDir: dir.path,
      out: out,
    );
    final String moduleContent = module.readAsStringSync();
    expect(
      moduleContent,
      'module(name = "init_e2e")\n'
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
      'bazel_dep(name = "gazelle", version = "0.54.0")\n'
      'use_repo(flutter, "deps", "flutter_web_sdk")\n'
      'bazel_dep(name = "rules_kotlin", version = "2.4.20")\n',
    );
    expect(
      'bazel_dep(name = "gazelle", version = "0.54.0")'
          .allMatches(moduleContent)
          .length,
      1,
    );
    expect(analysis.readAsStringSync(), initialAnalysis);
    expect(
      out.toString(),
      contains('skipped additions to analysis_options.yaml'),
    );
  });

  test('finds the test.log of every failed test', () {
    final Directory dir = Directory.systemTemp.createTempSync('init_e2e_logs_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final widgetLog =
        File(
            p.join(dir.path, 'bazel-testlogs', 'widget_test', 'test.log'),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('widget failure\n');
    final unitLog =
        File(
            p.join(dir.path, 'bazel-testlogs', 'pkg', 'unit_test', 'test.log'),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('unit failure\n');
    final output =
        '''
FAIL: //:widget_test (see /missing/widget_test/test.log)
FAIL: //pkg:unit_test (see ${unitLog.path})
FAIL: //:widget_test (see /another/missing/test.log)
''';
    expect(
      failedTestLogs(projectDir: dir.path, commandOutput: output),
      <String>[widgetLog.path, unitLog.path],
    );
  });

  test('falls back to every test.log under bazel-testlogs', () {
    final Directory dir = Directory.systemTemp.createTempSync('init_e2e_logs_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final a =
        File(
            p.join(dir.path, 'bazel-testlogs', 'a_test', 'test.log'),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('a failure\n');
    final b =
        File(
            p.join(dir.path, 'bazel-testlogs', 'pkg', 'b_test', 'test.log'),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('b failure\n');
    expect(
      failedTestLogs(projectDir: dir.path, commandOutput: 'BUILD FAILED'),
      <String>[a.path, b.path]..sort(),
    );
  });

  test('sanitizes nested Bazel environment and puts the SDK on PATH', () {
    final environment = <String, String>{
      'PATH': '/usr/bin',
      'BUILD_WORKING_DIRECTORY': '/outer',
      'BUILD_WORKSPACE_DIRECTORY': '/outer/ws',
      'RUNFILES_DIR': '/outer/runfiles',
      'HOME': '/home/runner',
    };
    final Map<String, String> child = childEnvironment(
      environment,
      sdkBin: '/cache/sdk/3.47.9/bin',
      sdkRoot: '/cache/sdk/3.47.9',
    );
    expect(child.containsKey('BUILD_WORKING_DIRECTORY'), isFalse);
    expect(child.containsKey('BUILD_WORKSPACE_DIRECTORY'), isFalse);
    expect(child.containsKey('RUNFILES_DIR'), isFalse);
    expect(child['HOME'], '/home/runner');
    expect(child['PATH'], '/cache/sdk/3.47.9/bin:/usr/bin');
    expect(child['FLUTTER_ROOT'], '/cache/sdk/3.47.9');
  });

  test('parses CLI options and derives the checkout siblings', () {
    final InitE2eOptions options = parseInitE2eOptions(
      <String>[
        '--line=3.47',
        '--out=/tmp/init-e2e-3.47',
        '--org=dev.rdf',
      ],
      environment: <String, String>{
        'BUILD_WORKSPACE_DIRECTORY': '/repo/rules_flutter',
      },
      fallbackCwd: '/elsewhere',
    );
    expect(options.line, '3.47');
    expect(options.outDir, _host('/tmp/init-e2e-3.47'));
    expect(options.rulesFlutter, _host('/repo/rules_flutter'));
    expect(options.rulesDart, _host('/repo/rules_dart'));
    expect(options.bazel, 'bazel');
    expect(options.org, 'dev.rdf');
    expect(options.projectName, 'init_e2e');
    expect(options.template, 'app');
    for (final template in <String>[
      'package',
      'plugin',
      'plugin_ffi',
    ]) {
      final InitE2eOptions selected = parseInitE2eOptions(
        <String>['--template=$template'],
        environment: <String, String>{},
        fallbackCwd: '/elsewhere',
      );
      expect(selected.template, template);
    }
    expect(
      () => parseInitE2eOptions(
        <String>['--template=module'],
        environment: <String, String>{},
        fallbackCwd: '/elsewhere',
      ),
      throwsA(isA<InitE2eException>()),
    );
    final InitE2eOptions explicit = parseInitE2eOptions(
      <String>[
        '--matrix',
        '--rules-flutter=/a/rf',
        '--rules-dart=/b/rd',
        '--bazel=/bin/bazel',
      ],
      environment: <String, String>{},
      fallbackCwd: '/elsewhere',
    );
    expect(explicit.matrix, isTrue);
    expect(explicit.rulesFlutter, _host('/a/rf'));
    expect(explicit.rulesDart, _host('/b/rd'));
    expect(explicit.bazel, '/bin/bazel');
    expect(explicit.line, isNull);
    expect(explicit.template, 'app');
  });

  test('builds flutter create arguments per template', () {
    List<String> args(String template) => buildFlutterCreateArgs(
      template: template,
      org: 'dev.rdf',
      projectName: 'init_e2e',
      projectDir: '/tmp/out/app',
    );
    expect(
      args('app'),
      <String>[
        'create',
        '-t',
        'app',
        '--platforms=android,web,linux',
        '--org',
        'dev.rdf',
        '--project-name',
        'init_e2e',
        '/tmp/out/app',
      ],
    );
    expect(
      args('package'),
      <String>[
        'create',
        '-t',
        'package',
        '--org',
        'dev.rdf',
        '--project-name',
        'init_e2e',
        '/tmp/out/app',
      ],
    );
    for (final template in <String>['plugin', 'plugin_ffi']) {
      expect(
        args(template),
        <String>[
          'create',
          '-t',
          template,
          '--platforms=android,linux',
          '--org',
          'dev.rdf',
          '--project-name',
          'init_e2e',
          '/tmp/out/app',
        ],
      );
    }
    expect(
      () => buildFlutterCreateArgs(
        template: 'module',
        org: 'dev.rdf',
        projectName: 'init_e2e',
        projectDir: '/tmp/out/app',
      ),
      throwsArgumentError,
    );
  });

  test(
    'a second run ends the servers of the first and deletes its read-only tree',
    () async {
      final Directory dir = Directory.systemTemp.createTempSync(
        'init_e2e_again_',
      );
      addTearDown(() {
        Process.runSync('chmod', <String>['-R', 'u+rwx', dir.path]);
        dir.deleteSync(recursive: true);
      });
      void write(String path, String content) => File(p.join(dir.path, path))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
      write('rules_flutter/flutter/private/sdk_lines.bzl', _sdkLines);
      write('rules_flutter/flutter/private/versions.bzl', _versions);
      write(
        'rules_flutter/MODULE.bazel',
        'bazel_dep(name = "ai_rules_dart", version = "1.3.0")\n',
      );
      // Notes each call and fails, so the run ends at its first `bazel run`.
      write('bazel', '#!/bin/sh\necho "\$*" >> "${dir.path}/calls"\nexit 1\n');
      Process.runSync('chmod', <String>['+x', p.join(dir.path, 'bazel')]);

      final String out = p.join(dir.path, 'out');
      write('out/.init_e2e', '');
      write('out/_app_ob/server/server.pid.txt', '1');
      write('out/_app_ob/external/repo/old', '');
      Process.runSync('chmod', <String>[
        '-R',
        'a-w',
        p.join(out, '_app_ob', 'external'),
      ]);

      final err = StringBuffer();
      final int code = await runInitE2e(
        <String>[
          '--line=3.47',
          '--out=$out',
          '--rules-flutter=${dir.path}/rules_flutter',
          '--rules-dart=${dir.path}/rules_dart',
          '--bazel=${dir.path}/bazel',
        ],
        out: StringBuffer(),
        err: err,
        environment: Platform.environment,
      );
      expect(code, 1);
      expect(err.toString(), contains('fetching Flutter 3.47.9 failed'));
      expect(Directory(p.join(out, '_app_ob')).existsSync(), isFalse);
      final List<String> calls = File(
        p.join(dir.path, 'calls'),
      ).readAsLinesSync();
      expect(calls.first, '--output_base=$out/_app_ob shutdown');
      expect(calls[1], startsWith('--output_base=$out/_bootstrap_ob run '));
    },
    skip: Platform.isWindows ? 'a POSIX script and POSIX modes' : false,
  );

  test('requires build platforms per template', () {
    const android = InitCommand(
      raw: 'bazel build //:init_e2e_android',
      tokens: <String>[
        'bazel',
        'build',
        '//:init_e2e_android',
      ],
    );
    const androidRelease = InitCommand(
      raw: 'bazel build //:init_e2e_android_release',
      tokens: <String>[
        'bazel',
        'build',
        '//:init_e2e_android_release',
      ],
    );
    const linux = InitCommand(
      raw: 'bazel build //:init_e2e_linux',
      tokens: <String>[
        'bazel',
        'build',
        '//:init_e2e_linux',
      ],
    );
    const appBuilds = <InitCommand>[
      android,
      androidRelease,
      linux,
    ];
    const pluginBuilds = <InitCommand>[
      InitCommand(
        raw: 'bazel build //...',
        tokens: <String>['bazel', 'build', '//...'],
      ),
    ];
    for (final template in <String>[
      'package',
      'plugin',
      'plugin_ffi',
    ]) {
      expect(
        missingInitBuildPlatforms(pluginBuilds, template: template),
        isEmpty,
      );
      expect(
        missingInitBuildPlatforms(
          const <InitCommand>[],
          template: template,
        ),
        isEmpty,
      );
    }
    expect(
      missingInitBuildPlatforms(appBuilds),
      <String>['web'],
    );
  });
}
