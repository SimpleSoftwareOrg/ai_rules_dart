// The suite host: `package:test`'s runner spawns this program's app-JIT snapshot
// in place of a test's kernel, so the code of `package:test` starts compiled.
// It loads the test's own kernel, a delta against the base kernel this program
// holds, into its isolate group and hands it the runner's port.
//
// The test's kernel is the file beside this script with `.suite` after its
// name, and before it `.suite.part` when the test uses a shared part. The
// launcher (`test_runner.dart`) puts links to them in its scratch directory,
// and `dart_test_suite_host` copies the whole training kernel as `.suite`.
//
// The VM keeps a library this program already holds, even where the test's
// kernel brings another version of it. So the rule chooses the host only for a
// test linked against the very base the host was trained on
// (`_usable_suite_host` in `dart_test.bzl`).
//
// Started without a port, the program trains: a fixed fake runner speaks the
// suite protocol with the training suite in the same isolate, so no order of
// threads reaches the snapshot.
//
// The functions of the VM's embedding API are not an API of `dart:ffi`: a new
// SDK version must pass the training and an end-to-end test before it is
// supported.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:stream_channel/isolate_channel.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test_api/backend.dart'
    show Compiler, Metadata, Runtime, SuitePlatform;

@Native<Void Function()>(symbol: 'Dart_EnterScope')
external void _enterScope();

@Native<Void Function()>(symbol: 'Dart_ExitScope')
external void _exitScope();

@Native<Pointer<Void> Function(Pointer<Uint8>, IntPtr)>(
  symbol: 'Dart_LoadLibraryFromKernel',
)
external Pointer<Void> _loadLibrary(Pointer<Uint8> kernel, int length);

@Native<Pointer<Void> Function(Bool)>(symbol: 'Dart_FinalizeLoading')
external Pointer<Void> _finalizeLoading(bool completeFutures);

@Native<Bool Function(Pointer<Void>)>(symbol: 'Dart_IsError')
external bool _isError(Pointer<Void> handle);

@Native<Pointer<Uint8> Function(Pointer<Void>)>(symbol: 'Dart_GetError')
external Pointer<Uint8> _errorOf(Pointer<Void> handle);

@Native<Pointer<Void> Function(Pointer<Uint8>)>(
  symbol: 'Dart_NewStringFromCString',
)
external Pointer<Void> _newString(Pointer<Uint8> text);

@Native<Handle Function(Pointer<Void>, Pointer<Void>)>(symbol: 'Dart_GetField')
external Object _getField(Pointer<Void> container, Pointer<Void> name);

@Native<Pointer<Uint8> Function(IntPtr)>(symbol: 'malloc')
external Pointer<Uint8> _malloc(int size);

@Native<Void Function(Pointer<Void>)>(symbol: 'free')
external void _free(Pointer<Void> pointer);

@Native<Int32 Function(Pointer<Uint8>, Int32, VarArgs<()>)>(symbol: 'open')
external int _open(Pointer<Uint8> path, int flags);

@Native<Int32 Function(Int32)>(symbol: 'close')
external int _close(int fd);

@Native<Int64 Function(Int32, Int64, Int32)>(symbol: 'lseek')
external int _lseek(int fd, int offset, int whence);

@Native<
  Pointer<Uint8> Function(Pointer<Void>, Size, Int32, Int32, Int32, Int64)
>(symbol: 'mmap')
external Pointer<Uint8> _mmap(
  Pointer<Void> addr,
  int length,
  int prot,
  int flags,
  int fd,
  int offset,
);

// Same values on Linux and macOS (x64 and arm64). `off_t` is 64-bit on LP64,
// guarded by `sizeOf<IntPtr>() == 8` below; `Size` tracks `size_t`.
const int _oRdonly = 0;
const int _seekEnd = 2;
const int _protRead = 1;
const int _mapPrivate = 2;

typedef KernelMapperForTesting = ({Pointer<Uint8> data, int length})? Function(
  String path,
);

