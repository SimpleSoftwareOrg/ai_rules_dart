/// Project workspace discovery shared by the Dart and Flutter initializers.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Error raised when a project cannot be initialized (for example a
/// `WORKSPACE`-only repository).
class InitProjectException implements Exception {
  /// Creates an [InitProjectException].
  const InitProjectException(this.message);

  /// Actionable diagnostic message.
  final String message;
}

/// Finds the enclosing Bazel workspace root for [projectDir].
///
/// Returns [projectDir] itself when no `MODULE.bazel` is found, and throws
/// [InitProjectException] for a legacy `WORKSPACE`-only repository.
String findWorkspaceRoot(
  String projectDir, {
  String moduleName = 'rules_flutter',
}) {
  var dir = Directory(projectDir);
  while (true) {
    final bool hasModule = File(p.join(dir.path, 'MODULE.bazel')).existsSync();
    if (hasModule) {
      return dir.path;
    }

    final String? legacyWorkspace = legacyWorkspaceFile(dir.path);
    if (legacyWorkspace != null) {
      throw InitProjectException(
        'Refusing to initialize a legacy WORKSPACE-only repository '
        '($legacyWorkspace found without MODULE.bazel). '
        '$moduleName requires Bzlmod (MODULE.bazel). Migrate the workspace '
        'to MODULE.bazel or remove the empty WORKSPACE file first.',
      );
    }

    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  return projectDir;
}

/// Returns the path of a legacy `WORKSPACE` file in [dirPath], if any.
String? legacyWorkspaceFile(String dirPath) {
  for (final name in const <String>['WORKSPACE.bazel', 'WORKSPACE']) {
    final candidate = File(p.join(dirPath, name));
    if (candidate.existsSync()) {
      return candidate.path;
    }
  }
  return null;
}

/// Reads [path] as a string, or returns `null` when it does not exist.
String? readIfExists(String path) {
  final file = File(path);
  return file.existsSync() ? file.readAsStringSync() : null;
}

/// Reads `BUILD.bazel` or `BUILD` in [dirPath], or returns `null`.
String? readBuildFile(String dirPath) {
  return readIfExists(p.join(dirPath, 'BUILD.bazel')) ??
      readIfExists(p.join(dirPath, 'BUILD'));
}
