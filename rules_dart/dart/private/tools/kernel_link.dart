// Links an executable's kernel from the kernels its entry reaches, or a shared
// base kernel from `--seed-module` directories. Run by `kernel_link_action` in
// `dart/private/dart_kernel.bzl`.
//
// The arguments are a params file holding optional flags (`--label=<label>`, the
// program's name in messages, `--write-keys <path>`, `--base-keys <path>`, `--append-base <path>`, repeatable `--seed-module <dir>`),
// `<output>`, the entry module's directory (when `--seed-module` is not used), and
// then each dependency module's directory, one per line. Each directory holds an `index.json` that
// lists its kernels: the file of each, the keys of the libraries it defines, and
// the keys it imports. The entry's index names the entry kernel and what the
// entry imports.
//
// The link walks the imports from the entry (or seed modules), and writes only
// the kernels it reaches. The entry kernel comes first, then each dependency
// kernel after every kernel it imports. When `--base-keys <path>` is passed, any
// dependency kernel whose `<dir>:<dill>` key is already in the base kernel is
// skipped from the output (while still traversed during reachability so
// transitive imports through base modules are discovered).
//
// `--append-base <path>` writes that base kernel after the others, so a delta
// against it becomes a whole program that holds exactly that base.
//
// `--texts <file>` (repeatable) puts the source text a module's compile wrote
// (`--output-texts`) into the kernels after the entry's (`lib/kernel_text.dart`).
//
// `--shared-module <module> <shared module>` (repeatable) names, beside a module
// that a flavour fixed up, the shared one it may be the same as. When <module>
// holds a note that says so (`lib/same_note.dart`), the link reads <shared
// module> in its place, compares what it takes with the note, and calls the
// kernels what it would call those of a copy.
//
// The entry comes first because the VM runs the `main` of the first component that
// has one, and a dependency's component can have a `main` of its own: a library that
// defines `main` for its CLI, say. Linking the entry last ran that library's `main`
// instead of the test's, and the test hung. With the entry first the test's `main` runs.
//
// The VM loads a file of concatenated kernels as one program. This is a compiled
// `dart_binary` of the exec platform, so the link runs without the SDK as an input,
// and a `dart_test` can name it as an executable attribute.
//
// Supports both one-shot execution (with `@flagfile` expansion) and Bazel's
// multiplexed `--persistent_worker` binary protobuf protocol over
// stdin/stdout, caching parsed `index.json` manifests, `--base-keys` sets, and
// `.dill` bytes across requests. The caches hold at most `--max-cache-mb=N`
// megabytes together (512 by default, shared across concurrent requests in one
// multiplexed worker), least recently used first out; `--max-cache-mb=0` keeps
// nothing. The flag is a startup argument:
// `--worker_extra_flag=DartKernelLink=--max-cache-mb=N`. The linked kernel is
// written as it is read (gathering small kernels in a 256 KB buffer between
// writes), so the output is never held in memory whole.
//
// With `--worker-timing` (or `RULES_DART_WORKER_TIMING=1`; see
// `lib/worker_timing.dart`) each request also writes one line to stderr: the
// time each phase took, what the caches served and read, and why they dropped
// what they kept.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Shared through `srcs`: this binary is
// an implicit exec tool of every `dart_library`, so it takes no
// `dart_library` dependency (that would be a cycle).
import 'lib/kernel_text.dart';
import 'lib/same_note.dart';
import 'lib/worker_protocol.dart';
import 'lib/worker_timing.dart';

const _tool = 'kernel_link';

/// A kernel an index lists: its file, its `<dir>:<dill>` key, and what it defines and imports.
///
/// A kernel in a bundle (an index entry with `bundle`, `offset` and `length`)
/// is the [length] bytes at [offset] of the file [path], which holds other
/// kernels too; any other is the whole of its file.
class _Kernel {
  _Kernel(
    this.path,
    this.key,
    this.defines,
    this.imports, {
    this.shared,
    this.offset,
    this.length,
  });

  final String path;
  final String key;
  final List<String> defines;
  final List<String> imports;

  /// The shared directory the file is in, when the one of [key] has a note.
  final String? shared;
  final int? offset;
  final int? length;

  /// What messages call this kernel: its file, or its key when its file holds
  /// others too.
  String get name => offset == null ? path : key;

  /// The bytes of this kernel in [file], the contents of [path].
  Uint8List bytesIn(Uint8List file) {
    final int? start = offset;
    final int? size = length;
    if (start == null || size == null) return file;
    if (start < 0 || size < 0 || start + size > file.length) {
      throw FormatException(
        'kernel_link: the index lists $key at bytes $start to ${start + size} '
        'of $path, which has ${file.length}.',
      );
    }
    return Uint8List.sublistView(file, start, start + size);
  }
}

/// The kernel an index entry of the module [dir] lists, whose files are in
/// [root]. An entry with `bundle` must
/// give `offset` and `length` as whole numbers: one that does not fails the
/// link naming the kernel and its bundle.
_Kernel _kernelOf(
  String dir,
  String root,
  Map<String, dynamic> scc, {
  String? lastPath,
}) {
  final key = '$dir:${scc['dill']}';
  final Object? bundle = scc['bundle'];
  int? offset;
  int? length;
  if (bundle != null) {
    final Object? at = scc['offset'];
    final Object? size = scc['length'];
    if (at is! int || size is! int) {
      throw FormatException(
        'kernel_link: the index lists $key in the bundle $root/$bundle '
        'without a whole-number offset and length '
        '(offset: $at, length: $size).',
      );
    }
    offset = at;
    length = size;
  }
  final rawPath = '$root/${bundle ?? scc['dill']}';
  return _Kernel(
    rawPath == lastPath ? lastPath! : rawPath,
    key,
    (scc['defines'] as List).cast<String>(),
    (scc['imports'] as List).cast<String>()..sort(),
    shared: identical(root, dir) ? null : root,
    offset: offset,
    length: length,
  );
}

class _CachedEntry<T> {
  _CachedEntry({
    required this.value,
    required this.inputDigest,
    required this.contentSha256,
    required this.byteSize,
    required this.tick,
  });

  final T value;
  final Uint8List? inputDigest;
  final Uint8List? contentSha256;
  final int byteSize;
  int tick;

  /// What a note says of the file, when one was compared with it.
  NotedFile? noted;
}

/// Caches parsed `index.json` manifests, `--base-keys` sets, and `.dill` bytes
/// across persistent-worker requests within a single byte budget.
///
/// Bazel 9.3.0 expands tree artifacts (`declare_directory`, such as `.kmod` and
/// `.koutline`) in `WorkRequest.inputs` into individual file entries, each with
/// its own SHA-256 digest, and never sends an entry for the tree-artifact
/// directory itself. Cache lookups therefore match exact or normalized file
/// paths in `WorkRequest.inputs` and fall back to reading from disk when no
/// per-file digest is present.
///
/// What is read is kept under Bazel's digest only when it has that digest, or
/// is below `bazel-out` and older than the request: another file may have
/// changed after Bazel looked at it (see [isOutputAsSent]).
class KernelLinkCache {
  KernelLinkCache({
    this.maxCacheBytes = defaultMaxCacheBytes,
    int? maxIndexCacheBytes,
    int? maxBaseKeysCacheBytes,
    int? maxSingleDillBytes,
  }) : maxIndexCacheBytes =
           maxIndexCacheBytes ??
           _share(maxCacheBytes, indexShare, minMaxIndexCacheBytes),
       maxBaseKeysCacheBytes =
           maxBaseKeysCacheBytes ??
           _share(maxCacheBytes, indexShare, minMaxBaseKeysCacheBytes),
       maxSingleDillBytes =
           maxSingleDillBytes ??
           _share(maxCacheBytes, singleDillShare, minMaxSingleDillBytes);

