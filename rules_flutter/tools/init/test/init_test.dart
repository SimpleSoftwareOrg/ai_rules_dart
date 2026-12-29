import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pbxproj/pbxproj.dart';
import 'package:rules_flutter_init/init.dart';
import 'package:rules_flutter_init/src/defaults.dart';
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:rules_flutter_init/src/platforms.dart';
import 'package:rules_flutter_init/src/targets.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('rules_flutter_init_test_');
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  String writeFile(Directory dir, String relPath, String content) {
    final file = File(p.join(dir.path, relPath));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file.path;
  }

  String readFile(Directory dir, String relPath) =>
      File(p.join(dir.path, relPath)).readAsStringSync();

  void createFlutterProject(
    Directory dir, {
    String name = 'counter_app',
    bool withLock = true,
    bool withLints = true,
    List<String> platforms = const <String>['android', 'ios'],
    String? existingAnalysisOptions,
    bool withTests = true,
  }) {
    final devDeps = withLints
        ? 'dev_dependencies:\n  flutter_test:\n    sdk: flutter\n  flutter_lints: ^5.0.0\n'
        : 'dev_dependencies:\n  flutter_test:\n    sdk: flutter\n';
    writeFile(
      dir,
      'pubspec.yaml',
      'name: $name\n'
          'publish_to: none\n'
          'environment:\n'
          '  sdk: ^3.13.0\n'
          'dependencies:\n'
          '  flutter:\n'
          '    sdk: flutter\n'
          '$devDeps',
    );
    if (withLock) {
      writeFile(dir, 'pubspec.lock', '# generated lock\npackages: {}\n');
    }
    writeFile(dir, 'lib/main.dart', 'void main() {}\n');
    if (withTests) {
      writeFile(dir, 'test/widget_test.dart', 'void main() {}\n');
    }
    for (final platform in platforms) {
      Directory(p.join(dir.path, platform)).createSync(recursive: true);
    }
    if (existingAnalysisOptions != null) {
      writeFile(dir, 'analysis_options.yaml', existingAnalysisOptions);
    }
  }

  String moduleWithGazelle(String gazelleLine) =>
      'module(name = "counter_app")\n'
      'bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")\n'
      'bazel_dep(name = "ai_rules_dart", version = "1.1.0", repo_name = "rules_dart")\n'
      '$gazelleLine\n'
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
      'flutter.toolchain(flutter_version = "3.47.9")\n'
      'flutter.pub(name = "deps", lock = "//:pubspec.lock")\n'
      'use_repo(flutter, "deps", "flutter_toolchains")\n'
      'register_toolchains("@flutter_toolchains//:all")\n';

  String buildWithDirectives(List<String> directives) =>
      '${directives.join('\n')}\n'
      'exports_files(["pubspec.lock"])\n'
      '\n'
      'load("@gazelle//:def.bzl", "gazelle", "gazelle_binary")\n'
      '\n'
      'gazelle_binary(\n'
      '    name = "gazelle_bin",\n'
      '    languages = ["@rules_dart//gazelle/dart"],\n'
      '    tags = ["manual"],\n'
      ')\n'
      '\n'
      'gazelle(\n'
      '    name = "gazelle",\n'
      '    data = ["@deps//flutter:plugins.json"],\n'
      '    gazelle = "gazelle_bin",\n'
      '    tags = ["manual"],\n'
      ')\n';

  Future<String> dryRun(
    Directory dir, {
    List<String> args = const <String>[],
  }) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runInit(
      <String>['--cwd=${dir.path}', '--dry-run', ...args],
      out: out,
      err: err,
      commandRunner:
          (
            String executable,
            List<String> arguments, {
            required String workingDirectory,
          }) {
            fail('dry-run must not run subprocesses: $arguments');
          },
    );
    expect(code, 0, reason: err.toString());
    return out.toString();
  }

  Future<String> dryRunProject(
    Directory dir, {
    required String module,
    String? build,
  }) {
    createFlutterProject(dir, platforms: const <String>[]);
    writeFile(dir, 'MODULE.bazel', module);
    if (build != null) {
      writeFile(dir, 'BUILD.bazel', build);
    }
    return dryRun(dir);
  }

  test(
    'initializes a fresh Flutter project and preserves existing files',
    () async {
      const initialAnalysis =
          'include: package:flutter_lints/flutter.yaml\n\nlints: {}\n';
      createFlutterProject(
        tempRoot,
        platforms: const <String>['android', 'ios', 'macos', 'web'],
        existingAnalysisOptions: initialAnalysis,
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
      );

      expect(code, 0, reason: err.toString());
      expect(err.toString(), isEmpty);

      final String moduleBazel = readFile(tempRoot, 'MODULE.bazel');
      expect(moduleBazel, contains('module(name = "counter_app")'));
      expect(moduleBazel, contains('bazel_dep(name = "ai_rules_flutter"'));
      expect(
        moduleBazel,
        contains(
          'bazel_dep(name = "ai_rules_dart", version = "$defaultRulesDartVersion", repo_name = "rules_dart")',
        ),
      );
      expect(moduleBazel, contains('bazel_dep(name = "gazelle"'));
      expect(moduleBazel, contains('flutter.toolchain('));
      expect(moduleBazel, contains('flutter.pub('));
      expect(
        moduleBazel,
        contains(
          'use_repo(flutter, "deps", "flutter_ios_engine", '
          '"flutter_macos_engine", "flutter_toolchains", "flutter_web_sdk")',
        ),
      );
      expect(
        moduleBazel,
        contains('register_toolchains("@flutter_toolchains//:all")'),
      );

      expect(readFile(tempRoot, '.bazelversion'), '9.3.0\n');
      expect(
        readFile(tempRoot, '.bazelrc'),
        contains('startup --windows_enable_symlinks'),
      );
      expect(readFile(tempRoot, '.gitignore'), '/bazel-*\n.bazelrc.user\n');
      expect(
        File(p.join(tempRoot.path, '.bazelignore')).existsSync(),
        isFalse,
      );

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(buildBazel, contains('# gazelle:dart_flutter_rules on'));
      expect(buildBazel, contains('exports_files(["pubspec.lock"])'));
      expect(buildBazel, contains('name = "gazelle"'));
      expect(buildBazel, contains('@deps//flutter:plugins.json'));

      // Existing analysis_options.yaml must never be overwritten.
      expect(readFile(tempRoot, 'analysis_options.yaml'), initialAnalysis);
      expect(
        out.toString(),
        contains(
          'Existing file left unchanged: analysis_options.yaml '
          '(Exclude Bazel output symlinks from the Dart analyzer under '
          '`analyzer: exclude:`.)',
        ),
      );
      expect(
        out.toString(),
        contains(
          'Add to analysis_options.yaml:\n'
          '---\n'
          'analyzer:\n'
          '  exclude:\n'
          '    - "bazel-*/**"\n'
          '---',
        ),
      );
      expect(out.toString(), contains('Next commands:'));
      expect(out.toString(), contains('bazel test //...'));
    },
  );

  test(
    'the check of an app without tests names the app in debug mode',
    () async {
      const check = 'bazel build //:counter_app_application //...\n';
      createFlutterProject(tempRoot, withTests: false);

      final dryOut = StringBuffer();
      final dryErr = StringBuffer();
      final int dryCode = await runInit(
        <String>['--cwd=${tempRoot.path}', '--dry-run'],
        out: dryOut,
        err: dryErr,
      );
      expect(dryCode, 0, reason: dryErr.toString());
      expect(dryOut.toString(), contains(check));
      expect(dryOut.toString(), isNot(contains('bazel test //...')));

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      expect(err.toString(), isEmpty);
      expect(out.toString(), contains(check));
      expect(out.toString(), isNot(contains('bazel test //...')));
    },
  );

  test(
    'leaves Gazelle to the user when the printed snippet has the flutter_application',
    () async {
      createFlutterProject(tempRoot, platforms: const <String>['linux']);
      writeFile(
        tempRoot,
        'MODULE.bazel',
        moduleWithGazelle('bazel_dep(name = "gazelle", version = "0.54.0")'),
      );
      final String gazelleOnly = buildWithDirectives(
        const <String>['# gazelle:dart_flutter_rules on'],
      );
      Future<(String, List<String>)> init() async {
        final ran = <String>[];
        final out = StringBuffer();
        final err = StringBuffer();
        final int code = await runInit(
          <String>['--cwd=${tempRoot.path}'],
          out: out,
          err: err,
          commandRunner:
              (
                String executable,
                List<String> arguments, {
                required String workingDirectory,
              }) {
                ran.add(arguments.last);
                return Future<CommandResult>.value(
                  const CommandResult(exitCode: 0),
                );
              },
        );
        expect(code, 0, reason: err.toString());
        return (out.toString(), ran);
      }

      // Gazelle would write a second `counter_app_application`, without tag.
      writeFile(tempRoot, 'BUILD.bazel', gazelleOnly);
      final (String printed, List<String> ran) = await init();
      expect(ran, isEmpty);
      expect(
        printed,
        stringContainsInOrder(<String>[
          'flutter_application(\n    name = "counter_app_application",\n',
          '# Apply the snippets above to: ',
          'bazel run //:gazelle\n',
        ]),
      );

      // With the target in the file, it runs as before.
      writeFile(
        tempRoot,
        'BUILD.bazel',
        '$gazelleOnly\n'
            'flutter_application(name = "mine", main = "lib/main.dart")\n',
      );
      final (_, List<String> ranAgain) = await init();
      expect(ranAgain, <String>['//:gazelle']);
    },
  );

  test(
    'a new .bazelrc has no fast_tests config, and an old one keeps it',
    () async {
      Future<String> init() async {
        final out = StringBuffer();
        final err = StringBuffer();
        final int code = await runInit(
          <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
          out: out,
          err: err,
        );
        expect(code, 0, reason: err.toString());
        return out.toString();
      }

      createFlutterProject(tempRoot, platforms: const <String>[]);
      expect(await init(), isNot(contains('fast_tests')));
      final String bazelRc = readFile(tempRoot, '.bazelrc');
      expect(
        bazelRc.split('\n').where((l) => l.isNotEmpty && !l.startsWith('#')),
        <String>[
          'startup --windows_enable_symlinks',
          'common --@rules_flutter//flutter:fastbuild_mode=debug',
          'common --@rules_flutter//flutter:test_track_widget_creation',
          'try-import %workspace%/.bazelrc.user',
        ],
      );

      // What `init` 1.8.0 wrote.
      final old =
          'build:fast_tests '
          '--@rules_flutter//flutter:test_snapshot_kind=compiled\n$bazelRc';
      writeFile(tempRoot, '.bazelrc', old);
      expect(await init(), isNot(contains('fast_tests')));
      expect(readFile(tempRoot, '.bazelrc'), old);
    },
  );

  test(
    'suggests .bazelrc.user for .gitignore when .bazelrc names it',
    () async {
      createFlutterProject(tempRoot, platforms: const <String>[]);
      writeFile(tempRoot, '.gitignore', '/bazel-*\n');
      expect(
        await dryRun(tempRoot),
        contains(
          'Existing file left unchanged: .gitignore '
          '(Ignore your own settings in .bazelrc.user.)\n'
          'Add to .gitignore:\n'
          '---\n'
          '.bazelrc.user\n'
          '---',
        ),
      );

      writeFile(tempRoot, '.gitignore', '.dart_tool/\n');
      expect(
        await dryRun(tempRoot),
        contains('---\n/bazel-*\n.bazelrc.user\n---'),
      );

      writeFile(tempRoot, '.gitignore', '/bazel-*\n/.bazelrc.user\n');
      expect(await dryRun(tempRoot), isNot(contains('Add to .gitignore')));

      writeFile(tempRoot, '.gitignore', '/bazel-*\n');
      writeFile(tempRoot, '.bazelrc', 'startup --windows_enable_symlinks\n');
      expect(await dryRun(tempRoot), isNot(contains('Add to .gitignore')));
    },
  );

  test('subfolder init changes nothing on a second run', () async {
    final appDir = Directory(p.join(tempRoot.path, 'app'))..createSync();
    createFlutterProject(
      appDir,
      platforms: const <String>['linux'],
      existingAnalysisOptions:
          'include: package:flutter_lints/flutter.yaml\n'
          '\n'
          'analyzer:\n'
          '  exclude:\n'
          '    - "bazel-*/**"\n',
    );
    writeFile(
      tempRoot,
      'MODULE.bazel',
      'module(name = "workspace_root")\n'
          'bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")\n'
          'bazel_dep(name = "ai_rules_dart", version = "1.3.1", repo_name = "rules_dart")\n'
          'bazel_dep(name = "gazelle", version = "0.54.0")\n'
          'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
          'flutter.toolchain(flutter_version = "3.47.9")\n'
          'flutter.pub(name = "deps", lock = "//app:pubspec.lock")\n'
          'use_repo(flutter, "deps", "flutter_toolchains")\n'
          'register_toolchains("@flutter_toolchains//:all")\n',
    );

    final out1 = StringBuffer();
    final err1 = StringBuffer();
    final int code1 = await runInit(
      <String>['--cwd=${appDir.path}', '--no-gazelle'],
      out: out1,
      err: err1,
    );
    expect(code1, 0, reason: err1.toString());
    final String beforeBuild = readFile(appDir, 'BUILD.bazel');
    expect(beforeBuild, contains('flutter_linux_app('));

    final out2 = StringBuffer();
    final int code2 = await runInit(
      <String>['--cwd=${appDir.path}', '--no-gazelle'],
      out: out2,
      err: StringBuffer(),
    );
    expect(code2, 0);
    expect(out2.toString(), contains('Everything is already initialized.'));
    expect(out2.toString(), isNot(contains('Existing file left unchanged')));
    expect(readFile(appDir, 'BUILD.bazel'), beforeBuild);
  });

  test('prints analysis_options snippets that fit existing sections', () async {
    createFlutterProject(
      tempRoot,
      platforms: const <String>[],
      existingAnalysisOptions:
          'include: package:flutter_lints/flutter.yaml\n\n'
          'analyzer:\n'
          '  exclude:\n'
          '    - build/**\n',
    );
    final String withExclude = await dryRun(tempRoot);
    expect(
      withExclude,
      contains(
        'Existing file left unchanged: analysis_options.yaml '
        '(Add `bazel-*/**` under the existing `analyzer: exclude:` list to '
        'exclude Bazel output symlinks.)',
      ),
    );
    expect(
      withExclude,
      contains(
        'Add to analysis_options.yaml:\n'
        '---\n'
        '    - "bazel-*/**"\n'
        '---',
      ),
    );

    createFlutterProject(
      tempRoot,
      platforms: const <String>[],
      existingAnalysisOptions:
          'include: package:flutter_lints/flutter.yaml\n\n'
          'analyzer:\n'
          '  language:\n'
          '    strict-casts: true\n',
    );
    final String withoutExclude = await dryRun(tempRoot);
    expect(
      withoutExclude,
      contains(
        'Existing file left unchanged: analysis_options.yaml '
        '(Add an `exclude:` list under the existing `analyzer:` section to '
        'exclude Bazel output symlinks.)',
      ),
    );
    expect(
      withoutExclude,
      contains(
        'Add to analysis_options.yaml:\n'
        '---\n'
        '  exclude:\n'
        '    - "bazel-*/**"\n'
        '---',
      ),
    );
  });

  test(
    'keeps existing MODULE.bazel byte-for-byte identical and prints additions',
    () async {
      createFlutterProject(
        tempRoot,
        withLock: false,
        platforms: const <String>['android', 'macos', 'linux'],
      );
      const initialModule = '''
bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.1.0", repo_name = "rules_dart")

flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.9")
use_repo(flutter, "flutter_toolchains")

register_toolchains("@flutter_toolchains//:all")
''';
      writeFile(tempRoot, 'MODULE.bazel', initialModule);
      writeFile(tempRoot, '.gitignore', '.dart_tool/\n');

      final invoked = <List<String>>[];
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              invoked.add(<String>[executable, ...arguments]);
              if (arguments.contains('get')) {
                writeFile(tempRoot, 'pubspec.lock', 'packages: {}\n');
              }
              return Future<CommandResult>.value(
                const CommandResult(exitCode: 0),
              );
            },
      );

      expect(code, 0, reason: err.toString());
      // MODULE.bazel and .gitignore must remain byte-for-byte untouched.
      expect(readFile(tempRoot, 'MODULE.bazel'), initialModule);
      expect(readFile(tempRoot, '.gitignore'), '.dart_tool/\n');

      expect(
        out.toString(),
        contains('Existing file left unchanged: MODULE.bazel'),
      );
      expect(out.toString(), contains('bazel_dep(name = "gazelle"'));
      expect(out.toString(), contains('flutter.pub('));
      expect(
        out.toString(),
        contains('use_repo(flutter, "deps", "flutter_macos_engine")'),
      );
      expect(
        out.toString(),
        contains('Existing file left unchanged: .gitignore'),
      );
      expect(out.toString(), contains('/bazel-*'));

      // Should have run pub get because MODULE.bazel already has rules_flutter + toolchains.
      expect(invoked, hasLength(1));
      expect(invoked.single, containsAllInOrder(<String>['bazel', 'run']));
      expect(invoked.single.last, 'get');
      // Since MODULE.bazel lacked gazelle + flutter.pub, gazelle is in Next commands.
      expect(out.toString(), contains('bazel run //:gazelle'));
      expect(out.toString(), contains('bazel test //...'));
    },
  );

  test('runs pub get then gazelle automatically when MODULE.bazel already configures both, and second run is a no-op', () async {
    createFlutterProject(
      tempRoot,
      withLock: false,
      platforms: const <String>['linux'],
    );
    const completeModule = '''
module(name = "counter_app")
bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "1.1.0", repo_name = "rules_dart")
bazel_dep(name = "gazelle", version = "0.54.0")

flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.toolchain(flutter_version = "3.47.9")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")

register_toolchains("@flutter_toolchains//:all")
''';
    writeFile(tempRoot, 'MODULE.bazel', completeModule);

    final invoked = <List<String>>[];
    final out1 = StringBuffer();
    final err1 = StringBuffer();
    final int code1 = await runInit(
      <String>['--cwd=${tempRoot.path}'],
      out: out1,
      err: err1,
      commandRunner:
          (
            String executable,
            List<String> arguments, {
            required String workingDirectory,
          }) {
            invoked.add(<String>[executable, ...arguments]);
            if (arguments.contains('get')) {
              writeFile(tempRoot, 'pubspec.lock', 'packages: {}\n');
            }
            return Future<CommandResult>.value(
              const CommandResult(exitCode: 0),
            );
          },
    );

    expect(code1, 0, reason: err1.toString());
    expect(invoked, hasLength(2));
    expect(invoked[0], contains('get'));
    expect(invoked[1], equals(<String>['bazel', 'run', '//:gazelle']));
    expect(readFile(tempRoot, 'MODULE.bazel'), completeModule);
    expect(
      readFile(tempRoot, 'analysis_options.yaml'),
      contains('include: package:flutter_lints/flutter.yaml'),
    );
    expect(readFile(tempRoot, 'analysis_options.yaml'), contains('bazel-*/**'));

    // Snapshot generated files before second run.
    final String beforeBazelRc = readFile(tempRoot, '.bazelrc');
    final String beforeBazelVersion = readFile(tempRoot, '.bazelversion');
    final String beforeGitignore = readFile(tempRoot, '.gitignore');
    final String beforeBuild = readFile(tempRoot, 'BUILD.bazel');
    final String beforeAnalysis = readFile(tempRoot, 'analysis_options.yaml');

    // Second run with --no-gazelle writes nothing and reports no missing snippets.
    final out2 = StringBuffer();
    final int code2 = await runInit(
      <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
      out: out2,
      err: StringBuffer(),
      commandRunner:
          (
            String executable,
            List<String> arguments, {
            required String workingDirectory,
          }) {
            fail('unexpected subprocess invocation on second run: $arguments');
          },
    );

    expect(code2, 0);
    expect(out2.toString(), contains('Everything is already initialized.'));
    expect(out2.toString(), isNot(contains('Created ')));
    expect(out2.toString(), isNot(contains('Existing file left unchanged')));
    expect(readFile(tempRoot, 'MODULE.bazel'), completeModule);
    expect(readFile(tempRoot, '.bazelrc'), beforeBazelRc);
    expect(readFile(tempRoot, '.bazelversion'), beforeBazelVersion);
    expect(readFile(tempRoot, '.gitignore'), beforeGitignore);
    expect(readFile(tempRoot, 'BUILD.bazel'), beforeBuild);
    expect(readFile(tempRoot, 'analysis_options.yaml'), beforeAnalysis);
  });

  test(
    '--dry-run writes nothing, prints unified diffs, and skips processes',
    () async {
      createFlutterProject(
        tempRoot,
        withLock: false,
        platforms: const <String>['web'],
      );
      writeFile(tempRoot, '.gitignore', '*.iml\n');

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--dry-run'],
        out: out,
        err: err,
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              fail('dry-run must not run subprocesses');
            },
      );

      expect(code, 0, reason: err.toString());
      expect(File(p.join(tempRoot.path, 'MODULE.bazel')).existsSync(), isFalse);
      expect(File(p.join(tempRoot.path, '.bazelrc')).existsSync(), isFalse);
      expect(
        File(p.join(tempRoot.path, '.bazelversion')).existsSync(),
        isFalse,
      );
      expect(File(p.join(tempRoot.path, 'BUILD.bazel')).existsSync(), isFalse);
      expect(
        File(p.join(tempRoot.path, 'analysis_options.yaml')).existsSync(),
        isFalse,
      );
      expect(readFile(tempRoot, '.gitignore'), '*.iml\n');

      expect(out.toString(), contains('--- /dev/null'));
      expect(out.toString(), contains('+++ b/MODULE.bazel'));
      expect(out.toString(), contains('+++ b/BUILD.bazel'));
      expect(out.toString(), contains('"flutter_web_sdk"'));
      expect(
        out.toString(),
        contains('Existing file left unchanged: .gitignore'),
      );
      expect(out.toString(), contains('Next commands:'));
    },
  );

  test(
    '--dry-run prints the Gazelle Would run message and writes nothing',
    () async {
      final String module = moduleWithGazelle(
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String build = buildWithDirectives(
        const <String>['# gazelle:dart_flutter_rules on'],
      );
      createFlutterProject(tempRoot, platforms: const <String>[]);
      writeFile(tempRoot, 'MODULE.bazel', module);
      writeFile(tempRoot, 'BUILD.bazel', build);

      final String out = await dryRun(tempRoot);
      expect(
        out,
        contains(
          'Dry run in ${p.canonicalize(tempRoot.path)} (no files written):',
        ),
      );
      expect(out.split('\n'), contains('Would run: bazel run //:gazelle'));
      for (final relPath in const <String>[
        '.bazelversion',
        '.bazelrc',
        '.gitignore',
        'analysis_options.yaml',
      ]) {
        expect(File(p.join(tempRoot.path, relPath)).existsSync(), isFalse);
      }
      expect(readFile(tempRoot, 'MODULE.bazel'), module);
      expect(readFile(tempRoot, 'BUILD.bazel'), build);

      final String noGazelleOut = await dryRun(
        tempRoot,
        args: const <String>['--no-gazelle'],
      );
      expect(
        noGazelleOut,
        isNot(contains('Would run: bazel run //:gazelle')),
      );

      File(p.join(tempRoot.path, 'pubspec.lock')).deleteSync();
      final String noPubOut = await dryRun(
        tempRoot,
        args: const <String>['--no-pub'],
      );
      expect(noPubOut, isNot(contains('Would run: bazel run //:gazelle')));

      final String pubThenGazelleOut = await dryRun(tempRoot);
      expect(
        pubThenGazelleOut,
        contains('Would run: bazel run //:gazelle'),
      );
      expect(
        File(p.join(tempRoot.path, '.bazelversion')).existsSync(),
        isFalse,
      );
    },
  );

  test(
    'handles comments around triple-quoted Starlark strings',
    () async {
      final String doubleQuotedModule = moduleWithGazelle(
        '"""note: say "hi # not a comment"""; '
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String doubleQuotedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'double_quoted')),
        module: doubleQuotedModule,
      );
      expect(
        doubleQuotedOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );
      expect(
        doubleQuotedOut,
        isNot(contains('bazel_dep(name = "gazelle"')),
      );

      final String singleQuotedModule = moduleWithGazelle(
        "'''note: say 'hi # not a comment'''; "
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String singleQuotedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'single_quoted')),
        module: singleQuotedModule,
      );
      expect(
        singleQuotedOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );
      expect(
        singleQuotedOut,
        isNot(contains('bazel_dep(name = "gazelle"')),
      );

      final String commentedModule = moduleWithGazelle(
        '# bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String commentedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'commented')),
        module: commentedModule,
      );
      expect(
        commentedOut,
        contains('Existing file left unchanged: MODULE.bazel'),
      );
      expect(commentedOut, contains('bazel_dep(name = "gazelle"'));

      final String trailingCommentModule = moduleWithGazelle(
        '"""note""" # bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String trailingCommentOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'trailing_comment')),
        module: trailingCommentModule,
      );
      expect(
        trailingCommentOut,
        contains('Existing file left unchanged: MODULE.bazel'),
      );

      final String unterminatedDoubleModule = moduleWithGazelle(
        '"""unterminated " # bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String unterminatedDoubleOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'unterminated_double')),
        module: unterminatedDoubleModule,
      );
      expect(
        unterminatedDoubleOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );

      final String unterminatedSingleModule = moduleWithGazelle(
        '\'\'\'unterminated \' # bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String unterminatedSingleOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'unterminated_single')),
        module: unterminatedSingleModule,
      );
      expect(
        unterminatedSingleOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );
    },
  );

  test(
    'balances parentheses inside triple-quoted flutter.pub arguments',
    () async {
      const doubleQuotedModule =
          'module(name = "counter_app")\n'
          'bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")\n'
          'bazel_dep(name = "ai_rules_dart", version = "1.1.0", repo_name = "rules_dart")\n'
          'bazel_dep(name = "gazelle", version = "0.54.0")\n'
          '\n'
          'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
          'flutter.toolchain(flutter_version = "3.47.9")\n'
          'flutter.pub(\n'
          '    name = "deps",\n'
          '    doc = """say "hi ) bye" # x\n'
          '""",\n'
          '    lock = "//:pubspec.lock",\n'
          ')\n'
          'use_repo(flutter, "deps", "flutter_toolchains")\n'
          'register_toolchains("@flutter_toolchains//:all")\n';
      final String doubleQuotedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'double_paren')),
        module: doubleQuotedModule,
      );
      expect(
        doubleQuotedOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );

      const singleQuotedModule =
          'module(name = "counter_app")\n'
          'bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")\n'
          'bazel_dep(name = "ai_rules_dart", version = "1.1.0", repo_name = "rules_dart")\n'
          'bazel_dep(name = "gazelle", version = "0.54.0")\n'
          '\n'
          'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
          'flutter.toolchain(flutter_version = "3.47.9")\n'
          'flutter.pub(\n'
          '    name = "deps",\n'
          "    doc = '''say 'hi ) bye' # x\n"
          "''',\n"
          '    lock = "//:pubspec.lock",\n'
          ')\n'
          'use_repo(flutter, "deps", "flutter_toolchains")\n'
          'register_toolchains("@flutter_toolchains//:all")\n';
      final String singleQuotedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'single_paren')),
        module: singleQuotedModule,
      );
      expect(
        singleQuotedOut,
        isNot(contains('Existing file left unchanged: MODULE.bazel')),
      );
    },
  );

  test(
    'does not run Gazelle when gazelle:dart_flutter_rules is off and prints the enabling snippet',
    () async {
      final String module = moduleWithGazelle(
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String build = buildWithDirectives(
        const <String>['# gazelle:dart_flutter_rules off'],
      );
      createFlutterProject(tempRoot, platforms: const <String>[]);
      writeFile(tempRoot, 'MODULE.bazel', module);
      writeFile(tempRoot, 'BUILD.bazel', build);

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              fail(
                'gazelle must not run while the directive is off: $arguments',
              );
            },
      );

      expect(code, 0, reason: err.toString());
      expect(err.toString(), isEmpty);
      expect(out.toString(), isNot(contains('Running: bazel run //:gazelle')));
      expect(
        out.toString(),
        contains('Existing file left unchanged: BUILD.bazel'),
      );
      expect(out.toString(), contains('# gazelle:dart_flutter_rules on'));
      expect(out.toString(), contains('bazel run //:gazelle'));
      expect(readFile(tempRoot, 'BUILD.bazel'), build);
    },
  );

  test(
    'runs Gazelle when the directive is on and ignores commented-out gazelle rules',
    () async {
      final String module = moduleWithGazelle(
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final String build = buildWithDirectives(
        const <String>['# gazelle:dart_flutter_rules on'],
      );
      final onDir = Directory(p.join(tempRoot.path, 'on'))
        ..createSync(recursive: true);
      createFlutterProject(onDir, platforms: const <String>[]);
      writeFile(onDir, 'MODULE.bazel', module);
      writeFile(onDir, 'BUILD.bazel', build);

      final invoked = <List<String>>[];
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${onDir.path}'],
        out: out,
        err: err,
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              invoked.add(<String>[executable, ...arguments]);
              return Future<CommandResult>.value(
                const CommandResult(exitCode: 0),
              );
            },
      );
      expect(code, 0, reason: err.toString());
      expect(invoked, hasLength(1));
      expect(invoked.single, equals(<String>['bazel', 'run', '//:gazelle']));
      expect(out.toString(), contains('Running: bazel run //:gazelle'));
      expect(readFile(onDir, 'BUILD.bazel'), build);

      final String commentedOut = await dryRunProject(
        Directory(p.join(tempRoot.path, 'commented_rule')),
        module: module,
        build:
            '# gazelle:dart_flutter_rules on\n'
            'exports_files(["pubspec.lock"])\n'
            '\n'
            '# gazelle(name = "gazelle")\n',
      );
      expect(
        commentedOut,
        contains('Existing file left unchanged: BUILD.bazel'),
      );
      expect(commentedOut, contains('gazelle_binary('));
    },
  );

  test(
    'treats off, false and the last gazelle:dart_flutter_rules directive as disabling Gazelle',
    () async {
      final String module = moduleWithGazelle(
        'bazel_dep(name = "gazelle", version = "0.54.0")',
      );
      final disabled = <String, List<String>>{
        'off': <String>['# gazelle:dart_flutter_rules off'],
        'upper_off': <String>['# gazelle:dart_flutter_rules OFF'],
        'false': <String>['# gazelle:dart_flutter_rules false'],
        'off_then_on_then_off': <String>[
          '# gazelle:dart_flutter_rules off',
          '# gazelle:dart_flutter_rules on',
          '# gazelle:dart_flutter_rules off',
        ],
      };
      for (final MapEntry<String, List<String>> entry in disabled.entries) {
        final String out = await dryRunProject(
          Directory(p.join(tempRoot.path, entry.key)),
          module: module,
          build: buildWithDirectives(entry.value),
        );
        expect(
          out,
          isNot(contains('Would run: bazel run //:gazelle')),
          reason: entry.key,
        );
        expect(
          out,
          contains('Existing file left unchanged: BUILD.bazel'),
          reason: entry.key,
        );
        expect(
          out,
          contains('# gazelle:dart_flutter_rules on'),
          reason: entry.key,
        );
      }

      final enabled = <String, List<String>>{
        'on': <String>['# gazelle:dart_flutter_rules on'],
        'off_then_on': <String>[
          '# gazelle:dart_flutter_rules off',
          '# gazelle:dart_flutter_rules on',
        ],
        'bare': <String>['# gazelle:dart_flutter_rules'],
      };
      for (final MapEntry<String, List<String>> entry in enabled.entries) {
        final String out = await dryRunProject(
          Directory(p.join(tempRoot.path, entry.key)),
          module: module,
          build: buildWithDirectives(entry.value),
        );
        expect(
          out,
          contains('Would run: bazel run //:gazelle'),
          reason: entry.key,
        );
        expect(
          out,
          isNot(contains('Existing file left unchanged: BUILD.bazel')),
          reason: entry.key,
        );
      }
    },
  );

  test('refuses a legacy WORKSPACE-only repository', () async {
    createFlutterProject(tempRoot);
    writeFile(tempRoot, 'WORKSPACE', 'workspace(name = "legacy_app")\n');

    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runInit(
      <String>['--cwd=${tempRoot.path}'],
      out: out,
      err: err,
    );

    expect(code, 1);
    expect(err.toString(), contains('WORKSPACE'));
    expect(err.toString(), contains('MODULE.bazel'));
    expect(File(p.join(tempRoot.path, '.bazelversion')).existsSync(), isFalse);
    expect(File(p.join(tempRoot.path, 'BUILD.bazel')).existsSync(), isFalse);
  });

  test(
    'supports a project in a subfolder of an existing Bazel workspace',
    () async {
      const rootModule = '''
module(name = "monorepo")
bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")
bazel_dep(name = "gazelle", version = "0.54.0")
flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//other_app:pubspec.lock")
use_repo(flutter, "deps", "flutter_toolchains")
register_toolchains("@flutter_toolchains//:all")
''';
      writeFile(tempRoot, 'MODULE.bazel', rootModule);
      writeFile(tempRoot, '.bazelversion', '9.3.0\n');
      writeFile(
        tempRoot,
        '.bazelrc',
        'startup --windows_enable_symlinks\n',
      );
      writeFile(tempRoot, '.gitignore', '/bazel-*\n');

      final subDir = Directory(p.join(tempRoot.path, 'apps', 'mobile'));
      createFlutterProject(
        subDir,
        name: 'mobile_app',
        withLock: false,
        platforms: const <String>['ios'],
      );

      final invoked = <List<String>>[];
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        const <String>[],
        out: out,
        err: err,
        environment: <String, String>{
          'BUILD_WORKING_DIRECTORY': subDir.path,
        },
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              expect(workingDirectory, p.canonicalize(tempRoot.path));
              invoked.add(arguments);
              if (arguments.contains('get')) {
                writeFile(subDir, 'pubspec.lock', 'packages: {}\n');
              }
              return Future<CommandResult>.value(
                const CommandResult(exitCode: 0),
              );
            },
      );

      expect(code, 0, reason: err.toString());
      // Workspace files must not be duplicated into subfolder.
      expect(File(p.join(subDir.path, 'MODULE.bazel')).existsSync(), isFalse);
      expect(File(p.join(subDir.path, '.bazelversion')).existsSync(), isFalse);
      expect(File(p.join(subDir.path, '.bazelrc')).existsSync(), isFalse);
      expect(File(p.join(subDir.path, '.gitignore')).existsSync(), isFalse);
      expect(readFile(tempRoot, 'MODULE.bazel'), rootModule);

      // Subproject pub get used -C apps/mobile.
      expect(
        invoked.single,
        containsAllInOrder(<String>['-C', 'apps/mobile', 'get']),
      );

      // Distinct hub name selected when "deps" is already taken.
      expect(out.toString(), contains('name = "mobile_app_deps"'));
      expect(out.toString(), contains('lock = "//apps/mobile:pubspec.lock"'));
      expect(out.toString(), contains('"flutter_ios_engine"'));
      expect(out.toString(), contains('"mobile_app_deps"'));

      final String subBuild = readFile(subDir, 'BUILD.bazel');
      expect(subBuild, contains('# gazelle:dart_flutter_rules on'));
      expect(
        subBuild,
        contains('# gazelle:dart_pub_deps_repo mobile_app_deps'),
      );
      expect(subBuild, contains('exports_files(["pubspec.lock"])'));
      expect(out.toString(), contains('bazel run //:gazelle -- apps/mobile'));
      expect(out.toString(), contains('bazel test //apps/mobile/...'));
    },
  );

  test(
    'supports a Dart pub workspace root and scans member platforms',
    () async {
      writeFile(
        tempRoot,
        'pubspec.yaml',
        'name: mono_workspace\n'
            'publish_to: none\n'
            'environment:\n'
            '  sdk: ^3.13.0\n'
            'workspace:\n'
            '  - apps/flutter_app\n'
            '  - packages/core\n',
      );
      writeFile(tempRoot, 'pubspec.lock', 'packages: {}\n');
      createFlutterProject(
        Directory(p.join(tempRoot.path, 'apps', 'flutter_app')),
        name: 'flutter_app',
        platforms: const <String>['macos', 'web'],
      );
      writeFile(
        tempRoot,
        'packages/core/pubspec.yaml',
        'name: core\nresolution: workspace\nenvironment:\n  sdk: ^3.13.0\n',
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
      );

      expect(code, 0, reason: err.toString());
      final String moduleBazel = readFile(tempRoot, 'MODULE.bazel');
      expect(
        moduleBazel,
        contains(
          'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")',
        ),
      );
      expect(moduleBazel, contains('pub.project(lock = "//:pubspec.lock")'));
      expect(moduleBazel, contains('"flutter_macos_engine"'));
      expect(moduleBazel, contains('"flutter_web_sdk"'));
    },
  );

  test(
    'returns exit code from failing pub command and validates CLI errors',
    () async {
      createFlutterProject(
        tempRoot,
        withLock: false,
        platforms: const <String>[],
      );
      writeFile(
        tempRoot,
        'MODULE.bazel',
        'bazel_dep(name = "ai_rules_flutter", version = "0.51.0", repo_name = "rules_flutter")\n'
            'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
            'use_repo(flutter, "flutter_toolchains")\n'
            'register_toolchains("@flutter_toolchains//:all")\n',
      );

      final failErr = StringBuffer();
      final int pubFailCode = await runInit(
        <String>['--cwd=${tempRoot.path}'],
        out: StringBuffer(),
        err: failErr,
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              return Future<CommandResult>.value(
                const CommandResult(exitCode: 69),
              );
            },
      );
      expect(pubFailCode, 69);
      expect(failErr.toString(), contains('exited with 69'));

      final helpOut = StringBuffer();
      expect(
        await runInit(<String>['--help'], out: helpOut, err: StringBuffer()),
        0,
      );
      expect(helpOut.toString(), contains('--dry-run'));

      final usageErr = StringBuffer();
      expect(
        await runInit(
          <String>['--unknown-flag'],
          out: StringBuffer(),
          err: usageErr,
        ),
        2,
      );
      expect(usageErr.toString(), contains('Usage'));

      final noPubspecErr = StringBuffer();
      final emptyDir = Directory(p.join(tempRoot.path, 'empty'))..createSync();
      expect(
        await runInit(
          <String>['--cwd=${emptyDir.path}'],
          out: StringBuffer(),
          err: noPubspecErr,
        ),
        1,
      );
      expect(noPubspecErr.toString(), contains('No pubspec.yaml found'));
    },
  );

  test(
    'writes Android debug and release app targets and reads the application ID',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['android'],
      );
      writeFile(
        tempRoot,
        'android/app/build.gradle.kts',
        'android {\n'
            '    defaultConfig {\n'
            '        applicationId = "com.example.omni"\n'
            '    }\n'
            '}\n',
      );
      expect(
        inspectProject(tempRoot.path).platformConfigs.android!.applicationId,
        'com.example.omni',
      );

      final out1 = StringBuffer();
      final err1 = StringBuffer();
      final int code1 = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out1,
        err: err1,
      );
      expect(code1, 0, reason: err1.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(buildBazel, contains('flutter_android_pin(name = "android_pin")'));
      expect(
        buildBazel,
        contains(
          'flutter_android_app(\n'
          '    name = "omni_app_android",\n'
          '    application = ":omni_app_application",\n'
          ')',
        ),
      );
      expect(
        buildBazel,
        contains(
          'flutter_android_app(\n'
          '    name = "omni_app_android_release",\n'
          '    application = ":omni_app_application",\n'
          '    tags = ["manual"],\n'
          '    variant = "release",\n'
          ')',
        ),
      );

      final String moduleBazel = readFile(tempRoot, 'MODULE.bazel');
      expect(moduleBazel, contains('bazel_dep(name = "rules_kotlin"'));
      expect(
        moduleBazel,
        contains('android_model.pin(model = "//:android_model.json")'),
      );
      expect(
        moduleBazel,
        contains('register_toolchains("@android_model//:kotlin_toolchain")'),
      );

      expect(
        out1.toString(),
        stringContainsInOrder(<String>[
          'flutter pub get',
          'bazel run //:android_pin',
          'bazel build //:omni_app_android\n',
          'bazel test //...',
          '# Release builds, only when you want one',
          'bazel build //:omni_app_android_release',
        ]),
      );

      final out2 = StringBuffer();
      final int code2 = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out2,
        err: StringBuffer(),
      );
      expect(code2, 0);
      expect(out2.toString(), contains('Everything is already initialized.'));
      expect(readFile(tempRoot, 'BUILD.bazel'), buildBazel);
    },
  );

  test(
    'adds the Android release app target to an existing BUILD.bazel with the debug app',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['android'],
      );
      const existingBuild =
          'load("@android_model//:defs.bzl", "flutter_android_app")\n'
          'load("@rules_flutter//flutter:android.bzl", "flutter_android_pin")\n'
          '\n'
          '# gazelle:dart_flutter_rules on\n'
          '\n'
          'exports_files(["pubspec.lock"])\n'
          '\n'
          'flutter_android_pin(name = "android_pin")\n'
          '\n'
          'flutter_android_app(\n'
          '    name = "omni_app_android",\n'
          '    application = ":omni_app_application",\n'
          ')\n';
      writeFile(tempRoot, 'BUILD.bazel', existingBuild);

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      expect(
        out.toString(),
        contains(
          'flutter_android_app(\n'
          '    name = "omni_app_android_release",\n'
          '    application = ":omni_app_application",\n'
          '    tags = ["manual"],\n'
          '    variant = "release",\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        contains('bazel build //:omni_app_android_release'),
      );
      expect(readFile(tempRoot, 'BUILD.bazel'), existingBuild);
    },
  );

  test(
    'writes iOS app target with bundle ID, families and version from Xcode project',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['ios'],
      );
      writeFile(tempRoot, 'ios/Runner.xcodeproj/project.pbxproj', '''
{
  objects = {
    APP = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFGS;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFGS;
      targets = (APP);
    };
    PROJ_CFGS = {isa = XCConfigurationList; buildConfigurations = (PROJ_REL);};
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        IPHONEOS_DEPLOYMENT_TARGET = 16.2;
        TARGETED_DEVICE_FAMILY = "1";
      };
      name = Release;
    };
    APP_CFGS = {isa = XCConfigurationList; buildConfigurations = (APP_REL);};
    APP_REL = {
      isa = XCBuildConfiguration;
      buildSettings = {
        PRODUCT_BUNDLE_IDENTIFIER = "com.example.omniIos";
      };
      name = Release;
    };
  };
}
''');

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(
        buildBazel,
        contains(
          'flutter_ios_app(\n'
          '    name = "omni_app_ios",\n'
          '    application = ":omni_app_application",\n'
          '    bundle_id = "com.example.omniIos",\n'
          '    families = ["iphone"],\n'
          '    minimum_os_version = "16.2",\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        contains(
          'bazel build --ios_multi_cpus=sim_arm64 //:omni_app_ios',
        ),
      );
    },
  );

  test(
    'writes macOS app target with bundle ID and app name from xcconfig',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['macos'],
      );
      writeFile(
        tempRoot,
        'macos/Runner/Configs/AppInfo.xcconfig',
        'PRODUCT_NAME = OmniDesktop\n'
            'PRODUCT_BUNDLE_IDENTIFIER = com.example.omniMac\n',
      );
      writeFile(tempRoot, 'macos/Runner.xcodeproj/project.pbxproj', '''
{
  objects = {
    REF = {isa = PBXFileReference; path = Runner/Configs/AppInfo.xcconfig;};
    APP = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFGS;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFGS;
      targets = (APP);
    };
    PROJ_CFGS = {isa = XCConfigurationList; buildConfigurations = (PROJ_REL);};
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = { MACOSX_DEPLOYMENT_TARGET = 13.5; };
      name = Release;
    };
    APP_CFGS = {isa = XCConfigurationList; buildConfigurations = (APP_REL);};
    APP_REL = {
      isa = XCBuildConfiguration;
      baseConfigurationReference = REF;
      buildSettings = {};
      name = Release;
    };
  };
}
''');

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(
        buildBazel,
        contains(
          'flutter_macos_app(\n'
          '    name = "omni_app_macos",\n'
          '    app_name = "OmniDesktop",\n'
          '    application = ":omni_app_application",\n'
          '    bundle_id = "com.example.omniMac",\n'
          '    minimum_os_version = "13.5",\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        stringContainsInOrder(<String>[
          'bazel build //:omni_app_macos\n',
          '# Release builds, only when you want one',
          'bazel build -c opt //:omni_app_macos\n',
        ]),
      );
    },
  );

  test(
    'writes Linux app target with gtk app ID and binary name from CMake',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['linux'],
      );
      writeFile(
        tempRoot,
        'linux/CMakeLists.txt',
        'set(BINARY_NAME "omni_bin")\n'
            'set(APPLICATION_ID "com.example.omniLinux")\n',
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(
        buildBazel,
        contains(
          'flutter_linux_app(\n'
          '    name = "omni_app_linux",\n'
          '    app_name = "omni_bin",\n'
          '    application = ":omni_app_application",\n'
          '    gtk_app_id = "com.example.omniLinux",\n'
          '    tags = ["manual"],\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        stringContainsInOrder(<String>[
          'bazel build //:omni_app_linux\n',
          '# Release builds, only when you want one',
          'bazel build -c opt //:omni_app_linux\n',
        ]),
      );
    },
  );

  test(
    'writes Windows app target with binary name from CMake',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['windows'],
      );
      writeFile(
        tempRoot,
        'windows/CMakeLists.txt',
        'set(BINARY_NAME "OmniWin")\n',
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(
        buildBazel,
        contains(
          'flutter_windows_app(\n'
          '    name = "omni_app_windows",\n'
          '    app_name = "OmniWin",\n'
          '    application = ":omni_app_application",\n'
          '    tags = ["manual"],\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        stringContainsInOrder(<String>[
          'bazel build //:omni_app_windows\n',
          '# Release builds, only when you want one',
          'bazel build -c opt //:omni_app_windows\n',
        ]),
      );
    },
  );

  test(
    'writes web app target with package name from pubspec',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['web'],
      );

      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(
        buildBazel,
        contains(
          'flutter_web_app(\n'
          '    name = "omni_app_web",\n'
          '    package_name = "omni_app",\n'
          '    tags = ["manual"],\n'
          '    deps = [":omni_app"],\n'
          ')',
        ),
      );
      expect(
        out.toString(),
        stringContainsInOrder(<String>[
          'bazel build //:omni_app_web\n',
          '# Release builds, only when you want one',
          'bazel build -c opt //:omni_app_web\n',
        ]),
      );
    },
  );

  test(
    'keeps every release compile of the app out of bazel test //...',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['android', 'linux', 'windows', 'web'],
      );
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: StringBuffer(),
        err: err,
      );
      expect(code, 0, reason: err.toString());

      final String build = readFile(tempRoot, 'BUILD.bazel');
      expect(
        build,
        contains(
          'flutter_application(\n'
          '    name = "omni_app_application",\n'
          '    package_name = "omni_app",\n'
          '    main = "lib/main.dart",\n'
          '    deps = [":omni_app"],\n'
          ')',
        ),
      );
      expect(
        build,
        contains(
          'load("@rules_flutter//flutter:defs.bzl", "flutter_application")',
        ),
      );
      final targets = <String, bool>{
        for (final RegExpMatch m in RegExp(
          r'^(flutter_\w+)\(\n    name = "(\w+)",\n(.*?)^\)',
          multiLine: true,
          dotAll: true,
        ).allMatches(build))
          m.group(2)!: m.group(3)!.contains('    tags = ["manual"],\n'),
      };
      expect(targets, <String, bool>{
        // `//...` checks that it compiles, in debug.
        'omni_app_application': false,
        // Debug: its build compiles no release code.
        'omni_app_android': false,
        'omni_app_android_release': true,
        'omni_app_linux': true,
        'omni_app_windows': true,
        'omni_app_web': true,
      });
      // It would also keep the `dart_analyze` aspect off every library.
      expect(
        readFile(tempRoot, '.bazelrc'),
        isNot(contains('build_tests_only')),
      );
    },
  );

  test(
    'names the existing flutter_application and adds no second one',
    () async {
      createFlutterProject(
        tempRoot,
        name: 'omni_app',
        platforms: const <String>['web'],
      );
      writeFile(
        tempRoot,
        'BUILD.bazel',
        'flutter_application(name = "mine", main = "lib/main.dart")\n',
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      expect(out.toString(), contains('flutter_web_app('));
      expect(out.toString(), isNot(contains('flutter_application(')));
    },
  );

  test(
    'selects CocoaPods vs SwiftPM pin targets and handles edge cases with TODOs',
    () async {
      // Case A: CocoaPods (ios/Podfile) + productFlavors + gdkx.h + unresolved Windows var
      final podsDir = Directory(p.join(tempRoot.path, 'pods_app'));
      createFlutterProject(
        podsDir,
        name: 'pods_app',
        platforms: const <String>['android', 'ios', 'linux', 'windows'],
      );
      writeFile(podsDir, 'ios/Podfile', "platform :ios, '15.0'\n");
      writeFile(podsDir, 'ios/Runner.xcodeproj/project.pbxproj', '''
{
  objects = {
    APP = {
      isa = PBXNativeTarget;
      buildConfigurationList = APP_CFGS;
      name = Runner;
      productType = "com.apple.product-type.application";
    };
    EXT = {
      isa = PBXNativeTarget;
      buildConfigurationList = EXT_CFGS;
      name = ShareExt;
      productType = "com.apple.product-type.app-extension";
    };
    PROJ = {
      isa = PBXProject;
      buildConfigurationList = PROJ_CFGS;
      targets = (APP, EXT);
    };
    PROJ_CFGS = {isa = XCConfigurationList; buildConfigurations = (PROJ_REL);};
    PROJ_REL = {
      isa = XCBuildConfiguration;
      buildSettings = { IPHONEOS_DEPLOYMENT_TARGET = 13.0; };
      name = Release;
    };
    APP_CFGS = {isa = XCConfigurationList; buildConfigurations = (APP_DBG, APP_REL);};
    APP_DBG = {
      isa = XCBuildConfiguration;
      buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = com.example.dev; };
      name = Debug;
    };
    APP_REL = {
      isa = XCBuildConfiguration;
      buildSettings = { PRODUCT_BUNDLE_IDENTIFIER = com.example.prod; };
      name = Release;
    };
    EXT_CFGS = {isa = XCConfigurationList; buildConfigurations = ();};
  };
}
''');
      writeFile(
        podsDir,
        'android/app/build.gradle',
        'android {\n'
            '    productFlavors {\n'
            '        dev {\n'
            '            ndk { abiFilters "arm64-v8a" }\n'
            '        }\n'
            '        prod {\n'
            '            manifestPlaceholders = [appName: "Prod"]\n'
            '        }\n'
            '    }\n'
            '}\n',
      );
      writeFile(
        podsDir,
        'linux/CMakeLists.txt',
        'set(APPLICATION_ID "\$ENV{MY_APP_ID}")\n',
      );
      writeFile(
        podsDir,
        'linux/runner/my_application.cc',
        '#include <gdk/gdkx.h>\n',
      );
      writeFile(
        podsDir,
        'windows/CMakeLists.txt',
        'set(BINARY_NAME "\${WIN_NAME}")\n',
      );

      final podsOut = StringBuffer();
      expect(
        await runInit(
          <String>['--cwd=${podsDir.path}', '--no-gazelle'],
          out: podsOut,
          err: StringBuffer(),
        ),
        0,
      );
      final String podsBuild = readFile(podsDir, 'BUILD.bazel');
      expect(
        podsBuild,
        contains('load("@apple_model//:defs.bzl", "flutter_ios_app")'),
      );
      expect(podsBuild, contains('flutter_apple_pin(name = "apple_pin")'));
      expect(podsBuild, contains('# Product flavors found (dev, prod)'));
      expect(podsBuild, contains('ShareExt'));
      expect(podsBuild, isNot(contains('ios_extension(')));
      expect(podsBuild, contains('# TODO: set bundle_id'));
      expect(podsBuild, isNot(contains('minimum_os_version = "13.0"')));
      expect(podsBuild, contains('# TODO: set gtk_app_id'));
      expect(podsBuild, contains('# TODO: set app_name'));
      expect(readFile(podsDir, 'MODULE.bazel'), contains('apple_model.pin('));
      expect(podsOut.toString(), contains('gdk/gdkx.h'));
      expect(podsOut.toString(), contains('bazel run //:apple_pin'));

      // Case B: SwiftPM plugins on iOS and macOS + --platforms filter
      final spmDir = Directory(p.join(tempRoot.path, 'spm_app'));
      createFlutterProject(
        spmDir,
        name: 'spm_app',
        platforms: const <String>['android', 'ios', 'macos', 'web'],
      );
      writeFile(
        spmDir,
        '.flutter-plugins-dependencies',
        '{"plugins":{"ios":[{"name":"path_provider_foundation"}],"macos":[{"name":"path_provider_foundation"}]}}',
      );

      final spmOut = StringBuffer();
      expect(
        await runInit(
          <String>[
            '--cwd=${spmDir.path}',
            '--platforms=ios,macos',
            '--no-gazelle',
          ],
          out: spmOut,
          err: StringBuffer(),
        ),
        0,
      );
      final String spmBuild = readFile(spmDir, 'BUILD.bazel');
      expect(spmBuild, contains('flutter_swiftpm_pin(name = "swiftpm_pin")'));
      expect(
        spmBuild,
        contains(
          'flutter_swiftpm_pin(\n'
          '    name = "swiftpm_pin_macos",\n'
          '    platform = "macos",\n'
          ')',
        ),
      );
      expect(spmBuild, isNot(contains('flutter_android_app')));
      expect(spmBuild, isNot(contains('flutter_web_app')));
      expect(
        spmOut.toString(),
        stringContainsInOrder(<String>[
          'bazel run //:swiftpm_pin',
          'bazel run //:swiftpm_pin_macos',
        ]),
      );

      final badPlatformErr = StringBuffer();
      expect(
        await runInit(
          <String>['--cwd=${spmDir.path}', '--platforms=bogus'],
          out: StringBuffer(),
          err: badPlatformErr,
        ),
        2,
      );
      expect(badPlatformErr.toString(), contains('Unknown platform `bogus`'));
    },
  );

  test(
    'escapes newlines and tabs in Starlark string attrs and collapses comment newlines',
    () {
      final layout = ProjectLayout(
        projectDir: tempRoot.path,
        workspaceRoot: tempRoot.path,
        packagePrefix: '',
        packageName: 'crafted_app',
        isPubWorkspaceRoot: false,
        workspaceMembers: const <String>[],
        hasFlutterDependency: true,
        hasFlutterLints: false,
        hasPubspecLock: false,
        hasPluginsDependencies: false,
        platforms: const <String>['android', 'ios', 'macos'],
        localPlatforms: const <String>['android', 'ios', 'macos'],
        missingRequestedPlatforms: const <String>[],
        platformConfigs: const PlatformConfigs(
          android: AndroidPlatformInfo(
            hasModelJson: true,
            flavors: <String>['dev\ninjected_call()'],
          ),
          ios: ApplePlatformInfo(
            platform: 'ios',
            hasPbxproj: true,
            hasPlugins: false,
            hasPodfile: false,
            hasModelJson: false,
            summary: PbxProjectSummary(
              hasAppTarget: true,
              productName: 'My\nApp\tTitle',
              bundleId: 'com.example.app\r\ninjected',
              extensionTargets: <String>['ShareExt\nevil_rule()'],
              familiesIssue: 'line1\r\nline2',
            ),
          ),
          macos: ApplePlatformInfo(
            platform: 'macos',
            hasPbxproj: true,
            hasPlugins: false,
            hasPodfile: false,
            hasModelJson: false,
            summary: PbxProjectSummary(
              hasAppTarget: true,
              bundleIdIssue: 'missing\nbad_code()',
              minimumOsVersionIssue: 'ver\r\nbad_os()',
            ),
          ),
        ),
        moduleBazelContent: null,
        bazelVersionContent: null,
        bazelRcContent: null,
        gitignoreContent: null,
        analysisOptionsContent: null,
        rootBuildContent: null,
        projectBuildContent: null,
      );

      final PlatformTargetsPlan plan = planPlatformTargets(
        layout,
        existingBuildStripped: '',
      );
      final String joined = plan.blocks.join('\n');

      expect(joined, contains(r'app_name = "My\nApp\tTitle"'));
      expect(joined, contains(r'bundle_id = "com.example.app\r\ninjected"'));
      expect(
        joined,
        contains('# Product flavors found (dev injected_call()):'),
      );
      expect(joined, contains('(ShareExt evil_rule())'));
      expect(joined, contains('# TODO: check families (line1 line2)'));
      expect(
        joined,
        contains('# TODO: set bundle_id = "..." (missing bad_code())'),
      );
      expect(
        joined,
        contains('# TODO: check minimum_os_version (ver bad_os())'),
      );
      for (final String line in joined.split('\n')) {
        expect(line, isNot(startsWith('injected_call')));
        expect(line, isNot(startsWith('evil_rule')));
        expect(line, isNot(startsWith('bad_code')));
        expect(line, isNot(startsWith('bad_os')));
      }
    },
  );
}
