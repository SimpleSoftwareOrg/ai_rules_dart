import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  test('fix_applier rejects --code and prints the build setting', () {
    final String exe = Runfiles.create().rlocation(args[0]);
    final ProcessResult result = Process.runSync(exe, [
      '--code=annotate_overrides',
    ]);
    expect(result.exitCode, isNot(0));
    final output = '${result.stdout}${result.stderr}';
    expect(
      output,
      contains('--@rules_dart//dart:fix_codes=annotate_overrides'),
    );
  });
}