  /// The default budget of all caches together: one multiplexed worker keeps
  /// one shared hot cache across concurrent link requests instead of
  /// duplicating per-worker caches.
  static const int defaultMaxCacheBytes = 512 * 1024 * 1024;

  /// When the request that is served arrived (see [isOutputAsSent]).
  DateTime arrival = DateTime.fromMillisecondsSinceEpoch(0);

  /// The parsed `index.json` manifests, and the `--base-keys` sets, may each
  /// take up to this share of the budget (an app of about 600 modules has
  /// about 20 MB of manifests), but never less than their minimum.
  static const int indexShare = 8;
  static const int minMaxIndexCacheBytes = 8 * 1024 * 1024;
  static const int minMaxBaseKeysCacheBytes = 8 * 1024 * 1024;

  /// A single kernel is cached when it is at most this share of the budget,
  /// or at most its minimum.
  static const int singleDillShare = 16;
  static const int minMaxSingleDillBytes = 16 * 1024 * 1024;

  /// [total] / [share], and at least [floor], but never more than [total].
  static int _share(int total, int share, int floor) {
    final int part = total ~/ share;
    final atLeast = part < floor ? floor : part;
    return atLeast < total ? atLeast : total;
  }

  final int maxCacheBytes;
  final int maxIndexCacheBytes;
  final int maxBaseKeysCacheBytes;
  final int maxSingleDillBytes;

  final _indexCache = <String, _CachedEntry<List<_Kernel>>>{};
  final _baseKeysCache = <String, _CachedEntry<Set<String>>>{};
  final _dillCache = <String, _CachedEntry<Uint8List>>{};
  int _indexBytesTotal = 0;
  int _baseKeysBytesTotal = 0;
  int _dillBytesTotal = 0;
  int _clock = 0;

  int get indexBytes => _indexBytesTotal;
  int get baseKeysBytes => _baseKeysBytesTotal;
  int get dillBytes => _dillBytesTotal;
  int get totalBytes =>
      _indexBytesTotal + _baseKeysBytesTotal + _dillBytesTotal;

  int get indexEntryCount => _indexCache.length;
  int get baseKeysEntryCount => _baseKeysCache.length;
  int get dillEntryCount => _dillCache.length;

  // What the caches did since the last [takeCounts].
  int _hits = 0;
  int _reads = 0;
  int _stale = 0;
  int _evicted = 0;
  int _uncacheable = 0;

  /// What the caches did since the last call, and resets it: `hits`, inputs
  /// served from a cache; `reads`, inputs read from disk; `stale`, of those,
  /// inputs whose cached copy was dropped because it changed; `evicted`,
  /// entries dropped to stay within the byte budgets; `uncacheable`, inputs
  /// too large to keep.
  Map<String, int> takeCounts() {
    final counts = <String, int>{
      'hits': _hits,
      'reads': _reads,
      'stale': _stale,
      'evicted': _evicted,
      'uncacheable': _uncacheable,
    };
    _hits = _reads = _stale = _evicted = _uncacheable = 0;
    return counts;
  }

  /// Returns an unpinned copy of [bytes] when it views a larger [ByteBuffer].
  static Uint8List _unpin(Uint8List bytes) =>
      bytes.buffer.lengthInBytes == bytes.lengthInBytes
      ? bytes
      : Uint8List.fromList(bytes);

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static Uint8List? _lookupDigest(String path, Map<String, Uint8List>? inputs) {
    if (inputs == null) return null;
    final Uint8List? direct = inputs[path];
    if (direct != null && direct.isNotEmpty) return direct;
    final String norm = normalizePath(path);
    if (norm != path) {
      final Uint8List? normHit = inputs[norm];
      if (normHit != null && normHit.isNotEmpty) return normHit;
    }
    if (!norm.startsWith('/')) {
      final Uint8List? dotHit = inputs['./$norm'];
      if (dotHit != null && dotHit.isNotEmpty) return dotHit;
    }
    return null;
  }

  void _evictForTotalBudget(int incomingBytes) {
    while (totalBytes + incomingBytes > maxCacheBytes) {
      String? oldestIndexKey;
      int? oldestIndexTick;
      if (_indexCache.isNotEmpty) {
        final MapEntry<String, _CachedEntry<List<_Kernel>>> first =
            _indexCache.entries.first;
        oldestIndexKey = first.key;
        oldestIndexTick = first.value.tick;
      }

      String? oldestBaseKey;
      int? oldestBaseTick;
      if (_baseKeysCache.isNotEmpty) {
        final MapEntry<String, _CachedEntry<Set<String>>> first =
            _baseKeysCache.entries.first;
        oldestBaseKey = first.key;
        oldestBaseTick = first.value.tick;
      }

      String? oldestDillKey;
      int? oldestDillTick;
      if (_dillCache.isNotEmpty) {
        final MapEntry<String, _CachedEntry<Uint8List>> first =
            _dillCache.entries.first;
        oldestDillKey = first.key;
        oldestDillTick = first.value.tick;
      }

      if (oldestIndexTick == null &&
          oldestBaseTick == null &&
          oldestDillTick == null) {
        break;
      }

      // Evict the globally least-recently-used entry across all three maps.
      int minTick = oldestDillTick ?? oldestIndexTick ?? oldestBaseTick!;
      if (oldestIndexTick != null && oldestIndexTick < minTick) {
        minTick = oldestIndexTick;
      }
      if (oldestBaseTick != null && oldestBaseTick < minTick) {
        minTick = oldestBaseTick;
      }

      if (oldestDillTick != null && oldestDillTick == minTick) {
        final _CachedEntry<Uint8List> removed = _dillCache.remove(
          oldestDillKey!,
        )!;
        _dillBytesTotal -= removed.byteSize;
        _evicted++;
      } else if (oldestIndexTick != null && oldestIndexTick == minTick) {
        final _CachedEntry<List<_Kernel>> removed = _indexCache.remove(
          oldestIndexKey!,
        )!;
        _indexBytesTotal -= removed.byteSize;
        _evicted++;
      } else if (oldestBaseTick != null) {
        final _CachedEntry<Set<String>> removed = _baseKeysCache.remove(
          oldestBaseKey!,
        )!;
        _baseKeysBytesTotal -= removed.byteSize;
        _evicted++;
      }
    }
  }

  /// Evicts index entries, then others, until [entryBytes] more fit.
  void _makeRoomForIndex(int entryBytes) {
    while (_indexBytesTotal + entryBytes > maxIndexCacheBytes &&
        _indexCache.isNotEmpty) {
      final _CachedEntry<List<_Kernel>> removed = _indexCache.remove(
        _indexCache.keys.first,
      )!;
      _indexBytesTotal -= removed.byteSize;
      _evicted++;
    }
    _evictForTotalBudget(entryBytes);
  }

  /// The shared directory to read in place of the module [dir], or null when
  /// [dir] holds the module itself and no note. The index of the shared one is
  /// compared with the note here, its kernels when they are read
  /// ([sharedBytesOf]).
  SharedDirectory? sharedOf(
    String dir,
    String shared,
    Map<String, Uint8List>? inputs,
  ) {
    if (_lookupDigest('$dir/index.json', inputs) != null) return null;
    final Uint8List? digest = _lookupDigest('$dir/$sameNoteName', inputs);
    return _notes.of(dir, shared, digest, arrival);
  }

  late final SharedNotes _notes = SharedNotes(
    most: maxCacheBytes > 0 ? 8192 : 0,
  );

  /// The contents of the kernels' file [path] of [directory], which has to be
  /// the one the note means.
  Uint8List sharedBytesOf(
    SharedDirectory directory,
    String path,
    Map<String, Uint8List>? inputs,
  ) {
    final String name = path.substring(directory.shared.length + 1);
    final Uint8List bytes;
    try {
      bytes = dillBytesOf(path, inputs);
    } on FileSystemException {
      directory.check(name, null);
      rethrow;
    }
    final _CachedEntry<Uint8List>? cached = _dillCache[normalizePath(path)];
    final NotedFile found = cached != null && identical(cached.value, bytes)
        ? cached.noted ??= notedFileOf(bytes)
        : notedFileOf(bytes);
    directory.check(name, found);
    return bytes;
  }

