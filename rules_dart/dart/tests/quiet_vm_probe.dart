import 'dart:convert';
import 'dart:io';

/// Emits JSON describing the executing Dart VM path and `args` for runtime
/// verification of quiet VM launchers.
void main(List<String> args) {
  final exe = Platform.resolvedExecutable;
  final sep = Platform.pathSeparator;
  final vmDir = File(exe).parent.parent;
  final runtimeServiceSnapshot = File(
    '${vmDir.path}${sep}bin${sep}snapshots${sep}dart_runtime_service_vm.dart.snapshot',
  );
  final kernelServiceSnapshot = File(
    '${vmDir.path}${sep}bin${sep}snapshots${sep}kernel-service.dart.snapshot',
  );
  stdout.writeln(
    jsonEncode({
      'exe': exe,
      'args': args,
      'hasRuntimeServiceSnapshot': runtimeServiceSnapshot.existsSync(),
      'hasKernelServiceSnapshot': kernelServiceSnapshot.existsSync(),
      'version': Platform.version,
    }),
  );
}