/// Optional override for tests to exercise the read fallback.
KernelMapperForTesting? kernelMapperForTesting;

Pointer<Uint8> _cString(String text) {
  final Uint8List bytes = utf8.encode(text);
  final Pointer<Uint8> out = _malloc(bytes.length + 1);
  out.asTypedList(bytes.length).setAll(0, bytes);
  out[bytes.length] = 0;
  return out;
}

/// Maps [path] read-only (`MAP_PRIVATE`) on 64-bit Linux/macOS, or returns
/// `null` on any failure so the caller falls back to `readIntoSync`.
///
/// The mapping stays for the life of the process because the VM reads kernel
/// bytes lazily. Bazel replaces an output by a new file, which leaves the
/// mapping as it was. A write into the same file would show in the mapping, and
/// a cut would end the process.
/// Public for `suite_host_mmap_test.dart`.
({Pointer<Uint8> data, int length})? mapKernelFile(String path) {
  if (!Platform.isLinux && !Platform.isMacOS) return null;
  if (sizeOf<IntPtr>() != 8) return null;
  try {
    final Pointer<Uint8> pathChars = _cString(path);
    final int fd;
    try {
      fd = _open(pathChars, _oRdonly);
    } finally {
      _free(pathChars.cast());
    }
    if (fd < 0) return null;
    try {
      final int length = _lseek(fd, 0, _seekEnd);
      // Nothing to map: an empty file, or a directory, which the read refuses.
      if (length <= 0) return null;
      final Pointer<Uint8> mapped = _mmap(
        nullptr,
        length,
        _protRead,
        _mapPrivate,
        fd,
        0,
      );
      if (mapped == nullptr || mapped.address == -1) return null;
      return (data: mapped, length: length);
    } finally {
      _close(fd);
    }
  } on Object {
    return null;
  }
}

/// Loads [file] via `mmap`, falling back to `malloc` and `readIntoSync`.
({Pointer<Uint8> data, int length}) _readOrMap(File file) {
  final KernelMapperForTesting mapper = kernelMapperForTesting ?? mapKernelFile;
  try {
    final ({Pointer<Uint8> data, int length})? mapped = mapper(file.path);
    if (mapped != null) return mapped;
  } on Object {
    // Fall back to reading the file into heap memory.
  }
  final int length = file.lengthSync();
  if (length == 0) return (data: nullptr, length: 0);
  // Never freed: the VM keeps reading the kernel.
  final Pointer<Uint8> kernel = _malloc(length);
  final RandomAccessFile f = file.openSync();
  try {
    final Uint8List into = kernel.asTypedList(length);
    for (var n = 0; n < length;) {
      n += f.readIntoSync(into, n);
    }
  } finally {
    f.closeSync();
  }
  return (data: kernel, length: length);
}

// Called from `suite_host_mmap_test.dart` to test mmap and its read fallback.
// ignore: unreachable_from_main
({Pointer<Uint8> data, int length}) loadKernelBytesForTesting(File file) =>
    _readOrMap(file);

String _text(Pointer<Uint8> chars) {
  final codes = <int>[];
  for (var i = 0; chars[i] != 0; i++) {
    codes.add(chars[i]);
  }
  return String.fromCharCodes(codes);
}

void _check(Pointer<Void> handle, String path) {
  if (_isError(handle)) {
    throw StateError(
      'The suite host cannot load $path: ${_text(_errorOf(handle))}. Run '
      'without the host: --@rules_dart//dart:test_suite_host=false',
    );
  }
}

