/// Starts every tool of `rules_flutter` as `bazel run` does, so that one which
/// cannot start is noticed.
///
/// A test gives a program the place of its data files (`RUNFILES_DIR`), and
/// `bazel run` does not: a tool must find them beside its own executable. An
/// option such as `--help` proves nothing here, for a tool may answer it before
/// it looks for a file.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

typedef _Result = ({int code, String output});

void main() {
  final runfiles = Runfiles.create();
  final tools = jsonDecode(
    File(
      runfiles.rlocation(Platform.environment['TOOLS']!),
    ).readAsStringSync(),
  ) as Map<String, Object?>;
  final started = <String>{};
  late Directory workspace;
  setUp(() => workspace = Directory.systemTemp.createTempSync('start_test_'));
  tearDown(() => workspace.deleteSync(recursive: true));

  _Result start(String rule, List<String> args) {
    started.add(rule);
    final tool = tools[rule]! as Map<String, Object?>;
    final executable = tool['executable']! as String;
    final path = '${workspace.path}/bin/${executable.split('/').last}';
    _install(runfiles.rlocation(executable), path, {
      for (final Object? name in tool['files']! as List)
        name! as String: runfiles.rlocation(name as String),
    });
    final Map<String, String> environment = Map.of(Platform.environment)
      ..removeWhere((name, _) => name.contains(RegExp('RUNFILES|TEST_SRCDIR')))
      ..addAll((tool['environment']! as Map).cast<String, String>())
      ..['BUILD_WORKSPACE_DIRECTORY'] = workspace.path
      ..['BUILD_WORKING_DIRECTORY'] = workspace.path;
    final ProcessResult result = Process.runSync(
      path,
      args,
      environment: environment,
      includeParentEnvironment: false,
    );
    return (
      code: result.exitCode,
      output: '${result.stdout}${result.stderr}',
    );
  }

  test('flutter_desktop_export writes the app', () {
    final _Result result = start('flutter_desktop_export', []);
    expect(result.code, 0, reason: result.output);
    expect(
      File(
        '${workspace.path}/flutter/private/tools/start/build/macos/Build/'
        'Products/Release/Fake.app/Contents/file',
      ).readAsStringSync(),
      contains('fake_app = rule('),
    );
  });

  test('flutter_desktop_export says in a sentence why it failed', () {
    File('${workspace.path}/file').createSync();
    final _Result result = start(
      'flutter_desktop_export',
      ['--dest', 'file/app'],
    );
    expect(result.code, 1, reason: result.output);
    expect(result.output, startsWith('flutter_desktop_export: could not'));
    expect(result.output, isNot(contains('#0')));
  });

  test('flutter_dist writes its list', () {
    final _Result result = start('flutter_dist', ['--out', 'dist']);
    expect(result.code, 0, reason: result.output);
    expect(File('${workspace.path}/dist/manifest.json').existsSync(), isTrue);
  });

  test('flutter_symbols_upload finds the uploader and the symbols', () {
    final _Result result = start('flutter_symbols_upload', ['--dry-run']);
    expect(result.code, 0, reason: result.output);
    expect(result.output, contains('app.app.dSYM'));
  });

  test('flutter_macos_notarize opens the app on a Mac', () {
    final _Result result = start('flutter_macos_notarize', ['--dry-run']);
    expect(result.code, 1, reason: result.output);
    expect(
      result.output,
      contains(Platform.isMacOS ? 'Fake.app' : 'require macOS'),
    );
  });

  test('every rule that bazel run starts is here', () {
    final String index = runfiles.rlocation(Platform.environment['RULES']!);
    final Iterable<RegExpMatch> rules = RegExp(
      r'^\| \[`(\w+)`\]\([^)]*\) \| executable rule',
      multiLine: true,
    ).allMatches(File(index).readAsStringSync());
    expect(
      {for (final rule in rules) rule[1]},
      // e2e/run_home starts the `dart` command.
      {...started, 'flutter_sdk_binary'}..remove('flutter_dist'),
    );
  });
}

/// Puts [tool] at [path] as a build leaves it: beside it are its own [files],
/// in a folder or, on Windows, as a list.
void _install(String tool, String path, Map<String, String> files) {
  Directory(path).parent.createSync(recursive: true);
  if (Platform.isWindows) {
    File(tool).copySync(path);
    File('$path.runfiles_manifest').writeAsStringSync(
      [for (final file in files.entries) '${file.key} ${file.value}\n'].join(),
    );
    return;
  }
  Link(path).createSync(tool);
  for (final MapEntry(:key, :value) in files.entries) {
    Link('$path.runfiles/$key').createSync(value, recursive: true);
  }
}
