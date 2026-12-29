/// Unpacks the archive of a macOS app so that nothing lands outside its folder.
///
/// `desktop_export.dart` and `macos_notarize.dart` share it, on every system.
/// No other tool reads the archive, so what was checked is what is written.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'zip_reader.dart';
import 'zip_unpack.dart';
import 'zip_writer.dart' show CrcAndSizeSink;

/// Links followed for one target before it counts as endless, as on macOS.
const int _maxLinkSteps = 32;

/// Characters that no app needs in a name.
final RegExp _unsafeCharacters = RegExp(r'[\x00-\x1f\x7f\\]');

/// What a file starts with that keeps the extended attributes of another one.
/// Its name is the other one's with `._` in front, beside it or in `__MACOSX`.
const List<int> _attributesMark = [0x00, 0x05, 0x16, 0x07];

/// In which attributes `codesign` keeps the signature of a script.
const String _signatureMark = 'com.apple.cs.';

/// Unpacks the app archive [zipBytes] into the empty folder [into] and returns
/// the folder of the app.
///
/// Throws a [FormatException] when the archive lists something that no app
/// needs, before anything is written. Then every link is followed on the disk,
/// which has the last word, and every file is compared with the list: a
/// [FileSystemException] names one that differs.
///
/// Extended attributes and what stands beside the app are checked too, but not
/// unpacked. [note] gets a line about each of the two, and [unpacked] the
/// entries of [zipBytes] that were unpacked.
Directory unpackApp(
  Uint8List zipBytes,
  Directory into, {
  void Function(String line)? note,
  Set<String>? unpacked,
}) {
  unpacked ??= {};
  final List<ZipRawEntry> entries = readZipRawEntries(zipBytes, whole: true);
  final Set<String> attributes = {
    for (final entry in entries)
      if (_isAttributes(entry)) entry.path,
  };
  final String name = _checkNames(entries);
  final wanted = <ZipRawEntry>[];
  final beside = <String>[];
  final Set<String> tops = {
    for (final entry in entries)
      if (!attributes.contains(entry.path)) entry.path.split('/').first,
  };
  for (final entry in entries) {
    if (entry.isSymlink) {
      final List<String> path = entry.path.split('/');
      _followLink(path.length == 1 ? path : path.skip(1), readZipLink(entry));
    }
    if (attributes.contains(entry.path)) {
      _checkNoSignature(entry, tops);
    } else if (entry.path.startsWith('$name/')) {
      wanted.add(entry);
      continue;
    } else if (!entry.isDirectory) {
      beside.add(entry.path);
    }
    _checkContent(entry);
  }

  for (final entry in wanted) {
    final path = '${into.path}/${entry.path}';
    if (entry.isDirectory) {
      Directory(path).createSync(recursive: true);
      continue;
    }
    File(path).parent.createSync(recursive: true);
    if (!entry.isSymlink) writeZipFile(entry, path);
  }
  // The files are complete before the first link.
  for (final entry in wanted) {
    if (entry.isSymlink) {
      Link('${into.path}/${entry.path}').createSync(readZipLink(entry));
    }
  }
  final app = Directory('${into.path}/$name');
  _checkLinksOnDisk(app);
  unpacked.addAll(wanted.map((entry) => entry.path));
  checkUnpacked(
    zipBytes,
    (path) => unpacked!.contains(path) ? '${into.path}/$path' : null,
  );

  if (attributes.isNotEmpty) {
    note?.call('extended attributes left out: ${attributes.length}');
  }
  if (beside.isNotEmpty) {
    final Set<String> top = {for (final path in beside) path.split('/').first};
    note?.call(
      'files beside $name left out: ${beside.length} '
      '(${top.take(3).join(', ')}${top.length > 3 ? ', ...' : ''})',
    );
  }
  return app;
}

/// Whether [entry] keeps extended attributes. The content decides: a file of
/// the app may have such a name too.
bool _isAttributes(ZipRawEntry entry) {
  if (entry.isDirectory || entry.isSymlink) return false;
  if (!entry.path.split('/').last.startsWith('._')) return false;
  final Uint8List content = readZipContent(entry);
  if (content.length < _attributesMark.length) return false;
  for (var i = 0; i < _attributesMark.length; i++) {
    if (content[i] != _attributesMark[i]) return false;
  }
  return true;
}

/// Without these attributes the file they belong to would count as unsigned.
/// That is no matter for a file in one of [tops] that is not the app.
void _checkNoSignature(ZipRawEntry attributes, Set<String> tops) {
  final List<String> path = attributes.path.split('/');
  if (path.first.toLowerCase() == '__macosx') path.removeAt(0);
  path.add(path.removeLast().substring('._'.length));
  // The name of the app can be spelled in another way here.
  if (tops.contains(path.first) && !_isAppName(path.first)) return;
  final String owner = path.join('/');
  // Latin-1 has a letter for every byte.
  if (latin1.decode(readZipContent(attributes)).contains(_signatureMark)) {
    throw FormatException(
      'The signature of "$owner" is kept in extended attributes, which are '
      'not unpacked',
    );
  }
}

