/// File plan types, diff rendering, and write-or-print-missing helpers.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// A new file to be created by `init`.
class PlannedFileCreate {
  /// Creates a [PlannedFileCreate].
  const PlannedFileCreate({
    required this.absolutePath,
    required this.displayPath,
    required this.content,
  });

  /// Destination file path on disk.
  final String absolutePath;

  /// Path relative to the workspace root for output and diffs.
  final String displayPath;

  /// Full file text to write.
  final String content;
}

/// An existing file that `init` never overwrites, along with the missing
/// snippet.
class ExistingFileAddition {
  /// Creates an [ExistingFileAddition].
  const ExistingFileAddition({
    required this.displayPath,
    required this.reason,
    required this.snippet,
  });

  /// Path relative to the workspace root.
  final String displayPath;

  /// Short explanation of why the snippet is needed.
  final String reason;

  /// Text snippet the user should add to the existing file.
  final String snippet;
}

/// The file changes an initializer will write or print.
class InitFilePlan {
  /// Creates an [InitFilePlan].
  const InitFilePlan({required this.creates, required this.additions});

  /// New files to write (never includes files that already exist).
  final List<PlannedFileCreate> creates;

  /// Snippets to print for existing files without modifying them.
  final List<ExistingFileAddition> additions;

  /// Whether there is nothing to create or print.
  bool get isEmpty => creates.isEmpty && additions.isEmpty;

  /// Writes every planned new file and prints every missing snippet.
  void write(StringSink out) {
    for (final PlannedFileCreate create in creates) {
      final file = File(create.absolutePath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(create.content);
      out.writeln('Created ${create.displayPath}');
    }

    for (final ExistingFileAddition addition in additions) {
      out.writeln();
      printAddition(addition, out);
    }
  }

  /// Prints the dry-run diffs and missing snippets without writing files.
  void printDryRun(StringSink out) {
    for (final PlannedFileCreate create in creates) {
      out.writeln();
      out.writeln(formatCreateDiff(create));
    }

    for (final ExistingFileAddition addition in additions) {
      out.writeln();
      printAddition(addition, out);
    }
  }
}

/// Prints one existing-file addition in the `init` output format.
void printAddition(ExistingFileAddition addition, StringSink out) {
  out.writeln(
    'Existing file left unchanged: ${addition.displayPath} (${addition.reason})',
  );
  out.writeln('Add to ${addition.displayPath}:');
  out.writeln('---');
  out.writeln(addition.snippet);
  out.writeln('---');
}

/// Renders a unified-diff style preview for a [PlannedFileCreate].
String formatCreateDiff(PlannedFileCreate create) {
  final List<String> lines = create.content.split('\n');
  // Drop trailing empty element from final newline when counting lines.
  final int count = lines.isNotEmpty && lines.last.isEmpty
      ? lines.length - 1
      : lines.length;
  final String body = lines
      .take(count)
      .map((String line) => '+$line')
      .join('\n');
  return '--- /dev/null\n'
      '+++ b/${create.displayPath}\n'
      '@@ -0,0 +1,$count @@\n'
      '$body';
}

/// Joins a workspace-relative path using POSIX separators.
String workspaceDisplayPath(String path, String workspaceRoot) {
  final String rel = p.posix.normalize(
    p.posix.joinAll(p.split(p.relative(path, from: workspaceRoot))),
  );
  return rel == '.' ? '' : rel;
}
