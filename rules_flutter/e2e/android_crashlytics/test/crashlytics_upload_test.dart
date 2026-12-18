/// E2e verification of `bazel run //:android_release_crashlytics_upload` and
/// `bazel run //:android_obfuscated_release_crashlytics_upload`:
///   - `--dry-run` prints the expected commands and exits 0 without executing `firebase`
///   - fake `firebase` receives `crashlytics:mappingfile:upload` with `--app=<google_app_id>`,
///     `--resource-file` matching `<app>_crashlytics_id`, and the R8 mapping file
///   - obfuscated release stages all 3 ABIs' `.symbols` files for `crashlytics:symbols:upload`
///     and excludes `.obfuscation_map.json`
///   - `--app <id>` overrides the pin's `google_app_id`
library;

import 'dart:io';

Never _fail(String message) {
  stderr.writeln('FAIL: $message');
  exit(1);
}

void _expect(bool ok, String message) {
  if (!ok) _fail(message);
}

String _run(
  String exe,
  List<String> args,
  Map<String, String> env,
  String what,
) {
  final ProcessResult res = Process.runSync(
    File(exe).absolute.path,
    args,
    environment: env,
  );
  if (res.exitCode != 0) {
    _fail('$what failed (exit ${res.exitCode}):\n${res.stdout}\n${res.stderr}');
  }
  return '${res.stdout}';
}

String _extractId(String path) {
  final String xml = File(path).readAsStringSync();
  final RegExpMatch? m = RegExp(
    r'<string name="com\.google\.firebase\.crashlytics\.mapping_file_id"[^>]*>([^<]*)</string>',
  ).firstMatch(xml);
  if (m == null) {
    _fail('$path has no com.google.firebase.crashlytics.mapping_file_id');
  }
  return m.group(1)!;
}

String _pathWithoutFirebase() {
  final sep = Platform.isWindows ? ';' : ':';
  final String raw = Platform.environment['PATH'] ?? '';
  final kept = <String>[];
  for (final String dir in raw.split(sep)) {
    if (dir.isEmpty) continue;
    final bool hasFb = Platform.isWindows
        ? [
            'firebase.cmd',
            'firebase.bat',
            'firebase.exe',
          ].any((f) => File('$dir\\$f').existsSync())
        : File('$dir/firebase').existsSync();
    if (!hasFb) kept.add(dir);
  }
  return kept.join(sep);
}

