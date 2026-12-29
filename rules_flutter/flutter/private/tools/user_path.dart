/// Folders that a person types for a tool that `bazel run` starts: what the
/// system they use takes them for, seen from the folder they typed them in.
library;

import 'dart:io';

/// The part of a path that `..` cannot leave, and the names below it.
typedef _Parts = ({String root, List<String> names});

final RegExp _drive = RegExp(r'^[A-Za-z]:\\');

/// Reads [path] as Windows does ([windows]) or as Linux and macOS do, without
/// looking at the disk. Both separators count on every system.
_Parts _split(String path, {required bool windows}) {
  final String plain = path.replaceAll(r'\', '/');
  if (!windows) {
    if (path.startsWith(r'\\')) {
      throw FormatException('"$path" is a network path of Windows');
    }
    return (root: plain.startsWith('/') ? '/' : '', names: _names(plain));
  }
  // The long spellings `\\?\C:\folder` and `\\?\UNC\server\share`.
  final RegExpMatch? long = RegExp(
    r'^(?://|/\?)[?.]/(?:(UNC)/|([A-Za-z]:)(?=/|$))?',
    caseSensitive: false,
  ).firstMatch(plain);
  if (long != null) {
    final String rest = plain.substring(long.end);
    if (long[1] != null) return _split('//$rest', windows: true);
    if (long[2] != null) return _split('${long[2]}/$rest', windows: true);
    throw FormatException('"$path" names a device, not a folder');
  }
  final List<String> names;
  final String root;
  if (plain.startsWith('//')) {
    final List<String> all = plain
        .split('/')
        .where((n) => n.isNotEmpty)
        .toList();
    if (all.length < 2 || all.take(2).any((n) => n == '.' || n == '..')) {
      throw FormatException(
        '"$path" is no network path: it needs a server and a share, as in '
        r'\\server\share\folder',
      );
    }
    root = '\\\\${all[0]}\\${all[1]}\\';
    names = _names(all.skip(2).join('/'));
  } else if (RegExp('^[A-Za-z]:').hasMatch(plain)) {
    if (!plain.startsWith('/', 2)) {
      throw FormatException(
        '"$path" depends on the current folder of drive ${plain[0]}: write '
        '${plain.substring(0, 2)}\\${plain.substring(2)} instead',
      );
    }
    root = '${plain.substring(0, 2)}\\';
    names = _names(plain.substring(2));
  } else {
    root = plain.startsWith('/') ? r'\' : '';
    names = _names(plain);
  }
  if (names.any((n) => n.contains(':'))) {
    throw FormatException('"$path" has a : in a name');
  }
  return (root: root, names: names);
}

/// The names of [path] without `.` and `..`; a `..` above the start stays.
List<String> _names(String path) {
  final names = <String>[];
  for (final String name in path.split('/')) {
    if (name.isEmpty || name == '.') continue;
    if (name == '..' && names.isNotEmpty && names.last != '..') {
      names.removeLast();
    } else {
      names.add(name);
    }
  }
  return names;
}

String _write(_Parts parts, {required bool windows}) {
  final Iterable<String> names = parts.root.isEmpty
      ? parts.names
      : parts.names.skipWhile((n) => n == '..');
  final all = '${parts.root}${names.join(windows ? r'\' : '/')}';
  return all.isEmpty ? '.' : all;
}

/// [path] in one spelling: no `.`, no `..` below a root, one separator.
String normalizePath(String path, {bool? windows}) {
  final bool win = windows ?? Platform.isWindows;
  return _write(_split(path, windows: win), windows: win);
}

/// Whether [path] says where it is without a current folder. `/folder` counts
/// on Windows, where only the drive is missing.
bool isRooted(String path, {bool? windows}) =>
    _split(path, windows: windows ?? Platform.isWindows).root.isNotEmpty;

/// Whether [path] is the top of a disk or of a network share.
bool isTopFolder(String path, {bool? windows}) {
  final _Parts parts = _split(path, windows: windows ?? Platform.isWindows);
  return parts.root.isNotEmpty && parts.names.every((n) => n == '..');
}

/// The absolute form of [typed], typed in the absolute folder [from].
///
/// Throws a [FormatException] for a path that means nothing here. On Windows
/// `/folder` is on the drive, or the share, of [from]. Dart's own
/// `File.absolute` puts it below the current folder, which is one of Bazel's.
String resolveTypedPath(String typed, {required String from, bool? windows}) {
  final bool win = windows ?? Platform.isWindows;
  final _Parts parts = _split(typed, windows: win);
  if (parts.root == r'\') {
    final String root = _split(from, windows: win).root;
    if (_drive.hasMatch(root) || root.startsWith(r'\\')) {
      return _write((root: root, names: parts.names), windows: win);
    }
  }
  if (parts.root.isNotEmpty) return _write(parts, windows: win);
  return normalizePath('$from/$typed', windows: win);
}

/// [path] for a comparison: Windows does not tell letters by their case.
String pathKey(String path, {bool? windows}) {
  final bool win = windows ?? Platform.isWindows;
  final String key = normalizePath(path, windows: win).replaceAll(r'\', '/');
  return win ? key.toLowerCase() : key;
}

/// Whether [a] and [b] are the same place, going by their text.
bool isSamePath(String a, String b, {bool? windows}) =>
    pathKey(a, windows: windows) == pathKey(b, windows: windows);

/// Whether [path] is [folder] or lies in it, going by their text.
bool isInFolder(String path, String folder, {bool? windows}) {
  final String inner = pathKey(path, windows: windows);
  final String outer = pathKey(folder, windows: windows);
  return inner == outer ||
      inner.startsWith(outer.endsWith('/') ? outer : '$outer/');
}

/// Whether the disk has one and the same folder at [a] and at [b].
bool _isOneFolder(String a, String b) {
  bool exists(String path) =>
      FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;
  try {
    return exists(a) && exists(b) && FileSystemEntity.identicalSync(a, b);
  } on FileSystemException {
    return false;
  }
}

/// Whether [a] and [b] are the same folder: by their text, or for the disk.
/// Both are absolute, with their links followed.
bool isSameFolder(String a, String b) => isSamePath(a, b) || _isOneFolder(a, b);

/// The absolute [path], then each folder above it, up to the top.
Iterable<String> _upwards(String path) sync* {
  final _Parts parts = _split(path, windows: Platform.isWindows);
  for (int depth = parts.names.length; depth >= 0; depth--) {
    yield _write(
      (root: parts.root, names: parts.names.sublist(0, depth)),
      windows: Platform.isWindows,
    );
  }
}

/// Whether [path] is [folder] or lies in it: by their text, or for the disk.
/// Both are absolute, with their links followed.
bool isInSameFolder(String path, String folder) =>
    _upwards(path).any((above) => isSameFolder(above, folder));

/// Whether [path] is the top of a disk or share, or of the disk that holds the
/// absolute folder [workspace].
bool isTopOfDisk(String path, {required String workspace}) {
  if (isTopFolder(path)) return true;
  final _Parts parts = _split(workspace, windows: Platform.isWindows);
  return _isOneFolder(
    normalizePath([path, ...parts.names].join('/')),
    workspace,
  );
}

/// A name that is `.git`, or that a disk can take for it: some disks ignore
/// case, and Windows drops dots and spaces at the end.
final RegExp _git = RegExp(r'[/\\]\.git[. ]*$', caseSensitive: false);

/// Whether [path] is a `.git` or lies in one, also in what the `.git` of
/// [workspace] links to. Both are absolute.
///
/// Ask for a target as typed and with its links followed. A [workspace] can lie
/// in a `.git` itself, as some worktrees do: for a path in the workspace only
/// the part below the workspace counts.
bool isInGitFolder(String path, {required String workspace}) {
  if (_upwards(path)
      .takeWhile((above) => !isSameFolder(above, workspace))
      .any(_git.hasMatch)) {
    return true;
  }
  try {
    return isInSameFolder(path, followLinks('$workspace/.git'));
  } on FormatException {
    return false; // It is a link to nothing.
  }
}

/// The absolute [path] with every link in it followed, as far as it exists.
///
/// Throws a [FormatException] when a part of it is a link to nothing.
String followLinks(String path) {
  final missing = <String>[];
  String cursor = normalizePath(path);
  while (true) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      cursor,
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound) {
      final String real;
      try {
        real = Directory(cursor).existsSync()
            ? Directory(cursor).resolveSymbolicLinksSync()
            : File(cursor).resolveSymbolicLinksSync();
      } on FileSystemException {
        throw FormatException('"$cursor" is a link to nothing');
      }
      return normalizePath([real, ...missing.reversed].join('/'));
    }
    final _Parts parts = _split(cursor, windows: Platform.isWindows);
    if (parts.names.isEmpty) return normalizePath(path);
    missing.add(parts.names.last);
    cursor = _write(
      (
        root: parts.root,
        names: parts.names.sublist(0, parts.names.length - 1),
      ),
      windows: Platform.isWindows,
    );
  }
}
