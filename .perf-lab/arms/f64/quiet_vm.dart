// Builds the toolchain's quiet JIT VM.
//
// `copy <source> <destination>`, on Linux and macOS, copies `bin/dartvm` with
// its mode bits, so the VM resolves its own directory instead of the SDK's.
//
// `<sdk-root> <output-dir> <dartvm-rel>`, on Windows, lays out a copy of the
// whole SDK with the experimental VM service snapshot left out. Every file is
// copied: creating a `Link` there requires Administrator or Developer Mode, and
// Bazel's symlink action can be a copy that has no SDK around it. The toolchain
// rule declares the directory as one tree artifact.
import 'dart:io';

void main(List<String> args) {
  if (args.length != 3) {
    stderr.writeln(
      'usage: quiet_vm.dart copy <source> <destination>\n'
      '       quiet_vm.dart <sdk-root> <output-dir> <dartvm-rel>',
    );
    exit(64);
  }
  if (args[0] == 'copy') {
    File(args[1]).copySync(args[2]);
    return;
  }
  _mirror(Directory(args[0]), Directory(args[1]), '');
}

void _mirror(Directory source, Directory destination, String relative) {
  destination.createSync(recursive: true);
  for (final FileSystemEntity entry in source.listSync(followLinks: false)) {
    final String name = _basename(entry.path);
    final childRelative = relative.isEmpty ? name : '$relative/$name';
    if (childRelative ==
        'bin/snapshots/dart_runtime_service_vm.dart.snapshot') {
      continue;
    }
    final target = '${destination.path}/$name';
    // `flutter.toolchain(local_path = ...)` links the SDK's files and
    // directories. `File.copySync` refuses a link on Windows and says that it
    // cannot find the file.
    final String real = entry is Link
        ? entry.resolveSymbolicLinksSync()
        : entry.path;
    if (FileSystemEntity.isDirectorySync(real)) {
      _mirror(Directory(real), Directory(target), childRelative);
    } else {
      File(real).copySync(target);
    }
  }
}

String _basename(String path) => path.replaceAll(r'\', '/').split('/').last;