void _verifyApp({
  required String uploadExe,
  required String idFile,
  required String appId,
  required List<String> expectedSymbols,
  required Directory tmp,
}) {
  final logDir = Directory('${tmp.path}/logs_${expectedSymbols.length}')
    ..createSync(recursive: true);

  final String dryOut = _run(
    uploadExe,
    ['--dry-run'],
    {'PATH': _pathWithoutFirebase(), 'TEST_TMPDIR': tmp.path},
    '$uploadExe --dry-run',
  );
  _expect(
    dryOut.contains('crashlytics:mappingfile:upload --app=$appId'),
    '--dry-run missing mappingfile:upload:\n$dryOut',
  );
  if (expectedSymbols.isEmpty) {
    _expect(
      dryOut.contains('skipping symbol upload'),
      '--dry-run missing symbol skip message:\n$dryOut',
    );
  } else {
    _expect(
      dryOut.contains('crashlytics:symbols:upload --app=$appId'),
      '--dry-run missing symbols:upload:\n$dryOut',
    );
  }

  if (Platform.isWindows) {
    return;
  }

  final fakeFb = File('${tmp.path}/fake firebase');
  fakeFb.writeAsStringSync(
    '#!/bin/sh\n'
    'count_file="${logDir.path}/count"\n'
    'n=0\n'
    'if [ -f "\$count_file" ]; then n=\$(cat "\$count_file"); fi\n'
    'n=\$((n + 1))\n'
    'echo "\$n" > "\$count_file"\n'
    'args_file="${logDir.path}/call_\${n}.args"\n'
    ': > "\$args_file"\n'
    'for a in "\$@"; do printf \'%s\\n\' "\$a" >> "\$args_file"; done\n'
    'if [ "\$1" = "crashlytics:symbols:upload" ]; then\n'
    '  ls -1 "\$3" | sort > "${logDir.path}/staged_\${n}.txt"\n'
    'fi\n',
  );
  Process.runSync('chmod', ['+x', fakeFb.path]);

  _run(
    uploadExe,
    [],
    {'FIREBASE_CLI': fakeFb.path, 'TEST_TMPDIR': tmp.path},
    '$uploadExe (fake firebase)',
  );

  final expectedCalls = expectedSymbols.isEmpty ? 1 : 2;
  final int gotCalls = int.parse(
    File('${logDir.path}/count').readAsStringSync().trim(),
  );
  _expect(
    gotCalls == expectedCalls,
    'expected $expectedCalls calls, got $gotCalls',
  );

  final List<String> call1 = File('${logDir.path}/call_1.args')
      .readAsLinesSync();
  _expect(
    call1.length == 4 &&
        call1[0] == 'crashlytics:mappingfile:upload' &&
        call1[1] == '--app=$appId' &&
        call1[2].startsWith('--resource-file='),
    'unexpected mappingfile:upload args: $call1',
  );
  final String passedValues = call1[2].substring('--resource-file='.length);
  final String passedMapping = call1[3];
  _expect(
    File(passedValues).existsSync(),
    'missing values file: $passedValues',
  );
  _expect(
    File(passedMapping).existsSync() && File(passedMapping).lengthSync() > 0,
    'missing/empty mapping: $passedMapping',
  );
  _expect(
    _extractId(passedValues) == _extractId(idFile),
    'mapping_file_id mismatch between $passedValues and $idFile',
  );

  if (expectedSymbols.isNotEmpty) {
    final List<String> call2 = File('${logDir.path}/call_2.args')
        .readAsLinesSync();
    _expect(
      call2.length == 3 &&
          call2[0] == 'crashlytics:symbols:upload' &&
          call2[1] == '--app=$appId',
      'unexpected symbols:upload args: $call2',
    );
    final List<String> staged = File('${logDir.path}/staged_2.txt')
        .readAsLinesSync();
    final sortedExpected = [...expectedSymbols]..sort();
    _expect(
      staged.length == sortedExpected.length &&
          List.generate(
            staged.length,
            (i) => staged[i] == sortedExpected[i],
          ).every((b) => b),
      'expected staged symbols $sortedExpected, got $staged',
    );
  }

  File('${logDir.path}/count').deleteSync();
  _run(
    uploadExe,
    ['--app', '1:000:android:override'],
    {'FIREBASE_CLI': fakeFb.path, 'TEST_TMPDIR': tmp.path},
    '$uploadExe --app override',
  );
  final List<String> overrideCall1 = File('${logDir.path}/call_1.args')
      .readAsLinesSync();
  _expect(
    overrideCall1.contains('--app=1:000:android:override'),
    'override missing in $overrideCall1',
  );
}

void main(List<String> args) {
  final Map<String, String> opt = {};
  for (var i = 0; i + 1 < args.length; i += 2) {
    opt[args[i]] = args[i + 1];
  }
  final String tmpParent =
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path;
  final Directory tmp = Directory(tmpParent)
      .createTempSync('crashlytics_e2e_upload_');
  try {
    const appId = '1:123456789012:android:abcdef1234567890';
    _verifyApp(
      uploadExe: opt['--plain-upload']!,
      idFile: opt['--plain-id']!,
      appId: appId,
      expectedSymbols: const [],
      tmp: tmp,
    );
    _verifyApp(
      uploadExe: opt['--obf-upload']!,
      idFile: opt['--obf-id']!,
      appId: appId,
      expectedSymbols: const [
        'app_obfuscated.android-arm.symbols',
        'app_obfuscated.android-arm64.symbols',
        'app_obfuscated.android-x64.symbols',
      ],
      tmp: tmp,
    );
  } finally {
    tmp.deleteSync(recursive: true);
  }
  stdout.writeln('ok: crashlytics upload verified');
}
