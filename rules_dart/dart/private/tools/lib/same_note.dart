/// The note that stands in an output directory of a flavour's module in place
/// of a copy of the shared module's: "the same as the shared one".
///
/// An application's modules compile once and are shared. For each application
/// a fix-up asks whether a module would come out different with that target's
/// environment (see `module_env.dart`). When it would not, and the rules ask
/// for it (`--fixup-note`), the fix-up writes one file, [sameNoteName], into
/// each output directory of the module, which holds nothing else.
///
/// Whoever reads such a directory is given the shared one beside it, by its
/// path on the command line, and reads that one. The note names no path: one
/// inside a file would be wrong in a sandbox, with mapped paths and on another
/// machine. It lists each file of the shared directory with its length and its
/// [checksumOf], and a reader compares them with what it takes. So a shared
/// directory that is missing, damaged, of another compiler or simply another
/// module's is an error that names both, and never a wrong program. The
/// checksum is not SHA-256, which costs a hundred times as much here: a page of
/// web modules has tens of megabytes.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'worker_protocol.dart' show checksumOf;

/// The one file of a directory that is the same as the shared one.
const sameNoteName = 'same_as_shared.json';

/// The format of the note. A reader refuses any other.
const sameNoteVersion = 1;

/// The length of a file and the [checksumOf] what is in it.
typedef NotedFile = ({int length, int sum});

/// What a note says of the file that holds [bytes].
NotedFile notedFileOf(Uint8List bytes) =>
    (length: bytes.length, sum: checksumOf(bytes));

/// The text of the note for a directory with [files], by their path below it,
/// with `/` between its segments.
String sameNoteText(Map<String, NotedFile> files) {
  final List<String> names = files.keys.toList()..sort();
  return '${jsonEncode({
    'version': sameNoteVersion,
    'files': {
      for (final name in names) name: [files[name]!.length, files[name]!.sum],
    },
  })}\n';
}

/// A note and the shared directory do not go together.
class SharedDirectoryException extends FormatException {
  const SharedDirectoryException(super.message);
}

/// A directory with a note, and the shared one that is read in its place.
///
/// Every fault is a [SharedDirectoryException] that names both.
class SharedDirectory {
  /// The directory [dir], whose note holds [text], read at [shared].
  SharedDirectory(this.dir, this.shared, String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      fail('the note is damaged');
    }
    if (json is! Map<String, Object?>) fail('the note is damaged');
    if (json['version'] != sameNoteVersion) {
      fail('another version of the rules wrote the note');
    }
    final Object? listed = json['files'];
    if (listed is! Map<String, Object?>) fail('the note is damaged');
    for (final MapEntry(key: name, :value) in listed.entries) {
      if (value case [final int length, final int sum]) {
        files[name] = (length: length, sum: sum);
      } else {
        fail('the note is damaged');
      }
    }
  }

  /// The directory that holds the note.
  final String dir;

  /// The directory that holds the files.
  final String shared;

  /// Each file of [shared], by its path below it.
  final Map<String, NotedFile> files = {};

  /// Checks that the file [name] of [shared] is the one the note means:
  /// [found] is what is there, null for nothing.
  void check(String name, NotedFile? found) {
    final NotedFile? noted = files[name];
    if (noted == null) fail('the note does not list $name');
    if (found == null) fail('$shared/$name is missing');
    if (found != noted) fail('$shared/$name is not the file the note means');
  }

  /// Refuses [dir] and [shared], for [reason].
  Never fail(String reason) => throw SharedDirectoryException(
    '$dir/$sameNoteName says that the module is the same as the shared one in '
    '$shared, but $reason.',
  );
}

/// The fault of a request that names no shared directory for [dir], which has a
/// note.
SharedDirectoryException unnamedShared(String dir) => SharedDirectoryException(
  '$dir/$sameNoteName says that the module is the same as the shared one, but '
  'the request does not name the shared one.',
);
