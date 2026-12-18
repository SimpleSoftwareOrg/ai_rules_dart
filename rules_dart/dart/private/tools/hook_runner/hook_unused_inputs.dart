// Makefile depfile parsing and `unused_inputs_list` derivation for hook actions.
//
// Kept apart from `hook_runner.dart` (on `package:path` alone) so unit tests
// can exercise both POSIX and Windows path rules on any host.

import 'package:path/path.dart' as p;

/// Parses prerequisite paths from a GNU Make / Ninja depfile written by
/// `gen_kernel --depfile`.
///
/// Handles backslash line continuations (`\\\n` and `\\\r\n`), trailing
/// continuations, multiple targets and rules, Windows drive-letter colons and
/// `org-dartlang-root:///` URIs, escaped spaces (`\ `), and escaped backslashes
/// (`\\`). Returns an empty list when [content] is empty or contains no rule
/// with a `:` separator.
List<String> parseDepfile(String content) {
  if (content.trim().isEmpty) return const [];
  final deps = <String>[];
  for (final String rawLine in _logicalLines(content)) {
    final String line = rawLine.trimLeft();
    if (line.isEmpty) continue;
    final int colon = _targetSeparatorIndex(line);
    if (colon < 0) continue;
    _tokenizeDeps(line.substring(colon + 1), deps);
  }
  return deps;
}

