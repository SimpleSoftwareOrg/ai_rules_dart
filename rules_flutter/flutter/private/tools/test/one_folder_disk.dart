/// A disk that has one and the same folder at two places.
library;

import 'dart:io';

/// Has at [other] what is at [first]. Both are real folders with the same
/// content; only the question whether two paths are one place is answered here.
base class OneFolderDisk extends IOOverrides {
  /// Creates the disk.
  OneFolderDisk(this.first, this.other);

  /// The folder.
  final String first;

  /// The same folder at its other place.
  final String other;

  String _key(String path) {
    final String key = path.replaceAll(r'\', '/');
    final String from = other.replaceAll(r'\', '/');
    return key == from || key.startsWith('$from/')
        ? '$first${path.substring(other.length)}'
        : path;
  }

  @override
  bool fseIdenticalSync(String path1, String path2) =>
      super.fseIdenticalSync(_key(path1), _key(path2));
}
