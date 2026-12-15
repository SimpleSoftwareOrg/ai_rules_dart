// Which inputs of a hook action it did not read, for Bazel's
// `unused_inputs_list`: an edit of one of them reruns nothing.
import 'dart:io';

import 'package:path/path.dart' as p;

/// The files a Ninja depfile names after its target: names are separated by
/// spaces, and a space or a backslash of a name is escaped by a backslash.
Set<String> depfileInputs(String depfile) {
  final int colon = depfile.indexOf(': ');
  if (colon < 0) return const {};
  final files = <String>{};
  final name = StringBuffer();
  void end() {
    if (name.isNotEmpty) files.add('$name');
    name.clear();
  }

  final String text = depfile.substring(colon + 2);
  for (var i = 0; i < text.length; i++) {
    final String c = text[i];
    if (c == r'\' && i + 1 < text.length) {
      name.write(text[++i]);
    } else if (c == ' ' || c == '\n' || c == '\r') {
      end();
    } else {
      name.write(c);
    }
  }
  end();
  return files;
}

/// The [inputs] that are none of [used] and under no directory of [used].
///
/// A path of either list is relative to [cwd] or absolute. An input counts as
/// used by its own path or by the file it links to (a sandbox holds links).
/// Where [used] is empty, nothing is known, so no input is unused.
List<String> unusedInputs(
  Iterable<String> inputs,
  Iterable<String> used,
  String cwd, {
  String Function(String path)? resolve,
}) {
  String full(String path) => p.normalize(p.join(cwd, path));
  final Set<String> read = {for (final path in used) full(path)};
  if (read.isEmpty) return const [];
  bool isRead(String path) {
    for (var at = path; ; at = p.dirname(at)) {
      if (read.contains(at)) return true;
      if (p.dirname(at) == at) return false;
    }
  }

  final String Function(String) real =
      resolve ?? (path) => File(path).resolveSymbolicLinksSync();
  return [
    for (final input in inputs)
      if (!isRead(full(input)) && !isRead(p.normalize(real(full(input)))))
        input,
  ];
}