  /// The kernels of the module [dir], read from its [shared] directory when it
  /// has one. They are called after [dir] all the same.
  List<_Kernel> kernelsOf(
    String dir,
    Map<String, Uint8List>? inputs, {
    SharedDirectory? shared,
  }) {
    final ({List<_Kernel> kernels, NotedFile? noted}) index = _indexOf(
      dir,
      inputs,
      shared,
    );
    shared?.check('index.json', index.noted);
    return index.kernels;
  }

  /// What the index of the module [dir] lists, and with a [shared] directory
  /// what a note says of that one's index.
  ({List<_Kernel> kernels, NotedFile? noted}) _indexOf(
    String dir,
    Map<String, Uint8List>? inputs,
    SharedDirectory? shared,
  ) {
    final String root = shared?.shared ?? dir;
    // The kernels of a shared directory are called after [dir], so they are an
    // entry of their own. No path has a line break.
    final String normDir = shared == null
        ? normalizePath(dir)
        : '${normalizePath(dir)}\n${normalizePath(root)}';
    final indexPath = '$root/index.json';
    final Uint8List? digest = _lookupDigest(indexPath, inputs);
    final bool hasDigest = digest != null && digest.isNotEmpty;
    final _CachedEntry<List<_Kernel>>? cached = _indexCache.remove(normDir);
    if (cached != null) {
      if (hasDigest &&
          cached.inputDigest != null &&
          _sameBytes(digest, cached.inputDigest!)) {
        cached.tick = ++_clock;
        _indexCache[normDir] = cached;
        _hits++;
        return (kernels: cached.value, noted: cached.noted);
      }
      _indexBytesTotal -= cached.byteSize;
    }

    final Uint8List bytes;
    try {
      bytes = File(indexPath).readAsBytesSync();
    } on FileSystemException {
      shared?.check('index.json', null);
      if (File('$root/$sameNoteName').existsSync()) throw unnamedShared(root);
      rethrow;
    }
    final int entryBytes = bytes.length;
    final Uint8List? contentSha256 = hasDigest ? null : sha256Of(bytes);
    if (!hasDigest &&
        cached != null &&
        cached.byteSize == entryBytes &&
        cached.contentSha256 != null &&
        _sameBytes(contentSha256!, cached.contentSha256!)) {
      if (entryBytes <= maxIndexCacheBytes && entryBytes <= maxCacheBytes) {
        _makeRoomForIndex(entryBytes);
        cached.tick = ++_clock;
        _indexCache[normDir] = cached;
        _indexBytesTotal += entryBytes;
      }
      _hits++;
      return (kernels: cached.value, noted: cached.noted);
    }
    _reads++;
    if (cached != null) _stale++;
    final NotedFile? noted = shared == null ? null : notedFileOf(bytes);

    final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final List<_Kernel> kernels = [];
    String? lastPath;
    final Iterable<Map<String, dynamic>> sccs = (json['sccs'] as List).cast();
    for (final scc in sccs) {
      final _Kernel kernel = _kernelOf(dir, root, scc, lastPath: lastPath);
      lastPath = kernel.path;
      kernels.add(kernel);
    }
    if (entryBytes > maxIndexCacheBytes || entryBytes > maxCacheBytes) {
      _uncacheable++;
    }
    if (entryBytes <= maxIndexCacheBytes &&
        entryBytes <= maxCacheBytes &&
        (!hasDigest || isOutputAsSent(indexPath, digest, bytes, arrival))) {
      _makeRoomForIndex(entryBytes);
      _indexCache[normDir] = _CachedEntry(
        value: kernels,
        inputDigest: hasDigest ? _unpin(digest) : null,
        contentSha256: contentSha256,
        byteSize: entryBytes,
        tick: ++_clock,
      )..noted = noted;
      _indexBytesTotal += entryBytes;
    }
    return (kernels: kernels, noted: noted);
  }

  /// Evicts base-key entries, then others, until [entryBytes] more fit.
  void _makeRoomForBaseKeys(int entryBytes) {
    while (_baseKeysBytesTotal + entryBytes > maxBaseKeysCacheBytes &&
        _baseKeysCache.isNotEmpty) {
      final _CachedEntry<Set<String>> removed = _baseKeysCache.remove(
        _baseKeysCache.keys.first,
      )!;
      _baseKeysBytesTotal -= removed.byteSize;
      _evicted++;
    }
    _evictForTotalBudget(entryBytes);
  }

  Set<String> baseKeysOf(String path, Map<String, Uint8List>? inputs) {
    final String key = normalizePath(path);
    final Uint8List? digest = _lookupDigest(path, inputs);
    final bool hasDigest = digest != null && digest.isNotEmpty;
    final _CachedEntry<Set<String>>? cached = _baseKeysCache.remove(key);
    if (cached != null) {
      if (hasDigest &&
          cached.inputDigest != null &&
          _sameBytes(digest, cached.inputDigest!)) {
        cached.tick = ++_clock;
        _baseKeysCache[key] = cached;
        _hits++;
        return cached.value;
      }
      _baseKeysBytesTotal -= cached.byteSize;
    }

    final Uint8List bytes = File(path).readAsBytesSync();
    final int entryBytes = bytes.length;
    final Uint8List? contentSha256 = hasDigest ? null : sha256Of(bytes);
    if (!hasDigest &&
        cached != null &&
        cached.byteSize == entryBytes &&
        cached.contentSha256 != null &&
        _sameBytes(contentSha256!, cached.contentSha256!)) {
      if (entryBytes <= maxBaseKeysCacheBytes && entryBytes <= maxCacheBytes) {
        _makeRoomForBaseKeys(entryBytes);
        cached.tick = ++_clock;
        _baseKeysCache[key] = cached;
        _baseKeysBytesTotal += entryBytes;
      }
      _hits++;
      return cached.value;
    }
    _reads++;
    if (cached != null) _stale++;

    final keys = <String>{};
    for (final String line in const LineSplitter().convert(
      utf8.decode(bytes),
    )) {
      final String trimmed = line.trim();
      if (trimmed.isNotEmpty) keys.add(trimmed);
    }
    if (entryBytes > maxBaseKeysCacheBytes || entryBytes > maxCacheBytes) {
      _uncacheable++;
    }
    if (entryBytes <= maxBaseKeysCacheBytes &&
        entryBytes <= maxCacheBytes &&
        (!hasDigest || isOutputAsSent(path, digest, bytes, arrival))) {
      _makeRoomForBaseKeys(entryBytes);
      _baseKeysCache[key] = _CachedEntry(
        value: keys,
        inputDigest: hasDigest ? _unpin(digest) : null,
        contentSha256: contentSha256,
        byteSize: entryBytes,
        tick: ++_clock,
      );
      _baseKeysBytesTotal += entryBytes;
    }
    return keys;
  }

