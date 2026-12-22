// Regression: the analyzer and other tools find the SDK from the running
// executable (`Platform.resolvedExecutable`, two levels up). A `dart_test`
// runs under the quiet VM, which must report a `dart` inside a SDK: the real
// one, or on Windows the one in the quiet VM's copy of the SDK.
import 'dart:io';

void main() {
  final executable = File(Platform.resolvedExecutable);
  final Directory sdk = executable.parent.parent;
  final String name = executable.uri.pathSegments.last.toLowerCase();
  if (sdk.path.contains('.quiet_vm') != Platform.isWindows) {
    stderr.writeln('quiet_vm_sdk_layout_test: unexpected SDK root ${sdk.path}');
    exit(1);
  }
  if (name != 'dart' && name != 'dart.exe') {
    stderr.writeln(
      'quiet_vm_sdk_layout_test: expected the dart CLI, got ${executable.path}',
    );
    exit(1);
  }
  final bool hasDartdev =
      File('${sdk.path}/bin/snapshots/dartdev.dart.snapshot').existsSync() ||
      File('${sdk.path}/bin/snapshots/dartdev_aot.dart.snapshot').existsSync();
  if (!hasDartdev) {
    stderr.writeln(
      'quiet_vm_sdk_layout_test: the dartdev snapshot is missing from '
      '${sdk.path}/bin/snapshots',
    );
    exit(1);
  }
  final cli = Platform.isWindows ? 'bin/dart.exe' : 'bin/dart';
  for (final relative in [
    cli,
    'lib/_internal/allowed_experiments.json',
    'version',
  ]) {
    final file = File('${sdk.path}/$relative');
    if (!file.existsSync()) {
      stderr.writeln(
        'quiet_vm_sdk_layout_test: SDK file ${file.path} does not resolve '
        'from Platform.resolvedExecutable',
      );
      exit(1);
    }
  }
  final ProcessResult command = Process.runSync(Platform.executable, const [
    'compile',
    'js',
    '--version',
  ]);
  if (command.exitCode != 0) {
    stderr.writeln(
      'quiet_vm_sdk_layout_test: `${Platform.executable} compile js` failed '
      '(${command.exitCode}):\n${command.stdout}${command.stderr}',
    );
    exit(1);
  }
  stdout.writeln('quiet_vm_sdk_layout_test: PASS');
}
