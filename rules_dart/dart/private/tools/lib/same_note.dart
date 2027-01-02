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
import 'dart:io';
import 'dart:typed_data';

import 'worker_protocol.dart' show checksumOf, isOutputAsSent;

/// The one file of a directory that is the same as the shared one.
const sameNoteName = 'same_as_shared.json';

/// The format of the note. A reader refuses any other.
const sameNoteVersion = 1;

/// The length of a file and the [checksumOf] what is in it.
typedef NotedFile = ({int length, int sum});

/// What a note says of the file that holds [bytes].
NotedFile notedFileOf(Uint8List bytes) =>
    (length: bytes.length, sum: checksumOf(bytes));

/// The notes that a worker has read, as to read and parse one costs as much as
/// all else a link or a page does for a module that did not change.
class SharedNotes {
  /// Keeps the [most] notes that were used last. One has less than 1 KB, for
  /// most modules.
  SharedNotes({this.most = 8192});

  final int most;

  /// By the directory, the least recently used first.
  final Map<String, ({Uint8List digest, SharedDirectory note})> _kept = {};

  /// As [SharedDirectory.of], for a note with the [digest] that Bazel gives for
  /// it in a request that came at [arrival] or later (see [isOutputAsSent]).
  SharedDirectory? of(
    String dir,
    String shared,
    Uint8List? digest,
    DateTime arrival,
  ) {
    final ({Uint8List digest, SharedDirectory note})? kept = _kept.remove(dir);
    if (digest == null || digest.isEmpty) {
      return SharedDirectory.of(dir, shared);
    }
    if (kept != null &&
        kept.note.shared == shared &&
        _sameBytes(kept.digest, digest)) {
      _kept[dir] = kept;
      return kept.note;
    }
    final path = '$dir/$sameNoteName';
    final Uint8List bytes = File(path).readAsBytesSync();
    final note = SharedDirectory(
      dir,
      shared,
      utf8.decode(bytes, allowMalformed: true),
    );
    if (most > 0 && isOutputAsSent(path, digest, bytes, arrival)) {
      // A copy, as a digest may be a view of the whole request.
      _kept[dir] = (digest: Uint8List.fromList(digest), note: note);
      if (_kept.length > most) _kept.remove(_kept.keys.first);
    }
    return note;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Reads the notes, and what they are compared with.
///
/// A worker keeps one for all its requests. It then reads a file once for each
/// digest that Bazel gives for it, and an edit costs one module's files rather
/// than all of them.
class NotedFiles {
  /// What Bazel says of each input of the request, by its path. Empty for a
  /// program that is no worker: every file is then read.
  Map<String, Uint8List> inputs = const {};

  /// When the request came, at the earliest (see [isOutputAsSent]).
  DateTime arrival = DateTime.fromMillisecondsSinceEpoch(0);

  final SharedNotes _notes = SharedNotes();

  /// As [SharedDirectory.of].
  SharedDirectory? noteOf(String dir, String shared) =>
      _notes.of(dir, shared, inputs['$dir/$sameNoteName'], arrival);

  /// By the digest that Bazel gives, the least recently used first.
  final Map<String, NotedFile> _kept = {};

  /// An entry has about 200 bytes.
  static const int _maxKept = 1 << 15;

  /// What is at [path], null for nothing.
  NotedFile? at(String path) {
    final Uint8List digest = inputs[path] ?? Uint8List(0);
    final key = String.fromCharCodes(digest);
    final NotedFile? kept = digest.isEmpty ? null : _kept.remove(key);
    if (kept != null) return _kept[key] = kept;
    final file = File(path);
    if (!file.existsSync()) return null;
    final Uint8List bytes = file.readAsBytesSync();
    final NotedFile found = notedFileOf(bytes);
    if (digest.isNotEmpty && isOutputAsSent(path, digest, bytes, arrival)) {
      _kept[key] = found;
      if (_kept.length > _maxKept) _kept.remove(_kept.keys.first);
    }
    return found;
  }
}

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
  /// Names both directories in [message].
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

  /// The note of the directory [dir], read at [shared], or null when [dir] holds
  /// files of its own.
  static SharedDirectory? of(String dir, String shared) {
    final note = File('$dir/$sameNoteName');
    if (!note.existsSync()) return null;
    return SharedDirectory(
      dir,
      shared,
      utf8.decode(note.readAsBytesSync(), allowMalformed: true),
    );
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

  /// Checks no more than that the file [name] of [shared] has the length that
  /// the note lists, where it lists the file.
  void checkLength(String name) {
    final NotedFile? noted = files[name];
    if (noted == null) return;
    final file = File('$shared/$name');
    if (!file.existsSync()) fail('$shared/$name is missing');
    if (file.lengthSync() != noted.length) {
      fail('$shared/$name is not the file the note means');
    }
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
