/// The overlay of a real app: the files the gate adds to the app's checkout.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';

/// The files of [overlayDir], as paths relative to it, `/`-separated and
/// sorted.
List<String> overlayFiles(String overlayDir) {
  final result = <String>[];
  for (final FileSystemEntity entity in Directory(
    overlayDir,
  ).listSync(recursive: true, followLinks: false)) {
    final String rel = p
        .relative(entity.path, from: overlayDir)
        .replaceAll(r'\', '/');
    if (entity is Link) {
      throw RealAppException(
        '$overlayDir: $rel is a symlink; an overlay holds only files',
      );
    }
    if (entity is File) result.add(rel);
  }
  return result..sort();
}

/// Copies every file of [overlayDir] into [appDir] and returns their relative
/// paths.
///
/// The overlay only adds files. When any of its files would replace or shadow
/// something of the app (a file, a directory or a link at that path, or a file
/// of the app where the overlay needs a directory), nothing is copied and the
/// [RealAppException] names every such path.
List<String> applyOverlay({
  required String overlayDir,
  required String appDir,
}) {
  final List<String> files = overlayFiles(overlayDir);
  if (files.isEmpty) {
    throw RealAppException('$overlayDir: the overlay has no file');
  }
  final collisions = <String>[];
  for (final rel in files) {
    final List<String> parts = rel.split('/');
    for (var i = 1; i < parts.length; i++) {
      final String parent = p.joinAll([appDir, ...parts.take(i)]);
      final FileSystemEntityType type = FileSystemEntity.typeSync(
        parent,
        followLinks: false,
      );
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.directory) {
        collisions.add('$rel (the app has ${parts.take(i).join('/')})');
      }
    }
    final String target = p.joinAll([appDir, ...parts]);
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      collisions.add(rel);
    }
  }
  if (collisions.isNotEmpty) {
    throw RealAppException(
      'the overlay would replace files of the app; an overlay only adds '
      'files:\n  ${collisions.toSet().join('\n  ')}',
    );
  }
  for (final rel in files) {
    final String target = p.joinAll([appDir, ...rel.split('/')]);
    Directory(p.dirname(target)).createSync(recursive: true);
    File(p.joinAll([overlayDir, ...rel.split('/')])).copySync(target);
  }
  return files;
}
