/// Shared update and check logic for generated files kept in the workspace.
///
/// Used by `<name>.update` (`bazel run`) and `<name>.check` (`bazel test`)
/// targets to copy Bazel-generated files into `BUILD_WORKSPACE_DIRECTORY`,
/// report stale generated-looking files without deleting them, and verify
/// checked-in copies match generated outputs byte for byte.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

/// Lines of unchanged context printed either side of a diff hunk.
const int _contextLines = 3;

/// Environment variable carrying the runfiles path of the JSON config.
const String sourceFilesConfigEnv = 'RULES_DART_SOURCE_FILES_CONFIG';

/// Operation mode of [runSourceFilesCli].
enum SourceFilesMode {
  /// Copies generated outputs into the workspace.
  update,

  /// Compares checked-in workspace files against generated outputs.
  check,
}

/// One generated output and its corresponding workspace path.
final class SourceFileEntry {
  /// Creates a source file mapping entry.
  const SourceFileEntry({
    required this.workspacePath,
    this.generated,
    this.committed,
    this.executable = false,
  });

  /// Parses an entry from its JSON map representation.
  factory SourceFileEntry.fromJson(Map<String, dynamic> json) {
    final Object? workspacePath = json['workspace_path'];
    if (workspacePath is! String || workspacePath.isEmpty) {
      throw const FormatException('entry is missing string "workspace_path"');
    }
    final Object? generated = json['generated'];
    if (generated != null && generated is! String) {
      throw const FormatException('entry "generated" must be a string or null');
    }
    final Object? committed = json['committed'];
    if (committed != null && committed is! String) {
      throw const FormatException('entry "committed" must be a string or null');
    }
    final Object? executable = json['executable'];
    if (executable != null && executable is! bool) {
      throw const FormatException('entry "executable" must be a bool or null');
    }
    return SourceFileEntry(
      workspacePath: _requireNonEmptyPosix(workspacePath, 'workspace_path'),
      generated: generated as String?,
      committed: committed as String?,
      executable: (executable as bool?) ?? false,
    );
  }

  /// Workspace-relative POSIX path of the destination/committed file.
  final String workspacePath;

  /// Runfiles path (or direct path) of the Bazel-generated file, if any.
  final String? generated;

  /// Runfiles path (or direct path) of the checked-in file, or null if missing.
  final String? committed;

  /// Whether a newly created workspace file should have the executable bit set.
  final bool executable;
}

/// Parsed configuration for updating or checking workspace source files.
final class SourceFilesConfig {
  /// Creates a configuration.
  const SourceFilesConfig({
    required this.mode,
    required this.updateCommand,
    required this.entries,
    this.staleCandidates = const [],
    this.scanDir = '',
    this.staleSuffixes = const [],
  });

  /// Parses a JSON configuration file into a [SourceFilesConfig].
  factory SourceFilesConfig.fromJson(Map<String, dynamic> json) {
    final Object? rawMode = json['mode'];
    final SourceFilesMode mode = switch (rawMode) {
      'update' => SourceFilesMode.update,
      'check' => SourceFilesMode.check,
      _ => throw FormatException('invalid mode: $rawMode'),
    };
    final Object? rawCommand = json['update_command'];
    if (rawCommand is! String || rawCommand.isEmpty) {
      throw const FormatException('missing string "update_command"');
    }
    final Object? rawEntries = json['entries'];
    if (rawEntries is! List) {
      throw const FormatException('missing list "entries"');
    }
    final entries = <SourceFileEntry>[
      for (final item in rawEntries)
        if (item is Map<String, dynamic>)
          SourceFileEntry.fromJson(item)
        else
          throw const FormatException('each entry must be a JSON object'),
    ];
    final List<String> staleCandidates = [
      for (final String cand in _stringList(json['stale_candidates']))
        _requireNonEmptyPosix(cand, 'stale_candidates'),
    ];
    final Object? rawScanDir = json['scan_dir'];
    final String scanDir = rawScanDir is String
        ? normalizePosixPath(rawScanDir)
        : '';
    final List<String> staleSuffixes = _stringList(json['stale_suffixes']);
    return SourceFilesConfig(
      mode: mode,
      updateCommand: rawCommand,
      entries: entries,
      staleCandidates: staleCandidates,
      scanDir: scanDir,
      staleSuffixes: staleSuffixes,
    );
  }