/// The `main` of the kernel at [path], loaded into this isolate group.
Function _mainOf(String path) {
  final part = File('$path.part');
  // A link to a part that is gone counts too, so that opening it fails here.
  final hasPart =
      FileSystemEntity.typeSync(part.path, followLinks: false) !=
      FileSystemEntityType.notFound;
  final ({Pointer<Uint8> data, int length}) ownKernel = _readOrMap(File(path));
  final ({Pointer<Uint8> data, int length})? partKernel = hasPart
      ? _readOrMap(part)
      : null;
  final Pointer<Uint8> nameChars = _cString('main');
  _enterScope();
  // Load the shared part first so `own` can resolve against it, and so the
  // second call returns `own`'s root library (which defines `main`).
  if (partKernel != null && partKernel.length > 0) {
    final Pointer<Void> partLibrary = _loadLibrary(
      partKernel.data,
      partKernel.length,
    );
    _check(partLibrary, part.path);
  }
  final Pointer<Void> library = _loadLibrary(ownKernel.data, ownKernel.length);
  _check(library, path);
  _check(_finalizeLoading(false), path);
  final main = _getField(library, _newString(nameChars)) as Function;
  _exitScope();
  _free(nameChars.cast());
  return main;
}

Future<void> main(List<String> args, [SendPort? port]) async {
  final suite = '${Platform.script.toFilePath()}.suite';
  final main = _mainOf(suite) as void Function(List<String>, SendPort);
  if (port != null) {
    main(const [], port);
    return;
  }
  final receive = ReceivePort();
  main(const [], receive.sendPort);
  final int passed = await _train(receive);
  receive.close();
  if (passed != 2) {
    stderr.writeln('suite_host: $passed of the 2 training tests passed');
  }
  exit(passed == 2 ? 0 : 1);
}

/// Runs the suite at the other end of [receive] as `package:test`'s runner
/// does, and returns how many of its tests passed.
Future<int> _train(ReceivePort receive) async {
  final outer = MultiChannel<Object?>(
    IsolateChannel<Object?>.connectReceive(receive),
  );
  final suiteId = Completer<int>();
  outer.stream.listen((message) {
    if (!suiteId.isCompleted) suiteId.complete(message! as int);
  });
  final suite = MultiChannel<Object?>(
    outer.virtualChannel(await suiteId.future),
  );
  final root = Completer<Map<Object?, Object?>>();
  suite.stream.listen((message) {
    final event = message! as Map<Object?, Object?>;
    if (event['type'] == 'success') {
      root.complete(event['root']! as Map<Object?, Object?>);
    } else {
      stderr.writeln('suite_host: $event');
    }
  });
  suite.sink.add({
    'type': 'initial',
    'platform': SuitePlatform(
      Runtime.vm,
      compiler: Compiler.kernel,
    ).serialize(),
    'metadata': Metadata().serialize(),
    'asciiGlyphs': false,
    'path': 'runner_training_test.dart',
    // As the runner sets it for the JSON report.
    'collectTraces': true,
    'noRetry': false,
    'foldTraceExcept': <String>[],
    'foldTraceOnly': <String>[],
    'allowDuplicateTestNames': true,
    'ignoreTimeouts': false,
    'platformVariables': <String>[],
  });
  final int passed = await _runGroup(suite, await root.future);
  suite.sink.add({'type': 'close'});
  return passed;
}

Future<int> _runGroup(
  MultiChannel<Object?> suite,
  Map<Object?, Object?> group,
) async {
  var passed = 0;
  for (final entry in group['entries']! as List<Object?>) {
    final item = entry! as Map<Object?, Object?>;
    if (item['type'] == 'group') {
      passed += await _runGroup(suite, item);
    } else if (await _runTest(suite, item['channel']! as int)) {
      passed++;
    }
  }
  return passed;
}

Future<bool> _runTest(MultiChannel<Object?> suite, int channel) async {
  final VirtualChannel<Object?> live = suite.virtualChannel();
  final done = Completer<bool>();
  var failed = false;
  live.stream.listen((message) {
    final event = message! as Map<Object?, Object?>;
    if (event['type'] == 'error') {
      failed = true;
      stderr.writeln('suite_host: $event');
    } else if (event['type'] == 'complete') {
      done.complete(!failed);
    }
  });
  suite.virtualChannel(channel).sink.add({
    'command': 'run',
    'channel': live.id,
  });
  final bool passed = await done.future;
  await live.sink.close();
  return passed;
}
