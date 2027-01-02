// Writes the patched files of the reload compiler's sources into a directory
// that is laid over the pinned Dart SDK sources.
//
// The pinned sources stay as they were fetched: only the files that a patch
// changes, and the files that the rules add or replace, are written. The patch
// is applied here and not by a `patch` program, which Windows does not have.
//
// It runs from source, by the VM of the Dart SDK that the compiler is built
// for, so it imports nothing but `dart:` libraries.
//
// A hunk has to match the source exactly. It may have moved: then it must match
// at one place only. Anything else is an error that names the Dart version, the
// patch and the file, because a patch in the wrong place is a wrong compiler.
import 'dart:io';

void main(List<String> args) {
  final patches = <String>[];
  final additions = <String, String>{};
  var version = '';
  var source = '';
  var output = '';
  for (final arg in args) {
    final int equals = arg.indexOf('=');
    final String name = equals < 0 ? arg : arg.substring(0, equals);
    final String value = equals < 0 ? '' : arg.substring(equals + 1);
    switch (name) {
      case '--sdk-version':
        version = value;
      case '--source':
        source = value;
      case '--output':
        output = value;
      case '--patch':
        patches.add(value);
      case '--add':
        final int split = value.indexOf('=');
        additions[value.substring(0, split)] = value.substring(split + 1);
      default:
        stderr.writeln('patch_sources: unknown argument $arg');
        exit(64);
    }
  }
  try {
    writePatchedSources(
      version: version,
      source: source,
      output: output,
      patches: patches,
      additions: additions,
    );
  } on PatchException catch (e) {
    stderr.writeln(e);
    exit(1);
  }
}

/// Why a patch does not fit.
class PatchException implements Exception {
  /// A patch that does not fit, for the reason [message].
  PatchException(this.message);

  /// The reason, with what the reader needs to find the place.
  final String message;

  @override
  String toString() => message;
}

