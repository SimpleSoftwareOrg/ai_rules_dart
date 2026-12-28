/// The check every app archive passes before a tool unpacks it.
///
/// `desktop_export.dart` and `macos_notarize.dart` share it. On macOS `ditto`
/// does the unpacking, so [listZipItems] also makes sure that the archive's
/// list and the entries' own headers name the same files.
library;

import 'dart:typed_data';

import 'zip_reader.dart';

/// Links followed for one target before it counts as endless, as on macOS.
const int _maxLinkSteps = 32;

/// Throws a [FormatException] unless the archive [zipBytes] is safe to unpack.
void checkAppArchive(Uint8List zipBytes) =>
    checkArchiveItems(listZipItems(zipBytes));

/// Throws a [FormatException] unless [items] stay inside the folder they are
/// unpacked into, whichever way they are unpacked.
///
/// Refused are: an unsafe path, a name that appears twice, an entry below a
/// file or a link, and a link that is absolute or leads out of the folder,
/// also by way of other links. A link of an app bundle must stay in the bundle.
/// Names that differ only in case count as the same: they are one file on a Mac.
void checkArchiveItems(List<ZipItem> items) {
  final files = <String>{};
  final folders = <String>{};
  final links = <String, String>{};
  for (final item in items) {
    final String path = _withoutTrailingSlash(item.path);
    if (!isSafeRelativePath(path)) {
      throw FormatException('Unsafe ZIP entry path: "${item.path}"');
    }
    final String key = path.toLowerCase();
    for (
      int slash = key.lastIndexOf('/');
      slash > 0;
      slash = key.lastIndexOf('/', slash - 1)
    ) {
      folders.add(key.substring(0, slash));
    }
    if (item.isDirectory) {
      folders.add(key);
    } else if (!files.add(key)) {
      throw FormatException('ZIP entry appears twice: "${item.path}"');
    }
    final String? target = item.linkTarget;
    if (target != null) links[key] = target;
  }
  for (final item in items) {
    if (!item.isDirectory && folders.contains(item.path.toLowerCase())) {
      throw FormatException('ZIP entry is also a folder: "${item.path}"');
    }
  }
  for (final item in items) {
    final String? target = item.linkTarget;
    if (target != null) _checkLink(item.path, target, links);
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

bool _hasDrive(String path) => RegExp('^[A-Za-z]:').hasMatch(path);

String _withoutTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

/// Walks the [target] of the link at [path] as the system would, through the
/// other [links] of the archive.
void _checkLink(String path, String target, Map<String, String> links) {
  Never refuse(String why) =>
      throw FormatException('ZIP link $why: "$path" -> "$target"');

  final List<String> at = path.toLowerCase().split('/')..removeLast();
  final floor = at.isNotEmpty && at.first.endsWith('.app') ? 1 : 0;
  final todo = <String>[];
  void follow(String to) {
    if (to.isEmpty || to.contains('\x00')) refuse('has no usable target');
    if (to.startsWith('/') || to.startsWith(r'\') || _hasDrive(to)) {
      refuse('has an absolute target');
    }
    todo.insertAll(0, to.toLowerCase().replaceAll(r'\', '/').split('/'));
  }

  follow(target);
  var steps = 0;
  while (todo.isNotEmpty) {
    final String name = todo.removeAt(0);
    if (name.isEmpty || name == '.') continue;
    if (name == '..') {
      if (at.length <= floor) refuse('points outside its folder');
      at.removeLast();
      continue;
    }
    at.add(name);
    final String? next = links[at.join('/')];
    if (next == null) continue;
    if (++steps > _maxLinkSteps) refuse('never ends');
    at.removeLast();
    follow(next);
  }
}
