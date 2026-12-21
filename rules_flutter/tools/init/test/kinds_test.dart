import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/init.dart';
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:test/test.dart';

void main() {
  late Directory tempRoot;

  setUp(() {
    tempRoot = Directory.systemTemp.createTempSync('rules_flutter_init_kinds_');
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

  void writePackageProject(Directory dir, {bool withTests = true}) {
    writeFile(
      dir,
      'pubspec.yaml',
      'name: my_package\n'
          'description: A new Flutter package project.\n'
          'version: 0.0.1\n'
          'environment:\n'
          '  sdk: ^3.13.0\n'
          '  flutter: ">=1.17.0"\n'
          'dependencies:\n'
          '  flutter:\n'
          '    sdk: flutter\n'
          'dev_dependencies:\n'
          '  flutter_test:\n'
          '    sdk: flutter\n'
          '  flutter_lints: ^6.0.0\n'
          'flutter:\n',
    );
    writeFile(dir, 'pubspec.lock', 'packages:\n  flutter:\n    source: sdk\n');
    writeFile(
      dir,
      'analysis_options.yaml',
      'include: package:flutter_lints/flutter.yaml\n',
    );
    writeFile(dir, 'lib/my_package.dart', 'library;\n');
    if (withTests) {
      writeFile(dir, 'test/my_package_test.dart', 'void main() {}\n');
    }
  }

  void writePluginProject(
    Directory dir, {
    bool withExample = true,
    bool withFfi = false,
    bool withAndroid = false,
    bool withTests = true,
  }) {
    writeFile(
      dir,
      'pubspec.yaml',
      'name: my_plugin\n'
          'description: A new Flutter plugin project.\n'
          'version: 0.0.1\n'
          'environment:\n'
          '  sdk: ^3.13.0\n'
          '  flutter: ">=3.3.0"\n'
          'dependencies:\n'
          '  flutter:\n'
          '    sdk: flutter\n'
          '  plugin_platform_interface: ^2.0.2\n'
          'dev_dependencies:\n'
          '  flutter_test:\n'
          '    sdk: flutter\n'
          '  flutter_lints: ^6.0.0\n'
          'flutter:\n'
          '  plugin:\n'
          '    platforms:\n'
          '      android:\n'
          '        package: com.example.my_plugin\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPlugin'}\n'
          '      ios:\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPlugin'}\n'
          '      linux:\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPlugin'}\n'
          '      macos:\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPlugin'}\n'
          '      web:\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPluginWeb'}\n'
          '      windows:\n'
          '        ${withFfi ? 'ffiPlugin: true' : 'pluginClass: MyPluginCApi'}\n',
    );
    writeFile(dir, 'pubspec.lock', 'packages:\n  flutter:\n    source: sdk\n');
    writeFile(
      dir,
      'analysis_options.yaml',
      'include: package:flutter_lints/flutter.yaml\n'
          '\n'
          'analyzer:\n'
          '  exclude:\n'
          '    - "bazel-*/**"\n',
    );
    writeFile(dir, 'lib/my_plugin.dart', 'library;\n');
    if (withTests) {
      writeFile(dir, 'test/my_plugin_test.dart', 'void main() {}\n');
    }
    if (withFfi) {
      writeFile(
        dir,
        'src/my_plugin.c',
        'int sum(int a, int b) { return a + b; }\n',
      );
      writeFile(dir, 'src/my_plugin.h', 'int sum(int a, int b);\n');
      writeFile(
        dir,
        'src/CMakeLists.txt',
        'add_library(my_plugin SHARED my_plugin.c)\n',
      );
    } else {
      writeFile(dir, 'linux/my_plugin.cc', '// linux plugin\n');
      writeFile(dir, 'linux/include/my_plugin/my_plugin.h', '// header\n');
    }
    if (withAndroid) {
      writeFile(dir, 'android/build.gradle', '// plugin android\n');
    }
    if (withExample) {
      writeFile(
        dir,
        'example/pubspec.yaml',
        'name: my_plugin_example\n'
            'publish_to: none\n'
            'environment:\n'
            '  sdk: ^3.13.0\n'
            'dependencies:\n'
            '  flutter:\n'
            '    sdk: flutter\n'
            '  my_plugin:\n'
            '    path: ../\n'
            '  cupertino_icons: ^1.0.8\n'
            'dev_dependencies:\n'
            '  flutter_test:\n'
            '    sdk: flutter\n'
            '  flutter_lints: ^6.0.0\n',
      );
      writeFile(
        dir,
        'example/pubspec.lock',
        'packages:\n'
            '  cupertino_icons:\n'
            '    source: hosted\n'
            '  flutter:\n'
            '    source: sdk\n'
            '  my_plugin:\n'
            '    source: path\n',
      );
      writeFile(dir, 'example/lib/main.dart', 'void main() {}\n');
      writeFile(dir, 'example/test/widget_test.dart', 'void main() {}\n');
      writeFile(
        dir,
        'example/linux/CMakeLists.txt',
        'set(BINARY_NAME "my_plugin_example")\n'
            'set(APPLICATION_ID "com.example.my_plugin_example")\n',
      );
      if (withAndroid) {
        writeFile(
          dir,
          'example/android/app/build.gradle.kts',
          'android {\n'
              '    defaultConfig {\n'
              '        applicationId = "com.example.my_plugin_example"\n'
              '    }\n'
              '}\n',
        );
      }
    }
  }

  test(
    'prints bazel build //... when package, plugin, or FFI plugin has no test files',
    () async {
      final packageDir = Directory(p.join(tempRoot.path, 'package_project'))
        ..createSync();
      writePackageProject(packageDir, withTests: false);
      final pluginDir = Directory(p.join(tempRoot.path, 'plugin_project'))
        ..createSync();
      writePluginProject(pluginDir, withTests: false);
      final ffiDir = Directory(p.join(tempRoot.path, 'ffi_project'))
        ..createSync();
      writePluginProject(ffiDir, withFfi: true, withTests: false);

      for (final dir in <Directory>[packageDir, pluginDir, ffiDir]) {
        final out = StringBuffer();
        final err = StringBuffer();
        final int code = await runInit(
          <String>['--cwd=${dir.path}', '--no-gazelle'],
          out: out,
          err: err,
        );
        expect(code, 0, reason: '${dir.path}: $err');
        expect(
          out.toString(),
          contains('bazel build //...'),
          reason: dir.path,
        );
        expect(
          out.toString(),
          isNot(contains('bazel test //...')),
          reason: dir.path,
        );
      }
    },
  );

  test(
    'initializes a Flutter package with a flutter_library and tests',
    () async {
      writePackageProject(tempRoot);
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      expect(inspectProject(tempRoot.path).kind, FlutterProjectKind.package);
      final String build = readFile(tempRoot, 'BUILD.bazel');
      expect(build, contains('flutter_library('));
      expect(build, contains('name = "my_package"'));
      expect(build, contains('flutter_test('));
      expect(build, contains('name = "my_package_test"'));
      expect(build, contains('main = "test/my_package_test.dart"'));
      expect(build, contains('"@deps//:flutter"'));
      expect(build, contains('"@deps//:flutter_test"'));
      expect(build, isNot(contains('flutter_application(')));
    },
  );

  test(
    'initializes a plugin with example app using the flutter_plugin',
    () async {
      writePluginProject(tempRoot);
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      final ProjectLayout layout = inspectProject(tempRoot.path);
      expect(layout.kind, FlutterProjectKind.plugin);
      expect(layout.exampleLayout, isNotNull);

      final String build = readFile(tempRoot, 'BUILD.bazel');
      expect(build, contains('flutter_plugin('));
      expect(build, contains('name = "my_plugin"'));
      expect(build, contains('plugin_platforms_json = '));
      expect(build, contains('plugin_class = "MyPlugin"'));
      expect(build, contains('android_package = "com.example.my_plugin"'));
      expect(build, contains('flutter_linux_plugin_library('));
      expect(build, contains('linux_libs = [":my_plugin_linux_plugin"]'));
      expect(build, contains('flutter_test('));
      expect(build, contains('name = "my_plugin_test"'));

      expect(
        File(p.join(tempRoot.path, 'example', 'BUILD.bazel')).existsSync(),
        isFalse,
      );
      expect(
        readFile(tempRoot, '.bazelignore'),
        '# The example app is not built until '
        'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501\n'
        'example\n',
      );
      final String module = readFile(tempRoot, 'MODULE.bazel');
      expect(module, isNot(contains('example_deps')));
      expect(module, isNot(contains('//example:pubspec.lock')));
      expect(out.toString(), isNot(contains('bazel build //example:')));

      // Second run changes nothing.
      final String beforeRoot = readFile(tempRoot, 'BUILD.bazel');
      final String beforeModule = readFile(tempRoot, 'MODULE.bazel');
      final out2 = StringBuffer();
      final int code2 = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out2,
        err: StringBuffer(),
      );
      expect(code2, 0);
      expect(out2.toString(), contains('Everything is already initialized.'));
      expect(out2.toString(), isNot(contains('Created ')));
      expect(out2.toString(), isNot(contains('Existing file left unchanged')));
      expect(readFile(tempRoot, 'BUILD.bazel'), beforeRoot);
      expect(readFile(tempRoot, 'MODULE.bazel'), beforeModule);
      expect(
        File(p.join(tempRoot.path, 'example', 'BUILD.bazel')).existsSync(),
        isFalse,
      );
    },
  );

  test('prints a note that the plugin example app is not wired yet', () async {
    for (final withFfi in <bool>[false, true]) {
      final Directory dir = Directory.systemTemp.createTempSync(
        'rules_flutter_init_note_',
      );
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      writePluginProject(dir, withFfi: withFfi);
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${dir.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      final printed = out.toString();
      expect(
        RegExp('example app is not wired yet').allMatches(printed).length,
        1,
      );
      expect(
        printed,
        contains(
          'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501',
        ),
      );
      expect(
        File(p.join(dir.path, 'example', 'BUILD.bazel')).existsSync(),
        isFalse,
      );
      expect(
        readFile(dir, '.bazelignore'),
        '# The example app is not built until '
        'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1501\n'
        'example\n',
      );
    }
  });

  test(
    'initializes a plugin without example and writes no example BUILD',
    () async {
      writePluginProject(tempRoot, withExample: false);
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      final String build = readFile(tempRoot, 'BUILD.bazel');
      expect(build, contains('flutter_plugin('));
      expect(
        File(p.join(tempRoot.path, 'example', 'BUILD.bazel')).existsSync(),
        isFalse,
      );
    },
  );

  test('initializes an FFI plugin with a TODO naming src/', () async {
    writePluginProject(tempRoot, withExample: false, withFfi: true);
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runInit(
      <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
      out: out,
      err: err,
    );
    expect(code, 0, reason: err.toString());
    final ProjectLayout layout = inspectProject(tempRoot.path);
    expect(layout.kind, FlutterProjectKind.ffiPlugin);
    final String build = readFile(tempRoot, 'BUILD.bazel');
    expect(build, contains('flutter_plugin('));
    expect(build, contains('ffiPlugin'));
    expect(build, contains('TODO'));
    expect(build, contains('src/'));
    expect(build, isNot(contains('flutter_linux_plugin_library(')));
    expect(out.toString(), contains('src/'));
  });

  test(
    'prints the missing example folder in an existing .bazelignore',
    () async {
      writePluginProject(tempRoot, withAndroid: true);
      writeFile(
        tempRoot,
        '.bazelignore',
        'example/linux/flutter/ephemeral\n',
      );
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await runInit(
        <String>['--cwd=${tempRoot.path}', '--no-gazelle'],
        out: out,
        err: err,
      );
      expect(code, 0, reason: err.toString());
      expect(
        readFile(tempRoot, '.bazelignore'),
        'example/linux/flutter/ephemeral\n',
      );
      expect(
        out.toString(),
        contains('Existing file left unchanged: .bazelignore'),
      );
      expect(
        out.toString(),
        contains('Add to .bazelignore:\n---\nexample\n---'),
      );
      expect(
        out.toString(),
        isNot(contains('example/windows/flutter/ephemeral')),
      );
      expect(out.toString(), isNot(contains('example/build')));
      expect(out.toString(), isNot(contains('example/.dart_tool')));
      expect(
        out.toString(),
        isNot(
          contains(
            'Add to .bazelignore:\n---\nexample/linux/flutter/ephemeral\n',
          ),
        ),
      );
    },
  );

  test(
    'changes nothing on a second run for a package in a subfolder',
    () async {
      final packageDir = Directory(p.join(tempRoot.path, 'pkg'))..createSync();
      writePackageProject(packageDir);
      writeFile(
        packageDir,
        'analysis_options.yaml',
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
            'flutter.pub(name = "deps", lock = "//pkg:pubspec.lock")\n'
            'use_repo(flutter, "deps", "flutter_toolchains")\n'
            'register_toolchains("@flutter_toolchains//:all")\n',
      );

      final out1 = StringBuffer();
      final err1 = StringBuffer();
      final int code1 = await runInit(
        <String>['--cwd=${packageDir.path}', '--no-gazelle'],
        out: out1,
        err: err1,
      );
      expect(code1, 0, reason: err1.toString());
      final String beforeBuild = readFile(packageDir, 'BUILD.bazel');
      expect(beforeBuild, contains('flutter_library('));
      expect(beforeBuild, contains('flutter_test('));

      final out2 = StringBuffer();
      final int code2 = await runInit(
        <String>['--cwd=${packageDir.path}', '--no-gazelle'],
        out: out2,
        err: StringBuffer(),
      );
      expect(code2, 0);
      expect(out2.toString(), contains('Everything is already initialized.'));
      expect(out2.toString(), isNot(contains('Existing file left unchanged')));
      expect(readFile(packageDir, 'BUILD.bazel'), beforeBuild);
    },
  );

  test('refuses a flutter create -t module project with links', () async {
    writeFile(
      tempRoot,
      'pubspec.yaml',
      'name: my_module\n'
          'version: 1.0.0+1\n'
          'environment:\n'
          '  sdk: ^3.13.0\n'
          'dependencies:\n'
          '  flutter:\n'
          '    sdk: flutter\n'
          'flutter:\n'
          '  module:\n'
          '    androidX: true\n'
          '    androidPackage: com.example.my_module\n',
    );
    writeFile(tempRoot, 'lib/main.dart', 'void main() {}\n');
    final out = StringBuffer();
    final err = StringBuffer();
    final int code = await runInit(
      <String>['--cwd=${tempRoot.path}'],
      out: out,
      err: err,
    );
    expect(code, 1);
    expect(err.toString(), contains('flutter_ios_xcframeworks'));
    expect(err.toString(), contains('AAR'));
    expect(err.toString(), contains('flutter_android_aar'));
    expect(
      err.toString(),
      contains('android-library-aar-for-a-native-host-app'),
    );
    expect(File(p.join(tempRoot.path, 'MODULE.bazel')).existsSync(), isFalse);
    expect(File(p.join(tempRoot.path, 'BUILD.bazel')).existsSync(), isFalse);
  });
}
