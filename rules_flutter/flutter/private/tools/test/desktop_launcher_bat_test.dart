// The `.bat` behind `bazel run` of a desktop app, started by the real cmd.exe.
@TestOn('windows')
library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const String _bundle = '_main/pkg/app/My App';
final String _system = '${Platform.environment['SystemRoot']}\\System32';

void main() {
  late Directory tmp;
  // Bazel's output folders have a part that starts with a b, as every runfiles tree of an app does.
  late Directory out;
  late String launcher;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('desktop_launcher_bat');
    out = Directory('${tmp.path}\\bazel-out\\bin')..createSync(recursive: true);
    final String template = File(
      Runfiles.create().rlocation(
        Platform.environment['DESKTOP_LAUNCHER_BAT']!,
      ),
    ).readAsStringSync();
    String escaped(String key) => key.replaceAll(' ', r'\s');
    launcher = '${out.path}\\app.bat';
    File(launcher).writeAsStringSync(
      <String, String>{
        '@APP_EXE@': 'My App.exe',
        '@BUNDLE_RLOCATION@': _bundle,
        '@BUNDLE_RLOCATION_ESCAPED@': escaped(_bundle),
        '@BUNDLE_RLOCATION_WIN@': _bundle.replaceAll('/', r'\'),
        '@EXE_RLOCATION@': '$_bundle/My App.exe',
        '@EXE_RLOCATION_ESCAPED@': escaped('$_bundle/My App.exe'),
        '@TARGET_OS@': 'windows',
        '@TARGET_OS_LABEL@': 'Windows',
      }.entries.fold(template, (t, e) => t.replaceAll(e.key, e.value)),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// The app at [folder]: a copy of cmd.exe, whose exit code its arguments choose.
  void app(String folder) {
    Directory(folder).createSync(recursive: true);
    File('$_system\\cmd.exe').copySync('$folder\\My App.exe');
  }

  void starts([Map<String, String> environment = const {}]) {
    final ProcessResult r = Process.runSync(
      launcher,
      <String>['/d', '/c', 'exit', '7'],
      environment: <String, String>{
        'SystemRoot': Platform.environment['SystemRoot']!,
        'PATH': _system,
        ...environment,
      },
      includeParentEnvironment: false,
      runInShell: true,
    );
    expect(r.exitCode, 7, reason: '${r.stdout}${r.stderr}');
  }

  test('from the runfiles tree next to it', () {
    app('$launcher.runfiles\\${_bundle.replaceAll('/', r'\')}');
    starts();
  });

  test('from RUNFILES_DIR', () {
    app('${out.path}\\tree\\${_bundle.replaceAll('/', r'\')}');
    starts({'RUNFILES_DIR': '${out.path}\\tree'});
  });

  for (final key in <String>[_bundle, '$_bundle/My App.exe']) {
    test('from the manifest line of $key', () {
      app('${out.path}\\app\\My App');
      final String target = key.substring('_main/pkg/'.length);
      final manifest = File('${out.path}\\MANIFEST')
        ..writeAsStringSync(
          ' ${key.replaceAll(' ', r'\s')} ${'${out.path}\\$target'.replaceAll(r'\', '/')}\n',
        );
      starts({'RUNFILES_MANIFEST_FILE': manifest.path});
    });
  }
}
