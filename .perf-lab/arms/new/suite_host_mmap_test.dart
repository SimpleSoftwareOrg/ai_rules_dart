// Tests that the suite host maps kernel files with mmap on POSIX and falls back
// to malloc + readIntoSync when mapping fails.
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'suite_host.dart';

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('suite_host_mmap_');
    kernelMapperForTesting = null;
  });

  tearDown(() {
    kernelMapperForTesting = null;
    if (temp.existsSync()) {
      temp.deleteSync(recursive: true);
    }
  });

  test('running suite host maps its .suite kernel file', () {
    final suiteFile = File('${Platform.script.toFilePath()}.suite');
    if (!Platform.isLinux || !suiteFile.existsSync()) {
      markTestSkipped('not Linux, or run without the suite host');
      return;
    }
    final String realPath = suiteFile.resolveSymbolicLinksSync();
    final String maps = File('/proc/self/maps').readAsStringSync();
    expect(maps, contains(realPath));
    final partFile = File('${suiteFile.path}.part');
    if (partFile.existsSync() && partFile.lengthSync() > 0) {
      expect(maps, contains(partFile.resolveSymbolicLinksSync()));
    }
  });

  test(
    'mapKernelFile maps a file on Linux and macOS, and nothing on Windows',
    () {
      final file = File('${temp.path}/any.dill');
      final bytes = Uint8List.fromList(
        List<int>.generate(70000, (i) => i % 251),
      );
      file.writeAsBytesSync(bytes);
      final ({Pointer<Uint8> data, int length})? mapped = mapKernelFile(
        file.path,
      );
      if (Platform.isWindows) {
        expect(mapped, isNull);
        return;
      }
      expect(mapped, isNotNull);
      // A build that replaces the file leaves the mapping as it was.
      file.deleteSync();
      file.writeAsStringSync('other');
      expect(mapped!.data.asTypedList(mapped.length), equals(bytes));
      expect(mapKernelFile('${temp.path}/missing.dill'), isNull);
    },
  );

  test('loadKernelBytesForTesting maps a regular file on Linux', () {
    if (!Platform.isLinux) return;
    final file = File('${temp.path}/mapped.dill');
    final bytes = Uint8List.fromList(List<int>.generate(4096, (i) => i % 251));
    file.writeAsBytesSync(bytes);
    final ({Pointer<Uint8> data, int length}) loaded =
        loadKernelBytesForTesting(file);
    expect(loaded.length, bytes.length);
    expect(loaded.data.asTypedList(loaded.length), equals(bytes));
    final String maps = File('/proc/self/maps').readAsStringSync();
    expect(maps, contains(file.resolveSymbolicLinksSync()));
  });

  test(
    'loadKernelBytesForTesting falls back to read when mmap returns null',
    () {
      final file = File('${temp.path}/fallback_null.dill');
      final bytes = Uint8List.fromList(
        List<int>.generate(2048, (i) => i % 199),
      );
      file.writeAsBytesSync(bytes);
      var called = false;
      kernelMapperForTesting = (String path) {
        called = true;
        expect(path, file.path);
        return null;
      };
      final ({Pointer<Uint8> data, int length}) loaded =
          loadKernelBytesForTesting(file);
      expect(called, isTrue);
      expect(loaded.length, bytes.length);
      expect(loaded.data.asTypedList(loaded.length), equals(bytes));
      if (Platform.isLinux) {
        final String maps = File('/proc/self/maps').readAsStringSync();
        expect(maps, isNot(contains(file.resolveSymbolicLinksSync())));
      }
    },
  );

  test('loadKernelBytesForTesting falls back to read when mmap throws', () {
    final file = File('${temp.path}/fallback_throw.dill');
    final bytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]);
    file.writeAsBytesSync(bytes);
    kernelMapperForTesting = (_) => throw StateError('mmap failed');
    final ({Pointer<Uint8> data, int length}) loaded =
        loadKernelBytesForTesting(file);
    expect(loaded.length, bytes.length);
    expect(loaded.data.asTypedList(loaded.length), equals(bytes));
  });

  test('loadKernelBytesForTesting handles empty and missing files', () {
    final empty = File('${temp.path}/empty.dill')..writeAsBytesSync(const []);
    final ({Pointer<Uint8> data, int length}) loaded =
        loadKernelBytesForTesting(empty);
    expect(loaded.length, 0);
    expect(loaded.data, nullptr);

    expect(
      () => loadKernelBytesForTesting(File(temp.path)),
      throwsA(isA<FileSystemException>()),
    );

    final missing = File('${temp.path}/missing.dill');
    expect(
      () => loadKernelBytesForTesting(missing),
      throwsA(isA<FileSystemException>()),
    );

    final broken = Link('${temp.path}/broken.dill')..createSync(missing.path);
    expect(
      () => loadKernelBytesForTesting(File(broken.path)),
      throwsA(isA<FileSystemException>()),
    );
  });
}