  Uint8List dillBytesOf(String path, Map<String, Uint8List>? inputs) {
    final String key = normalizePath(path);
    final Uint8List? digest = _lookupDigest(path, inputs);
    final bool hasDigest = digest != null && digest.isNotEmpty;
    final _CachedEntry<Uint8List>? cached = _dillCache.remove(key);
    if (cached != null) {
      if (hasDigest &&
          cached.inputDigest != null &&
          _sameBytes(digest, cached.inputDigest!)) {
        cached.tick = ++_clock;
        _dillCache[key] = cached;
        _hits++;
        return cached.value;
      }
      _dillBytesTotal -= cached.byteSize;
      _stale++;
    }

    final Uint8List bytes = _unpin(File(path).readAsBytesSync());
    final int entryBytes = bytes.length;
    _reads++;
    if (entryBytes > maxSingleDillBytes || entryBytes > maxCacheBytes) {
      _uncacheable++;
    }
    if (entryBytes <= maxSingleDillBytes &&
        entryBytes <= maxCacheBytes &&
        (!hasDigest || isOutputAsSent(path, digest, bytes, arrival))) {
      while (_dillBytesTotal + entryBytes > maxCacheBytes &&
          _dillCache.isNotEmpty) {
        final String oldestKey = _dillCache.keys.first;
        final _CachedEntry<Uint8List> removed = _dillCache.remove(oldestKey)!;
        _dillBytesTotal -= removed.byteSize;
        _evicted++;
      }
      _evictForTotalBudget(entryBytes);
      _dillCache[key] = _CachedEntry(
        value: bytes,
        inputDigest: hasDigest ? _unpin(digest) : null,
        contentSha256: null,
        byteSize: entryBytes,
        tick: ++_clock,
      );
      _dillBytesTotal += entryBytes;
    }
    return bytes;
  }
}

Future<void> main(List<String> args) async {
  final List<String> expanded = expandParamFiles(args);
  final Duration clockOffset = takeWorkerClockOffset(expanded);
  final DateTime started = workerClock(clockOffset)();
  final bool timing = takeWorkerTiming(expanded);
  final int? maxCacheMb = takeMaxCacheMb(expanded);
  final cache = maxCacheMb == null
      ? KernelLinkCache()
      : KernelLinkCache(maxCacheBytes: maxCacheMb << 20);
  if (expanded.contains('--persistent_worker')) {
    await _runPersistentWorker(
      cache,
      started,
      timing: timing,
      clockOffset: clockOffset,
    );
    return;
  }
  final WorkerTiming? timed = timing ? WorkerTiming(_tool) : null;
  final int code = linkOne(
    expanded,
    cache: cache,
    errSink: stderr,
    timing: timed,
  );
  if (timed != null) _reportTiming(timed, cache, code, 0);
  if (code != 0) exit(code);
}

/// Writes [timing]'s line to stderr, with what [cache] did for the request;
/// [served] is how many requests came before it.
void _reportTiming(
  WorkerTiming timing,
  KernelLinkCache cache,
  int code,
  int served,
) {
  final Map<String, int> counts = cache.takeCounts();
  counts.forEach(timing.fact);
  timing
    ..fact('cache', '${(cache.totalBytes + (1 << 19)) >> 20}MB')
    ..fact('exit', code);
  if (served == 0) {
    timing.reason('cold-start: the first request of this worker');
  }
  if (counts['stale']! > 0) {
    timing.reason('changed: ${counts['stale']} cached inputs had new contents');
  }
  if (counts['evicted']! > 0) {
    timing.reason(
      'evicted: ${counts['evicted']} cached inputs, to stay within '
      '${cache.maxCacheBytes >> 20} MB',
    );
  }
  if (counts['uncacheable']! > 0) {
    timing.reason(
      'uncacheable: ${counts['uncacheable']} inputs over the size limits',
    );
  }
  stderr.writeln(timing.line());
}

/// Removes every `--max-cache-mb=N` from [args], and returns the last N: the
/// budget of the link caches, in megabytes.
int? takeMaxCacheMb(List<String> args) {
  const flag = '--max-cache-mb=';
  int? megabytes;
  args.removeWhere((String arg) {
    if (!arg.startsWith(flag)) return false;
    final int? value = int.tryParse(arg.substring(flag.length));
    if (value == null || value < 0) {
      throw FormatException(
        '$arg: --max-cache-mb takes a number of megabytes, 0 or more.',
      );
    }
    megabytes = value;
    return true;
  });
  return megabytes;
}

Future<void> _runPersistentWorker(
  KernelLinkCache cache,
  DateTime started, {
  required bool timing,
  required Duration clockOffset,
}) async {
  var served = 0;
  await serveWorker(
    input: stdin,
    output: stdout,
    maxConcurrent: 4,
    started: started,
    clockOffset: clockOffset,
    handle: (Uint8List bytes, _, DateTime arrival) async {
      cache.arrival = arrival;
      final request = WorkerRequest.read(bytes, copyDigests: false);
      final output = StringBuffer();
      var code = 1;
      final WorkerTiming? timed = timing ? WorkerTiming(_tool) : null;
      try {
        // `linkOne` and `_reportTiming` are fully synchronous, so concurrent
        // slots in `serveWorker` never interleave inside `cache` or `served`.
        final List<String> expanded = expandParamFiles(request.arguments);
        code = linkOne(
          expanded,
          cache: cache,
          inputs: request.inputs,
          errSink: output,
          timing: timed,
        );
      } on Object catch (e, st) {
        // A worker must answer every request, so this stays broad; the error
        // goes to the work response and to stderr (Bazel keeps worker stderr
        // in the worker log).
        stderr.writeln('kernel_link: unhandled exception: $e');
        stderr.writeln(st);
        output
          ..writeln('kernel_link: unhandled exception: $e')
          ..writeln(st);
        code = 1;
      }
      if (timed != null) _reportTiming(timed, cache, code, served);
      served++;
      return (exitCode: code, output: output.toString());
    },
  );
}

int linkOne(
  List<String> rawArgs, {
  required KernelLinkCache cache,
  Map<String, Uint8List>? inputs,
  required StringSink errSink,
  WorkerTiming? timing,
}) {
  try {
    return _linkOne(
      rawArgs,
      cache: cache,
      inputs: inputs,
      errSink: errSink,
      timing: timing,
    );
  } on SharedDirectoryException catch (e) {
    errSink.writeln('kernel_link: ${e.message}');
    return 1;
  }
}

int _linkOne(
  List<String> rawArgs, {
  required KernelLinkCache cache,
  required Map<String, Uint8List>? inputs,
  required StringSink errSink,
  required WorkerTiming? timing,
}) {
  final _LinkArgs parsed = _parseLinkArgs(rawArgs);
  final String output = parsed.paths[0];
  timing?.subject = output;
  final _Kernel? entry;
  final Iterable<String> depDirs;
  if (parsed.seedModules.isEmpty) {
    entry = cache.kernelsOf(parsed.paths[1], inputs).single;
    depDirs = parsed.paths.skip(2);
  } else {
    entry = null;
    depDirs = parsed.paths.skip(1);
  }

  final shared = <String, SharedDirectory>{};
  for (final MapEntry(key: dir, value: other) in parsed.shared.entries) {
    if (cache.sharedOf(dir, other, inputs) case final SharedDirectory found) {
      shared[dir] = found;
    }
  }
  final _Indexed indexed = _indexKernels(
    cache,
    seedModules: parsed.seedModules,
    depDirs: depDirs,
    shared: shared,
    inputs: inputs,
  );
  final Set<String> baseKeys = parsed.baseKeysPath != null
      ? cache.baseKeysOf(parsed.baseKeysPath!, inputs)
      : const <String>{};
  timing?.lap('index');

  if (parsed.partOf case final String dir) {
    final String? keysOut = parsed.partKeysOut;
    if (keysOut == null) {
      errSink.writeln('kernel_link: --part-of requires --part-keys-out.');
      return 1;
    }
    final List<_Kernel>? own = indexed.kernelsByDir[dir];
    if (own == null) {
      errSink.writeln('kernel_link: --part-of directory not indexed: $dir');
      return 1;
    }
    return _writePart(
      output: output,
      keysOut: keysOut,
      skipDirs: parsed.partSkip.toSet()..remove(dir),
      own: own,
      owner: indexed.owner,
      cache: cache,
      inputs: inputs,
      errSink: errSink,
    );
  }
  final walker = _LinkWalker(
    owner: indexed.owner,
    baseKeys: baseKeys,
    errSink: errSink,
  );
  if (entry != null) {
    walker.visitImports(entry.imports, importerPath: entry.path);
  } else {
    walker.visitSeeds(indexed.kernelsByDir, parsed.seedModules);
  }
  if (walker.missingModule) return 1;

  final List<_Kernel> linked = [if (entry != null) entry, ...walker.order];
  if (!_checkDuplicateDefines(linked, errSink)) return 1;
  final List<_Kernel>? leftOut = indexed.leftOut;
  if (entry != null && leftOut != null) {
    _warnOfTwoBuilds(
      parsed.label ?? 'PROGRAM',
      parsed.paths[1],
      entry,
      walker.visited,
      leftOut,
      _KernelComparison(cache, inputs),
      errSink,
    );
  }
  timing?.lap('walk');

  final Set<String>? inPart = _placePart(parsed, walker, errSink);
  if (inPart == null) return 1;
  _emitLinked((
    output: output,
    platform: parsed.platform,
    entry: entry,
    order: inPart.isEmpty
        ? walker.order
        : [
            for (final _Kernel k in walker.order)
              if (!inPart.contains(k.key)) k,
          ],
    baseKeys: baseKeys,
    appendBasePath: parsed.appendBasePath,
    writeKeysPath: parsed.writeKeysPath,
    texts: parsed.texts,
    shared: {
      for (final SharedDirectory found in shared.values) found.shared: found,
    },
    cache: cache,
    inputs: inputs,
    timing: timing,
  ));
  return 0;
}

