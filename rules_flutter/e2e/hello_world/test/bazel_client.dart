/// Resolves the host executables the macOS stage-clean test spawns.
///
/// Bazel starts a test with a sanitized environment, so a nested `bazel` is
/// not on `PATH` and a bare-name spawn cannot succeed. The target explicitly
/// inherits `BAZEL` and `PATH`; this helper turns those values into an
/// executable path, or into one failure that names what was tried and why.
library;

import 'dart:convert';
import 'dart:io';

/// Signature matching [runHostTool] for injecting command execution in tests.
typedef HostToolRunner = ProcessResult Function({
  required String executable,
  required List<String> args,
  required String step,
  String? workingDirectory,
});

/// Pattern matching line 2 of POSIX `df -P` output: 5 whitespace-separated
/// fields followed by the mount point (which may contain spaces).
final _dfMountPointPattern = RegExp(r'^\s*(?:\S+\s+){5}(.+)$');

/// Parses the mount point from POSIX `df -P <path>` output.
///
/// Line 2 contains five whitespace-separated fields followed by the mount
/// point, which may contain spaces. Returns `null` on empty or malformed
/// output.
String? parseDfMountPoint(String dfStdout) {
  final lines = const LineSplitter()
      .convert(dfStdout)
      .where((line) => line.trim().isNotEmpty)
      .toList();
  if (lines.length < 2) {
    return null;
  }
  final match = _dfMountPointPattern.firstMatch(lines[1]);
  if (match == null) {
    return null;
  }
  final mountPoint = match.group(1)!.trimRight();
  return mountPoint.isEmpty ? null : mountPoint;
}

/// Extra Bazel build flags allowing macOS actions to write `.TemporaryItems`.
///
/// On a non-boot macOS volume (such as an external SSD), Cocoa's atomic
/// writes (`NSItemReplacementDirectory`, used by `xcstringstool compile`)
/// touch `<volume>/.TemporaryItems`, which `darwin-sandbox` blocks unless
/// `--sandbox_writable_path` includes it. Returns `[]` on non-macOS hosts,
/// when [outputBase] resides on `/` or `/System/Volumes/Data`, when
/// `df -P` yields no mount point, or when `<mount>/.TemporaryItems` does not
/// exist as a directory (Bazel fails sandboxed actions if a writable path is
/// missing).
List<String> macosTempItemsWritableArgs(
  String outputBase, {
  Map<String, String>? environment,
  String step = 'resolve volume for sandbox_writable_path',
  bool? isMacOS,
  HostToolRunner runTool = runHostTool,
  bool Function(String path)? directoryExists,
}) {
  if (!(isMacOS ?? Platform.isMacOS)) {
    return const [];
  }
  final target = _existingDirectory(outputBase);
  final df = resolveHostTool(
    tool: 'df',
    environment: environment ?? Platform.environment,
    step: step,
  );
  final result = runTool(
    executable: df,
    args: ['-P', target],
    step: step,
  );
  if (result.exitCode != 0) {
    return const [];
  }
  final mount = parseDfMountPoint('${result.stdout}');
  if (mount == null ||
      mount.isEmpty ||
      mount == '/' ||
      mount == '/System/Volumes/Data') {
    return const [];
  }
  final tempItems = '$mount/.TemporaryItems';
  final exists = directoryExists ?? _directoryExists;
  if (!exists(tempItems)) {
    return const [];
  }
  return ['--sandbox_writable_path=$tempItems'];
}

/// Whether [path] exists on disk as a directory.
bool _directoryExists(String path) => Directory(path).existsSync();

/// Walks up from [path] until an existing directory is found.
///
/// A fresh `output_base` does not exist before the first nested Bazel build,
/// so `df -P` inspects its nearest existing ancestor instead.
String _existingDirectory(String path) {
  var dir = Directory(path.isEmpty ? '.' : path).absolute;
  while (!dir.existsSync()) {
    final parent = dir.parent;
    if (parent.path == dir.path) {
      return dir.path;
    }
    dir = parent;
  }
  return dir.path;
}

/// A host tool the test could not resolve or start.
class ToolUnavailable implements Exception {
  /// Creates the failure for [tool], tried as [tried] during [step].
  ToolUnavailable({
    required this.tool,
    required this.tried,
    required this.step,
  });

  /// The tool the test needed, such as `bazel` or `unzip`.
  final String tool;

  /// The override value or `PATH` search the resolver tried.
  final String tried;

  /// The test step that needed the tool.
  final String step;

  @override
  String toString() => 'cannot run $tool for $step: $tried';
}

/// Resolves the `bazel` client for one nested build of [step].
///
/// `BAZEL` wins when it is set and non-empty, so a wrapper can stand in for
/// Bazel; otherwise `bazel` is searched on the inherited `PATH`. The target
/// declares both variables in `env_inherit`, because Bazel sanitizes the
/// environment a test starts with.
String resolveBazelClient({
  required Map<String, String> environment,
  required String step,
}) => resolveHostTool(
  tool: 'bazel',
  overrideVariable: 'BAZEL',
  environment: environment,
  step: step,
);

