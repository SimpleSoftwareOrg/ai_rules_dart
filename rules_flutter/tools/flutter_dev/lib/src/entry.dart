/// The file the app starts from, as the stock tool's `--target` takes it.
///
/// Without `--target` the stock tool compiles `lib/main.dart`: at every hot restart, and on the web
/// from the start. So `flutter_dev` gives it the application's `main`, relative to the project
/// directory, with `/` (which the stock tool takes on every host).
library;

import 'dart:io';

import 'package:flutter_dev/src/options.dart';
import 'package:path/path.dart' as p;

/// [main] (the application's entry file, relative to [workspace]) relative to [projectDir], with
/// `/`; null when [main] is null. [given] is the user's own `-t`/`--target`, which must name the
/// same file; the file must be in the project, since the stock tool compiles the project's files.
/// [label] names the application in the messages.
///
/// [context] is the host's path style unless a test gives another; [realDirectory] resolves the
/// links of a directory as far as it exists (the identity there). The file itself is not resolved:
/// a generated `main` is a link at its source path to Bazel's output.
String? entryPoint({
  required String? main,
  required String label,
  required String workspace,
  required String projectDir,
  required String? given,
  p.Context? context,
  String Function(String)? realDirectory,
}) {
  if (main == null) return null;
  final p.Context c = context ?? p.context;
  final String Function(String) real =
      realDirectory ?? (String dir) => _realDirectory(c, dir);
  String file(String path, {required String from}) {
    final String absolute = c.normalize(
      c.isAbsolute(path) ? path : c.join(from, path),
    );
    return c.join(real(c.dirname(absolute)), c.basename(absolute));
  }

  final String project = real(c.normalize(c.absolute(projectDir)));
  final String entry = file(main, from: workspace);
  if (!c.isWithin(project, entry)) {
    throw UsageException(
      "$label's main, $main, is outside the Flutter project $projectDir; the stock tool "
      'runs a file of the project. Run flutter_dev in the directory of its pubspec.yaml.',
    );
  }
  final String relative = c.split(c.relative(entry, from: project)).join('/');
  if (given != null && !c.equals(file(given, from: projectDir), entry)) {
    throw UsageException(
      '--target $given is not the main of $label, $relative, which Bazel builds. '
      'Leave out --target, or give it $relative.',
    );
  }
  return relative;
}

/// [dir] with its links resolved as far as it exists.
String _realDirectory(p.Context c, String dir) {
  try {
    return Directory(dir).resolveSymbolicLinksSync();
  } on FileSystemException {
    final String parent = c.dirname(dir);
    if (parent == dir) return dir;
    return c.join(_realDirectory(c, parent), c.basename(dir));
  }
}

/// The `-t`/`--target` of the stock arguments [args], if any.
String? targetOption(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    final String a = args[i];
    if ((a == '-t' || a == '--target') && i + 1 < args.length) {
      return args[i + 1];
    }
    if (a.startsWith('--target=')) return a.substring('--target='.length);
    if (a.startsWith('-t') && a.length > 2 && !a.startsWith('--')) {
      return a.substring(a[2] == '=' ? 3 : 2);
    }
  }
  return null;
}