/// Parsed `linkOne` command line.
typedef _LinkArgs = ({
  String? label,
  String? writeKeysPath,
  String? baseKeysPath,
  String? appendBasePath,
  String? platform,
  String? partOf,
  String? partKeysOut,
  List<String> partSkip,
  String? partPath,
  String? partKeys,
  String? partOutput,
  List<String> seedModules,
  List<String> texts,
  Map<String, String> shared,
  List<String> paths,
});

/// A library that reaches more kernels than this gets no shared part: what each
/// of them reaches would take more than 200 MB, at one bit per kernel.
const _maxPartKernels = 40000;

/// Reachability and size facts for choosing a library's shared part: `reach`
/// has a bit for each kernel that a kernel reaches, by `index`.
typedef _PartGraph = ({
  Map<_Kernel, int> index,
  List<Uint32List> reach,
  List<int> sizes,
  Set<_Kernel> imported,
});

/// Computes reachable non-skipped kernels, sizes, and which kernels of [own]
/// are imported by another kernel of [own].
///
/// Null when there are too many kernels, or when some import each other: files
/// of one module that do are one kernel, so that needs modules in a circle.
_PartGraph? _buildPartGraph(
  List<_Kernel> own,
  Map<String, _Kernel> owner,
  Set<String> skipDirs,
) {
  final index = <_Kernel, int>{};
  final kernels = <_Kernel>[];
  final imports = <List<_Kernel>>[];
  bool isSkipped(_Kernel k) =>
      skipDirs.any((String d) => k.key.startsWith('$d:'));

  // A kernel comes after all it imports.
  var circular = false;
  final seen = <_Kernel>{};
  void visit(_Kernel k) {
    if (!seen.add(k)) return;
    final used = <_Kernel>{
      for (final String imp in k.imports)
        if (owner[imp] case final _Kernel dep when dep != k && !isSkipped(dep))
          dep,
    };
    used.forEach(visit);
    circular = circular || !used.every(index.containsKey);
    index[k] = kernels.length;
    kernels.add(k);
    imports.add([...used]);
  }

  final imported = <_Kernel>{
    for (final _Kernel k in own)
      for (final String imp in k.imports)
        if (owner[imp] case final _Kernel dep when dep != k) dep,
  };
  own.forEach(visit);
  if (circular || kernels.length > _maxPartKernels) return null;
  final reach = <Uint32List>[];
  for (var i = 0; i < kernels.length; i++) {
    final bits = Uint32List((kernels.length + 31) >> 5);
    bits[i >> 5] |= 1 << (i & 31);
    for (final _Kernel dep in imports[i]) {
      final Uint32List theirs = reach[index[dep]!];
      for (var w = 0; w <= i >> 5; w++) {
        bits[w] |= theirs[w];
      }
    }
    reach.add(bits);
  }
  final sizes = <int>[
    for (final _Kernel k in kernels) k.length ?? File(k.path).lengthSync(),
  ];
  return (index: index, reach: reach, sizes: sizes, imported: imported);
}

/// The indexes of the bits set in [bits].
Iterable<int> _setBits(Uint32List bits) sync* {
  for (var w = 0; w < bits.length; w++) {
    for (int rest = bits[w]; rest != 0; rest &= rest - 1) {
      yield (w << 5) + (rest & -rest).bitLength - 1;
    }
  }
}

/// Picks the kernel of [own] whose part saves the most bytes across [roots].
_Kernel? _bestPartRoot(
  List<_Kernel> own,
  Iterable<_Kernel> roots,
  _PartGraph graph,
) {
  final users = <int, int>{};
  for (final root in roots) {
    // Each file of an import cycle counts: tests can enter through any of them.
    for (final int i in _setBits(graph.reach[graph.index[root]!])) {
      users[i] = (users[i] ?? 0) + root.defines.length;
    }
  }
  _Kernel? best;
  var most = 0;
  for (final k in own) {
    final int i = graph.index[k]!;
    var size = 0;
    for (final int j in _setBits(graph.reach[i])) {
      size += graph.sizes[j];
    }
    final int gain = ((users[i] ?? 0) - 1) * size;
    if (gain > most) {
      most = gain;
      best = k;
    }
  }
  return best;
}

/// Picks the best shared part root: outermost files first, else all own files.
_Kernel? _choosePartRoot(List<_Kernel> own, _PartGraph graph) {
  final List<_Kernel> outer = [
    for (final _Kernel k in own)
      if (!graph.imported.contains(k)) k,
  ];
  return _bestPartRoot(own, outer, graph) ?? _bestPartRoot(own, own, graph);
}

/// Writes the shared part of [own] to [output] and its root/member keys to [keysOut].
int _writePart({
  required String output,
  required String keysOut,
  required Set<String> skipDirs,
  required List<_Kernel> own,
  required Map<String, _Kernel> owner,
  required KernelLinkCache cache,
  required Map<String, Uint8List>? inputs,
  required StringSink errSink,
}) {
  final _PartGraph? graph = _buildPartGraph(own, owner, skipDirs);
  final _Kernel? best = graph == null ? null : _choosePartRoot(own, graph);
  final baseKeys = <String>{
    for (final _Kernel k in owner.values)
      if (skipDirs.any((String d) => k.key.startsWith('$d:'))) ...[
        k.key,
        ...k.defines,
      ],
  };
  final walker = _LinkWalker(
    owner: owner,
    baseKeys: baseKeys,
    errSink: errSink,
  );
  if (best != null) {
    walker.visit(best);
    if (walker.missingModule) return 1;
  }
  final RandomAccessFile out = File(output).openSync(mode: FileMode.writeOnly);
  try {
    for (final _Kernel k in walker.order) {
      out.writeFromSync(k.bytesIn(cache.dillBytesOf(k.path, inputs)));
    }
  } finally {
    out.closeSync();
  }
  File(keysOut).writeAsStringSync(
    [best?.key ?? '', for (final _Kernel k in walker.order) k.key].join('\n'),
  );
  return 0;
}

/// Whether [key] has the `<kmod>:<dill>` shape emitted in a part keys file.
bool _isValidPartKey(String key) {
  final int colon = key.indexOf(':');
  return colon > 0 && colon < key.length - 1;
}