  /// Whether to update workspace files or check them against generated outputs.
  final SourceFilesMode mode;

  /// User-facing `bazel run` command printed when files are missing or stale.
  final String updateCommand;

  /// Files to update or check.
  final List<SourceFileEntry> entries;

  /// Additional workspace-relative paths to report if present on disk.
  final List<String> staleCandidates;

  /// Workspace-relative directory scanned for stale files matching [staleSuffixes].
  final String scanDir;

  /// Filename suffixes identifying generated-looking files in [scanDir].
  final List<String> staleSuffixes;
}

List<String> _stringList(Object? raw) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw const FormatException('expected a JSON list of strings');
  }
  return [
    for (final item in raw)
      if (item is String)
        item
      else
        throw const FormatException('expected string list entry'),
  ];
}

/// Normalizes a workspace-relative POSIX path without leading `./` or trailing `/`.
///
/// Throws [FormatException] on absolute paths, Windows drive prefixes, colons,
/// backslashes escaping to root, or `..` segments.
String normalizePosixPath(String path) {
  if (path.isEmpty) return '';
  if (path.startsWith('/') ||
      path.startsWith(r'\') ||
      RegExp('^[A-Za-z]:').hasMatch(path) ||
      path.contains(':')) {
    throw FormatException('path "$path" must be relative to the workspace');
  }
  final String replaced = path.replaceAll(r'\', '/');
  final segments = <String>[];
  for (final String seg in replaced.split('/')) {
    if (seg == '..') {
      throw FormatException('path "$path" must not contain ".."');
    }
    if (seg.isNotEmpty && seg != '.') {
      segments.add(seg);
    }
  }
  return segments.join('/');
}

String _requireNonEmptyPosix(String path, String field) {
  final String clean = normalizePosixPath(path);
  if (clean.isEmpty) {
    throw FormatException('$field path "$path" must not be empty');
  }
  return clean;
}

String _canonicalWorkspaceRoot(String workspaceDir) {
  final dir = Directory(workspaceDir);
  if (!dir.existsSync()) {
    throw FileSystemException('workspace directory not found', workspaceDir);
  }
  return dir.resolveSymbolicLinksSync();
}

bool _isWithinCanonical(
  String candidateCanonical,
  String workspaceCanonical, {
  required bool isWindows,
}) {
  final String cand = isWindows
      ? candidateCanonical.toLowerCase()
      : candidateCanonical;
  final String root = isWindows
      ? workspaceCanonical.toLowerCase()
      : workspaceCanonical;
  if (cand == root) return true;
  final prefix = root.endsWith(Platform.pathSeparator)
      ? root
      : '$root${Platform.pathSeparator}';
  return cand.startsWith(prefix);
}

String _resolveSafeWorkspacePath({
  required String workspaceDir,
  required String canonicalWorkspace,
  required String posixRelative,
  required bool isWindows,
  String? separator,
  bool allowEmpty = false,
}) {
  final String clean = normalizePosixPath(posixRelative);
  if (clean.isEmpty) {
    if (!allowEmpty) {
      throw FormatException('path "$posixRelative" must not be empty');
    }
    return canonicalWorkspace;
  }
  final String sep = separator ?? Platform.pathSeparator;
  final List<String> parts = clean.split('/');
  var current = canonicalWorkspace;
  var deepestExisting = canonicalWorkspace;
  for (final seg in parts) {
    current = current.endsWith(sep) ? '$current$seg' : '$current$sep$seg';
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      current,
      followLinks: false,
    );
    if (type == FileSystemEntityType.link) {
      throw FileSystemException(
        'refusing to traverse or write through symlink',
        current,
      );
    }
    if (type == FileSystemEntityType.notFound) {
      break;
    }
    deepestExisting = current;
  }
  final String canonicalAncestor =
      FileSystemEntity.typeSync(deepestExisting, followLinks: false) ==
          FileSystemEntityType.directory
      ? Directory(deepestExisting).resolveSymbolicLinksSync()
      : File(deepestExisting).resolveSymbolicLinksSync();
  if (!_isWithinCanonical(
    canonicalAncestor,
    canonicalWorkspace,
    isWindows: isWindows,
  )) {
    throw FileSystemException(
      'path escapes workspace root ($canonicalWorkspace)',
      current,
    );
  }
  return joinNativePath(workspaceDir, clean, separator: separator);
}

/// Joins [posixRelative] onto [base] using [separator] (defaults to native).
String joinNativePath(String base, String posixRelative, {String? separator}) {
  final String sep = separator ?? Platform.pathSeparator;
  final String clean = normalizePosixPath(posixRelative);
  if (clean.isEmpty) return base;
  final String trimmedBase = base.endsWith(sep) && base.length > 1
      ? base.substring(0, base.length - 1)
      : base;
  return [trimmedBase, ...clean.split('/')].join(sep);
}

/// Returns whether two byte sequences are identical.
bool sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Formats a unified diff for UTF-8 text files, or a binary mismatch line.
String formatDiff(
  String workspacePath,
  List<int> beforeBytes,
  List<int> afterBytes,
) {
  try {
    final String beforeText = utf8.decode(beforeBytes);
    final String afterText = utf8.decode(afterBytes);
    return _formatUnifiedDiff(workspacePath, beforeText, afterText);
  } on FormatException {
    return 'Binary files a/$workspacePath (${beforeBytes.length} bytes) '
        'and b/$workspacePath (${afterBytes.length} bytes) differ';
  }
}

String _formatUnifiedDiff(
  String workspacePath,
  String beforeText,
  String afterText,
) {
  const splitter = LineSplitter();
  final List<String> before = splitter.convert(beforeText);
  final List<String> after = splitter.convert(afterText);
  final buf = StringBuffer()
    ..writeln('--- a/$workspacePath')
    ..writeln('+++ b/$workspacePath');

  final int shorter = before.length < after.length
      ? before.length
      : after.length;
  var prefix = 0;
  while (prefix < shorter && before[prefix] == after[prefix]) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < shorter - prefix &&
      before[before.length - 1 - suffix] == after[after.length - 1 - suffix]) {
    suffix++;
  }

  final int beforeEnd = before.length - suffix;
  final int afterEnd = after.length - suffix;
  if (prefix == beforeEnd && prefix == afterEnd) {
    buf.writeln('(trailing newline or line-ending difference)');
    return buf.toString().trimRight();
  }

  final int leading = prefix < _contextLines ? prefix : _contextLines;
  final int trailing = suffix < _contextLines ? suffix : _contextLines;
  final int start = prefix - leading;
  buf.writeln(
    '@@ -${_diffRange(start, beforeEnd + trailing - start)} '
    '+${_diffRange(start, afterEnd + trailing - start)} @@',
  );
  for (var i = start; i < prefix; i++) {
    buf.writeln(' ${before[i]}');
  }
  for (var i = prefix; i < beforeEnd; i++) {
    buf.writeln('-${before[i]}');
  }
  for (var i = prefix; i < afterEnd; i++) {
    buf.writeln('+${after[i]}');
  }
  for (var i = beforeEnd; i < beforeEnd + trailing; i++) {
    buf.writeln(' ${before[i]}');
  }
  return buf.toString().trimRight();
}

