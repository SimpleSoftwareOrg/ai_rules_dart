/// A test's files, laid out from the runfiles manifest where Bazel made no
/// runfiles tree.
///
/// A test finds its goldens and fixtures by path: relative to its own file, or
/// to the project directory it runs in. Bazel makes a runfiles tree that has
/// them there, but on Windows only with `--enable_runfiles`: without it a
/// manifest names where each file really is, and the directory the test starts
/// in is empty. rules_dart's launcher does the same for `dart_test`
/// (`dart/private/tools/test_runner_workspace.dart`); this module also runs
/// with older rules_dart releases, so it has its own.
library;

import 'dart:io';

import 'copy_file.dart';

/// One file or directory of the workspace: its path below the workspace's
/// runfiles directory, and where it really is.
typedef WorkspaceEntry = ({String path, String real});

/// The runfiles manifest of the test at [executable], or null without one.
String? findRunfilesManifest(Map<String, String> env, String executable) {
  final String manifest = env['RUNFILES_MANIFEST_FILE'] ?? '';
  final String runfiles = env['RUNFILES_DIR'] ?? '';
  for (final candidate in [
    if (manifest.isNotEmpty) manifest,
    if (runfiles.isNotEmpty) ...['$runfiles/MANIFEST', '${runfiles}_manifest'],
    '$executable.runfiles_manifest',
    '$executable.runfiles/MANIFEST',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// The entries of [workspace] in the [lines] of a runfiles manifest, without
/// those whose runfiles path is in [except].
///
/// A line is `<runfiles path> <real path>`. One that starts with a space writes
/// a space, a newline and a backslash in either path as `\s`, `\n` and `\b`.
List<WorkspaceEntry> workspaceEntries(
  Iterable<String> lines,
  String workspace, {
  Set<String> except = const {},
}) {
  final prefix = '$workspace/';
  final entries = <WorkspaceEntry>[];
  for (final line in lines) {
    final bool escaped = line.startsWith(' ');
    final int space = line.indexOf(' ', escaped ? 1 : 0);
    if (space < 0) continue;
    String path = line.substring(escaped ? 1 : 0, space);
    String real = line.substring(space + 1);
    if (escaped) {
      path = _unescape(path);
      real = _unescape(real);
    }
    if (!path.startsWith(prefix) || except.contains(path)) continue;
    entries.add((path: path.substring(prefix.length), real: real));
  }
  return entries;
}

String _unescape(String text) => text.replaceAllMapped(
  RegExp(r'\\([snb])'),
  (match) => switch (match[1]) {
    's' => ' ',
    'n' => '\n',
    _ => r'\',
  },
);

/// Whether every one of [entries] that exists is at its path below [root].
bool entriesInPlace(List<WorkspaceEntry> entries, String root) => entries.every(
  (entry) => _exists('$root/${entry.path}') || !_exists(entry.real),
);

bool _exists(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

/// Copies [entries] to their paths below [into], directories whole.
void layOutEntries(List<WorkspaceEntry> entries, String into) {
  for (final entry in entries) {
    final target = '$into/${entry.path}';
    if (FileSystemEntity.isDirectorySync(entry.real)) {
      Directory(target).createSync(recursive: true);
      for (final FileSystemEntity child in Directory(
        entry.real,
      ).listSync(recursive: true)) {
        final below = '$target${child.path.substring(entry.real.length)}';
        if (child is Directory) {
          Directory(below).createSync(recursive: true);
        } else if (child is File) {
          _copy(child.path, below);
        }
      }
    } else if (File(entry.real).existsSync()) {
      _copy(entry.real, target);
    }
  }
}

void _copy(String from, String to) {
  File(to).parent.createSync(recursive: true);
  copyFollowingLinks(from, to);
}