/// Reads and validates a part keys file.
///
/// Returns an empty list when the library has no part, `[root, ...members]`
/// when valid, or `null` after reporting the error to [errSink].
List<String>? _readPartKeys(String path, StringSink errSink) {
  final String raw;
  try {
    raw = File(path).readAsStringSync();
  } on FileSystemException catch (e) {
    errSink.writeln(
      'kernel_link: cannot read part keys file $path: ${e.message}',
    );
    return null;
  }
  if (raw.isEmpty) return const <String>[];
  final String trimmed = raw.endsWith('\n')
      ? raw.substring(0, raw.length - 1)
      : raw;
  if (trimmed.isEmpty) return const <String>[];
  final List<String> lines = trimmed.split('\n');
  if (lines.length < 2) {
    errSink.writeln(
      'kernel_link: malformed part keys file $path: expected root key and at least one member key.',
    );
    return null;
  }
  for (var i = 0; i < lines.length; i++) {
    if (!_isValidPartKey(lines[i])) {
      errSink.writeln(
        'kernel_link: malformed part keys file $path at line ${i + 1}: expected <kmod>:<dill>, got "${lines[i]}".',
      );
      return null;
    }
  }
  if (!lines.skip(1).contains(lines.first)) {
    errSink.writeln(
      'kernel_link: malformed part keys file $path: root key "${lines.first}" is not listed among members.',
    );
    return null;
  }
  return lines;
}