/// Writes to the directory [output] the files below [source] that [patches]
/// change, and [additions], which maps a path below [output] to the file it is
/// a copy of.
///
/// Throws a [PatchException] that names [version] when a patch does not apply.
void writePatchedSources({
  required String version,
  required String source,
  required String output,
  required List<String> patches,
  required Map<String, String> additions,
}) {
  final written = <String, String>{
    for (final MapEntry(:key, :value) in additions.entries)
      key: File(value).readAsStringSync(),
  };
  for (final patch in patches) {
    Never refuse(String problem) => throw PatchException(
      'The reload compiler of Dart $version cannot be built: '
      'the patch $patch does not apply. $problem\n'
      'The patch has to be made again for the sources of Dart $version.',
    );
    final List<FilePatch> files;
    try {
      files = parsePatch(File(patch).readAsStringSync());
    } on PatchException catch (e) {
      refuse(e.message);
    }
    for (final file in files) {
      if (additions.containsKey(file.path)) {
        refuse('The rules replace ${file.path} as a whole.');
      }
      final original = File('$source/${file.path}');
      if (!written.containsKey(file.path) && !original.existsSync()) {
        refuse('There is no ${file.path}.');
      }
      try {
        written[file.path] = applyHunks(
          written[file.path] ?? original.readAsStringSync(),
          file.hunks,
        );
      } on PatchException catch (e) {
        refuse('${file.path}: ${e.message}');
      }
    }
  }
  written.forEach((path, text) {
    File('$output/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text);
  });
}

/// What a patch changes in one file.
class FilePatch {
  /// The change of [path] by [hunks].
  FilePatch(this.path, this.hunks);

  /// The path below the root of the sources, without the `a/` of the patch.
  final String path;

  /// The changes, in the order of the file.
  final List<Hunk> hunks;
}

/// One change: the lines [before] of a file become [after].
class Hunk {
  /// A change that the patch places at [line].
  Hunk(this.header, this.line, this.before, this.after);

  /// The `@@` line of the patch.
  final String header;

  /// The line of the file that the change begins at, counted from 0.
  final int line;

  /// The lines that the file must have.
  final List<String> before;

  /// The lines that take their place.
  final List<String> after;
}

final RegExp _hunkHeader = RegExp(
  r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@',
);

/// Reads a unified diff whose paths begin with `a/` and `b/`.
///
/// It may change files, but not add, delete or rename one. Between two files
/// only empty lines and the `diff --git` and `index` lines of git may stand:
/// any other line may be a change, which must not get lost.
List<FilePatch> parsePatch(String text) {
  // A checkout on Windows may have given the patch other line ends.
  final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
  if (lines.last.isEmpty) lines.removeLast();
  final files = <FilePatch>[];
  var i = 0;
  while (i < lines.length) {
    if (!lines[i].startsWith('--- ')) {
      final String line = lines[i];
      if (line.isNotEmpty &&
          !line.startsWith('diff --git ') &&
          !line.startsWith('index ')) {
        throw PatchException('Line ${i + 1} belongs to no hunk: $line');
      }
      i++;
      continue;
    }
    final String from = _path(lines[i], 'a/', i);
    if (i + 1 == lines.length || !lines[i + 1].startsWith('+++ ')) {
      throw PatchException('Line ${i + 2} is not the +++ line of $from.');
    }
    if (_path(lines[i + 1], 'b/', i + 1) != from) {
      throw PatchException('It renames $from, which is not supported.');
    }
    i += 2;
    final hunks = <Hunk>[];
    while (i < lines.length && lines[i].startsWith('@@')) {
      final String header = lines[i];
      final RegExpMatch? match = _hunkHeader.firstMatch(header);
      if (match == null) {
        throw PatchException('Line ${i + 1} is no hunk header: $header');
      }
      final int start = int.parse(match[1]!);
      final int beforeCount = int.parse(match[2] ?? '1');
      final int afterCount = int.parse(match[4] ?? '1');
      final before = <String>[];
      final after = <String>[];
      i++;
      while (before.length < beforeCount || after.length < afterCount) {
        final String line = i < lines.length ? lines[i] : r'\';
        // An editor may have taken the space of an empty line.
        final String kind = line.isEmpty ? ' ' : line[0];
        final String content = line.isEmpty ? '' : line.substring(1);
        if (kind != ' ' && kind != '-' && kind != '+') {
          throw PatchException('The hunk $header of $from ends too early.');
        }
        if (kind != '+') before.add(content);
        if (kind != '-') after.add(content);
        i++;
      }
      if (before.length != beforeCount || after.length != afterCount) {
        throw PatchException('The hunk $header of $from has a wrong length.');
      }
      if (i < lines.length &&
          lines[i].startsWith(RegExp(r'[-+\\ ]')) &&
          !lines[i].startsWith('--- ')) {
        throw PatchException('The hunk $header of $from is too long.');
      }
      if (before.isEmpty) {
        throw PatchException('The hunk $header of $from has no context.');
      }
      hunks.add(Hunk(header, start - 1, before, after));
    }
    if (hunks.isEmpty) throw PatchException('It has no hunk for $from.');
    files.add(FilePatch(from, hunks));
  }
  if (files.isEmpty) throw PatchException('It changes no file.');
  return files;
}

/// The path of a `---` or `+++` line, which ends at a tab.
String _path(String line, String prefix, int index) {
  final String path = line.substring(4).split('\t').first.trimRight();
  if (!path.startsWith(prefix) || path.split('/').contains('..')) {
    throw PatchException(
      'Line ${index + 1} names no file below $prefix: $path',
    );
  }
  return path.substring(prefix.length);
}

/// [text] with [hunks] applied.
///
/// A hunk that is not where the patch says is looked for in the rest of the
/// file, and has to be there once.
String applyHunks(String text, List<Hunk> hunks) {
  final List<String> lines = text.split('\n');
  final result = <String>[];
  var done = 0; // The lines of the file that are in the result.
  var moved = 0; // How far the last hunk was from its place.
  for (final hunk in hunks) {
    bool fits(int at) {
      if (at < done || at + hunk.before.length > lines.length) return false;
      for (var i = 0; i < hunk.before.length; i++) {
        if (lines[at + i] != hunk.before[i]) return false;
      }
      return true;
    }

    int at = hunk.line + moved;
    if (!fits(at)) {
      final places = <int>[
        for (var i = done; i < lines.length; i++)
          if (fits(i)) i,
      ];
      if (places.length != 1) {
        throw PatchException(
          places.isEmpty
              ? 'its lines for the hunk ${hunk.header} are different.'
              : 'the hunk ${hunk.header} fits at the lines '
                    '${places.map((p) => p + 1).join(', ')}.',
        );
      }
      at = places.single;
    }
    moved = at - hunk.line;
    result
      ..addAll(lines.getRange(done, at))
      ..addAll(hunk.after);
    done = at + hunk.before.length;
  }
  result.addAll(lines.getRange(done, lines.length));
  return result.join('\n');
}