/// Holds an entry that is not unpacked to its size and checksum.
void _checkContent(ZipRawEntry entry) {
  final sink = CrcAndSizeSink();
  entry.method == 0
      ? sink.add(entry.rawData)
      : inflateInChunks(entry.rawData, sink);
  if (sink.totalLength != entry.uncompressedSize ||
      sink.crc32Value != entry.crc) {
    throw FormatException(
      'ZIP entry has other content than listed: "${entry.path}"',
    );
  }
}

/// Whether [path] names something below the folder it is relative to.
bool isSafeRelativePath(String path) {
  if (path.startsWith('/') || path.startsWith(r'\') || _hasDrive(path)) {
    return false;
  }
  return path
      .replaceAll(r'\', '/')
      .split('/')
      .every((name) => name.isNotEmpty && name != '.' && name != '..');
}

bool _isAppName(String name) => name.toLowerCase().endsWith('.app');

bool _hasDrive(String path) => RegExp('^[A-Za-z]:').hasMatch(path);

/// Returns the name of the one app that [entries] hold.
String _checkNames(List<ZipRawEntry> entries) {
  final apps = <String>{};
  final files = <String>{};
  final folders = <String>{};
  for (final entry in entries) {
    Never refuse(String why) =>
        throw FormatException('ZIP entry $why: "${entry.path}"');

    final String path = entry.path.endsWith('/')
        ? entry.path.substring(0, entry.path.length - 1)
        : entry.path;
    final int top = path.indexOf('/');
    if (!isSafeRelativePath(path) ||
        path.contains(_unsafeCharacters) ||
        // The app is exported without its own folder.
        !isSafeRelativePath(path.substring(top + 1))) {
      refuse('has an unsafe path');
    }
    if (entry.isDirectory && entry.uncompressedSize > 0) {
      refuse('is a folder and something else');
    }
    final String first = top < 0 ? path : path.substring(0, top);
    if (_isAppName(first) && (top > 0 || entry.isDirectory)) {
      apps.add(first);
    }
    // One name on a Mac, whatever the case of its letters.
    final String key = path.toLowerCase();
    for (
      int slash = key.lastIndexOf('/');
      slash > 0;
      slash = key.lastIndexOf('/', slash - 1)
    ) {
      folders.add(key.substring(0, slash));
    }
    if (entry.isDirectory) {
      folders.add(key);
    } else if (!files.add(key)) {
      refuse('appears twice');
    }
  }
  for (final entry in entries) {
    if (!entry.isDirectory && folders.contains(entry.path.toLowerCase())) {
      throw FormatException('ZIP entry is also a folder: "${entry.path}"');
    }
  }
  if (apps.length != 1) {
    throw FormatException(
      apps.isEmpty
          ? 'The archive has no app'
          : 'The archive has more than one app: ${apps.join(', ')}',
    );
  }
  return apps.single;
}

void _checkLinksOnDisk(Directory app) {
  for (final FileSystemEntity entity in app.listSync(
    recursive: true,
    followLinks: false,
  )) {
    if (entity is! Link) continue;
    final String path = entity.path.substring(app.path.length + 1);
    _followLink(path.split(RegExp(r'[/\\]')), _targetOnDisk(entity), app);
  }
}

/// Windows gives a target back with its own slashes.
String _targetOnDisk(Link link) => Platform.isWindows
    ? link.targetSync().replaceAll(r'\', '/')
    : link.targetSync();

/// Follows the link at [path], name by name, as the system would, and refuses
/// one that leaves the app. Links on the way count once [app] is on the disk.
void _followLink(Iterable<String> path, String target, [Directory? app]) {
  Never refuse(String why) =>
      throw FormatException('ZIP link $why: "${path.join('/')}" -> "$target"');

  final List<String> at = path.toList()..removeLast();
  final todo = <String>[];
  void follow(String to) {
    if (to.isEmpty) refuse('has no target');
    if (to.contains(_unsafeCharacters)) refuse('has an unsafe target');
    if (to.startsWith('/') || _hasDrive(to)) refuse('has an absolute target');
    todo.insertAll(0, to.split('/'));
  }

  follow(target);
  var steps = 0;
  var missing = false;
  while (todo.isNotEmpty) {
    final String name = todo.removeAt(0);
    if (name.isEmpty || name == '.') continue;
    if (name == '..') {
      if (missing) refuse('goes back from a name that is not there');
      if (at.isEmpty) refuse('points outside the app');
      at.removeLast();
      continue;
    }
    at.add(name);
    if (app == null) continue;
    final place = '${app.path}/${at.join('/')}';
    if (Link(place).existsSync()) {
      if (++steps > _maxLinkSteps) refuse('never ends');
      at.removeLast();
      follow(_targetOnDisk(Link(place)));
    } else {
      missing =
          !FileSystemEntity.isDirectorySync(place) && !File(place).existsSync();
    }
  }
}
