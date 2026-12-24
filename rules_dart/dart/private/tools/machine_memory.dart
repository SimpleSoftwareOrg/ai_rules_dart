// How much memory the machine has, for a worker that keeps more where there is
// room for it.

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// The bytes of memory the machine has, or, on Linux, those the process's
/// control group may use when that is less (a container on a bigger machine).
/// Null when the system does not say.
int? machineMemoryBytes() {
  try {
    if (Platform.isLinux) {
      return linuxMemoryBytes((path) {
        final file = File(path);
        return file.existsSync() ? file.readAsStringSync() : null;
      });
    }
    if (Platform.isMacOS) return _macOsMemoryBytes();
    if (Platform.isWindows) return _windowsMemoryBytes();
  } on Object {
    // Without a number the caller keeps to what fits every machine.
  }
  return null;
}

/// [machineMemoryBytes] on Linux; [read] gives a file's text, or null when
/// there is none.
int? linuxMemoryBytes(String? Function(String path) read) {
  final String? total = RegExp(
    r'^MemTotal:\s+(\d+) kB',
    multiLine: true,
  ).firstMatch(read('/proc/meminfo') ?? '')?.group(1);
  if (total == null) return null;
  int least = int.parse(total) << 10;
  // `0::<group>` with version 2 of control groups, `<n>:memory:<group>` with
  // version 1. A group's limit holds for all below it.
  for (final String line in LineSplitter.split(
    read('/proc/self/cgroup') ?? '',
  )) {
    final List<String> fields = line.split(':');
    if (fields.length < 3) continue;
    final (String root, String file)? place = switch (fields[1]) {
      '' => ('/sys/fs/cgroup', 'memory.max'),
      final String kinds when kinds.split(',').contains('memory') => (
        '/sys/fs/cgroup/memory',
        'memory.limit_in_bytes',
      ),
      _ => null,
    };
    if (place == null) continue;
    final (String root, String file) = place;
    String group = fields.sublist(2).join(':');
    while (true) {
      if (group.endsWith('/')) group = group.substring(0, group.length - 1);
      // `max` is no limit.
      final int? limit = int.tryParse(read('$root$group/$file')?.trim() ?? '');
      if (limit != null && limit > 0 && limit < least) least = limit;
      if (group.isEmpty) break;
      group = group.substring(0, group.lastIndexOf('/') + 1);
    }
  }
  return least;
}

typedef _Malloc = Pointer<Uint8> Function(int);
typedef _Free = void Function(Pointer<Uint8>);

/// Calls [body] with [bytes] of memory, all 0.
T _withMemory<T>(
  DynamicLibrary c,
  int bytes,
  T Function(Pointer<Uint8> memory) body,
) {
  final _Malloc malloc = c
      .lookupFunction<Pointer<Uint8> Function(Size), _Malloc>('malloc');
  final _Free free = c.lookupFunction<Void Function(Pointer<Uint8>), _Free>(
    'free',
  );
  final Pointer<Uint8> memory = malloc(bytes);
  if (memory == nullptr) throw const OutOfMemoryError();
  try {
    memory.asTypedList(bytes).fillRange(0, bytes, 0);
    return body(memory);
  } finally {
    free(memory);
  }
}

int? _macOsMemoryBytes() {
  final c = DynamicLibrary.process();
  final int Function(
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Uint8>,
    Pointer<Void>,
    int,
  )
  sysctl = c
      .lookupFunction<
        Int Function(
          Pointer<Uint8>,
          Pointer<Uint8>,
          Pointer<Uint8>,
          Pointer<Void>,
          Size,
        ),
        int Function(
          Pointer<Uint8>,
          Pointer<Uint8>,
          Pointer<Uint8>,
          Pointer<Void>,
          int,
        )
      >('sysctlbyname');
  // The value, its size, and the name with the 0 that ends it.
  return _withMemory(c, 32, (memory) {
    memory.cast<Uint64>()[1] = 8;
    memory.asTypedList(32).setAll(16, ascii.encode('hw.memsize'));
    final int failed = sysctl(memory + 16, memory, memory + 8, nullptr, 0);
    return failed == 0 ? memory.cast<Uint64>()[0] : null;
  });
}

int? _windowsMemoryBytes() {
  final int Function(Pointer<Uint8>) status =
      DynamicLibrary.open('kernel32.dll').lookupFunction<
        Int32 Function(Pointer<Uint8>),
        int Function(Pointer<Uint8>)
      >('GlobalMemoryStatusEx');
  // A `MEMORYSTATUSEX`: its own size first, the physical memory at 8.
  return _withMemory(DynamicLibrary.open('ucrtbase.dll'), 64, (memory) {
    memory.cast<Uint32>()[0] = 64;
    return status(memory) != 0 ? memory.cast<Uint64>()[1] : null;
  });
}
