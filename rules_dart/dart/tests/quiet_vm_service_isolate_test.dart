// The quiet VM starts without the experimental VM service isolate, under a
// `dart_test`, a kernel `dart_binary` and a `jit-snapshot` one. The VM starts
// it without a word wherever it finds its snapshot, so this looks for that
// file among the process's mappings. The control, the SDK's own `dartvm`, does
// map it: without that this test would prove nothing.
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'quiet_vm_maps_probe.dart' show mapsServiceSnapshot;

void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln('usage: <kernel-launcher> <jit-launcher> <source>');
    exit(64);
  }
  final runfiles = Runfiles.create();
  final sdkDartvm = '${File(Platform.resolvedExecutable).parent.path}/dartvm';
  _expect("the SDK's dartvm (control)", sdkDartvm, [
    runfiles.rlocation(args[2]),
  ], present: true);
  _expect(
    'a kernel dart_binary',
    runfiles.rlocation(args[0]),
    const [],
    present: false,
  );
  _expect(
    'a jit-snapshot dart_binary',
    runfiles.rlocation(args[1]),
    const [],
    present: false,
  );
  if (mapsServiceSnapshot()) {
    stderr.writeln('dart_test maps the VM service snapshot');
    exit(1);
  }
  stdout.writeln('quiet_vm_service_isolate_test: PASS');
}

void _expect(
  String what,
  String executable,
  List<String> args, {
  required bool present,
}) {
  final ProcessResult result = Process.runSync(executable, args);
  if (result.exitCode != 0 ||
      !'${result.stdout}'.contains('service_isolate=$present')) {
    stderr.writeln(
      '$what: expected service_isolate=$present (exit ${result.exitCode}):\n'
      '${result.stdout}${result.stderr}',
    );
    exit(1);
  }
}
