// Runs the Gazelle binary (with the Dart language) over small workspaces it
// builds in temp directories and checks the BUILD files it writes.
//
// Arguments: the gazelle binary's runfiles path, then the runfiles paths of
// the sample sources copied into the first workspace.
import 'dart:io';

import 'package:runfiles/runfiles.dart';

late final String gazelleBin;
var failed = false;

void fail(String message) {
  stdout.writeln('FAIL: $message');
  failed = true;
}

/// A throwaway repository root.
class Workspace {
  Workspace() : root = Directory.systemTemp.createTempSync('gazelle_e2e_');

  final Directory root;

  String path(String rel) => '${root.path}/$rel';

  void write(String rel, String content) {
    final file = File(path(rel));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  String read(String rel) => File(path(rel)).readAsStringSync();

  bool exists(String rel) => File(path(rel)).existsSync();

  /// `WORKSPACE` and an empty root `BUILD.bazel`, the markers Gazelle needs.
  void markRoot({String build = ''}) {
    write('WORKSPACE', '');
    write('BUILD.bazel', build);
  }

  /// Runs Gazelle on [target] (a path relative to the root; the root when
  /// omitted), with any [extra] flags before it. Fails unless it exits with
  /// [exitCode]. Returns what Gazelle printed on stderr.
  String gazelle({
    String target = '',
    List<String> extra = const [],
    int exitCode = 0,
  }) {
    final result = Process.runSync(gazelleBin, [
      '-lang',
      'dart',
      '-repo_root',
      root.path,
      ...extra,
      target.isEmpty ? root.path : path(target),
    ]);
    if (result.exitCode != exitCode) {
      fail(
        'gazelle exited ${result.exitCode}\n${result.stdout}${result.stderr}',
      );
    }
    return '${result.stderr}';
  }

  /// The BUILD files below [dir], relative to the root with `/` (Windows
  /// lists them with `\`), sorted.
  List<String> buildFiles(String dir) => [
    for (final e in Directory(path(dir)).listSync(recursive: true))
      if (e is File && e.uri.pathSegments.last == 'BUILD.bazel')
        e.path.substring(root.path.length + 1).replaceAll(r'\', '/'),
  ]..sort();

  void check(String file, String pattern, String desc) {
    final content = read(file);
    if (content.contains(pattern)) {
      stdout.writeln('PASS: $file contains $desc');
    } else {
      fail(
        '$file missing $desc\n  Contents:\n'
        '${content.split('\n').map((l) => '    $l').join('\n')}',
      );
    }
  }

  void checkAbsent(String file, String pattern, String desc) {
    if (read(file).contains(pattern)) {
      fail('$file: $desc');
    } else {
      stdout.writeln('PASS: $desc');
    }
  }

  void dispose() => root.deleteSync(recursive: true);
}

void main(List<String> args) {
  final runfiles = Runfiles.create();
  gazelleBin = runfiles.rlocation(args[0]);
  final samples = args.skip(1).toList();

  // ---- Basic generation from the sample sources -------------------------
  var w = Workspace();
  for (final rlocation in samples) {
    // `_main/lib/greeter.dart` -> `lib/greeter.dart`.
    final rel = rlocation.substring(rlocation.indexOf('/') + 1);
    w.write(rel, File(runfiles.rlocation(rlocation)).readAsStringSync());
  }
  w.markRoot();
  w.gazelle();

  w.check('lib/BUILD.bazel', 'dart_library', 'dart_library rule');
  for (final src in [
    'greeter.dart',
    'platform_client.dart',
    'stub.dart',
    'io_impl.dart',
    'web_impl.dart',
  ]) {
    w.check('lib/BUILD.bazel', src, '$src in srcs');
  }
  w.check('bin/BUILD.bazel', 'dart_binary', 'dart_binary rule');
  w.check('bin/BUILD.bazel', 'hello.dart', 'hello.dart as main');
  w.check('bin/BUILD.bazel', 'show_import', 'show_import rule (show modifier)');
  w.check(
    'bin/BUILD.bazel',
    'deferred_import',
    'deferred_import rule (deferred modifier)',
  );
  w.check('bin/BUILD.bazel', '//lib', '//lib dep for modifier imports');
  w.check('test/BUILD.bazel', 'dart_test', 'dart_test rule');
  w.check('test/BUILD.bazel', 'greeter_test.dart', 'greeter_test.dart as main');
  w.dispose();
  if (failed) {
    stdout.writeln('SOME TESTS FAILED');
    exit(1);
  }
  stdout.writeln('--- Basic tests passed ---');

  // ---- dart_pub_deps_repo directive -------------------------------------
  w = Workspace();
  w.write('WORKSPACE', '');
  w.write('BUILD.bazel', '# gazelle:dart_pub_deps_repo pub_deps\n');
  w.write('lib/app.dart', '''
import 'package:shelf/shelf.dart';
import 'package:path/path.dart';
void main() {}
''');
  w.write('lib/BUILD.bazel', '');
  w.gazelle();
  w.check('lib/BUILD.bazel', '@pub_deps//:shelf', '@pub_deps//:shelf dep');
  w.check('lib/BUILD.bazel', '@pub_deps//:path', '@pub_deps//:path dep');
  w.dispose();

  // ---- dart_package_name directive emits package_name -------------------
  w = Workspace();
  w.markRoot();
  w.write('lib/BUILD.bazel', '# gazelle:dart_package_name my_app\n');
  w.write('lib/app.dart', "String hello() => 'hello';\n");
  w.gazelle();
  w.check('lib/BUILD.bazel', 'name = "my_app"', 'name = my_app');
  w.check(
    'lib/BUILD.bazel',
    'package_name = "my_app"',
    'package_name = my_app',
  );
  w.dispose();

  // ---- pubspec.yaml auto-detection of the package name ------------------
  w = Workspace();
  w.markRoot();
  w.write('pubspec.yaml', 'name: my_server\n');
  w.write('lib/app.dart', "String greet() => 'hi';\n");
  w.gazelle();
  w.check('BUILD.bazel', 'name = "my_server"', 'name = my_server');
  w.check(
    'BUILD.bazel',
    'package_name = "my_server"',
    'package_name = my_server',
  );
  w.dispose();

  // ---- one BUILD file per Dart package ----------------------------------
  // All rules of a package go beside its pubspec.yaml: one dart_library for
  // all of lib/, a binary per file of bin/ and per file of tool/ or example/
  // with a main(), a test per test/**_test.dart. web/ gets no rule, and a
  // nested package has its own BUILD file.
  w = Workspace();
  w.markRoot();
  w.write('app/pubspec.yaml', 'name: my_app\n');
  w.write(
    'app/lib/a.dart',
    "import 'src/models/b.dart';\nString a() => b();\n",
  );
  w.write('app/lib/src/models/b.dart', "String b() => 'b';\n");
  w.write(
    'app/bin/tool.dart',
    "import 'package:my_app/a.dart';\nvoid main() => print(a());\n",
  );
  w.write(
    'app/test/sub/c_test.dart',
    "import 'package:my_app/a.dart';\nvoid main() => a();\n",
  );
  w.write('app/web/main.dart', 'void main() {}\n');
  w.write('app/tool/gen.dart', 'void main(List<String> args) {}\n');
  w.write('app/tool/util.dart', 'int util() => 1;\n');
  w.write('app/example/example.dart', 'void main() {}\n');
  w.write('app/test/fixture/pubspec.yaml', 'name: fixture\n');
  w.write('app/test/fixture/lib/f.dart', 'int f() => 1;\n');
  w.gazelle();
  final appFiles = w.buildFiles('app');
  if (appFiles.join(' ') == 'app/BUILD.bazel app/test/fixture/BUILD.bazel') {
    stdout.writeln('PASS: one BUILD file per Dart package');
  } else {
    fail('BUILD files of app/: $appFiles');
  }
  w.check(
    'app/BUILD.bazel',
    '"lib/a.dart",\n        "lib/src/models/b.dart",',
    'one library for all of lib/',
  );
  w.check('app/BUILD.bazel', 'main = "bin/tool.dart"', 'binary of app/bin');
  w.check('app/BUILD.bazel', 'name = "sub/c_test"', 'test of test/sub/');
  w.check('app/BUILD.bazel', 'main = "tool/gen.dart"', 'binary of tool/');
  w.check(
    'app/BUILD.bazel',
    'main = "example/example.dart"',
    'binary of example/',
  );
  for (final absent in ['web/', 'tool/util.dart', 'fixture']) {
    w.checkAbsent('app/BUILD.bazel', absent, 'app/BUILD.bazel names $absent');
  }
  w.check(
    'app/test/fixture/BUILD.bazel',
    'srcs = ["lib/f.dart"]',
    "the nested package's own library",
  );
  final firstApp = w.read('app/BUILD.bazel');
  w.gazelle();
  if (w.read('app/BUILD.bazel') == firstApp) {
    stdout.writeln('PASS: second run on a package is a no-op');
  } else {
    fail('second run changed app/BUILD.bazel');
  }
  // A BUILD file with Dart rules left from the per-directory layout stops
  // the run: Gazelle writes no file, exits 1, and names both fixes.
  const oldBuild = '''
load("@rules_dart//dart:defs.bzl", "dart_library")

dart_library(
    name = "my_app",
    package_name = "my_app",
    srcs = ["b.dart"],
)
''';
  w.write('app/lib/src/models/BUILD.bazel', oldBuild);
  File(w.path('app/BUILD.bazel')).deleteSync();
  final stderr = w.gazelle(exitCode: 1);
  for (final part in [
    'rm app/lib/src/models/BUILD.bazel',
    '# gazelle:dart_per_directory',
  ]) {
    if (stderr.contains(part)) {
      stdout.writeln('PASS: the message names $part');
    } else {
      fail('the message does not name $part:\n$stderr');
    }
  }
  if (w.exists('app/BUILD.bazel') ||
      w.read('app/lib/src/models/BUILD.bazel') != oldBuild) {
    fail('Gazelle wrote a file although it stopped');
  } else {
    stdout.writeln('PASS: nothing written when old BUILD files stop the run');
  }
  // The directive keeps the old layout: the run succeeds.
  w.write('app/BUILD.bazel', '# gazelle:dart_per_directory\n');
  w.gazelle();
  w.check(
    'app/lib/src/models/BUILD.bazel',
    'dart_library(',
    'old layout kept with dart_per_directory',
  );
  w.dispose();

  // ---- gazelle:resolve directive override -------------------------------
  w = Workspace();
  w.write('WORKSPACE', '');
  w.write(
    'BUILD.bazel',
    '# gazelle:resolve dart shelf //third_party:shelf_custom\n',
  );
  w.write('lib/app.dart', '''
import 'package:shelf/shelf.dart';
import 'package:path/path.dart';
void main() {}
''');
  w.write('lib/BUILD.bazel', '');
  w.gazelle();
  w.check(
    'lib/BUILD.bazel',
    '//third_party:shelf_custom',
    'gazelle:resolve override for shelf',
  );
  w.check('lib/BUILD.bazel', '@path', 'default resolution for path');
  w.dispose();

  // ---- annotated sources get a plain dart_library -----------------------
  // Codegen belongs to `dart_build_runner`, which Gazelle does not emit: an
  // annotated source is an ordinary library source, with no codegen rule, no
  // per-builder macro and no load from `dart/ext` beside it.
  w = Workspace();
  w.markRoot(build: '# gazelle:dart_pub_deps_repo pub_deps\n');
  w.write('pubspec.yaml', 'name: my_models\nenvironment:\n  sdk: ^3.11.0\n');
  w.write('lib/user.dart', '''
import 'package:json_annotation/json_annotation.dart';
part 'user.g.dart';
@JsonSerializable()
class User {
  User({required this.id, required this.name});
  final int id;
  final String name;
}
''');
  w.gazelle();
  w.check('BUILD.bazel', 'dart_library(', 'dart_library for annotated source');
  w.check('BUILD.bazel', '"lib/user.dart"', 'annotated source in srcs');
  w.check(
    'BUILD.bazel',
    '@pub_deps//:json_annotation',
    'annotation package resolved as a dep',
  );
  for (final emitted in [
    'dart_codegen',
    'dart_aggregate_codegen',
    'json_serializable_library',
    'dart/ext/',
  ]) {
    w.checkAbsent('BUILD.bazel', emitted, 'annotated source emitted $emitted');
  }
  w.dispose();

  // ---- code generation: one dart_build_runner in the package's BUILD ----
  // The builder facts a pub hub writes (`@<hub>//build_runner:builders.json`),
  // cut to source_gen's combining builder and mockito.
  w = Workspace();
  w.markRoot(build: '# gazelle:dart_pub_deps_repo pub_deps\n');
  w.write('facts.json', '''
{"version": 1, "builders": [
  {"key": "mockito:mockBuilder", "package": "mockito", "auto_apply": "dependents",
   "build_to": "source", "build_extensions": {".dart": [".mocks.dart"]},
   "applies_builders": [], "required_inputs": [], "runs_before": [],
   "is_optional": false, "generate_for": {"include": ["test/**"], "exclude": null}},
  {"key": "source_gen:combining_builder", "package": "source_gen", "auto_apply": "none",
   "build_to": "source", "build_extensions": {".dart": [".g.dart"]},
   "applies_builders": [], "required_inputs": [".g.part"], "runs_before": [],
   "is_optional": false, "generate_for": null}
]}
''');
  w.write('pkg/pubspec.yaml', 'name: pkg\n');
  w.write('pkg/lib/src/user.dart', '''
import 'package:json_annotation/json_annotation.dart';
part 'user.g.dart';
''');
  w.write('pkg/test/user_test.dart', '''
import 'package:pkg/src/user.dart';
import 'user_test.mocks.dart';
''');
  final facts = ['-dart_build_runner_facts=facts.json'];
  w.gazelle(extra: facts);
  for (final dir in ['pkg/lib', 'pkg/lib/src', 'pkg/test']) {
    if (w.exists('$dir/BUILD.bazel')) {
      fail(
        '$dir/BUILD.bazel written: the package\'s rules belong next to its pubspec',
      );
    } else {
      stdout.writeln('PASS: no $dir/BUILD.bazel');
    }
  }
  w.check('pkg/BUILD.bazel', 'dart_build_runner(', 'dart_build_runner');
  w.check(
    'pkg/BUILD.bazel',
    '":lib/src/user.g.dart"',
    'generated part in srcs',
  );
  w.check(
    'pkg/BUILD.bazel',
    '":test/user_test.mocks.dart"',
    'generated mocks in the test',
  );
  final firstPkg = w.read('pkg/BUILD.bazel');
  w.gazelle(extra: facts);
  if (w.read('pkg/BUILD.bazel') == firstPkg) {
    stdout.writeln('PASS: second code generation run is a no-op');
  } else {
    fail('second run changed pkg/BUILD.bazel');
  }
  // Switched off: the package's rules, and no dart_build_runner.
  w.write('pkg/BUILD.bazel', '# gazelle:dart_build_runner off\n');
  w.gazelle(extra: facts);
  w.check('pkg/BUILD.bazel', '"lib/src/user.dart"', "the package's library");
  if (w.exists('pkg/lib/src/BUILD.bazel')) {
    fail('pkg/lib/src/BUILD.bazel written with generation off');
  } else {
    stdout.writeln('PASS: no pkg/lib/src/BUILD.bazel with generation off');
  }
  w.checkAbsent(
    'pkg/BUILD.bazel',
    'dart_build_runner(',
    'dart_build_runner written with generation off',
  );
  w.dispose();

  // ---- analysis options: per-directory targets and the root config ------
  w = Workspace();
  w.markRoot();
  w.write('analysis_options.yaml', 'linter: {rules: {}}\n');
  w.write(
    'tools/analysis_options.yaml',
    'include: package:very_good_analysis/analysis_options.yaml\n',
  );
  w.gazelle();

  w.check(
    'BUILD.bazel',
    'dart_analysis_options(',
    'root dart_analysis_options',
  );
  w.check(
    'tools/BUILD.bazel',
    'name = "analysis_options"',
    'nested options target',
  );
  w.check(
    'tools/BUILD.bazel',
    '"@very_good_analysis"',
    'package: include resolved into deps',
  );
  w.check('BUILD.bazel', 'dart_analysis_config(', 'dart_analysis_config');
  w.check('BUILD.bazel', '":analysis_options",', 'root options listed');
  w.check(
    'BUILD.bazel',
    '"//tools:analysis_options",',
    'nested options listed',
  );

  // A second full run changes nothing (what `gazelle -mode=diff` checks in CI).
  final firstRoot = w.read('BUILD.bazel');
  final firstTools = w.read('tools/BUILD.bazel');
  w.gazelle();
  if (w.read('BUILD.bazel') == firstRoot &&
      w.read('tools/BUILD.bazel') == firstTools) {
    stdout.writeln('PASS: second run is a no-op');
  } else {
    fail('second run changed the BUILD files');
  }

  // Partial runs never drop entries they did not visit, and list nothing
  // outside what they visit.
  w.write('extra/analysis_options.yaml', 'linter: {rules: {}}\n');
  w.gazelle(target: 'tools');
  w.check(
    'BUILD.bazel',
    '"//tools:analysis_options",',
    'nested entry kept by a run on tools/',
  );
  w.gazelle(extra: ['-r=false']);
  w.check(
    'BUILD.bazel',
    '"//tools:analysis_options",',
    'nested entry kept by a root-only run',
  );
  w.checkAbsent(
    'BUILD.bazel',
    '//extra',
    'a run that did not visit extra/ listed it',
  );
  w.gazelle();
  w.check(
    'BUILD.bazel',
    '"//extra:analysis_options",',
    'new directory listed by a full run',
  );

  File(w.path('extra/analysis_options.yaml')).deleteSync();
  w.gazelle();
  w.checkAbsent(
    'BUILD.bazel',
    '//extra',
    'a full run kept the entry of a deleted analysis_options.yaml',
  );

  // Removing every yaml never deletes the config: `.bazelrc` files name it.
  File(w.path('analysis_options.yaml')).deleteSync();
  File(w.path('tools/analysis_options.yaml')).deleteSync();
  w.gazelle();
  w.check(
    'BUILD.bazel',
    'dart_analysis_config(',
    'dart_analysis_config kept with nothing to list',
  );
  w.checkAbsent(
    'BUILD.bazel',
    ':analysis_options',
    'the empty config still lists a removed options target',
  );
  w.dispose();

  runFlutterTests();

  if (failed) {
    stdout.writeln('SOME TESTS FAILED');
    exit(1);
  }
  stdout.writeln('All Gazelle e2e tests passed');
}

/// Tests `# gazelle:dart_flutter_rules on`: flutter_library & flutter_test
/// emission, apparent repo name for rules_flutter, flutter.pub hub resolution,
/// l10n.yaml exclusion, dart_library <-> flutter_library and dart_test <->
/// flutter_test transitions (and `# keep` guard), `# gazelle:dart_test_kind`,
/// `integration_test/` notice, idempotency with custom attributes,
/// dart_build_runner codegen, and second-run new pub imports.
void runFlutterTests() {
  // ---- Whole-package Flutter + pure Dart + apparent repo + l10n ----------
  final w = Workspace();
  w.write('MODULE.bazel', '''
module(name = "flutter_gazelle_e2e")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "my_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
flutter = use_extension("@my_flutter//flutter:extensions.bzl", "flutter")
flutter.pub(name = "deps", lock = "//:pubspec.lock")
use_repo(flutter, "deps")
pub = use_extension("@rules_dart//dart/pub:extensions.bzl", "pub")
pub.from_lock(name = "build_deps", lock = "//:pubspec.lock")
use_repo(pub, "build_deps")
''');
  w.write('BUILD.bazel', '# gazelle:dart_flutter_rules on\n');

  // Flutter app transitioning from dart_library -> flutter_library and
  // dart_test -> flutter_test, with l10n, shared test helper, and integration_test/.
  w.write('app/pubspec.yaml', '''
name: my_app
dependencies:
  flutter:
    sdk: flutter
  flutter_localizations:
    sdk: flutter
''');
  w.write('app/l10n.yaml', '''
arb-dir: lib/l10n
template-arb-file: app_en.arb
output-localization-file: app_localizations.dart
''');
  w.write('app/lib/l10n/app_en.arb', '{"@@locale": "en"}');
  w.write(
    'app/lib/l10n/app_localizations.dart',
    "import 'package:intl/intl.dart';\n",
  );
  w.write('app/lib/l10n/helper.dart', "String helper() => 'ok';\n");
  w.write('app/lib/main.dart', '''
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:pure_core/core.dart';
import 'package:ui_kit/ui.dart';
part 'main_part.dart';
''');
  w.write('app/lib/main_part.dart', "part of 'main.dart';\n");
  w.write('app/test/helpers/common.dart', 'void expectOk() {}\n');
  w.write('app/test/a/x_test.dart', '''
import 'package:flutter_test/flutter_test.dart';
import 'package:my_app/main.dart';
import '../helpers/common.dart';
void main() => expectOk();
''');
  w.write('app/test/b/x_test.dart', '''
import 'package:my_app/main.dart';
import 'package:test/test.dart';
import '../helpers/common.dart';
void main() => expectOk();
''');
  w.write('app/integration_test/a_test.dart', 'void main() {}\n');
  w.write('app/integration_test/b_test.dart', 'void main() {}\n');
  w.write('app/BUILD.bazel', '''
load("@rules_dart//dart:defs.bzl", "dart_library", "dart_test")

dart_library(
    name = "my_app",
    package_name = "my_app",
    srcs = ["lib/main.dart"],
)

dart_test(
    name = "a/x_test",
    main = "test/a/x_test.dart",
)
''');

  // Flutter library without package:flutter import (only dart:ui), plus custom attrs on lib and test.
  w.write(
    'ui_kit/pubspec.yaml',
    'name: ui_kit\ndependencies: {flutter: {sdk: flutter}}\n',
  );
  w.write('ui_kit/lib/ui.dart', "import 'dart:ui';\n");
  w.write('ui_kit/test/widget_test.dart', '''
import 'package:flutter_test/flutter_test.dart';
import 'package:ui_kit/ui.dart';
void main() {}
''');
  w.write('ui_kit/BUILD.bazel', '''
load("@my_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")

flutter_library(
    name = "ui_kit",
    package_name = "ui_kit",
    srcs = ["lib/ui.dart"],
    data = ["assets/logo.png"],
    visibility = ["//visibility:public"],
)

flutter_test(
    name = "widget_test",
    package_name = "ui_kit",
    size = "medium",
    main = "test/widget_test.dart",
    tags = ["smoke"],
    deps = [":ui_kit"],
)
''');

  // Flutter package overriding test kind back to dart_test, plus # keep guard.
  w.write(
    'dart_override/pubspec.yaml',
    'name: dart_override\ndependencies: {flutter: {sdk: flutter}}\n',
  );
  w.write('dart_override/lib/lib.dart', "import 'package:flutter/widgets.dart';\n");
  w.write('dart_override/test/unit_test.dart', '''
import 'package:dart_override/lib.dart';
import 'package:test/test.dart';
void main() {}
''');
  w.write('dart_override/BUILD.bazel', '''
load("@my_flutter//flutter:defs.bzl", "flutter_test")

# gazelle:dart_test_kind dart_test

flutter_test(
    name = "unit_test",
    package_name = "dart_override",
    main = "test/unit_test.dart",
)
''');

  w.write(
    'kept_pkg/pubspec.yaml',
    'name: kept_pkg\ndependencies: {flutter: {sdk: flutter}}\n',
  );
  w.write('kept_pkg/lib/lib.dart', "import 'package:flutter/widgets.dart';\n");
  w.write('kept_pkg/test/kept_test.dart', 'void main() {}\n');
  w.write('kept_pkg/BUILD.bazel', '''
load("@rules_dart//dart:defs.bzl", "dart_test")

# keep
dart_test(
    name = "kept_test",
    main = "test/kept_test.dart",
)
''');

  // Pure Dart library in the same workspace.
  w.write(
    'pure_core/pubspec.yaml',
    'name: pure_core\ndependencies:\n  path: ^1.9.0\n',
  );
  w.write(
    'pure_core/lib/core.dart',
    "import 'package:flutter_web_plugins/flutter_web_plugins.dart';\nimport 'package:path/path.dart';\n",
  );
  w.write('pure_core/test/core_test.dart', '''
import 'package:pure_core/core.dart';
import 'package:test/test.dart';
void main() {}
''');

  // Codegen Flutter package.
  w.write('facts.json', '''
{"version": 1, "builders": [
  {"key": "source_gen:combining_builder", "package": "source_gen", "auto_apply": "none",
   "build_to": "source", "build_extensions": {".dart": [".g.dart"]},
   "applies_builders": []}
]}
''');
  w.write(
    'codegen_pkg/pubspec.yaml',
    'name: codegen_pkg\ndependencies:\n  flutter:\n    sdk: flutter\n',
  );
  w.write(
    'codegen_pkg/BUILD.bazel',
    '# gazelle:dart_build_runner build_deps\n',
  );
  w.write('codegen_pkg/lib/routes.dart', '''
import 'package:flutter/widgets.dart';
part 'routes.g.dart';
''');
  w.write('codegen_pkg/test/routes_test.dart', '''
import 'package:codegen_pkg/routes.dart';
import 'package:flutter_test/flutter_test.dart';
part 'routes_test.g.dart';
void main() {}
''');

  final facts = ['-dart_build_runner_facts=facts.json'];
  final stderr = w.gazelle(extra: facts);

  w.check(
    'app/BUILD.bazel',
    'load("@my_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")',
    'apparent @my_flutter load for library and test',
  );
  w.check('app/BUILD.bazel', 'flutter_library(', 'flutter_library for app');
  w.checkAbsent(
    'app/BUILD.bazel',
    'dart_library(',
    'old dart_library left in app/BUILD.bazel after transition',
  );
  w.checkAbsent(
    'app/BUILD.bazel',
    'dart_test(',
    'old dart_test left in app/BUILD.bazel after transition',
  );
  w.check('app/BUILD.bazel', 'name = "a/x_test"', 'a/x_test flutter_test');
  w.check('app/BUILD.bazel', 'name = "b/x_test"', 'b/x_test flutter_test (package:test only)');
  w.check('app/BUILD.bazel', 'srcs = ["test/helpers/common.dart"]', 'shared helper in test srcs');
  w.checkAbsent(
    'app/BUILD.bazel',
    'data =',
    'app/BUILD.bazel emitted redundant data attr on flutter_test',
  );
  w.checkAbsent(
    'app/BUILD.bazel',
    'integration_test',
    'integration_test target emitted in app/BUILD.bazel',
  );
  final integrationNoticeCount = stderr
      .split('\n')
      .where((l) => l.contains('flutter_integration_test'))
      .length;
  if (integrationNoticeCount == 1) {
    stdout.writeln('PASS: integration_test/ printed one notice naming flutter_integration_test');
  } else {
    fail('expected 1 flutter_integration_test notice, got $integrationNoticeCount:\n$stderr');
  }

  w.checkAbsent(
    'app/BUILD.bazel',
    'app_localizations.dart',
    'generated l10n file listed in srcs',
  );
  w.check('app/BUILD.bazel', '"lib/l10n/helper.dart"', 'non-l10n helper kept');
  w.check('app/BUILD.bazel', '"lib/main_part.dart"', 'part file kept');
  w.check('app/BUILD.bazel', '"//ui_kit"', 'intra-repo flutter_library dep');
  w.check('app/BUILD.bazel', '"//pure_core"', 'intra-repo dart_library dep');
  w.check('app/BUILD.bazel', '"@deps//:flutter"', 'flutter SDK hub dep');
  w.check(
    'app/BUILD.bazel',
    '"@deps//:flutter_localizations"',
    'flutter_localizations hub dep',
  );

  w.check(
    'ui_kit/BUILD.bazel',
    'flutter_library(',
    'flutter_library without package:flutter import',
  );
  w.check(
    'ui_kit/BUILD.bazel',
    'data = ["assets/logo.png"]',
    'custom data attribute preserved',
  );
  w.check('ui_kit/BUILD.bazel', 'size = "medium"', 'custom size attribute preserved on flutter_test');
  w.check('ui_kit/BUILD.bazel', 'tags = ["smoke"]', 'custom tags attribute preserved on flutter_test');

  w.check('dart_override/BUILD.bazel', 'dart_test(', 'dart_test_kind dart_test override');
  w.checkAbsent(
    'dart_override/BUILD.bazel',
    'flutter_test(',
    'old flutter_test left in dart_override/BUILD.bazel after transition',
  );

  w.check('kept_pkg/BUILD.bazel', 'dart_test(', '# keep dart_test preserved');
  w.checkAbsent(
    'kept_pkg/BUILD.bazel',
    'flutter_test(',
    'kept_pkg/BUILD.bazel emitted duplicate flutter_test despite # keep',
  );

  w.check(
    'pure_core/BUILD.bazel',
    'dart_library(',
    'pure Dart package still gets dart_library',
  );
  w.check(
    'pure_core/BUILD.bazel',
    'dart_test(',
    'pure Dart package still gets dart_test',
  );
  w.check(
    'pure_core/BUILD.bazel',
    '"@deps//:flutter_web_plugins"',
    'Flutter SDK package resolved to flutter.pub hub',
  );

  w.check(
    'codegen_pkg/BUILD.bazel',
    'load("@my_flutter//flutter:defs.bzl", "flutter_library", "flutter_test")',
    'codegen flutter_library + flutter_test load',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    'flutter_library(',
    'codegen flutter_library rule',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    'flutter_test(',
    'codegen flutter_test rule',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    '":test/routes_test.g.dart"',
    'codegen test generated source in flutter_test srcs',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    'dart_build_runner(',
    'codegen dart_build_runner rule',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    'build_runner_sdk_summary(',
    'codegen flutter_sdk_summary rule',
  );
  w.check(
    'codegen_pkg/BUILD.bazel',
    '"@deps//:flutter"',
    'codegen deps resolved to flutter.pub hub',
  );

  // Second run must be a no-op (-mode=diff exits 0).
  w.gazelle(extra: [...facts, '-mode=diff']);
  stdout.writeln('PASS: Flutter Gazelle second run is a no-op (-mode=diff)');

  // Second run after adding a new pub import updates deps cleanly and preserves custom attrs.
  w.write('app/lib/main.dart', '''
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:go_router/go_router.dart';
import 'package:pure_core/core.dart';
import 'package:ui_kit/ui.dart';
part 'main_part.dart';
''');
  w.gazelle(extra: facts);
  w.check(
    'app/BUILD.bazel',
    '"@deps//:go_router"',
    'new pub import added on second run',
  );
  w.check('app/BUILD.bazel', 'name = "a/x_test"', 'a/x_test preserved after second run');
  w.check('ui_kit/BUILD.bazel', 'size = "medium"', 'custom size preserved after second run');
  w.gazelle(extra: [...facts, '-mode=diff']);
  stdout.writeln('PASS: Flutter Gazelle third run after pub import edit is a no-op (-mode=diff)');

  w.dispose();
}
