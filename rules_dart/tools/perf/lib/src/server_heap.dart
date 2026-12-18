/// The Bazel server's heap figures, as `bazel info` reports them.
library;

/// `bazel info` keys read after a flow, in the order they are asked for.
const List<String> serverHeapInfoKeys = [
  'max-heap-size',
  'used-heap-size',
  'used-heap-size-after-gc',
];

/// Heap sizes in bytes of the measured server, or why they are unknown.
final class ServerHeap {
  /// Creates a heap reading.
  const ServerHeap({
    required this.maxHeapBytes,
    required this.usedAfterGcBytes,
    this.usedBytes,
  }) : error = null;

  /// Creates a reading that could not be taken because of [error].
  const ServerHeap.unavailable(String this.error)
    : maxHeapBytes = 0,
      usedBytes = null,
      usedAfterGcBytes = 0;

  /// `max-heap-size` in bytes.
  final int maxHeapBytes;

  /// `used-heap-size` in bytes, or null when not reported.
  final int? usedBytes;

  /// `used-heap-size-after-gc` in bytes.
  final int usedAfterGcBytes;

  /// Why the figures are unknown, or null.
  final String? error;

  /// The `dart-scale.json` form of this reading.
  Map<String, Object?> toJson() => error != null
      ? {'error': error}
      : {
          'max_heap_bytes': maxHeapBytes,
          if (usedBytes != null) 'used_heap_bytes': usedBytes,
          'used_heap_after_gc_bytes': usedAfterGcBytes,
        };

  /// The `Row.extra` entries in MB for this reading (empty when unavailable).
  Map<String, Object?> toExtra({bool setup = false}) {
    if (error != null) return const {};
    final prefix = setup ? 'setup_' : '';
    return {
      '${prefix}server_heap_max_mb': _round1Mb(maxHeapBytes),
      if (usedBytes != null)
        '${prefix}server_heap_used_mb': _round1Mb(usedBytes!),
      '${prefix}server_heap_used_after_gc_mb': _round1Mb(usedAfterGcBytes),
    };
  }
}

double _round1Mb(int bytes) =>
    double.parse((bytes / (1 << 20)).toStringAsFixed(1));

/// Parses the `key: value` lines of `bazel info max-heap-size ...` output.
///
/// A value is a byte count, or a count with a `KB`, `MB` or `GB` suffix.
/// Throws a [FormatException] naming the key when a required figure is missing.
ServerHeap parseServerHeap(String infoOutput) {
  final values = <String, String>{};
  for (final line in infoOutput.split('\n')) {
    final at = line.indexOf(':');
    if (at > 0) values[line.substring(0, at).trim()] = line.substring(at + 1);
  }
  int bytes(String key) {
    final raw = values[key]?.trim();
    final match = raw == null
        ? null
        : RegExp(r'^(\d+)\s*(KB|MB|GB)?$').firstMatch(raw);
    if (match == null) {
      throw FormatException('bazel info $key is not a size: "$raw"');
    }
    final factor = switch (match.group(2)) {
      'KB' => 1 << 10,
      'MB' => 1 << 20,
      'GB' => 1 << 30,
      _ => 1,
    };
    return int.parse(match.group(1)!) * factor;
  }

  return ServerHeap(
    maxHeapBytes: bytes('max-heap-size'),
    usedBytes: values.containsKey('used-heap-size')
        ? bytes('used-heap-size')
        : null,
    usedAfterGcBytes: bytes('used-heap-size-after-gc'),
  );
}
