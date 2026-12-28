/// Unpacks the archive of a macOS app so that nothing lands outside its folder.
///
/// `desktop_export.dart` and `macos_notarize.dart` share it, on every system.
/// No other tool reads the archive, so what was checked is what is written.
library;

import 'dart:io';
import 'dart:typed_data';

import 'zip_reader.dart';
import 'zip_unpack.dart';

/// Links followed for one target before it counts as endless, as on macOS.
const int _maxLinkSteps = 32;

/// Characters that no app needs in a name, and that systems read differently.
final RegExp _unsafeCharacters = RegExp(r'[\x00-\x1f\x7f\\]');

/// Unpacks the app archive [zipBytes] into the empty folder [into] and returns
/// the folder of the app.
///
/// Throws a [FormatException] when the archive lists something that no app
/// needs, before anything is written. Links come last, so that no file is
/// written through one. Then every link is followed on the disk, for only the
/// disk knows which names are the same: one that leaves the app is refused.
Directory unpackApp(Uint8List zipBytes, Directory into) {
  final List<ZipRawEntry> entries = readZipRawEntries(
    zipBytes,
    whole: true,
  ).where((entry) => !isMacMetadata(entry.path)).toList();
  final app = Directory('${into.path}/${_checkNames(entries)}');
  final links = <String, String>{
    for (final entry in entries)
      if (entry.isSymlink) entry.path: readZipLink(entry),
  };
  for (final MapEntry(key: path, value: target) in links.entries) {
    _followLink(path.split('/').skip(1), target);
  }

  for (final entry in entries) {
    final path = '${into.path}/${entry.path}';
    if (entry.isDirectory) {
      Directory(path).createSync(recursive: true);
      continue;
    }
    File(path).parent.createSync(recursive: true);
    if (!entry.isSymlink) writeZipFile(entry, path);
  }
  for (final MapEntry(key: path, value: target) in links.entries) {
    Link('${into.path}/$path').createSync(target);
  }
  _checkLinksOnDisk(app);
  return app;
}

/// Whether [path] is an entry that Mac tools add for attributes of the app's
/// files. It is not part of the app and is not unpacked.
bool isMacMetadata(String path) => path.startsWith('__MACOSX/');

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

bool _hasDrive(String path) => RegExp('^[A-Za-z]:').hasMatch(path);

/// Returns the name of the one folder that holds all [entries].
String _checkNames(List<ZipRawEntry> entries) {
  if (entries.isEmpty) throw const FormatException('The archive is empty.');
  final String app = entries.first.path.split('/').first;
  final files = <String>{};
  final folders = <String>{};
  for (final entry in entries) {
    Never refuse(String why) =>
        throw FormatException('ZIP entry $why: "${entry.path}"');

    final String path = entry.path.endsWith('/')
        ? entry.path.substring(0, entry.path.length - 1)
        : entry.path;
    if (!isSafeRelativePath(path) || path.contains(_unsafeCharacters)) {
      refuse('has an unsafe path');
    }
    if (!app.endsWith('.app') || !'$path/'.startsWith('$app/')) {
      refuse('is not in the folder of the app');
    }
    if (entry.isDirectory && (entry.isSymlink || entry.uncompressedSize > 0)) {
      refuse('is a folder and something else');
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
  if (!folders.contains(app.toLowerCase())) {
    throw FormatException('"$app" is not a folder.');
  }
  return app;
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
      // Another system may find the name, and a link there.
      if (missing) refuse('goes back from a name that is not there');
      if (at.isEmpty) refuse('points outside the app');
      at.removeLast();
      continue;
    }
    at.add(name);
    if (app == null) continue;
    final place = '${app.path}/${at.join('/')}';
    switch (FileSystemEntity.typeSync(place, followLinks: false)) {
      case FileSystemEntityType.notFound:
        missing = true;
      case FileSystemEntityType.link:
        if (++steps > _maxLinkSteps) refuse('never ends');
        at.removeLast();
        follow(_targetOnDisk(Link(place)));
      default:
    }
  }
}