/// Resolves [tool] for [step] from [environment].
///
/// The [overrideVariable] value wins when it is set and non-empty. Otherwise
/// every `PATH` entry is tried in order, and a bare override value is tried
/// the same way. [ToolUnavailable] names the tool, the value or search path
/// tried, and the step, so a missing client fails clearly instead of
/// surfacing a bare `ProcessException` from the later spawn.
String resolveHostTool({
  required String tool,
  required Map<String, String> environment,
  required String step,
  String? overrideVariable,
}) {
  if (overrideVariable != null) {
    final overrideValue = environment[overrideVariable];
    if (overrideValue != null && overrideValue.isNotEmpty) {
      return _resolveOverride(
        tool: tool,
        variable: overrideVariable,
        value: overrideValue,
        environment: environment,
        step: step,
      );
    }
  }
  final pathValue = environment['PATH'];
  final lookup = _lookupOnPath(tool, pathValue);
  if (lookup.found != null) {
    return lookup.found!;
  }
  throw ToolUnavailable(
    tool: tool,
    tried: _pathFailure(tool, pathValue, lookup.skipped),
    step: step,
  );
}

/// Runs [executable] for [step] and turns a spawn failure into
/// [ToolUnavailable].
///
/// A non-zero exit stays in the returned [ProcessResult], so the caller keeps
/// reporting the command's own output and exit code.
ProcessResult runHostTool({
  required String executable,
  required List<String> args,
  required String step,
  String? workingDirectory,
}) {
  try {
    return Process.runSync(
      executable,
      args,
      workingDirectory: workingDirectory,
    );
  } on ProcessException catch (error) {
    throw ToolUnavailable(
      tool: executable,
      tried: error.message.isEmpty ? '$error' : error.message,
      step: step,
    );
  }
}

/// Resolves an [variable] value that is either an executable path or the name
/// of an executable on `PATH`.
///
/// A bare name is searched on `PATH` and never returned as-is, so the test
/// never spawns a name it has not resolved to a path. A value that names a
/// path is used only when it is executable; otherwise it fails like a missing
/// `PATH` hit, naming the value tried.
String _resolveOverride({
  required String tool,
  required String variable,
  required String value,
  required Map<String, String> environment,
  required String step,
}) {
  if (!_namesAPath(value)) {
    final found = _findOnPath(value, environment['PATH']);
    if (found != null) {
      return found;
    }
  } else if (_isExecutable(value)) {
    return value;
  }
  throw ToolUnavailable(tool: tool, tried: '$variable=$value', step: step);
}

/// Whether [value] names a path rather than a bare executable name.
bool _namesAPath(String value) => value.contains('/') || value.contains(r'\');

/// The outcome of one `PATH` search: the executable found, and the files that
/// were present but not executable.
class _PathLookup {
  /// Creates a lookup that found [found] and skipped [skipped].
  _PathLookup(this.found, this.skipped);

  /// The executable path, or null when the search found none.
  final String? found;

  /// Existing candidates that could not be executed, in `PATH` order.
  final List<String> skipped;
}

/// Searches [pathValue] for the first executable [tool], in `PATH` order.
_PathLookup _lookupOnPath(String tool, String? pathValue) {
  final skipped = <String>[];
  if (pathValue == null || pathValue.isEmpty) {
    return _PathLookup(null, skipped);
  }
  final separator = Platform.isWindows ? ';' : ':';
  for (final directory in pathValue.split(separator)) {
    if (directory.isEmpty) {
      continue;
    }
    for (final candidate in _candidates(directory, tool)) {
      if (_isExecutable(candidate)) {
        return _PathLookup(candidate, skipped);
      }
      if (FileSystemEntity.typeSync(candidate) !=
          FileSystemEntityType.notFound) {
        skipped.add(candidate);
      }
    }
  }
  return _PathLookup(null, skipped);
}

/// The first executable [tool] in [pathValue], in `PATH` order.
String? _findOnPath(String tool, String? pathValue) =>
    _lookupOnPath(tool, pathValue).found;

/// The `tried` text for a `PATH` search that found no executable.
String _pathFailure(String tool, String? pathValue, List<String> skipped) {
  if (pathValue == null || pathValue.isEmpty) {
    return 'PATH is not set and no $tool override was given';
  }
  if (skipped.isEmpty) {
    return 'no $tool on PATH=$pathValue';
  }
  return 'no executable $tool on PATH=$pathValue; '
      'not executable: ${skipped.join(', ')}';
}

/// The file names [tool] may carry inside [directory] on this host.
Iterable<String> _candidates(String directory, String tool) sync* {
  final path = '$directory${Platform.pathSeparator}$tool';
  yield path;
  if (Platform.isWindows && !tool.toLowerCase().endsWith('.exe')) {
    yield '$path.exe';
  }
}

/// Whether [path] is a regular file this host can execute.
bool _isExecutable(String path) {
  if (FileSystemEntity.typeSync(path) != FileSystemEntityType.file) {
    return false;
  }
  if (Platform.isWindows) {
    return true;
  }
  // Any of the owner/group/other execute bits makes the file spawnable.
  return FileStat.statSync(path).mode & 0x49 != 0;
}
