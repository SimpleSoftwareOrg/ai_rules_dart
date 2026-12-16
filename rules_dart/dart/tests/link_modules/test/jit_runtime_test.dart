import 'dart:io';

import 'package:jit_runtime_lib/jit_runtime_lib.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  test(
    'linked jit-snapshot runs with dart.vm.product false and defines',
    () async {
      expect(args, hasLength(1));
      final runfiles = Runfiles.create();
      final String launcher = runfiles.rlocation(args.single);
      final ProcessResult result = await Process.run(
        launcher,
        const <String>[],
      );
      final output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 0, reason: output);
      expect(result.stdout, contains('entry_product=false'));
      expect(result.stdout, contains('lib_product=false'));
      expect(result.stdout, contains('entry_mirrors=true'));
      expect(result.stdout, contains('mirrors_flavor=reflective'));
      expect(result.stdout, contains('entry_tag=linked-jit'));
      expect(result.stdout, contains('lib_tag=linked-jit'));
      expect(jitRuntimeLibProduct(), isFalse);
    },
  );
}