String _diffRange(int start, int count) =>
    count == 0 ? '$start,0' : '${start + 1},$count';

/// Finds workspace files that look generated but are no longer in [config].
///
/// Never modifies or deletes any files. Skips hidden directories, Bazel output
/// links (`bazel-*`), `build/`, `node_modules/`, `*.generated/`, and child
/// Bazel packages (directories containing `BUILD` or `BUILD.bazel`).
List<String> findStaleFiles(
  SourceFilesConfig config, {
  required String workspaceDir,
  String? pathSeparator,
  bool? isWindowsOverride,
}) {
  final bool isWindows = isWindowsOverride ?? Platform.isWindows;
  final String canonicalWorkspace = _canonicalWorkspaceRoot(workspaceDir);
  final expected = <String>{
    for (final entry in config.entries)
      _requireNonEmptyPosix(entry.workspacePath, 'workspace_path'),
  };
  final stale = <String>{};

  for (final String cand in config.staleCandidates) {
    final String norm = _requireNonEmptyPosix(cand, 'stale_candidates');
    if (expected.contains(norm)) continue;
    final String path = _resolveSafeWorkspacePath(
      workspaceDir: workspaceDir,
      canonicalWorkspace: canonicalWorkspace,
      posixRelative: norm,
      isWindows: isWindows,
      separator: pathSeparator,
    );
    if (File(path).existsSync()) {
      stale.add(norm);
    }
  }

  if (config.staleSuffixes.isNotEmpty) {
    final String scanRel = normalizePosixPath(config.scanDir);
    final String scanRoot = _resolveSafeWorkspacePath(
      workspaceDir: workspaceDir,
      canonicalWorkspace: canonicalWorkspace,
      posixRelative: scanRel,
      isWindows: isWindows,
      separator: pathSeparator,
      allowEmpty: true,
    );
    final dir = Directory(scanRoot);
    if (dir.existsSync()) {
      _walkForStale(
        dir: dir,
        relPrefix: scanRel,
        expected: expected,
        suffixes: config.staleSuffixes,
        stale: stale,
        separator: pathSeparator,
      );
    }
  }

  return stale.toList()..sort();
}