/// Computes the forward-slashed relative path from [fromFile] to [toFile].
String _relativeLinkTarget(String fromFile, String toFile) {
  final List<String> at = fromFile.replaceAll(r'\', '/').split('/')
    ..removeLast();
  final List<String> to = toFile.replaceAll(r'\', '/').split('/');
  while (at.isNotEmpty && to.length > 1 && at.first == to.first) {
    at.removeAt(0);
    to.removeAt(0);
  }
  return [for (final _ in at) '..', ...to].join('/');
}

/// Links the shared part beside the program when the program holds all of its
/// keys, else writes an empty file. Returns the member keys omitted from the
/// program, or `null` on error.
Set<String>? _placePart(
  _LinkArgs parsed,
  _LinkWalker walker,
  StringSink errSink,
) {
  final String? output = parsed.partOutput;
  if (output == null) {
    if (parsed.partPath != null || parsed.partKeys != null) {
      errSink.writeln(
        'kernel_link: --part and --part-keys require --part-output.',
      );
      return null;
    }
    return const <String>{};
  }
  if (parsed.partPath == null || parsed.partKeys == null) {
    errSink.writeln(
      'kernel_link: --part-output requires --part and --part-keys.',
    );
    return null;
  }
  final List<String>? keys = _readPartKeys(parsed.partKeys!, errSink);
  if (keys == null) return null;
  final Set<String> held = {for (final _Kernel k in walker.order) k.key};
  if (keys.isEmpty || !keys.every(held.contains)) {
    File(output).writeAsBytesSync(const []);
    return const <String>{};
  }
  Link(output).createSync(_relativeLinkTarget(output, parsed.partPath!));
  return keys.skip(1).toSet();
}

/// Splits the runner flags from the output, entry, and dependency paths.
_LinkArgs _parseLinkArgs(List<String> rawArgs) {
  String? label;
  String? writeKeysPath;
  String? baseKeysPath;
  String? appendBasePath;
  String? platform;
  String? partOf;
  String? partKeysOut;
  final partSkip = <String>[];
  String? partPath;
  String? partKeys;
  String? partOutput;
  final seedModules = <String>[];
  final texts = <String>[];
  final shared = <String, String>{};
  final paths = <String>[];
  String nextValue(int index, String flag) {
    if (index >= rawArgs.length) {
      throw FormatException('kernel_link: missing value for $flag.');
    }
    return rawArgs[index];
  }

  for (var i = 0; i < rawArgs.length; i++) {
    final String arg = rawArgs[i];
    if (arg.isEmpty) continue;
    if (arg.startsWith('--label=')) {
      label = arg.substring('--label='.length);
    } else if (arg == '--write-keys') {
      writeKeysPath = nextValue(++i, arg);
    } else if (arg == '--base-keys') {
      baseKeysPath = nextValue(++i, arg);
    } else if (arg == '--append-base') {
      appendBasePath = nextValue(++i, arg);
    } else if (arg == '--part-of') {
      partOf = nextValue(++i, arg);
    } else if (arg == '--part-keys-out') {
      partKeysOut = nextValue(++i, arg);
    } else if (arg == '--part-skip') {
      partSkip.addAll(
        nextValue(++i, arg).split(',').where((String s) => s.isNotEmpty),
      );
    } else if (arg == '--part') {
      partPath = nextValue(++i, arg);
    } else if (arg == '--part-keys') {
      partKeys = nextValue(++i, arg);
    } else if (arg == '--part-output') {
      partOutput = nextValue(++i, arg);
    } else if (arg == '--texts') {
      texts.add(nextValue(++i, arg));
    } else if (arg == '--shared-module') {
      shared[nextValue(++i, arg)] = nextValue(++i, arg);
    } else if (arg == '--seed-module') {
      seedModules.add(nextValue(++i, arg));
    } else if (arg == '--platform' && i + 1 < rawArgs.length) {
      platform = rawArgs[++i];
    } else if (arg.startsWith('--platform=')) {
      platform = arg.substring('--platform='.length);
    } else {
      paths.add(arg);
    }
  }
  if (shared.isNotEmpty && seedModules.isNotEmpty) {
    throw const FormatException(
      'kernel_link: --shared-module is for the link of an entry, and not for '
      '--seed-module.',
    );
  }
  return (
    label: label,
    writeKeysPath: writeKeysPath,
    baseKeysPath: baseKeysPath,
    appendBasePath: appendBasePath,
    platform: platform,
    partOf: partOf,
    partKeysOut: partKeysOut,
    partSkip: partSkip,
    partPath: partPath,
    partKeys: partKeys,
    partOutput: partOutput,
    seedModules: seedModules,
    texts: texts,
    shared: shared,
    paths: paths,
  );
}

/// The kernels each seed and dependency directory provides, which kernel owns
/// each defined library, and alternating `(left, owner)` pairs for each kernel
/// that defines a library an earlier one owns (null when none do).
typedef _Indexed = ({
  Map<String, _Kernel> owner,
  Map<String, List<_Kernel>> kernelsByDir,
  List<_Kernel>? leftOut,
});

_Indexed _indexKernels(
  KernelLinkCache cache, {
  required List<String> seedModules,
  required Iterable<String> depDirs,
  required Map<String, SharedDirectory> shared,
  required Map<String, Uint8List>? inputs,
}) {
  final owner = <String, _Kernel>{};
  final kernelsByDir = <String, List<_Kernel>>{};
  List<_Kernel>? leftOut;
  for (final dir in <String>{...seedModules, ...depDirs}) {
    final List<_Kernel> kernels = cache.kernelsOf(
      dir,
      inputs,
      shared: shared[dir],
    );
    kernelsByDir[dir] = kernels;
    for (var k = 0; k < kernels.length; k++) {
      final _Kernel kernel = kernels[k];
      final List<String> defines = kernel.defines;
      for (var d = 0; d < defines.length; d++) {
        final String key = defines[d];
        final _Kernel first = owner.putIfAbsent(key, () => kernel);
        if (!identical(first, kernel)) {
          leftOut = _recordLeftOut(leftOut, kernel, first);
        }
      }
    }
  }
  return (owner: owner, kernelsByDir: kernelsByDir, leftOut: leftOut);
}

List<_Kernel> _recordLeftOut(
  List<_Kernel>? leftOut,
  _Kernel kernel,
  _Kernel first,
) {
  if (leftOut == null) return [kernel, first];
  if (!identical(leftOut.last, first) ||
      !identical(leftOut[leftOut.length - 2], kernel)) {
    leftOut
      ..add(kernel)
      ..add(first);
  }
  return leftOut;
}

/// Walks kernel imports in dependency order, reporting missing modules.
class _LinkWalker {
  _LinkWalker({
    required this.owner,
    required this.baseKeys,
    required this.errSink,
  });

  final Map<String, _Kernel> owner;
  final Set<String> baseKeys;
  final StringSink errSink;
  final List<_Kernel> order = [];
  final Set<_Kernel> visited = {};
  var missingModule = false;

  void visit(_Kernel kernel) {
    if (baseKeys.contains(kernel.key) || !visited.add(kernel)) return;
    visitImports(kernel.imports, importerPath: kernel.path);
    order.add(kernel);
  }

  /// Visits each import's owning kernel, refusing unowned libraries.
  void visitImports(Iterable<String> imports, {required String importerPath}) {
    for (final key in imports) {
      if (baseKeys.contains(key)) continue;
      final _Kernel? dependency = owner[key];
      if (dependency != null) {
        visit(dependency);
      } else if (!key.startsWith('dart:')) {
        errSink.writeln(
          'kernel_link: missing module for imported library $key (imported by $importerPath)',
        );
        missingModule = true;
      }
    }
  }

  /// Visits every seed kernel, keeping only the test API for test seeds.
  void visitSeeds(
    Map<String, List<_Kernel>> kernelsByDir,
    List<String> seedModules,
  ) {
    for (final seedDir in seedModules) {
      final List<_Kernel> kernels = kernelsByDir[seedDir]!;
      final bool isPackageTest = kernels.any(
        (k) => k.defines.any((d) => d.endsWith('/lib/bootstrap/vm.dart')),
      );
      for (final kernel in kernels) {
        if (isPackageTest && !_isTestApiKernel(kernel)) continue;
        visit(kernel);
      }
    }
  }

  /// Whether [kernel] is part of `package:test`'s own API.
  bool _isTestApiKernel(_Kernel kernel) => kernel.defines.any(
    (d) =>
        d.endsWith('/lib/test.dart') ||
        d.endsWith('/lib/scaffolding.dart') ||
        d.endsWith('/lib/expect.dart') ||
        d.endsWith('/lib/bootstrap/vm.dart') ||
        d.endsWith('/lib/fake.dart'),
  );
}

/// Refuses linked kernels that define the same library twice.
bool _checkDuplicateDefines(List<_Kernel> linked, StringSink errSink) {
  final definedBy = <String, _Kernel>{};
  for (final kernel in linked) {
    for (final String key in kernel.defines) {
      final _Kernel? other = definedBy[key];
      if (other != null) {
        errSink.writeln(
          'kernel_link: $key is defined by ${other.name} and ${kernel.name}.',
        );
        return false;
      }
      definedBy[key] = kernel;
    }
  }
  return true;
}

/// How many libraries a warning of two builds names.
const _namedTwoBuilds = 5;

/// Warns when [program], of the entry module [entryDir], holds one of two
/// builds of a library and the other, which [leftOut] holds as alternating
/// `(left, owner)` pairs, is not the same.
///
/// Two builds of one library are one path in two output folders, which Bazel
/// makes when a transition changes the options on one way to the library.
/// Mostly the library does not depend on them and the two are equal: that is
/// no fault, and says nothing. Neither do two modules at other paths.
void _warnOfTwoBuilds(
  String program,
  String entryDir,
  _Kernel entry,
  Set<_Kernel> visited,
  List<_Kernel> leftOut,
  _KernelComparison comparison,
  StringSink errSink,
) {
  final bool flutter = entryDir.endsWith('.flutter_entry.kmod');
  final differ = <String, ({String taken, String left, String? pattern})>{};
  for (var i = 0; i < leftOut.length; i += 2) {
    final _Kernel left = leftOut[i];
    final _Kernel taken = leftOut[i + 1];
    final bool? byDigest = comparison.compareDigests(left, taken);
    if (byDigest == true) continue;
    if (!identical(taken, entry) && !visited.contains(taken)) continue;
    if (byDigest == null && comparison.sameBytes(left, taken)) continue;
    final _Module? leftModule = _moduleOf(left, flutter: flutter);
    final _Module? takenModule = _moduleOf(taken, flutter: flutter);
    if (leftModule == null || leftModule.path != takenModule?.path) continue;
    differ[leftModule.label ?? leftModule.path] ??= (
      taken: takenModule!.folder,
      left: leftModule.folder,
      pattern: leftModule.pattern,
    );
  }
  if (differ.isEmpty) return;
  final bool several = differ.length > 1;
  errSink.writeln(
    'WARNING: $program uses ${several ? '${differ.length} libraries' : 'a library'} '
    'in two builds that are not the same. A program can hold only one of the '
    'two; the order of `deps` decides which.',
  );
  for (final MapEntry(key: label, value: builds) in differ.entries.take(
    _namedTwoBuilds,
  )) {
    errSink
      ..writeln('  $label')
      ..writeln('    in the program: the build in ${builds.taken}')
      ..writeln('    left out:       the build in ${builds.left}');
  }
  if (differ.length > _namedTwoBuilds) {
    errSink.writeln('  and ${differ.length - _namedTwoBuilds} more');
  }
  final String? firstPattern = differ.values.first.pattern;
  errSink.writeln(
    'Why there are two: on one way from the program to the library, a '
    'target changes the build options for everything below it, for example '
    'the mode (`-c`), a define, a flavor or the platform. Bazel calls this a '
    'transition. It builds the library once more with those options, and '
    'here the result is not the same.',
  );
  if (firstPattern != null) {
    errSink
      ..writeln(
        'How to find it${several ? ' (start with the first library, the others may follow from it)' : ''}: '
        'run this with the flags of your build, such as `-c opt`:',
      )
      ..writeln(
        '  bazel cquery --noimplicit_deps '
        '"allpaths($program, '
        "filter('$firstPattern', deps($program)))\"",
      )
      ..writeln(
        'It lists every target on the ways to the library, by its exact name '
        '(above it is read from the folder of the build). The code in brackets '
        'is the build, and the library is there once for each. The targets that '
        'share a code with it are one way. The topmost of them changes the '
        'options, or the target that has it in its `deps` does.',
      );
  }
  errSink.writeln(
    'How to repair it: take the change away, or make it for the whole '
    'program with a flag, or make the library the same either way (no '
    '`select()`, define or generated file in it that follows the option).',
  );
}

/// Where a module lies: the output folder of its build
/// (`bazel-out/k8-opt/bin`), its path in there, and its target when it can be
/// read without ambiguity.
typedef _Module = ({
  String folder,
  String path,
  String? label,
  String? pattern,
});

final _modulePath = RegExp(
  r'^(bazel-out/[^/]+/[^/]+)/((?:external/([^/]+)/)?(?:(.*)/)?([^/]+)\.kmod)$',
);

/// What a Flutter program's rules add to the name of a library's target. A Dart
/// program's add nothing.
final _flutterVariant = RegExp(r'((?:\.app_debug)?(?:\.tracked)?)\.flutter$');

/// The module of [kernel], null where its directory has another form.
/// [flutter] says that a Flutter program links it.
_Module? _moduleOf(_Kernel kernel, {required bool flutter}) {
  final Match? match = _modulePath.firstMatch(
    normalizePath(kernel.path.substring(0, kernel.path.lastIndexOf('/'))),
  );
  if (match == null) return null;
  final repo = match[3] == null ? '' : '@@${match[3]}';
  final String package = match[4] ?? '';
  final Match? variant = flutter ? _flutterVariant.firstMatch(match[5]!) : null;
  final String name = match[5]!.substring(0, variant?.start);
  // The name of a target can end like a variant.
  final maybe = (variant?[1] ?? '').isEmpty ? '' : r'(\.app_debug|\.tracked)*';
  final path = package.isEmpty ? name : '$package/$name';
  return (
    folder: match[1]!,
    path: match[2]!,
    label: '$repo//$package:$name',
    pattern: '//:?${path.replaceAll(RegExp(r'[^\w-]'), '.')}$maybe\$',
  );
}

/// Compares kernels of two builds with the least reading. What it reads lives
/// as long as one link: a left-out module is in no program, so the worker's
/// cache does not hold it.
class _KernelComparison {
  _KernelComparison(this.cache, this.inputs);

  final KernelLinkCache cache;
  final Map<String, Uint8List>? inputs;

  String? _lastDigestLeft;
  String? _lastDigestTaken;
  bool? _lastDigestEqual;
  ({String path, Uint8List bytes})? _lastLeft;
  ({String path, Uint8List bytes})? _lastTaken;

  /// Compares [left] and [taken] using only the request's digests and their
  /// slices in the file, without reading either file. Returns null where
  /// lengths and bytes must settle it. The kernels of a bundle share a file,
  /// whose digests are looked up once for them.
  bool? compareDigests(_Kernel left, _Kernel taken) {
    final bool? digestEqual;
    if (identical(left.path, _lastDigestLeft) &&
        identical(taken.path, _lastDigestTaken)) {
      digestEqual = _lastDigestEqual;
    } else {
      _lastDigestLeft = left.path;
      _lastDigestTaken = taken.path;
      final Uint8List? leftDigest = KernelLinkCache._lookupDigest(
        left.path,
        inputs,
      );
      final Uint8List? takenDigest = KernelLinkCache._lookupDigest(
        taken.path,
        inputs,
      );
      digestEqual = _lastDigestEqual = leftDigest != null && takenDigest != null
          ? KernelLinkCache._sameBytes(leftDigest, takenDigest)
          : null;
    }
    if (digestEqual == null) return null;
    if (digestEqual) {
      if (left.offset == taken.offset && left.length == taken.length) {
        return true;
      }
      return null;
    }
    return left.offset == null && taken.offset == null ? false : null;
  }

  /// Whether [left] and [taken] have the same length and bytes, keeping the
  /// last left and taken bundle read so consecutive kernels in one bundle do
  /// not read it again.
  bool sameBytes(_Kernel left, _Kernel taken) {
    if (_lengthOf(left) != _lengthOf(taken)) return false;
    final ({String path, Uint8List bytes}) a = _lastLeft?.path == left.path
        ? _lastLeft!
        : _lastLeft = (
            path: left.path,
            bytes: File(left.path).readAsBytesSync(),
          );
    // The link reads this one too, by the same cache.
    final ({String path, Uint8List bytes}) b = _lastTaken?.path == taken.path
        ? _lastTaken!
        : _lastTaken = (
            path: taken.path,
            bytes: cache.dillBytesOf(taken.path, inputs),
          );
    return KernelLinkCache._sameBytes(
      left.bytesIn(a.bytes),
      taken.bytesIn(b.bytes),
    );
  }

  static int _lengthOf(_Kernel kernel) =>
      kernel.length ?? File(kernel.path).lengthSync();
}

/// Concatenates the platform and linked kernels into [output], and records
/// the emitted keys when asked. `shared` has each shared directory that is read
/// in the place of a module, by its path.
typedef _LinkedOutput = ({
  String output,
  String? platform,
  _Kernel? entry,
  List<_Kernel> order,
  Set<String> baseKeys,
  String? appendBasePath,
  String? writeKeysPath,
  List<String> texts,
  Map<String, SharedDirectory> shared,
  KernelLinkCache cache,
  Map<String, Uint8List>? inputs,
  WorkerTiming? timing,
});

/// Size of [_gathered], the scratch buffer between writes in [_emitLinked].
const int _gatherBufferBytes = 1 << 18;

/// Scratch buffer reused across synchronous [_emitLinked] calls in one isolate
/// so small library kernels batch into fewer `write` syscalls.
final Uint8List _gathered = Uint8List(_gatherBufferBytes);

/// The text of each file in the `--texts` files of [linked], by URI.
///
/// Keeps where each text lies and the bytes of the file read last, never the
/// texts of the whole program: the cache decides what stays in memory.
Uint8List? Function(String uri) _textsOf(_LinkedOutput linked) {
  final places = <String, (String path, int offset, int length)>{};
  String? path;
  var bytes = Uint8List(0);
  void open(String next) {
    if (path == next) return;
    bytes = linked.cache.dillBytesOf(path = next, linked.inputs);
  }

  for (final String file in linked.texts) {
    open(file);
    readKernelTexts(bytes, file).forEach((uri, text) {
      final int offset = text.offsetInBytes - bytes.offsetInBytes;
      places[uri] = (file, offset, text.length);
    });
  }
  return (uri) {
    final (String, int, int)? place = places[uri];
    if (place == null) return null;
    final (String file, int offset, int length) = place;
    open(file);
    return Uint8List.sublistView(bytes, offset, offset + length);
  };
}

/// Concatenates the platform and linked kernels into [output], and records
/// the emitted keys when asked.
void _emitLinked(_LinkedOutput linked) {
  final _Kernel? entry = linked.entry;
  final String? platform = linked.platform;
  final String? writeKeysPath = linked.writeKeysPath;
  final List<_Kernel> emitted = [
    if (entry != null) entry,
    for (final kernel in linked.order)
      if (!linked.baseKeys.contains(kernel.key)) kernel,
  ];

  // Each kernel goes to the output as it is read: the whole program is
  // never held in memory, beside what the cache keeps of it. Small kernels are
  // gathered into `_gathered`, so a program of hundreds of them takes a few
  // writes.
  final RandomAccessFile out = File(linked.output)
      .openSync(mode: FileMode.writeOnly);
  try {
    if (platform != null) {
      out.writeFromSync(linked.cache.dillBytesOf(platform, linked.inputs));
    }
    var held = 0;
    final Uint8List? Function(String uri) textOf = _textsOf(linked);
    String? checked;
    for (final kernel in emitted) {
      final String path = kernel.path;
      // The kernels of a bundle have one path between them, mostly in a row.
      final String? shared = path == checked ? null : kernel.shared;
      if (shared != null) checked = path;
      final Uint8List whole = kernel.bytesIn(
        shared == null
            ? linked.cache.dillBytesOf(path, linked.inputs)
            : linked.cache.sharedBytesOf(
                linked.shared[shared]!,
                path,
                linked.inputs,
              ),
      );
      for (final Uint8List bytes
          in linked.texts.isEmpty || kernel == entry
              ? [whole]
              : withKernelTexts(whole, textOf)) {
        if (held > 0 && held + bytes.length > _gathered.length) {
          out.writeFromSync(_gathered, 0, held);
          held = 0;
        }
        if (bytes.length >= _gathered.length) {
          out.writeFromSync(bytes);
        } else {
          _gathered.setAll(held, bytes);
          held += bytes.length;
        }
      }
    }
    if (held > 0) {
      out.writeFromSync(_gathered, 0, held);
    }
    if (linked.appendBasePath case final String base) {
      out.writeFromSync(linked.cache.dillBytesOf(base, linked.inputs));
    }
  } on SharedDirectoryException {
    // No part of a program stays behind.
    out.truncateSync(0);
    rethrow;
  } finally {
    out.closeSync();
  }
  linked.timing
    ?..lap('read')
    ..fact('kernels', emitted.length);

  if (writeKeysPath != null) {
    final keysOut = StringBuffer();
    for (final k in emitted) {
      keysOut.writeln(k.key);
      for (final String def in k.defines) {
        keysOut.writeln(def);
      }
    }
    File(writeKeysPath).writeAsStringSync(keysOut.toString());
  }
  linked.timing?.lap('write');
}

/// Decodes the `inputs` map from a raw `WorkRequest` protobuf payload,
/// copying each digest out of [bytes] so the request buffer is not pinned.
Map<String, Uint8List> decodeKernelLinkWorkRequestInputs(Uint8List bytes) =>
    WorkerRequest.read(bytes).inputs;