/// Joins backslash line continuations (`\\\n`, `\\\r\n`) and strips an
/// unescaped trailing backslash at EOF.
List<String> _logicalLines(String content) {
  final lines = <String>[];
  final current = StringBuffer();
  var i = 0;
  while (i < content.length) {
    final String c = content[i];
    if (c == r'\') {
      if (i + 1 >= content.length) {
        // Trailing continuation at EOF: drop it cleanly.
        i++;
      } else if (content[i + 1] == '\n') {
        current.write(' ');
        i += 2;
      } else if (i + 2 < content.length &&
          content[i + 1] == '\r' &&
          content[i + 2] == '\n') {
        current.write(' ');
        i += 3;
      } else if (content[i + 1] == r'\') {
        // Keep escaped backslash intact for target/dep tokenization.
        current.write(r'\\');
        i += 2;
      } else {
        current
          ..write(r'\')
          ..write(content[i + 1]);
        i += 2;
      }
    } else if (c == '\r') {
      if (i + 1 < content.length && content[i + 1] == '\n') {
        i++;
      }
      lines.add(current.toString());
      current.clear();
      i++;
    } else if (c == '\n') {
      lines.add(current.toString());
      current.clear();
      i++;
    } else {
      current.write(c);
      i++;
    }
  }
  if (current.isNotEmpty) {
    lines.add(current.toString());
  }
  return lines;
}

/// Index of the unescaped `:` separating targets from prerequisites on [line],
/// or `-1` when none is present.
///
/// Only a `:` followed by whitespace or end-of-line counts, so Windows drive
/// prefixes (`C:\...`, `C:/...`) and scheme URIs (`org-dartlang-root:///...`)
/// inside targets are never mistaken for the separator.
int _targetSeparatorIndex(String line) {
  var i = 0;
  while (i < line.length) {
    final String c = line[i];
    if (c == r'\') {
      i += i + 1 < line.length ? 2 : 1;
      continue;
    }
    if (c == ':') {
      if (i + 1 == line.length || line[i + 1] == ' ' || line[i + 1] == '\t') {
        return i;
      }
    }
    i++;
  }
  return -1;
}

void _tokenizeDeps(String depsPart, List<String> out) {
  final current = StringBuffer();
  var i = 0;
  while (i < depsPart.length) {
    final String c = depsPart[i];
    if (c == ' ' || c == '\t') {
      if (current.isNotEmpty) {
        out.add(current.toString());
        current.clear();
      }
      i++;
    } else if (c == r'\') {
      if (i + 1 >= depsPart.length) {
        i++;
      } else {
        final String next = depsPart[i + 1];
        if (next == ' ' || next == r'\' || next == ':' || next == '#') {
          current.write(next);
          i += 2;
        } else {
          // Single-backslash Windows separator (e.g. `C:\foo`) when not escaped.
          current.write(r'\');
          i++;
        }
      }
    } else {
      current.write(c);
      i++;
    }
  }
  if (current.isNotEmpty) {
    out.add(current.toString());
  }
}

/// Returns the exec-root-relative [candidateInputs] that do not appear in
/// [depfileReads].
///
/// When [depfileReads] is empty (for example when the depfile is missing or
/// empty, so nothing is known to be read), returns an empty list so Bazel
/// keeps all inputs unconditional rather than falsely pruning everything.
///
/// When [isDirectory] reports a candidate input as a directory (such as a
/// `dart_closure` TreeArtifact forwarded with `expand_directories = False`),
/// keeps it whenever any path in [depfileReads] lies inside it.
List<String> unusedCompileInputs({
  required List<String> candidateInputs,
  required List<String> depfileReads,
  required String execRoot,
  String? resolvedExecRoot,
  String? scheme,
  String? binRoot,
  bool Function(String path)? isDirectory,
  p.Context? context,
}) {
  if (depfileReads.isEmpty || candidateInputs.isEmpty) return const [];
  final p.Context ctx = context ?? p.context;
  final isWindows = ctx.style == p.Style.windows;
  final String? schemePrefix = scheme != null && scheme.isNotEmpty
      ? '$scheme:///'
      : null;
  final readPaths = <String>{};
  for (final raw in depfileReads) {
    if (raw.startsWith('file://')) {
      readPaths.add(
        _canonicalExecPath(
          Uri.parse(raw).toFilePath(windows: isWindows),
          execRoot: execRoot,
          context: ctx,
        ),
      );
    } else if (schemePrefix != null && raw.startsWith(schemePrefix)) {
      final Uri? parsed = Uri.tryParse(raw);
      final String stripped = parsed != null && parsed.path.startsWith('/')
          ? parsed.path.substring(1)
          : raw.substring(schemePrefix.length);
      readPaths.add(
        _canonicalExecPath(stripped, execRoot: execRoot, context: ctx),
      );
      if (binRoot != null && binRoot.isNotEmpty) {
        readPaths.add(
          _canonicalExecPath(
            ctx.join(binRoot, stripped),
            execRoot: execRoot,
            context: ctx,
          ),
        );
      }
    } else {
      readPaths.add(_canonicalExecPath(raw, execRoot: execRoot, context: ctx));
    }
  }
  bool isRead(String path, {required bool isDir}) {
    if (readPaths.contains(path)) return true;
    if (!isDir) return false;
    for (final readPath in readPaths) {
      if (ctx.isWithin(path, readPath)) return true;
    }
    return false;
  }

  final unused = <String>[];
  final String? resolvedRoot =
      resolvedExecRoot != null && resolvedExecRoot != execRoot
      ? resolvedExecRoot
      : null;
  for (final input in candidateInputs) {
    final String direct = _canonicalExecPath(
      input,
      execRoot: execRoot,
      context: ctx,
    );
    final String? resolved = resolvedRoot == null
        ? null
        : _canonicalExecPath(input, execRoot: resolvedRoot, context: ctx);
    final bool isDir =
        isDirectory != null &&
        (isDirectory(direct) || (resolved != null && isDirectory(resolved)));
    if (isRead(direct, isDir: isDir)) continue;
    if (resolved != null && isRead(resolved, isDir: isDir)) continue;
    unused.add(input);
  }
  return unused;
}

/// Returns the package's own `.dart` sources in [ownDartInputs] that the build
/// hook did not declare in [declaredDependencies].
///
/// When [declaredDependencies] is empty (nothing is known to be read), returns
/// an empty list so Bazel reruns the action on all inputs as before.
///
/// Matches both exact file paths and directory dependencies (either ending with
/// `/` or `\` in the URI, or matching [isDirectory]), and compares both direct
/// exec-root paths and symlink-resolved targets so a hook that resolved
/// `packageRoot` or individual source symlinks is never falsely pruned.
List<String> unusedBuildHookInputs({
  required List<String> ownDartInputs,
  required List<Uri> declaredDependencies,
  required String execRoot,
  String? resolvedExecRoot,
  String? packageRoot,
  String? Function(String path)? resolveSymlinks,
  bool Function(String path)? isDirectory,
  p.Context? context,
}) {
  if (declaredDependencies.isEmpty || ownDartInputs.isEmpty) return const [];
  final p.Context ctx = context ?? p.context;
  final isWindows = ctx.style == p.Style.windows;
  final declaredFiles = <String>{};
  final declaredDirs = <String>[];

  void addDeclared(String absPath, {required bool asDir}) {
    final String canonical = ctx.canonicalize(absPath);
    if (asDir) {
      declaredDirs.add(canonical);
    } else {
      declaredFiles.add(canonical);
    }
    if (resolveSymlinks != null) {
      final String? target = resolveSymlinks(absPath);
      if (target != null) {
        final String canonicalTarget = ctx.canonicalize(target);
        if (asDir) {
          declaredDirs.add(canonicalTarget);
        } else {
          declaredFiles.add(canonicalTarget);
        }
      }
    }
  }

  for (final depUri in declaredDependencies) {
    if (depUri.hasScheme && depUri.scheme != 'file') continue;
    final String depRaw = depUri.hasScheme
        ? depUri.toFilePath(windows: isWindows)
        : depUri.path;
    final bool uriLooksDir =
        depUri.path.endsWith('/') ||
        depRaw.endsWith('/') ||
        depRaw.endsWith(r'\');
    if (ctx.isAbsolute(depRaw)) {
      final bool dir =
          uriLooksDir || (isDirectory != null && isDirectory(depRaw));
      addDeclared(depRaw, asDir: dir);
    } else {
      final String fromExec = ctx.join(execRoot, depRaw);
      final bool dirFromExec =
          uriLooksDir || (isDirectory != null && isDirectory(fromExec));
      addDeclared(fromExec, asDir: dirFromExec);
      if (packageRoot != null) {
        final String fromPkg = ctx.join(packageRoot, depRaw);
        final bool dirFromPkg =
            uriLooksDir || (isDirectory != null && isDirectory(fromPkg));
        addDeclared(fromPkg, asDir: dirFromPkg);
      }
    }
  }

  bool isDeclared(String candidateAbs) {
    final String canonical = ctx.canonicalize(candidateAbs);
    if (declaredFiles.contains(canonical)) return true;
    for (final dir in declaredDirs) {
      if (ctx.isWithin(dir, canonical)) return true;
    }
    return false;
  }

  final unused = <String>[];
  for (final input in ownDartInputs) {
    final String direct = ctx.join(execRoot, input);
    if (isDeclared(direct)) continue;
    if (resolvedExecRoot != null &&
        resolvedExecRoot != execRoot &&
        isDeclared(ctx.join(resolvedExecRoot, input))) {
      continue;
    }
    if (resolveSymlinks != null) {
      final String? resolved = resolveSymlinks(direct);
      if (resolved != null && isDeclared(resolved)) continue;
    }
    unused.add(input);
  }
  return unused;
}

String _canonicalExecPath(
  String path, {
  required String execRoot,
  required p.Context context,
}) => context.canonicalize(
  context.isAbsolute(path) ? path : context.join(execRoot, path),
);