void _walkForStale({
  required Directory dir,
  required String relPrefix,
  required Set<String> expected,
  required List<String> suffixes,
  required Set<String> stale,
  String? separator,
}) {
  final List<FileSystemEntity> entities = dir.listSync(followLinks: false)
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final entity in entities) {
    if (FileSystemEntity.typeSync(entity.path, followLinks: false) ==
        FileSystemEntityType.link) {
      continue;
    }
    final String name = _basename(entity.path);
    if (name.startsWith('.')) continue;
    if (entity is Directory) {
      if (_shouldSkipDir(name, relPrefix)) continue;
      final childRel = relPrefix.isEmpty ? name : '$relPrefix/$name';
      if (_isChildBazelPackage(entity.path, separator: separator)) {
        continue;
      }
      _walkForStale(
        dir: entity,
        relPrefix: childRel,
        expected: expected,
        suffixes: suffixes,
        stale: stale,
        separator: separator,
      );
    } else if (entity is File) {
      final fileRel = relPrefix.isEmpty ? name : '$relPrefix/$name';
      if (expected.contains(fileRel)) continue;
      if (suffixes.any(name.endsWith)) {
        stale.add(fileRel);
      }
    }
  }
}

bool _shouldSkipDir(String name, String parentRel) {
  if (name == 'build' ||
      name == 'node_modules' ||
      name.startsWith('bazel-') ||
      name.endsWith('.generated')) {
    return true;
  }
  if (name == 'Pods' && (parentRel == 'ios' || parentRel == 'macos')) {
    return true;
  }
  return false;
}

bool _isChildBazelPackage(String dirPath, {String? separator}) {
  return File(joinNativePath(dirPath, 'BUILD.bazel', separator: separator))
          .existsSync() ||
      File(joinNativePath(dirPath, 'BUILD', separator: separator)).existsSync();
}

String _basename(String path) => path.split(RegExp(r'[\\/]')).last;

/// Copies generated outputs into [workspaceDir] and reports stale files.
int runSourceFilesUpdate(
  SourceFilesConfig config, {
  required String workspaceDir,
  required String Function(String) resolveRunfile,
  StringSink? stdoutSink,
  StringSink? stderrSink,
  bool? isWindowsOverride,
}) {
  final StringSink out = stdoutSink ?? stdout;
  final StringSink err = stderrSink ?? stderr;
  final bool isWindows = isWindowsOverride ?? Platform.isWindows;

  final String canonicalWorkspace;
  try {
    canonicalWorkspace = _canonicalWorkspaceRoot(workspaceDir);
  } on FileSystemException catch (e) {
    err.writeln('source_files: ${e.message}: ${e.path}');
    return 1;
  }

  final pending =
      <({SourceFileEntry entry, File src, File dest, String cleanRel})>[];
  for (final SourceFileEntry entry in config.entries) {
    final String? generatedKey = entry.generated;
    if (generatedKey == null || generatedKey.isEmpty) {
      err.writeln(
        'source_files: missing generated path for ${entry.workspacePath}',
      );
      return 1;
    }
    final String cleanRel;
    final String destPath;
    try {
      cleanRel = _requireNonEmptyPosix(entry.workspacePath, 'workspace_path');
      destPath = _resolveSafeWorkspacePath(
        workspaceDir: workspaceDir,
        canonicalWorkspace: canonicalWorkspace,
        posixRelative: cleanRel,
        isWindows: isWindows,
      );
    } on FormatException catch (e) {
      err.writeln('source_files: ${e.message}');
      return 1;
    } on FileSystemException catch (e) {
      err.writeln('source_files: ${e.message}: ${e.path}');
      return 1;
    }

    final src = File(resolveRunfile(generatedKey));
    if (!src.existsSync()) {
      err.writeln('source_files: generated file not found: ${src.path}');
      return 1;
    }
    pending.add((
      entry: entry,
      src: src,
      dest: File(destPath),
      cleanRel: cleanRel,
    ));
  }

  var updated = 0;
  var unchanged = 0;

  for (final item in pending) {
    final Uint8List srcBytes = item.src.readAsBytesSync();
    try {
      final bool wrote = _writeWorkspaceFile(
        dest: item.dest,
        bytes: srcBytes,
        executable: item.entry.executable,
        isWindows: isWindows,
      );
      if (wrote) {
        updated++;
        out.writeln('Updated ${item.cleanRel}');
      } else {
        unchanged++;
      }
    } on FileSystemException catch (e) {
      err.writeln('source_files: ${e.message}: ${e.path}');
      return 1;
    }
  }

  final List<String> stale;
  try {
    stale = findStaleFiles(
      config,
      workspaceDir: workspaceDir,
      isWindowsOverride: isWindows,
    );
  } on FormatException catch (e) {
    err.writeln('source_files: ${e.message}');
    return 1;
  } on FileSystemException catch (e) {
    err.writeln('source_files: ${e.message}: ${e.path}');
    return 1;
  }
  for (final path in stale) {
    err.writeln(
      'Warning: $path looks like a generated file that is no longer in '
      'outputs (not deleted).',
    );
  }

  final noun = updated == 1 ? 'file' : 'files';
  out.writeln('Updated $updated $noun ($unchanged unchanged)');
  return 0;
}

