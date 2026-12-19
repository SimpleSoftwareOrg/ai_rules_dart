import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

String _rlocPath(Runfiles runfiles, String envKey) {
  final String? value = Platform.environment[envKey];
  expect(value, isNotNull, reason: 'Missing env $envKey');
  return runfiles.rlocation(value!);
}

void main() {
  test('generates GeneratedPluginRegistrant.h stub and rejects *-Swift.h', () {
    final runfiles = Runfiles.create();

    for (final key in [
      'IOS_DISCOVERED_REGISTRANT_H',
      'TEMPLATE_ONLY_REGISTRANT_H',
    ]) {
      final String path = _rlocPath(runfiles, key);
      final String content = File(path).readAsStringSync();
      expect(content, contains('#ifndef GeneratedPluginRegistrant_h'));
      expect(content, contains('#endif'));
    }

    final checkEnv = <String, String>{
      'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
    };
    const checkCmd = r'''
set -eu
f="$1"
line=$(grep -nE '^[[:space:]]*#[[:space:]]*(import|include)[[:space:]]*["<][^">]*-Swift\.h[">]' "$f" || true)
if [ -n "$line" ]; then
  echo "ERROR: $f:$line: Objective-C file imports *-Swift.h (such as Runner-Swift.h)." >&2
  echo "Mixed Swift and Objective-C code in both directions is not built in the Runner target; move the Swift part into a separate swift_library and pass it in runner_deps." >&2
  exit 1
fi
''';

    for (final badKey in ['BAD_M', 'BAD_OTHER_MM']) {
      final String badPath = _rlocPath(runfiles, badKey);
      final ProcessResult res = Process.runSync(
        'sh',
        ['-c', checkCmd, '_', badPath],
        environment: checkEnv,
        includeParentEnvironment: false,
      );
      expect(res.exitCode, isNonZero, reason: 'Expected rejection for $badKey');
      expect(res.stderr.toString(), contains('*-Swift.h'));
      expect(res.stderr.toString(), contains('Runner-Swift.h'));
      expect(res.stderr.toString(), contains('runner_deps'));
    }
  });
}
