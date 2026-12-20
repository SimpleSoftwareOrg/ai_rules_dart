import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/init.dart';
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
    writeFile(dir, 'test/widget_test.dart', 'void main() {}\n');
    for (final platform in platforms) {
      Directory(p.join(dir.path, platform)).createSync(recursive: true);
    }
    if (existingAnalysisOptions != null) {
      writeFile(dir, 'analysis_options.yaml', existingAnalysisOptions);
    }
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
        contains('bazel_dep(name = "ai_rules_dart", version = "1.2.0"'),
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
      expect(readFile(tempRoot, '.gitignore'), '/bazel-*\n');

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(buildBazel, contains('# gazelle:dart_flutter_rules on'));
      expect(buildBazel, contains('exports_files(["pubspec.lock"])'));
      expect(buildBazel, contains('name = "gazelle"'));
      expect(buildBazel, contains('@deps//flutter:plugins.json'));

      // Existing analysis_options.yaml must never be overwritten.
      expect(readFile(tempRoot, 'analysis_options.yaml'), initialAnalysis);
      expect(
        out.toString(),
        contains('Existing file left unchanged: analysis_options.yaml'),
      );
      expect(out.toString(), contains('bazel-*/**'));
      expect(out.toString(), contains('Next commands:'));
      expect(out.toString(), contains('bazel test //...'));
    },
  );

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
}
