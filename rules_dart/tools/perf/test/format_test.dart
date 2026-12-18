import 'dart:io';

import 'package:perf/src/profile.dart';
import 'package:test/test.dart';

/// Runs the SDK's `dart format` in check mode over [dir]; the test runs on
/// the SDK's own `dart`.
ProcessResult _format(Directory dir) => Process.runSync(
  Platform.resolvedExecutable,
  ['format', '--output=none', '--set-exit-if-changed', dir.path],
);

void _write(AppPlan plan, Directory dir, {bool appOnly = false}) {
  for (final p in plan.packages) {
    if (!appOnly || p.kind == PkgKind.app) writePackage(plan, p, dir.path);
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('format'));
  tearDown(() => dir.deleteSync(recursive: true));

  void expectClean(ProcessResult r) =>
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');

  test('the tiny profile is dart-format clean', () {
    _write(planApp(const AppProfile.tiny()), dir);
    expectClean(_format(dir));
  });

  test('a small scaled profile is dart-format clean', () {
    _write(planApp(const AppProfile().scaled(0.05)), dir);
    expectClean(_format(dir));
  });

  test('the app package is dart-format clean at every small scale', () {
    for (final f in [0.01, 0.03, 0.05, 0.07, 0.1, 0.21]) {
      final plan = planApp(const AppProfile().scaled(f));
      _write(plan, Directory('${dir.path}/s$f'), appOnly: true);
    }
    expectClean(_format(dir));
  });
}
