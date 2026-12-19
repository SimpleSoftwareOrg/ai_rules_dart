/// Verifies `flutter_symbols_upload` runnable binaries against a fake
/// executable tool for `crashlytics`, `sentry`, and `custom` presets, `--dry-run`,
/// paths with spaces, runtime-only env tokens, and missing-dSYM errors.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  final runfiles = Runfiles.create();

  String resolveRlocEnv(String name) {
    final String raw = Platform.environment[name] ?? '';
    final String unquoted =
        raw.length >= 2 && raw.startsWith("'") && raw.endsWith("'")
        ? raw.substring(1, raw.length - 1)
        : raw;
    return runfiles.rlocation(unquoted);
  }

  Map<String, String> envWithRecord(String recordPath) {
    return <String, String>{
      ...Platform.environment,
      'FAKE_TOOL_RECORD': recordPath,
      'UPLOAD_RUNTIME_TOKEN': 'ephemeral-ci-token-value',
    };
  }

  test('crashlytics invokes tool -gsp <plist> -p ios <dsyms> and --dry-run skips exec', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sym_up_crash_');
    try {
      final String exe = resolveRlocEnv('CRASHLYTICS_EXE');
      final String plistPath = resolveRlocEnv('PLIST_RLOC');
      final String dsymPath = resolveRlocEnv('DSYM_SPACE_RLOC');
      final recordFile = File('${tmp.path}/record.json');

      final ProcessResult dry = Process.runSync(
        exe,
        <String>['--dry-run'],
        environment: envWithRecord(recordFile.path),
      );
      expect(dry.exitCode, 0, reason: dry.stderr.toString());
      expect(recordFile.existsSync(), isFalse);
      expect(
        dry.stdout.toString(),
        allOf(contains('-gsp'), contains('-p ios'), contains(dsymPath)),
      );

      final ProcessResult live = Process.runSync(
        exe,
        const <String>[],
        environment: envWithRecord(recordFile.path),
      );
      expect(live.exitCode, 0, reason: live.stderr.toString());
      expect(recordFile.existsSync(), isTrue);

      final recorded =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      expect(recorded['runtime_token'], 'ephemeral-ci-token-value');
      expect(
        recorded['argv'],
        <String>['-gsp', plistPath, '-p', 'ios', dsymPath],
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('sentry invokes tool debug-files upload <paths>', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sym_up_sentry_');
    try {
      final String exe = resolveRlocEnv('SENTRY_EXE');
      final String dsymPath = resolveRlocEnv('DSYM_SPACE_RLOC');
      final String symPath = resolveRlocEnv('DART_SYM_RLOC');
      final String mapPath = resolveRlocEnv('OBF_MAP_RLOC');
      final recordFile = File('${tmp.path}/record.json');

      final ProcessResult res = Process.runSync(
        exe,
        const <String>[],
        environment: envWithRecord(recordFile.path),
      );
      expect(res.exitCode, 0, reason: res.stderr.toString());
      final recorded =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      expect(
        recorded['argv'],
        <String>['debug-files', 'upload', dsymPath, symPath, mapPath],
      );
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('custom invokes tool with <paths> directly', () {
    final Directory tmp = Directory.systemTemp.createTempSync('sym_up_custom_');
    try {
      final String exe = resolveRlocEnv('CUSTOM_EXE');
      final String dsymPath = resolveRlocEnv('DSYM_SPACE_RLOC');
      final String symPath = resolveRlocEnv('DART_SYM_RLOC');
      final String mapPath = resolveRlocEnv('OBF_MAP_RLOC');
      final recordFile = File('${tmp.path}/record.json');

      final ProcessResult res = Process.runSync(
        exe,
        const <String>[],
        environment: envWithRecord(recordFile.path),
      );
      expect(res.exitCode, 0, reason: res.stderr.toString());
      final recorded =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      expect(recorded['argv'], <String>[dsymPath, symPath, mapPath]);
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('missing dSYMs fails clearly naming --apple_generate_dsym', () {
    final String exe = resolveRlocEnv('MISSING_DSYM_EXE');
    final ProcessResult res = Process.runSync(
      exe,
      <String>['--dry-run'],
      environment: Platform.environment,
    );
    expect(res.exitCode, isNonZero);
    expect(res.stderr.toString(), contains('--apple_generate_dsym'));
  });
}
