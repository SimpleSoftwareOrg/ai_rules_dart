/// Locates the launcher and kernel a dev build produced.
library;

import 'package:rules_dart_dev/src/build_events.dart';
import 'package:rules_dart_dev/src/options.dart';

/// The launcher and kernel of a dev target, as absolute paths.
class DevTargetOutputs {
  /// Creates the output paths for [launcher] and [kernel].
  DevTargetOutputs({required this.launcher, required this.kernel});

  /// The kernel launcher executable to start.
  final String launcher;

  /// The `.dill` kernel to load and hot reload.
  final String kernel;
}

/// Reads the target's own `compile_mode` attribute from Bazel.
typedef CompileModeOf = Future<String> Function(String target);

/// Resolves the launcher and kernel of [target] from [outputs].
///
/// When the build produced no kernel, queries [compileModeOf] for the target's
/// own `compile_mode` attribute and throws [DevUsageException] naming that
/// fixed mode (or reporting that an `auto`/`kernel` target built no kernel).
Future<DevTargetOutputs> resolveDevTarget(
  BuildOutputs outputs,
  String target, {
  required CompileModeOf compileModeOf,
}) async {
  final String label = normalizeLabel(target);
  final List<String> defaultFiles = outputs.files(label, 'default');
  final List<String> snapshotFiles = outputs.files(label, 'snapshot');
  final allFiles = <String>[...snapshotFiles, ...defaultFiles];

  final String? kernel = _firstWhere(
    allFiles,
    (String f) => f.endsWith('.dill'),
  );
  if (kernel == null) {
    final String mode = await compileModeOf(target);
    throw DevUsageException(_missingKernelMessage(target, mode));
  }
  final String? launcher = _firstWhere(
    defaultFiles,
    (String f) =>
        !f.endsWith('.dill') &&
        !f.endsWith('.json') &&
        !f.endsWith('.aot') &&
        !f.endsWith('.jit'),
  );
  if (launcher == null) {
    throw DevUsageException(
      '$target built a kernel without a launcher; hot reload needs the '
      'launcher to start the VM service. Set launcher = True or use '
      'compile_mode = "auto".',
    );
  }
  return DevTargetOutputs(
    launcher: outputs.absolute(launcher),
    kernel: outputs.absolute(kernel),
  );
}

String _missingKernelMessage(String target, String mode) {
  if (mode == 'exe' || mode == 'aot-snapshot' || mode == 'jit-snapshot') {
    return '$target has compile_mode = "$mode" fixed; hot reload needs a '
        'kernel build. Use compile_mode = "auto" or compile_mode = "kernel" '
        'with launcher = True.';
  }
  return '$target has compile_mode = "$mode" but the build produced no '
      'kernel; hot reload needs a kernel build. Use compile_mode = "auto" or '
      'compile_mode = "kernel" with launcher = True.';
}

String? _firstWhere(List<String> files, bool Function(String) test) {
  for (final file in files) {
    if (test(file)) return file;
  }
  return null;
}