bool _writeWorkspaceFile({
  required File dest,
  required Uint8List bytes,
  required bool executable,
  required bool isWindows,
}) {
  if (!dest.existsSync()) {
    dest.parent.createSync(recursive: true);
    dest.writeAsBytesSync(bytes);
    if (!isWindows && executable) {
      _chmod('+x', dest.path);
    }
    return true;
  }

  final Uint8List existingBytes = dest.readAsBytesSync();
  final bool bytesMatch = sameBytes(existingBytes, bytes);

  if (isWindows) {
    final isWritable = (dest.statSync().mode & 0x80) != 0;
    if (bytesMatch && isWritable) return false;
    if (!isWritable) {
      _attribClearReadOnly(dest.path);
    }
    if (!bytesMatch) {
      try {
        dest.writeAsBytesSync(bytes);
      } on FileSystemException {
        _attribClearReadOnly(dest.path);
        dest.writeAsBytesSync(bytes);
      }
    }
    return true;
  }

  final int mode = dest.statSync().mode;
  final isWritable = (mode & 0x80) != 0;
  final isExec = (mode & 0x40) != 0;
  if (bytesMatch && isWritable && (!executable || isExec)) {
    return false;
  }

  if (!isWritable) {
    _chmod('u+w', dest.path);
  }
  if (!bytesMatch) {
    dest.writeAsBytesSync(bytes);
  }
  if (executable && !isExec) {
    _chmod('+x', dest.path);
  }
  return true;
}

