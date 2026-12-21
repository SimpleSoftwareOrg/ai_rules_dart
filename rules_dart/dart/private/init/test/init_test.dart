import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_dart_init/init.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('rules_dart_init_test_');
  });

  tearDown(() {
    if (tempRoot.existsSync()) {
      tempRoot.deleteSync(recursive: true);
    }
  });

  void writeFile(Directory dir, String relPath, String content) {
    final file = File(p.join(dir.path, relPath));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  String readFile(Directory dir, String relPath) =>
      File(p.join(dir.path, relPath)).readAsStringSync();

  String configuredModule() =>
      'module(name = "my_cli")\n'
      'bazel_dep(name = "ai_rules_dart", version = "1.3.1", repo_name = "rules_dart")\n'
      'bazel_dep(name = "gazelle", version = "0.54.0")\n'
      'dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")\n'
      'dart.toolchain(dart_version = "3.14.4")\n'
      'use_repo(dart, "dart_toolchains")\n'
      'register_toolchains("@dart_toolchains//:all")\n'
      'pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")\n'
      'pub.from_lock(name = "pub_deps", lock = "//:pubspec.lock")\n'
      'use_repo(pub, "pub_deps")\n';

  void createDartCliProject(
    Directory dir, {
    String name = 'my_cli',
    bool withLock = true,
    bool withModule = false,
    String? analysisOptions =
        'include: package:lints/recommended.yaml\n'
        '\n'
        'analyzer:\n'
        '  exclude:\n'
        '    - "bazel-*/**"\n',
    bool withDockerfile = false,
  }) {
    writeFile(
      dir,
      'pubspec.yaml',
      'name: $name\n'
          'description: A sample command-line application.\n'
          'version: 1.0.0\n'
          'environment:\n'
          '  sdk: ^3.10.0\n'
          'dependencies:\n'
          '  args: ^2.7.0\n'
          'dev_dependencies:\n'
          '  lints: ^6.0.0\n'
          '  test: ^1.28.0\n',
    );
    if (withLock) {
      writeFile(
        dir,
        'pubspec.lock',
        'packages:\n  lints:\n    version: "6.0.0"\n',
      );
    }
    if (withModule) {
      writeFile(dir, 'MODULE.bazel', configuredModule());
    }
    if (analysisOptions != null) {
      writeFile(dir, 'analysis_options.yaml', analysisOptions);
    }
    writeFile(dir, 'bin/$name.dart', 'void main() {}\n');
    writeFile(dir, 'test/${name}_test.dart', 'void main() {}\n');
    if (withDockerfile) {
      writeFile(dir, 'Dockerfile', 'FROM dart:stable\nCOPY . .\n');
    }
  }

  void createDartPackageProject(Directory dir) {
    writeFile(
      dir,
      'pubspec.yaml',
      'name: my_package\n'
          'description: A new Dart package.\n'
          'version: 0.0.1\n'
          'environment:\n'
          '  sdk: ^3.10.0\n'
          'dev_dependencies:\n'
          '  lints: ^6.0.0\n'
          '  test: ^1.28.0\n',
    );
    writeFile(
      dir,
      'pubspec.lock',
      'packages:\n  lints:\n    version: "6.0.0"\n',
    );
    writeFile(
      dir,
      'analysis_options.yaml',
      'include: package:lints/recommended.yaml\n',
    );
    writeFile(
      dir,
      'lib/my_package.dart',
      'int addOne(int value) => value + 1;\n',
    );
    writeFile(dir, 'test/my_package_test.dart', 'void main() {}\n');
  }

  test(
    'initializes a configured Dart CLI project, runs Gazelle, and is a no-op '
    'on a second run',
    () async {
      createDartCliProject(tempRoot, withModule: true);
      final invoked = <List<String>>[];
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runDartInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
        rulesDartRepoName: '',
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
      expect(readFile(tempRoot, 'MODULE.bazel'), configuredModule());

      final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
      expect(buildBazel, contains('gazelle_binary('));
      expect(buildBazel, contains('name = "gazelle"'));
      expect(buildBazel, contains('dart_analysis_options('));
      expect(buildBazel, contains('"@pub_deps//:lints"'));
      expect(buildBazel, contains('dart_analysis_config('));
      expect(buildBazel, contains('dart_format(name = "format")'));
      expect(buildBazel, contains('exports_files(["pubspec.lock"])'));

      expect(readFile(tempRoot, '.bazelversion'), '9.3.0\n');
      expect(readFile(tempRoot, '.gitignore'), '/bazel-*\n');
      final String bazelrc = readFile(tempRoot, '.bazelrc');
      expect(
        bazelrc,
        contains('test --aspects=@rules_dart//dart:analyze.bzl%dart_analyze'),
      );
      expect(bazelrc, contains('test --output_groups=+dart_analyze'));
      expect(bazelrc, contains('test --output_groups=+dart_format'));
      expect(
        bazelrc,
        contains(
          'common --@rules_dart//dart:analysis_config=//:analysis_config',
        ),
      );
      expect(
        readFile(tempRoot, 'analysis_options.yaml'),
        contains('bazel-*/**'),
      );
      expect(out.toString(), contains('bazel test //...'));

      final String beforeBazelRc = readFile(tempRoot, '.bazelrc');
      final String beforeBuild = readFile(tempRoot, 'BUILD.bazel');
      final String beforeAnalysis = readFile(tempRoot, 'analysis_options.yaml');
      final String beforeModule = readFile(tempRoot, 'MODULE.bazel');
      final String beforeVersion = readFile(tempRoot, '.bazelversion');
      final String beforeGitignore = readFile(tempRoot, '.gitignore');

      final out2 = StringBuffer();
      final int code2 = await runDartInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out2,
        err: StringBuffer(),
        rulesDartRepoName: '',
        commandRunner:
            (
              String executable,
              List<String> arguments, {
              required String workingDirectory,
            }) {
              fail(
                'unexpected subprocess invocation on second run: $arguments',
              );
            },
      );
      expect(code2, 0);
      expect(out2.toString(), contains('Everything is already initialized.'));
      expect(out2.toString(), isNot(contains('Created ')));
      expect(out2.toString(), isNot(contains('Existing file left unchanged')));
      expect(readFile(tempRoot, '.bazelrc'), beforeBazelRc);
      expect(readFile(tempRoot, 'BUILD.bazel'), beforeBuild);
      expect(readFile(tempRoot, 'analysis_options.yaml'), beforeAnalysis);
      expect(readFile(tempRoot, 'MODULE.bazel'), beforeModule);
      expect(readFile(tempRoot, '.bazelversion'), beforeVersion);
      expect(readFile(tempRoot, '.gitignore'), beforeGitignore);
    },
  );

  test('creates MODULE.bazel and BUILD.bazel for a fresh server-shelf project '
      'and leaves its Dockerfile alone', () async {
    createDartCliProject(
      tempRoot,
      name: 'my_server',
      withLock: false,
      withDockerfile: true,
      analysisOptions: null,
    );
    const dockerfile = 'FROM dart:stable\nCOPY . .\n';
    writeFile(tempRoot, 'Dockerfile', dockerfile);
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runDartInit(
      <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
      out: out,
      err: err,
      rulesDartRepoName: '',
    );
    expect(code, 0, reason: err.toString());

    final String moduleBazel = readFile(tempRoot, 'MODULE.bazel');
    expect(moduleBazel, contains('module(name = "my_server")'));
    expect(moduleBazel, contains('bazel_dep(name = "ai_rules_dart"'));
    expect(moduleBazel, contains('bazel_dep(name = "gazelle"'));
    expect(moduleBazel, contains('dart.toolchain('));
    expect(moduleBazel, contains('pub.from_lock('));
    expect(moduleBazel, contains('lock = "//:pubspec.lock"'));
    expect(moduleBazel, contains('use_repo(pub, "pub_deps")'));

    final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
    expect(buildBazel, contains('gazelle_binary('));
    expect(buildBazel, contains('dart_analysis_options('));
    expect(buildBazel, contains('dart_format(name = "format")'));
    expect(readFile(tempRoot, 'analysis_options.yaml'), contains('bazel-*/**'));
    expect(readFile(tempRoot, 'Dockerfile'), dockerfile);
    expect(out.toString(), contains('bazel run @rules_dart//dart -- pub get'));
    expect(out.toString(), contains('bazel run //:gazelle'));
    expect(out.toString(), contains('bazel test //...'));
  });

  test('initializes a Dart package fixture', () async {
    createDartPackageProject(tempRoot);
    writeFile(tempRoot, 'MODULE.bazel', configuredModule());
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runDartInit(
      <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
      out: out,
      err: err,
      rulesDartRepoName: '',
    );
    expect(code, 0, reason: err.toString());
    final String buildBazel = readFile(tempRoot, 'BUILD.bazel');
    expect(buildBazel, contains('dart_analysis_options('));
    expect(buildBazel, contains('"@pub_deps//:lints"'));
    expect(buildBazel, contains('dart_format(name = "format")'));
    expect(
      readFile(tempRoot, '.bazelrc'),
      contains('test --output_groups=+dart_analyze'),
    );
    expect(
      out.toString(),
      contains('Existing file left unchanged: analysis_options.yaml'),
    );
  });

  test(
    'prints load lines and the hub directive for an existing BUILD.bazel',
    () async {
      createDartCliProject(tempRoot);
      writeFile(
        tempRoot,
        'MODULE.bazel',
        configuredModule().replaceAll('"pub_deps"', '"my_deps"'),
      );
      writeFile(
        tempRoot,
        'BUILD.bazel',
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
            '    gazelle = "gazelle_bin",\n'
            '    tags = ["manual"],\n'
            ')\n'
            '\n'
            'exports_files(["pubspec.lock"])\n',
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runDartInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
        rulesDartRepoName: '',
      );
      expect(code, 0, reason: err.toString());
      final printed = out.toString();
      expect(printed, contains('Existing file left unchanged: BUILD.bazel'));
      expect(
        printed,
        contains(
          'load("@rules_dart//dart:defs.bzl", '
          '"dart_analysis_options", "dart_analysis_config", "dart_format")',
        ),
      );
      expect(printed, contains('# gazelle:dart_pub_deps_repo my_deps'));
      expect(printed, contains('"@my_deps//:lints"'));
    },
  );

  test(
    'runs pub get with the canonical repository prefix when lock is missing',
    () async {
      createDartCliProject(tempRoot, withLock: false, withModule: true);
      final invoked = <List<String>>[];
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runDartInit(
        <String>['--cwd=${tempRoot.path}'],
        out: out,
        err: err,
        rulesDartRepoName: 'rules_dart',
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
      expect(invoked, hasLength(2));
      expect(
        invoked[0],
        equals(<String>[
          'bazel',
          'run',
          '@@rules_dart//dart',
          '--',
          'pub',
          'get',
        ]),
      );
      expect(invoked[1], equals(<String>['bazel', 'run', '//:gazelle']));
    },
  );

  test(
    'prints existing-file snippets beside a new MODULE.bazel template',
    () async {
      createDartCliProject(
        tempRoot,
        analysisOptions: 'include: package:lints/recommended.yaml\n',
      );
      writeFile(tempRoot, '.gitignore', '.dart_tool/\n');
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runDartInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
        rulesDartRepoName: '',
      );
      expect(code, 0, reason: err.toString());
      final printed = out.toString();
      expect(printed, contains('Add the ai_rules_dart archive_override block'));
      expect(
        printed,
        contains(
          '2. Apply the snippets above to: .gitignore, analysis_options.yaml',
        ),
      );
    },
  );

  test(
    '--dry-run writes nothing and prints diffs and Gazelle command',
    () async {
      createDartCliProject(tempRoot, withModule: true);
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runDartInit(
        <String>['--cwd=${tempRoot.path}', '--dry-run'],
        out: out,
        err: err,
        rulesDartRepoName: '',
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
      expect(File(p.join(tempRoot.path, 'BUILD.bazel')).existsSync(), isFalse);
      expect(File(p.join(tempRoot.path, '.bazelrc')).existsSync(), isFalse);
      expect(
        File(p.join(tempRoot.path, '.bazelversion')).existsSync(),
        isFalse,
      );
      expect(File(p.join(tempRoot.path, '.gitignore')).existsSync(), isFalse);
      expect(out.toString(), contains('--- /dev/null'));
      expect(out.toString(), contains('+++ b/BUILD.bazel'));
      expect(
        out.toString().split('\n'),
        contains('Would run: bazel run //:gazelle'),
      );
      expect(out.toString(), contains('bazel test //...'));
    },
  );

  test('parses pubspec plugin, FFI plugin, and module metadata', () {
    final PubspecInfo module = parsePubspecContent(
      'name: my_module\n'
          'flutter:\n'
          '  module:\n'
          '    androidPackage: dev.example.my_module\n',
      'pubspec.yaml',
    );
    expect(module.isFlutterModule, isTrue);

    final PubspecInfo plugin = parsePubspecContent(
      'name: my_plugin\n'
          'dependencies:\n'
          '  flutter:\n'
          '    sdk: flutter\n'
          'flutter:\n'
          '  plugin:\n'
          '    platforms:\n'
          '      android:\n'
          '        package: dev.example.my_plugin\n'
          '        pluginClass: MyPlugin\n'
          '      web:\n'
          '        pluginClass: MyPluginWeb\n'
          '        fileName: my_plugin_web.dart\n',
      'pubspec.yaml',
    );
    expect(plugin.flutterPlugin.present, isTrue);
    expect(plugin.flutterPlugin.hasFfiPlugin, isFalse);
    expect(plugin.flutterPlugin.platformNames, <String>['android', 'web']);
    expect(
      plugin.flutterPlugin.platforms['android']!['package'],
      'dev.example.my_plugin',
    );

    final PubspecInfo ffi = parsePubspecContent(
      'name: my_ffi\n'
          'flutter:\n'
          '  plugin:\n'
          '    platforms:\n'
          '      linux:\n'
          '        ffiPlugin: true\n',
      'pubspec.yaml',
    );
    expect(ffi.flutterPlugin.present, isTrue);
    expect(ffi.flutterPlugin.hasFfiPlugin, isTrue);
  });
}
