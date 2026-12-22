// Lays out the toolchain's quiet JIT VM directory: a faithful copy of the SDK
// layout, with every directory a real directory and the experimental VM
// service snapshot left out. On Linux and macOS every other file is a relative
// symlink to the SDK, except `bin/dartvm` (so the VM resolves its own directory
// instead of the SDK's) and the sibling `bin/*.dll` loader files it loads,
// which are real copies. On Windows, where creating a `Link` requires
// Administrator or Developer Mode and file links and directory links are
// distinct, non-interchangeable types, every other file is copied with
// `File.copySync`. The toolchain rule declares the directory as one tree
// artifact.
//
// Directories are real directories with per-file entries rather than directory
// symlinks: Windows creates directory symlinks with the wrong type when the
// target is a relative path, so a linked `lib/` there is not traversable.
import 'dart:io';

void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln('usage: quiet_vm.dart <sdk-root> <output-dir> <dartvm-rel>');
    exit(64);
  }
  final String sdkRoot = args[0];
  final String outputDir = args[1];
  final String dartRelative = args[2].replaceAll(r'\', '/');
  final String dartName = _basename(dartRelative);
  _mirror(Directory(sdkRoot), Directory(outputDir), '', dartName);
}

void _mirror(
  Directory source,
  Directory destination,
  String relative,
  String dartName,
) {
  destination.createSync(recursive: true);
  for (final FileSystemEntity entry in source.listSync(followLinks: false)) {
    final String name = _basename(entry.path);
    final String childRelative = relative.isEmpty ? name : '$relative/$name';
    if (childRelative ==
        'bin/snapshots/dart_runtime_service_vm.dart.snapshot') {
      continue;
    }
    final String target = '${destination.path}/$name';
    if (entry is Directory) {
      _mirror(entry, Directory(target), childRelative, dartName);
    } else if (Platform.isWindows ||
        (relative == 'bin' && (name == dartName || name.endsWith('.dll')))) {
      File(entry.path).copySync(target);
    } else {
      _symlink(entry.path, target);
    }
  }
}

void _symlink(String source, String linkPath) {
  File(linkPath).parent.createSync(recursive: true);
  Link(linkPath).createSync(_relativeLink(linkPath, source));
}

String _relativeLink(String linkPath, String targetPath) {
  final List<String> from = _segments(File(linkPath).absolute.parent.path);
  final List<String> to = _segments(File(targetPath).absolute.path);
  var common = 0;
  while (common < from.length &&
      common < to.length &&
      from[common] == to[common]) {
    common++;
  }
  final parts = <String>[
    for (var i = common; i < from.length; i++) '..',
    ...to.sublist(common),
  ];
  return parts.join('/');
}

List<String> _segments(String path) {
  final segments = <String>[];
  for (final String part in path.replaceAll(r'\', '/').split('/')) {
    if (part.isEmpty || part == '.') {
      continue;
    }
    if (part == '..') {
      if (segments.isNotEmpty && segments.last != '..') {
        segments.removeLast();
      } else {
        segments.add(part);
      }
    } else {
      segments.add(part);
    }
  }
  return segments;
}

String _basename(String path) => path.replaceAll(r'\', '/').split('/').last;
