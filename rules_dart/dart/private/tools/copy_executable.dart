// Copies an executable into a declared output as a real regular file with
// executable permissions, following any source symlink.
//
// `dart_toolchain` runs this through `dartvm` to populate each SDK's quiet-VM
// directory (`DartQuietVm` in `dart/toolchain.bzl`): `dartvm` resolves its own
// executable path to locate `bin/snapshots/dart_runtime_service_vm.dart.snapshot`,
// so a symlink into the full SDK would defeat the quiet layout. Running this
// small script directly on `dartvm` avoids shell/PATH host dependencies on
// Windows and POSIX alike.
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

typedef _MallocNative = ffi.Pointer<ffi.Uint8> Function(ffi.Size);
typedef _MallocDart = ffi.Pointer<ffi.Uint8> Function(int);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Uint8>);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Uint8>);
typedef _ChmodNative = ffi.Int Function(ffi.Pointer<ffi.Uint8>, ffi.Uint32);
typedef _ChmodDart = int Function(ffi.Pointer<ffi.Uint8>, int);

/// Copies [sourcePath] to [destinationPath] as a regular executable file,
/// following any symlink at [sourcePath].
///
/// Returns `null` on success, or an error description on failure.
String? copyExecutableFile(String sourcePath, String destinationPath) {
  final source = File(sourcePath);
  if (!source.existsSync()) {
    return 'copy_executable: source file does not exist: $sourcePath';
  }
  final destination = File(destinationPath);
  destination.parent.createSync(recursive: true);
  final temp = File('$destinationPath.$pid.tmp');
  try {
    source.copySync(temp.path);
    chmodExecutable(temp.path);
    if (Platform.isWindows && destination.existsSync()) {
      destination.deleteSync();
    }
    temp.renameSync(destination.path);
  } on FileSystemException catch (e) {
    if (temp.existsSync()) {
      try {
        temp.deleteSync();
      } on FileSystemException {
        // Best-effort cleanup after failure.
      }
    }
    return 'copy_executable: failed to copy $sourcePath to $destinationPath: '
        '${e.message}';
  }
  return null;
}

/// Sets POSIX `0755` permissions on [path]; no-op on Windows.
void chmodExecutable(String path) {
  if (Platform.isWindows) return;
  final lib = ffi.DynamicLibrary.process();
  final _MallocDart malloc = lib.lookupFunction<_MallocNative, _MallocDart>(
    'malloc',
  );
  final _FreeDart free = lib.lookupFunction<_FreeNative, _FreeDart>('free');
  final _ChmodDart chmod = lib.lookupFunction<_ChmodNative, _ChmodDart>(
    'chmod',
  );
  final Uint8List bytes = utf8.encode(path);
  final ffi.Pointer<ffi.Uint8> ptr = malloc(bytes.length + 1);
  if (ptr == ffi.nullptr) {
    throw FileSystemException('malloc failed for chmod', path);
  }
  try {
    ptr.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    final int rc = chmod(ptr, 0x1ed);
    if (rc != 0) {
      throw FileSystemException('chmod failed (rc=$rc)', path);
    }
  } finally {
    free(ptr);
  }
}

void main(List<String> args) {
  if (args.length != 2) {
    stderr.writeln('usage: copy_executable.dart <source> <destination>');
    exitCode = 64;
    return;
  }
  final String? error = copyExecutableFile(args[0], args[1]);
  if (error != null) {
    stderr.writeln(error);
    exitCode = 1;
  }
}