void _attribClearReadOnly(String path) {
  final ProcessResult res = Process.runSync(
    'attrib',
    ['-R', path],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (res.exitCode != 0) {
    throw FileSystemException('attrib -R failed (${res.stderr})', path);
  }
}

void _chmod(String mode, String path) {
  final ProcessResult res = Process.runSync(
    'chmod',
    [mode, path],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (res.exitCode != 0) {
    throw FileSystemException('chmod $mode failed (${res.stderr})', path);
  }
}

/// Checks that every workspace file exists and matches its generated output.
int runSourceFilesCheck(
  SourceFilesConfig config, {
  required String Function(String) resolveRunfile,
  StringSink? stdoutSink,
  StringSink? stderrSink,
}) {
  final StringSink out = stdoutSink ?? stdout;
  final StringSink err = stderrSink ?? stderr;

  final missing = <String>[];
  final outOfDate = <String>[];

  for (final SourceFileEntry entry in config.entries) {
    final String? committedKey = entry.committed;
    if (committedKey == null || committedKey.isEmpty) {
      missing.add(entry.workspacePath);
      err.writeln('Missing checked-in file: ${entry.workspacePath}');
      continue;
    }

    final String? generatedKey = entry.generated;
    if (generatedKey == null || generatedKey.isEmpty) {
      err.writeln(
        'source_files: missing generated path for ${entry.workspacePath}',
      );
      return 1;
    }

    final committedFile = File(resolveRunfile(committedKey));
    if (!committedFile.existsSync()) {
      missing.add(entry.workspacePath);
      err.writeln('Missing checked-in file: ${entry.workspacePath}');
      continue;
    }

    final generatedFile = File(resolveRunfile(generatedKey));
    if (!generatedFile.existsSync()) {
      err.writeln(
        'source_files: generated file not found: ${generatedFile.path}',
      );
      return 1;
    }

    final Uint8List committedBytes = committedFile.readAsBytesSync();
    final Uint8List generatedBytes = generatedFile.readAsBytesSync();
    if (!sameBytes(committedBytes, generatedBytes)) {
      outOfDate.add(entry.workspacePath);
      err.writeln('Out-of-date checked-in file: ${entry.workspacePath}');
      err.writeln(
        formatDiff(entry.workspacePath, committedBytes, generatedBytes),
      );
    }
  }

  for (final String cand in config.staleCandidates) {
    final String norm = normalizePosixPath(cand);
    if (norm.isNotEmpty) {
      err.writeln(
        'Warning: $norm looks like a generated file that is no longer in '
        'outputs (not deleted).',
      );
    }
  }

  if (missing.isNotEmpty || outOfDate.isNotEmpty) {
    err.writeln('Run `${config.updateCommand}` to update.');
    return 1;
  }

  final int count = config.entries.length;
  final noun = count == 1 ? 'file' : 'files';
  out.writeln('Checked $count $noun: all up to date.');
  return 0;
}

/// Entrypoint for the `source_files_tool` CLI binary.
int runSourceFilesCli(
  List<String> args, {
  Map<String, String>? environment,
  StringSink? stdoutSink,
  StringSink? stderrSink,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final StringSink err = stderrSink ?? stderr;

  String? configArg;
  String? workspaceArg;
  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--config') {
      if (++i >= args.length) {
        err.writeln('source_files: --config needs a value');
        return 64;
      }
      configArg = args[i];
    } else if (arg.startsWith('--config=')) {
      configArg = arg.substring('--config='.length);
    } else if (arg == '--workspace') {
      if (++i >= args.length) {
        err.writeln('source_files: --workspace needs a value');
        return 64;
      }
      workspaceArg = args[i];
    } else if (arg.startsWith('--workspace=')) {
      workspaceArg = arg.substring('--workspace='.length);
    } else {
      err.writeln('source_files: unknown argument $arg');
      return 64;
    }
  }

  final String? rawConfig = configArg ?? _nonEmpty(env[sourceFilesConfigEnv]);
  if (rawConfig == null) {
    err.writeln('source_files: --config or $sourceFilesConfigEnv is required.');
    return 64;
  }

  Runfiles? runfiles;
  String resolveRunfile(String key) {
    if (File(key).existsSync()) return key;
    runfiles ??= Runfiles.create();
    return runfiles!.rlocation(key);
  }

  final String configPath = resolveRunfile(rawConfig);
  final SourceFilesConfig config;
  try {
    final Object? decoded = jsonDecode(File(configPath).readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('config must be a JSON object');
    }
    config = SourceFilesConfig.fromJson(decoded);
  } on FormatException catch (e) {
    err.writeln('source_files: invalid config $configPath: ${e.message}');
    return 1;
  } on FileSystemException catch (e) {
    err.writeln('source_files: cannot read $configPath: ${e.message}');
    return 1;
  }

  switch (config.mode) {
    case SourceFilesMode.update:
      final String? workspace =
          workspaceArg ?? _nonEmpty(env['BUILD_WORKSPACE_DIRECTORY']);
      if (workspace == null) {
        err.writeln(
          'source_files: BUILD_WORKSPACE_DIRECTORY is not set. Run this with '
          '`bazel run` on the target.',
        );
        return 1;
      }
      return runSourceFilesUpdate(
        config,
        workspaceDir: workspace,
        resolveRunfile: resolveRunfile,
        stdoutSink: stdoutSink,
        stderrSink: stderrSink,
      );
    case SourceFilesMode.check:
      return runSourceFilesCheck(
        config,
        resolveRunfile: resolveRunfile,
        stdoutSink: stdoutSink,
        stderrSink: stderrSink,
      );
  }
}

String? _nonEmpty(String? value) =>
    value != null && value.isNotEmpty ? value : null;
