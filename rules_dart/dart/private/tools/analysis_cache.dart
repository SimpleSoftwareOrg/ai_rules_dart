// What the `analyzer_summary` worker keeps between requests: the analyzer's
// own byte store (parsed units, linked library cycles, each file's
// diagnostics), so a request re-reads only what changed since an earlier one.
//
// The analyzer keys an entry by the content of the source files it was made
// from, and by nothing it read from a summary: a library that comes from a
// `--summary` file is not a source file and adds nothing to any key. So each
// request reads and writes its entries under a salt, the digest of everything
// it resolves against that is not one of its own sources (the summaries, the
// SDK summary, the package config): two requests share an entry only when the
// analyzer's own key and those inputs both agree. A parsed unit
// (`.unlinked2`) depends on its file's bytes alone, so it is shared across
// salts.
//
// A summary request also writes which `--summary` files it did not read
// (`unused_inputs_list`). The analyzer loads the libraries of a cached linked
// bundle lazily, so a request that links from the store would see fewer of
// them loaded than one that links from source, and list a summary as unused
// that the linking did read. A summary request therefore reads linked bundles
// from the store only when an earlier request with the same salt and the same
// API signature of every source linked from source and recorded its list
// ([SummarizeMemo]); otherwise it links from source and records it.
//
// With fine-grained dependencies a summary session links again only the
// cycles whose requirements an edit breaks and reads the others from the
// store. It may then use only links it made itself, kept apart from every
// other request's: the libraries those read stay recorded with the session,
// and the list names no summary that holds one.
//
// A summarize request whose sources differ from an earlier request of the
// same target only in text that leaves every API signature alone writes what
// that request wrote ([SummaryRecords]): a summary is a function of the API
// signatures of its sources and of everything else the request reads, which
// is what the analyzer's own linked-bundle keys assume.
//
// An analyze request may also be answered from a session ([AnalysisSessions]):
// the project an earlier request of the same target laid out, with its
// analysis context left open. A session answers only a request whose
// arguments, layout manifest and set of inputs are the ones it was opened
// with and whose changed inputs (by Bazel's digests) are Dart files it
// staged; it tells the analyzer those files changed and checks only them
// again. Any other change opens a new session.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show Random, min;
import 'dart:typed_data';

import 'package:analyzer/src/dart/analysis/byte_store.dart' show ByteStore;
import 'package:crypto/crypto.dart' show Digest, sha256;
import 'package:path/path.dart' as p;

/// The default budget of the store, per worker process.
const int defaultAnalysisCacheMb = 512;

/// The startup flag setting the budget in MB; `0` turns the store off.
const String analysisCacheMbFlag = '--analysis-cache-mb';

/// The startup flag capping a worker process's RSS in MB; `0` disables
/// RSS-driven eviction.
const String analysisMaxRssMbFlag = '--analysis-max-rss-mb';

/// The startup flag naming how many MB the process grows during a request
/// before it drops the elements it loaded and reads those it still needs back
/// from the store; `0` never does (see `LettingGo`).
const String analysisLetGoMbFlag = '--analysis-let-go-mb';

/// The default of [analysisLetGoMbFlag].
const int defaultAnalysisLetGoMb = 1500;

/// The default of [analysisMaxRssMbFlag].
const int defaultAnalysisMaxRssMb = 1536;

/// Independent RAM cap on [SummaryRecords] (`min(maxBytes ~/ 4, 128 MB)`).
const int defaultMaxSummaryRecordsBytes = 128 * 1024 * 1024;

/// The startup flag that checks every cached request against one run without
/// the store, and fails the request when the two differ.
const String verifyAnalysisCacheFlag = '--verify-analysis-cache';

/// The startup flag that turns on the analyzer's fine-grained dependencies
/// in the sessions of analyze and summarize requests: a library whose files
/// did not change keeps its diagnostics, and a cycle its link, while the API
/// it uses did not change, not only while its dependencies' API did not.
///
/// Experimental, for tests and measurements. It can help one package of 1,024
/// files or more (see [analysisSessionMinFilesFlag]) with a large import
/// cycle; a smaller one keeps no session and is checked as without the flag.
/// An ambiguous name in a dependency can fail every lint that depends on it
/// (#1738).
const String analysisFineDependenciesFlag =
    '--experimental-analysis-fine-dependencies';

/// The name [analysisFineDependenciesFlag] had up to rules_dart 1.10.0, which
/// `consumer_big_module.bazelrc` set. Projects keep copies of that file, so the
/// name is still accepted, and does nothing.
const String ignoredFineDependenciesFlag = '--analysis-fine-dependencies';

/// The startup flag naming a directory (absolute, or relative to Bazel's
/// output base) the store also keeps its entries in, so a new worker (after
/// `bazel shutdown`, or a changed worker flag) starts from them; unset or
/// empty (`--analysis-cache-dir=`), the store lives in memory only.
const String analysisCacheDirFlag = '--analysis-cache-dir';

/// The startup flag bounding [analysisCacheDirFlag]'s directory, in MB.
const String analysisCacheDirMbFlag = '--analysis-cache-dir-mb';

/// The default of [analysisCacheDirMbFlag].
const int defaultAnalysisCacheDirMb = 4096;

/// The startup flag bounding how many analyzed files the open sessions of a
/// worker may hold; `0` turns sessions off.
const String analysisSessionFilesFlag = '--analysis-session-files';

/// The default of [analysisSessionFilesFlag].
const int defaultAnalysisSessionFiles = 30000;

/// The startup flag naming the fewest own staged `.dart` files (analyze) or
/// staged sources (summarize) a request keeps a session for.
const String analysisSessionMinFilesFlag = '--analysis-session-min-files';

/// The default of [analysisSessionMinFilesFlag]: a session holds the SDK's
/// and the dependencies' elements as well as the package's, about 40 MB
/// for a 300-file package of the 61k bench, and opening one that small
/// anew costs about 0.1 s more than answering from it.
const int defaultAnalysisSessionMinFiles = 1024;

/// The startup flag naming the fewest non-summary inputs (entries of the
/// request's inputs that do not end with `.sum`) for which a request uses the
/// store; `0` uses it for every request.
const String analysisStoreMinInputsFlag = '--analysis-store-min-inputs';

/// The default of [analysisStoreMinInputsFlag]: small targets pay more to
/// hash dependency summaries for store keys than to run without the store.
const int defaultAnalysisStoreMinInputs = 16;

/// What one session costs in [AnalysisSessions.maxFiles] beyond its files:
/// its fixed share of memory, as the files of 25 KB that take as much.
const int defaultSessionOverheadFiles = 1600;

/// The key suffix of a parsed unit, which depends on its file's bytes alone.
const String _unlinkedSuffix = '.unlinked2';

/// Bumped whenever what goes into a salt changes meaning, or entries of before
/// must not be read: up to 3 some held a call the analyzer cannot read back, up
/// to 4 some could hold the findings of other sources (#1770).
const String _saltFormat = 'rules_dart-analysis-cache-5';

/// Precedes the keys of parsed units, which no salt does. Bumped whenever
/// what they hold changes: 3 has the signatures of `api_signatures.dart`.
const String _unlinkedFormat = 'rules_dart-unlinked-3';

/// An LRU byte store bounded by the total length of its values, backed by a
/// [DiskTier] when one is given.
///
/// When [disk] is set, RAM keeps a split working set: hot fine-dependency
/// digests and bundle manifests up to [defaultDiskHotRamBytes], and a small cold
/// working set for `.unlinked2`/`.resolved`/`.linked` up to
/// [defaultDiskColdRamBytes], while all puts spill to [disk].
final class AnalysisByteCache {
  AnalysisByteCache({
    required this.maxBytes,
    this.disk,
    int? hotRamBytes,
    int? coldRamBytes,
  }) : _hotMaxBytes = disk == null
           ? maxBytes
           : min(maxBytes, hotRamBytes ?? defaultDiskHotRamBytes),
       _coldMaxBytes = disk == null
           ? maxBytes
           : min(maxBytes, coldRamBytes ?? defaultDiskColdRamBytes);

  /// Default in-memory cap for hot `.digest` and manifest keys when backed by
  /// [DiskTier].
  static const int defaultDiskHotRamBytes = 64 * 1024 * 1024;

  /// Default in-memory working-set cap for cold entries (`.unlinked2`,
  /// `.resolved`, `.linked`, `.resolved2`) when backed by [DiskTier].
  static const int defaultDiskColdRamBytes = 16 * 1024 * 1024;

  /// Where entries are also kept, across worker processes.
  final DiskTier? disk;

  /// The budget: least recently used entries go first once it is exceeded.
  final int maxBytes;

  final int _hotMaxBytes;
  final int _coldMaxBytes;

  // LinkedHashMaps: insertion order is use order. When `disk == null`, all
  // keys live in `_entries` under `maxBytes`; when `disk != null`, hot keys
  // live in `_entries` and cold blobs live in `_coldEntries`.
  final Map<String, Uint8List> _entries = <String, Uint8List>{};
  final Map<String, Uint8List> _coldEntries = <String, Uint8List>{};
  int _bytes = 0;
  int _coldBytes = 0;

  /// The summed length of the stored values in RAM.
  int get bytes => _bytes + _coldBytes;

  /// The summed length of cold entries currently retained in RAM.
  int get coldBytes => _coldBytes;

  /// The number of stored entries in RAM.
  int get length => _entries.length + _coldEntries.length;

  static bool _isHotKey(String key) =>
      key.endsWith('.digest') ||
      key.contains('.digest~') ||
      key == bundleManifestsKey ||
      key == bundleManifestChangesKey ||
      key.endsWith('/$bundleManifestsKey') ||
      key.endsWith('/$bundleManifestChangesKey');

  bool _usesColdTier(String key) => disk != null && !_isHotKey(key);

  Uint8List? get(String key) {
    final bool cold = _usesColdTier(key);
    final Map<String, Uint8List> map = cold ? _coldEntries : _entries;
    final Uint8List? value = map.remove(key);
    if (value != null) {
      map[key] = value;
      return value;
    }
    final Uint8List? stored = disk?.get(key);
    if (stored != null) _keep(key, stored);
    return stored;
  }

  void put(String key, Uint8List value) {
    _keep(key, value);
    disk?.put(key, value);
  }

  /// The entry of [key] if it is in memory, without looking on disk.
  Uint8List? getKept(String key) {
    final bool cold = _usesColdTier(key);
    final Map<String, Uint8List> map = cold ? _coldEntries : _entries;
    final Uint8List? value = map.remove(key);
    if (value != null) map[key] = value;
    return value;
  }

  /// Stores [value] in memory only.
  void keep(String key, Uint8List value) => _keep(key, value);

  void _keep(String key, Uint8List value) {
    if (_usesColdTier(key)) {
      _coldBytes = _putLru(_coldEntries, _coldBytes, _coldMaxBytes, key, value);
    } else {
      _bytes = _putLru(_entries, _bytes, _hotMaxBytes, key, value);
    }
  }

  static int _putLru(
    Map<String, Uint8List> map,
    int total,
    int limit,
    String key,
    Uint8List value,
  ) {
    var current = total;
    final Uint8List? old = map.remove(key);
    if (old != null) current -= old.length;
    if (value.length > limit) return current;
    map[key] = value;
    current += value.length;
    while (current > limit && map.isNotEmpty) {
      current -= map.remove(map.keys.first)!.length;
    }
    return current;
  }

  /// Drops cold in-memory entries (`.unlinked2`/`.resolved`/`.linked`) down to
  /// [keepColdBytes] while preserving hot `.digest` and manifest keys.
  int evictCold({int keepColdBytes = 0}) {
    final int before = _coldBytes;
    while (_coldBytes > keepColdBytes && _coldEntries.isNotEmpty) {
      _coldBytes -= _coldEntries.remove(_coldEntries.keys.first)!.length;
    }
    return before - _coldBytes;
  }

  /// Drops every entry.
  void clear() {
    _entries.clear();
    _coldEntries.clear();
    _bytes = 0;
    _coldBytes = 0;
  }
}

/// A directory of store entries shared by worker processes: one file per
/// entry, named by the SHA-256 of its key, holding [_format], a checksum of
/// the name and the value, and the value. An entry is written to a temporary
/// file and renamed into place, so a reader sees all of it or none; one of
/// another format or whose checksum does not match is deleted and read as
/// missing. The keys are the analyzer's, which name content, and the salts of
/// `analysis_cache.dart`, so an entry is a cache and never an input.
///
/// The checksum finds damage, such as a block the disk lost, and a value that
/// is not the name's. Nothing is named by it, so it need not be a
/// cryptographic hash, which takes more than half of what a small edit costs
/// when it is computed in Dart.
///
/// Entries are written in the background, a few at a time, so a request
/// does not wait for the disk; one not yet written when the worker exits is
/// simply not there next time.
final class DiskTier {
  /// Opens [dir], first deleting its least recently written entries until
  /// it holds at most 80 % of [maxBytes]. If [dir] cannot be created or opened,
  /// the disk tier disables itself instead of failing worker startup.
  DiskTier(this.dir, {required this.maxBytes}) {
    try {
      Directory(dir).createSync(recursive: true);
    } on FileSystemException {
      _disabled = true;
      return;
    }
    _trim();
  }

  final String dir;
  final int maxBytes;
  bool _disabled = false;
  int _written = 0;

  /// Whether startup failed to create [dir] so disk operations are no-ops.
  bool get disabled => _disabled;

  /// What an entry's file begins with. Earlier versions began with the
  /// SHA-256 of the value.
  static const int _format = 0x33306568 << 32 | 0x63614352;

  /// The bytes before the value: [_format] and the checksum.
  static const int _headerBytes = 16;

  static const int _maxInFlight = 16;
  final List<(String, Uint8List)> _queue = [];
  final Set<String> _queued = {};
  int _inFlight = 0;
  Completer<void>? _idle;

  String _path(String key) {
    final h = sha256.convert(utf8.encode(key)).toString();
    return p.join(dir, h.substring(0, 2), h);
  }

  static int _checksum(String path, Uint8List value) => xxh64(
    value,
    seed: int.parse(p.basename(path).substring(0, 15), radix: 16),
  );

  Uint8List? get(String key) {
    if (_disabled) return null;
    final file = File(_path(key));
    final Uint8List bytes;
    try {
      bytes = file.readAsBytesSync();
    } on FileSystemException {
      return null;
    }
    if (bytes.length < _headerBytes) return _drop(file);
    final header = ByteData.sublistView(bytes, 0, _headerBytes);
    final value = Uint8List.sublistView(bytes, _headerBytes);
    if (header.getUint64(0, Endian.little) != _format ||
        header.getUint64(8, Endian.little) != _checksum(file.path, value)) {
      return _drop(file);
    }
    return value;
  }

  Uint8List? _drop(File file) {
    try {
      file.deleteSync();
    } on FileSystemException {
      // Another worker removed or replaced it.
    }
    return null;
  }

  /// Queues [value] to be written under [key].
  void put(String key, Uint8List value) {
    if (_disabled) return;
    final String path = _path(key);
    if (!_queued.add(path)) return;
    _queue.add((path, value));
    _pump();
  }

  /// Completes once every queued entry is written.
  Future<void> flush() {
    if (_disabled || (_queue.isEmpty && _inFlight == 0)) {
      return Future<void>.value();
    }
    return (_idle ??= Completer<void>()).future;
  }

  void _pump() {
    while (_inFlight < _maxInFlight && _queue.isNotEmpty) {
      final (String path, Uint8List value) = _queue.removeLast();
      _inFlight++;
      unawaited(
        _write(path, value).whenComplete(() {
          _inFlight--;
          _queued.remove(path);
          _pump();
          if (_queue.isEmpty && _inFlight == 0) {
            _idle?.complete();
            _idle = null;
          }
        }),
      );
    }
  }

  Future<void> _write(String path, Uint8List value) async {
    if (_disabled) return;
    final tmp = File('$path.$pid.tmp');
    try {
      if (File(path).existsSync()) return;
      await tmp.parent.create(recursive: true);
      // Not a list of ints: eight times the size, for what may be 100 MB.
      final bytes = Uint8List(_headerBytes + value.length)
        ..setAll(_headerBytes, value);
      // The copy, as its words are aligned.
      final written = Uint8List.sublistView(bytes, _headerBytes);
      ByteData.sublistView(bytes)
        ..setUint64(0, _format, Endian.little)
        ..setUint64(8, _checksum(path, written), Endian.little);
      await tmp.writeAsBytes(bytes);
      await tmp.rename(path);
    } on FileSystemException {
      _drop(tmp);
      return;
    }
    _written += value.length + _headerBytes;
    if (_written > maxBytes ~/ 5) {
      _written = 0;
      _trim();
    }
  }

  void _trim() {
    if (_disabled) return;
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(dir).listSync(recursive: true, followLinks: false);
    } on FileSystemException {
      return;
    }
    final files = <(File, int, DateTime)>[];
    var total = 0;
    for (final e in entries) {
      if (e is! File || e.path.endsWith('.tmp')) continue;
      final FileStat stat;
      try {
        stat = e.statSync();
      } on FileSystemException {
        continue;
      }
      if (stat.type != FileSystemEntityType.file) continue;
      files.add((e, stat.size, stat.modified));
      total += stat.size;
    }
    final int keep = maxBytes * 4 ~/ 5;
    if (total <= keep) return;
    files.sort((a, b) => a.$3.compareTo(b.$3));
    for (final (File file, int size, DateTime _) in files) {
      if (total <= keep) break;
      _drop(file);
      total -= size;
    }
  }
}

/// The XXH64 checksum of [bytes] with [seed], for finding damage.
///
/// Written from the specification of the xxHash algorithms, version 0.2.0:
/// https://github.com/Cyan4973/xxHash/blob/dev/doc/xxhash_spec.md
int xxh64(Uint8List bytes, {int seed = 0}) {
  final int length = bytes.length;
  final data = ByteData.sublistView(bytes);
  final int wholeWords = length >>> 3;
  final Uint64List words;
  if (Endian.host == Endian.little && bytes.offsetInBytes & 7 == 0) {
    words = Uint64List.sublistView(bytes, 0, wholeWords << 3);
  } else {
    words = Uint64List(wholeWords);
    for (var i = 0; i < wholeWords; i++) {
      words[i] = data.getUint64(i << 3, Endian.little);
    }
  }
  var word = 0;
  int sum;
  if (length < 32) {
    sum = seed + _prime5;
  } else {
    int a = seed + _prime1 + _prime2;
    int b = seed + _prime2;
    var c = seed;
    int d = seed - _prime1;
    for (; word + 4 <= wholeWords; word += 4) {
      a += words[word] * _prime2;
      a = (a << 31 | a >>> 33) * _prime1;
      b += words[word + 1] * _prime2;
      b = (b << 31 | b >>> 33) * _prime1;
      c += words[word + 2] * _prime2;
      c = (c << 31 | c >>> 33) * _prime1;
      d += words[word + 3] * _prime2;
      d = (d << 31 | d >>> 33) * _prime1;
    }
    sum =
        (a << 1 | a >>> 63) +
        (b << 7 | b >>> 57) +
        (c << 12 | c >>> 52) +
        (d << 18 | d >>> 46);
    sum = (sum ^ _xxh64Round(a)) * _prime1 + _prime4;
    sum = (sum ^ _xxh64Round(b)) * _prime1 + _prime4;
    sum = (sum ^ _xxh64Round(c)) * _prime1 + _prime4;
    sum = (sum ^ _xxh64Round(d)) * _prime1 + _prime4;
  }
  sum += length;
  for (; word < wholeWords; word++) {
    sum ^= _xxh64Round(words[word]);
    sum = (sum << 27 | sum >>> 37) * _prime1 + _prime4;
  }
  int at = wholeWords << 3;
  if (at + 4 <= length) {
    sum ^= data.getUint32(at, Endian.little) * _prime1;
    sum = (sum << 23 | sum >>> 41) * _prime2 + _prime3;
    at += 4;
  }
  for (; at < length; at++) {
    sum ^= bytes[at] * _prime5;
    sum = (sum << 11 | sum >>> 53) * _prime1;
  }
  sum = (sum ^ sum >>> 33) * _prime2;
  sum = (sum ^ sum >>> 29) * _prime3;
  return sum ^ sum >>> 32;
}

int _xxh64Round(int word) {
  final int sum = word * _prime2;
  return (sum << 31 | sum >>> 33) * _prime1;
}

// In halves, as the linter asks of numbers JavaScript would round.
const int _prime1 = 0x9e3779b1 << 32 | 0x85ebca87;
const int _prime2 = 0xc2b2ae3d << 32 | 0x27d4eb4f;
const int _prime3 = 0x165667b1 << 32 | 0x9e3779f9;
const int _prime4 = 0x85ebca77 << 32 | 0xc2b2ae63;
const int _prime5 = 0x27d4eb2f << 32 | 0x165667c5;

/// How a request may read the store.
enum CacheReads {
  /// Every entry the request asks for.
  all,

  /// Parsed units only: linking and resolution start from source. The
  /// request still writes what it computes.
  unlinkedOnly,
}

/// What a [SaltedByteStore] asks of the cycle the analyzer just linked, or is
/// about to read or link.
abstract interface class CycleLoading {
  /// Whether the elements of the linked cycle say something its bytes do not,
  /// or the analyzer cannot read the bytes back: then it is linked again each
  /// time it is needed.
  bool losesWhenStored();

  /// Whether its elements are there: the analyzer cannot link it again then.
  bool hasElements();
}

/// One request's view of an [AnalysisByteCache]: its keys under its salt.
final class SaltedByteStore implements ByteStore {
  SaltedByteStore(
    this._cache,
    String salt, {
    this.reads = CacheReads.all,
    String? requirementsSalt,
    this.requirementEntries,
  }) : _salt = salt,
       _prefix = '$salt/',
       _requirementsPrefix = requirementsSalt == null
           ? null
           : '$requirementsSalt/';

  final AnalysisByteCache _cache;

  /// Where the entries that carry requirements (see [checksRequirements])
  /// are kept instead of in the shared cache, for a session that may use
  /// only those it wrote itself.
  final Map<String, Uint8List>? requirementEntries;

  /// The request's salt (see [requestSalt]).
  String get salt => _salt;
  String _salt;
  String _prefix;

  /// Keys the entries the analyzer reads and writes from now on by [salt]:
  /// a session whose dependency summaries changed under it.
  void resalt(String salt) {
    _salt = salt;
    _prefix = '$salt/';
  }

  /// The prefix of the keys whose entries carry the fine-grained
  /// requirements the analyzer checks them against before use (see
  /// [checksRequirements]), when it is not [_prefix].
  final String? _requirementsPrefix;

  /// Told of every entry that carries requirements [get] finds or [putGet]
  /// stores.
  void Function(String key, Uint8List bytes)? sawRequirements;

  /// Whether the analyzer should be given the entry that [StoredEntry] `was`
  /// is, which another replaced, instead of that one, `now`.
  ///
  /// The analyzer keys a linked cycle and a library's diagnostics by the
  /// files they are of, not by what those use, so an edit elsewhere replaces
  /// them. Once it is undone those it replaced hold again, and an entry the
  /// analyzer is given it checks like any other.
  ///
  /// While this is set, the entries [putGet] replaces are kept in memory,
  /// the last few of each key.
  bool Function(
    String key, {
    required StoredEntry was,
    required StoredEntry now,
  })?
  takesReplaced;

  /// Gives what to store of a cycle the analyzer linked instead of `now`, when
  /// that is not right: `was` is what it was given before, if anything.
  Uint8List? Function({required Uint8List? was, required Uint8List now})?
  correctsLinked;

  /// Given each parsed unit before it is stored, and may change its bytes; see
  /// `api_signatures.dart`.
  void Function(String key, Uint8List bytes)? completesUnlinked;

  /// What the analyzer loads now, if something says so.
  CycleLoading? loading;

  /// The cycles linked with this store that are not in the cache, as reading
  /// them back would lose something (see [CycleLoading.losesWhenStored]).
  final Map<String, Uint8List> _notStored = {};

  /// The linked cycle [get] gave last.
  (String, Uint8List)? _lastLinked;

  /// What [get] may return; may change during the request.
  CacheReads reads;

  /// Entries [get] found.
  int hits = 0;

  /// Those of them made from more than one file's bytes.
  int resultHits = 0;

  /// Entries [get] did not find, or was not allowed to return.
  int misses = 0;

  /// Entries [putGet] stored.
  int puts = 0;

  /// The keys of the cycles linked since this was set, when something wants
  /// to know.
  Set<String>? get linkedKeys => _linkedKeys;
  Set<String>? _linkedKeys;
  set linkedKeys(Set<String>? keys) {
    _linkedKeys = keys;
    linkedAgain = 0;
  }

  /// How many bytes of those were linked again.
  int linkedAgain = 0;

  /// Completes once every entry stored so far is on disk, if it goes there.
  Future<void> flush() async => await _cache.disk?.flush();

  /// The contents of every file of the library whose diagnostics the
  /// request is reading or writing, when it has more than one; see
  /// [librarySalt].
  String library = '';

  String _key(String key) {
    if (key.endsWith(_unlinkedSuffix)) return '$_unlinkedFormat/$key';
    final String? requirements = _requirementsPrefix;
    final String prefix = requirements != null && checksRequirements(key)
        ? requirements
        : _prefix;
    if (library.isNotEmpty &&
        (key.endsWith(_resolvedSuffix) || key.contains(_diagnosticsSuffix))) {
      return '$prefix$key/$library';
    }
    return '$prefix$key';
  }

  @override
  Uint8List? get(String key) {
    if (reads == CacheReads.unlinkedOnly && !key.endsWith(_unlinkedSuffix)) {
      misses++;
      return null;
    }
    if (_notStored[key] case final Uint8List linked?) {
      if (loading?.hasElements() ?? true) return linked;
    }
    _chooseEntry(key);
    return getChosen(key);
  }

  /// The entry of [key] as [get] gives it, but never the one it replaced.
  Uint8List? getChosen(String key) {
    final Map<String, Uint8List>? own = requirementEntries;
    final Uint8List? value = own != null && checksRequirements(key)
        ? own[key]
        : _cache.get(_key(key));
    if (value == null) {
      misses++;
    } else {
      hits++;
      if (!key.endsWith(_unlinkedSuffix)) resultHits++;
      if (checksRequirements(key)) sawRequirements?.call(key, value);
      if (correctsLinked != null && key.endsWith('.linked')) {
        _lastLinked = (key, value);
      }
    }
    return value;
  }

  int get _maxReplacedKept => _cache.disk != null ? 1 : _replacedKept;

  @override
  Uint8List putGet(String key, Uint8List given) {
    puts++;
    if (key.endsWith(_unlinkedSuffix)) completesUnlinked?.call(key, given);
    if (_linkedKeys case final Set<String> linked?
        when key.endsWith('.linked') && !linked.add(key)) {
      linkedAgain += given.length;
    }
    var bytes = given;
    if (correctsLinked case final correct? when key.endsWith('.linked')) {
      final (String, Uint8List)? last = _lastLinked;
      _lastLinked = null;
      final Uint8List? was = last?.$1 == key ? last!.$2 : null;
      bytes = correct(was: was, now: given) ?? given;
    }
    if (key.endsWith('.linked')) {
      _notStored.remove(key);
      if (loading?.losesWhenStored() ?? false) return _notStored[key] = bytes;
    }
    if (takesReplaced != null && _replaceable(key)) {
      final StoredEntry? was = _kept(_key(key), _key('$key.digest'));
      if (was != null) {
        for (int back = _maxReplacedKept; back > 1; back--) {
          final StoredEntry? older = _keptReplaced(key, back - 1);
          if (older != null) _keepReplaced(key, back, older);
        }
        _keepReplaced(key, 1, was);
      }
    }
    if (checksRequirements(key)) sawRequirements?.call(key, bytes);
    final Map<String, Uint8List>? own = requirementEntries;
    if (own != null && checksRequirements(key)) {
      own[key] = bytes;
    } else {
      _cache.put(_key(key), bytes);
    }
    return bytes;
  }

  static bool _replaceable(String key) =>
      key.endsWith('.linked') || key.endsWith(_diagnosticsSuffix);

  StoredEntry? _kept(String entryKey, String digestKey) {
    final Uint8List? entry = _cache.getKept(entryKey);
    final Uint8List? digest = entry == null ? null : _cache.getKept(digestKey);
    return digest == null ? null : (entry: entry!, digest: digest);
  }

  /// The entry of [key] that [back] others replaced since, the last one 1.
  StoredEntry? _keptReplaced(String key, int back) =>
      _kept('${_key(key)}~$back', '${_key('$key.digest')}~$back');

  void _keepReplaced(String key, int back, StoredEntry was) => _cache
    ..keep('${_key(key)}~$back', was.entry)
    ..keep('${_key('$key.digest')}~$back', was.digest);

  /// Exchanges the entry of [key] and one it replaced, when
  /// [takesReplaced] says so.
  void _chooseEntry(String key) {
    final bool Function(
      String, {
      required StoredEntry was,
      required StoredEntry now,
    })?
    takes = takesReplaced;
    if (takes == null || !_replaceable(key)) return;
    final String entryKey = _key(key);
    final String digestKey = _key('$key.digest');
    StoredEntry? now;
    for (var back = 1; back <= _maxReplacedKept; back++) {
      final StoredEntry? was = _keptReplaced(key, back);
      if (was == null) return;
      now ??= _kept(entryKey, digestKey);
      if (now == null) return;
      if (!takes(key, was: was, now: now)) continue;
      _keepReplaced(key, back, now);
      _cache
        ..put(entryKey, was.entry)
        ..put(digestKey, was.digest);
      return;
    }
  }

  @override
  void release(Iterable<String> keys) {}
}

/// What the analyzer stored under a key, and its digest.
typedef StoredEntry = ({Uint8List entry, Uint8List digest});

/// How many of the entries a key had are kept once replaced: an edit that
/// breaks its users is often followed by others before it is undone.
const int _replacedKept = 3;

const String _resolvedSuffix = '.resolved';

/// Ends the key of a library's diagnostics found with fine-grained
/// dependencies, and is in that of their digest.
const String _diagnosticsSuffix = '.resolved2';

/// The key the bundle libraries' manifests are kept under, so that a new
/// context gives the declarations that did not change their old IDs.
const String bundleManifestsKey = 'rules_dart.bundle_manifests.2';

/// The key of the manifests that replaced some of [bundleManifestsKey]'s
/// since, after dependency summaries changed under a session.
const String bundleManifestChangesKey = 'rules_dart.bundle_manifests.2.changes';

/// Whether the analyzer with fine-grained dependencies uses the entry of
/// [key] only once the requirements it carries are met by the manifests of
/// the libraries it was resolved against (the bundle libraries' among
/// them): a linked library cycle, a library's diagnostics, the digest of
/// either, and [bundleManifestsKey] and [bundleManifestChangesKey], whose
/// entries only give IDs back.
///
/// A file's resolved unit (`.resolved`), which such an analyzer still reads
/// when a library's diagnostics do not meet their requirements, is keyed by
/// API signatures that do not cover summaries, so it is not one.
bool checksRequirements(String key) =>
    key.endsWith('.linked') ||
    key.endsWith('.resolved2') ||
    key.endsWith('.digest') ||
    key == bundleManifestsKey ||
    key == bundleManifestChangesKey;

/// The salt of the diagnostics of a library of [files], each a path and a
/// content hash: empty for a library of one file. Those it includes with a
/// `part` that are no parts of it are among them.
///
/// The analyzer keys the diagnostics of each file of a library by that
/// file's content and the API signatures it depends on, not by the content
/// of the library's other files, though they are found by analyzing the
/// library as a whole: an unused private declaration of the library file is
/// used, or not, in the body of one of its parts. Within one analysis that
/// holds, as it reads a file's diagnostics again only after analyzing the
/// file that changed; a store kept across requests could return the
/// diagnostics of a library file found with an earlier version of its part.
/// Nor does any key tell what an included file that is no part of the
/// library is, a library or another's part, which the diagnostics name.
String librarySalt(Iterable<(String, String)> files) {
  final List<String> lines = [
    for (final (String path, String hash) in files) '$path\t$hash',
  ];
  if (lines.length < 2) return '';
  lines.sort();
  return sha256.convert(utf8.encode(lines.join('\n'))).toString();
}

/// The unused-inputs lists of summary requests that linked from source, by
/// [summarizeMemoKey]. Bounded by entry count; each list is small.
final class SummarizeMemo {
  SummarizeMemo({this.maxEntries = 4096});

  final int maxEntries;
  final Map<String, String> _lists = <String, String>{};

  String? get(String key) {
    final String? value = _lists.remove(key);
    if (value != null) _lists[key] = value;
    return value;
  }

  void put(String key, String unused) {
    _lists.remove(key);
    _lists[key] = unused;
    while (_lists.length > maxEntries) {
      _lists.remove(_lists.keys.first);
    }
  }

  void clear() => _lists.clear();
}

/// One open session: a laid-out project and its analysis context.
abstract interface class AnalysisSession {
  /// The files it analyzes, which [AnalysisSessions.maxFiles] bounds.
  int get files;

  /// Closes the context and removes the laid-out project.
  Future<void> dispose();
}

/// The default age after which an unlocked leftover session folder is deleted on
/// worker startup.
const Duration defaultSessionStaleAge = Duration(minutes: 5);

/// The open sessions of a worker, one per project path, least recently used
/// closed first once their files exceed [maxFiles].
final class AnalysisSessions {
  AnalysisSessions({
    required this.maxFiles,
    this.minFiles = defaultAnalysisSessionMinFiles,
    this.overheadFiles = defaultSessionOverheadFiles,
    this.tempDir,
    this.staleAge = defaultSessionStaleAge,
    this.now,
  });

  /// The bound on the summed [AnalysisSession.files], each with
  /// [overheadFiles] more.
  final int maxFiles;

  /// The fewest files a request keeps a session for (see
  /// [analysisSessionMinFilesFlag]).
  final int minFiles;

  /// What a session costs beyond its files (see
  /// [defaultSessionOverheadFiles]).
  final int overheadFiles;

  /// Overrides the parent directory of `rules_dart_analyze` (defaults to
  /// `Directory.systemTemp`).
  final String? tempDir;

  /// How old an unlocked slot folder's lock must be before startup deletes it.
  final Duration staleAge;

  /// Clock used to check [staleAge] (defaults to `DateTime.now`).
  final DateTime Function()? now;

  /// The active slot project directories, keyed by request project path.
  Map<String, String> get dirsForTesting => {..._dirs};

  /// The open sessions currently retained by this registry.
  Iterable<AnalysisSession> get sessionsForTesting => _byProject.values;

  // A LinkedHashMap: insertion order is use order.
  final Map<String, AnalysisSession> _byProject = <String, AnalysisSession>{};

  /// The directory a session of request project [project] lays it out in.
  ///
  /// The same for the next worker: the analyzer's keys for fine-grained
  /// dependencies name file paths, so a project laid out at a new path
  /// would find none of an earlier worker's entries. A project takes the
  /// first slot of its own whose lock file this worker can lock; the lock
  /// goes with the process, so two live workers never share one, and a
  /// dead worker's slot is taken again, not left behind.
  String projectDir(String project) {
    if (!_cleaned) {
      _cleaned = true;
      _cleanStaleSlots(_rootDir, staleAge: staleAge, now: now);
    }
    final String? existing = _dirs[project];
    if (existing != null) return existing;
    final String prefix = sha256
        .convert(utf8.encode('${Directory.current.path}\u0000$project'))
        .toString()
        .substring(0, 16);
    final _LockedSlot slot = _acquireLockedSlot(_rootDir, prefix, _instance);
    _slots[project] = slot;
    return _dirs[project] = p.join(slot.resolvedPath, p.basename(project));
  }

  String get _rootDir => _analyzeRootDir(tempDir);

  void _releaseSlot(String project) {
    _dirs.remove(project);
    final _LockedSlot? slot = _slots.remove(project);
    if (slot != null) _releaseLockedSlot(slot);
  }

  final Map<String, String> _dirs = {};
  final Map<String, _LockedSlot> _slots = {};
  bool _cleaned = false;

  // Tells apart the registries of one process (tests make several).
  final int _instance = slotInstanceForTesting ?? _slotInstances++;

  /// The number of open sessions.
  int get length => _byProject.length;

  /// Whether an open session is currently held for [project].
  bool contains(String project) => _byProject.containsKey(project);

  /// Removes and returns the session of [project]: the caller owns it until
  /// it [put]s it back or disposes it.
  AnalysisSession? take(String project) => _byProject.remove(project);

  /// Keeps [session] for [project], closing the least recently used ones
  /// while the files exceed [maxFiles]. A session larger than [maxFiles] on
  /// its own is closed at once.
  Future<void> put(String project, AnalysisSession session) async {
    final AnalysisSession? old = _byProject.remove(project);
    if (old != null && !identical(old, session)) await old.dispose();
    _byProject[project] = session;
    var files = 0;
    for (final AnalysisSession s in _byProject.values) {
      files += s.files + overheadFiles;
    }
    while (files > maxFiles && _byProject.isNotEmpty) {
      final String oldest = _byProject.keys.first;
      final AnalysisSession s = _byProject.remove(oldest)!;
      files -= s.files + overheadFiles;
      await _disposeEntry(oldest, s);
    }
  }

  Future<void> _disposeEntry(String project, AnalysisSession session) async {
    try {
      await session.dispose();
    } finally {
      _releaseSlot(project);
    }
  }

  /// Closes and disposes the least recently used open session, if any.
  Future<bool> evictOldest() async {
    if (_byProject.isEmpty) return false;
    final String oldest = _byProject.keys.first;
    final AnalysisSession s = _byProject.remove(oldest)!;
    await _disposeEntry(oldest, s);
    return true;
  }

  /// Disposes any open session for [project] and releases its slot directory
  /// and lock handle.
  Future<void> release(String project) async {
    final AnalysisSession? session = _byProject.remove(project);
    try {
      if (session != null) await session.dispose();
    } finally {
      _releaseSlot(project);
    }
  }

  /// Closes every session, removes the projects they laid out, and gives
  /// up their slots.
  Future<void> close() async {
    try {
      for (final AnalysisSession s in _byProject.values) {
        try {
          await s.dispose();
        } on Object {
          // Best-effort so every slot lock and directory is still released.
        }
      }
    } finally {
      _byProject.clear();
      _slots.keys.toList().forEach(_releaseSlot);
      _dirs.clear();
    }
  }
}

/// A worker-owned short directory under `rules_dart_analyze` for sessionless
/// `analyze` requests, locked against concurrent workers and removed on
/// worker shutdown.
final class AnalyzeShortDir {
  AnalyzeShortDir({
    this.tempDir,
    this.staleAge = defaultSessionStaleAge,
    this.now,
  });

  /// Overrides the parent directory of `rules_dart_analyze` (defaults to
  /// `Directory.systemTemp`).
  final String? tempDir;

  /// How old an unlocked leftover folder's lock must be before startup deletes
  /// it.
  final Duration staleAge;

  /// Clock used to check [staleAge] (defaults to `DateTime.now`).
  final DateTime Function()? now;

  _LockedSlot? _slot;
  bool _cleaned = false;
  final int _instance = slotInstanceForTesting ?? _slotInstances++;

  /// The resolved path of this worker's scratch directory, acquiring and
  /// locking it on first call.
  String dir() {
    final String rootDir = _analyzeRootDir(tempDir);
    if (!_cleaned) {
      _cleaned = true;
      _cleanStaleSlots(rootDir, staleAge: staleAge, now: now);
    }
    return (_slot ??= _acquireLockedSlot(rootDir, 's', _instance)).resolvedPath;
  }

  /// Releases the lock and deletes the scratch directory, if acquired.
  Future<void> close() async {
    final _LockedSlot? held = _slot;
    _slot = null;
    if (held != null) _releaseLockedSlot(held);
  }
}

typedef _LockedSlot = ({
  Directory slotDir,
  String canonicalSlot,
  RandomAccessFile lock,
  String resolvedPath,
});

/// Called after a slot directory is created and before its `.lock` is opened;
/// tests remove the directory to exercise losing the race with cleanup.
void Function(String slotDir)? afterSlotCreateForTesting;

/// Called after a slot's `.lock` is locked and before it is checked; tests
/// replace the slot or its lock to exercise losing the race with cleanup.
void Function(String slotDir)? afterSlotLockForTesting;

/// Called after a slot's entries are listed and before its leftover entries are
/// removed; tests delete the marker or slot to exercise losing that race.
void Function(String slotDir)? afterSlotListForTesting;

/// The number of the registries made while it is set. Those of one process each
/// get their own, and so other directories; one that stands for the worker
/// after another needs the other's, or it finds nothing stored by path.
int? slotInstanceForTesting;

const int _slotAcquireAttempts = 10;
const Duration _slotGuardStaleAge = Duration(minutes: 1);

final Set<String> _activeSlotDirs = {};
final RegExp _slotDirPattern = RegExp(r'^(?:[0-9a-f]{16}|s)\.\d+(?:\.\d+)?$');
final String _slotProcess = '$pid';
final int _slotSeed = pid ^ identityHashCode(Isolate.current);
final Random _slotRandom = Random(_slotSeed);
final String _slotOwner =
    '$_slotProcess:${_slotRandom.nextInt(1 << 31).toRadixString(16)}';
int _slotTokens = 0;
int _slotInstances = 0;

String _newSlotToken(String prefix, int avoidLength) {
  final int minLength = prefix.length + 8;
  int length = minLength + _slotRandom.nextInt(64);
  if (length == avoidLength) length++;
  return '$prefix${'x' * (length - prefix.length)}';
}

String? _readSlotToken(String path) {
  try {
    return utf8.decode(File(path).readAsBytesSync(), allowMalformed: true);
  } on FileSystemException {
    return null;
  }
}

String? _readOpenSlotToken(RandomAccessFile file) {
  try {
    final int length = min(file.lengthSync(), 4096);
    if (length == 0) return '';
    file.setPositionSync(0);
    return utf8.decode(file.readSync(length), allowMalformed: true);
  } on FileSystemException {
    return null;
  }
}

bool _isDirectoryNoFollow(String path) {
  try {
    return FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.directory;
  } on FileSystemException {
    return false;
  }
}

bool _isGone(String path) {
  try {
    return FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound;
  } on FileSystemException {
    return false;
  }
}

/// Writes a token whose length differs from the lock file's current size
/// through [lock] and checks the path has that size, so another handle is never
/// opened and closed while the POSIX process lock is held.
bool _writeAndCheckLockFile(
  Directory dir,
  RandomAccessFile lock,
  String lockPath,
  String tokenPrefix,
) {
  final FileStat before;
  try {
    before = FileStat.statSync(lockPath);
  } on FileSystemException {
    return false;
  }
  if (before.type != FileSystemEntityType.file) return false;
  if (!_isDirectoryNoFollow(dir.path)) return false;
  final String token = _newSlotToken(tokenPrefix, before.size);
  try {
    lock
      ..setPositionSync(0)
      ..truncateSync(0)
      ..writeStringSync(token)
      ..flushSync();
  } on FileSystemException {
    return false;
  }
  final FileStat after;
  try {
    after = FileStat.statSync(lockPath);
  } on FileSystemException {
    return false;
  }
  return after.type == FileSystemEntityType.file &&
      after.size == token.length &&
      _isDirectoryNoFollow(dir.path);
}

String _analyzeRootDir(String? tempDir) => p.join(
  // Worker state, not action output: no output names this directory,
  // and printed paths are mapped back to the request's project.
  // ignore: no_wall_clock_in_actions
  tempDir ?? Directory.systemTemp.path,
  'rules_dart_analyze',
);

bool _tryAcquireCleanupSlotGuard(File guard, String token, DateTime now) {
  try {
    guard.createSync(exclusive: true);
  } on PathExistsException {
    try {
      final FileStat stat = guard.statSync();
      if (now.difference(stat.modified) <= _slotGuardStaleAge) return false;
      _deleteFileBestEffort(guard.path);
    } on FileSystemException {
      return false;
    }
    try {
      guard.createSync(exclusive: true);
    } on FileSystemException {
      return false;
    }
  } on FileSystemException {
    return false;
  }
  try {
    guard.writeAsStringSync(token, flush: true);
  } on FileSystemException {
    _releaseSlotGuard(guard.path, token);
    return false;
  }
  return true;
}

void _releaseSlotGuard(String path, String token) {
  if (_readSlotToken(path) != token) return;
  _deleteFileBestEffort(path);
}

_LockedSlot _acquireLockedSlot(String rootDir, String prefix, int instance) {
  final String base = p.join(rootDir, prefix);
  for (var slot = 0; ; slot++) {
    // Registries of one process (tests make several) share its locks.
    final dir = Directory('$base.$slot${instance == 0 ? '' : '.$instance'}');
    Object? lastError;
    StackTrace? lastStack;
    var occupied = false;
    for (var attempt = 0; attempt < _slotAcquireAttempts; attempt++) {
      try {
        dir.createSync(recursive: true);
      } on FileSystemException catch (error, stack) {
        lastError = error;
        lastStack = stack;
        continue;
      }
      final String guardPath = p.join(dir.path, '.guard');
      final guardToken = '$_slotOwner:${_slotTokens++}:guard';
      try {
        File(guardPath).createSync(exclusive: true);
      } on PathExistsException {
        occupied = true;
        break;
      } on FileSystemException catch (error, stack) {
        lastError = error;
        lastStack = stack;
        continue;
      }
      var guardWritten = false;
      try {
        try {
          File(guardPath).writeAsStringSync(guardToken, flush: true);
          guardWritten = true;
        } on FileSystemException catch (error, stack) {
          lastError = error;
          lastStack = stack;
          continue;
        }
        afterSlotCreateForTesting?.call(dir.path);
        final String lockPath = p.join(dir.path, '.lock');
        final String? held = _readSlotToken(lockPath);
        if (held != null &&
            held.startsWith('$_slotProcess:') &&
            !held.startsWith('$_slotOwner:')) {
          occupied = true;
          break;
        }
        final RandomAccessFile lock;
        try {
          lock = File(lockPath).openSync(mode: FileMode.append);
        } on FileSystemException catch (error, stack) {
          lastError = error;
          lastStack = stack;
          continue;
        }
        try {
          lock.lockSync();
        } on FileSystemException {
          _closeSlotLock(lock, unlock: false);
          occupied = true;
          break;
        }
        afterSlotLockForTesting?.call(dir.path);
        if (_readSlotToken(guardPath) != guardToken ||
            !_writeAndCheckLockFile(
              dir,
              lock,
              lockPath,
              '$_slotOwner:${_slotTokens++}:',
            ) ||
            _readSlotToken(guardPath) != guardToken) {
          _closeSlotLock(lock);
          lastError = FileSystemException(
            'slot lock lost the race with cleanup',
            lockPath,
          );
          lastStack = StackTrace.current;
          continue;
        }
        final String canonicalSlot = _canonicalSlotPath(dir.path);
        final List<FileSystemEntity> entries;
        try {
          entries = dir.listSync();
        } on FileSystemException catch (error, stack) {
          _closeSlotLock(lock);
          lastError = error;
          lastStack = stack;
          continue;
        }
        afterSlotListForTesting?.call(dir.path);
        Object? cleanupError;
        StackTrace? cleanupStack;
        for (final e in entries) {
          if (p.basename(e.path) == '.lock' || e.path == guardPath) {
            continue;
          }
          try {
            e.deleteSync(recursive: true);
          } on FileSystemException catch (error, stack) {
            if (_isGone(e.path)) continue;
            cleanupError = error;
            cleanupStack = stack;
            break;
          }
        }
        if (cleanupError != null) {
          _closeSlotLock(lock);
          lastError = cleanupError;
          lastStack = cleanupStack;
          continue;
        }
        final String resolvedPath;
        try {
          resolvedPath = dir.resolveSymbolicLinksSync();
        } on FileSystemException catch (error, stack) {
          _closeSlotLock(lock);
          lastError = error;
          lastStack = stack;
          continue;
        }
        if (_readSlotToken(guardPath) != guardToken ||
            !_isDirectoryNoFollow(dir.path)) {
          _closeSlotLock(lock);
          lastError = FileSystemException(
            'slot disappeared during acquisition',
            dir.path,
          );
          lastStack = StackTrace.current;
          continue;
        }
        _activeSlotDirs.add(canonicalSlot);
        return (
          slotDir: dir,
          canonicalSlot: canonicalSlot,
          lock: lock,
          resolvedPath: resolvedPath,
        );
      } finally {
        if (guardWritten) {
          _releaseSlotGuard(guardPath, guardToken);
        } else {
          final String? currentGuard = _readSlotToken(guardPath);
          if (currentGuard == null ||
              currentGuard.isEmpty ||
              guardToken.startsWith(currentGuard)) {
            _deleteFileBestEffort(guardPath);
          }
        }
      }
    }
    if (occupied) continue;
    Error.throwWithStackTrace(lastError!, lastStack!);
  }
}

void _cleanStaleSlots(
  String rootDir, {
  required Duration staleAge,
  DateTime Function()? now,
}) {
  final root = Directory(rootDir);
  if (!root.existsSync()) return;
  final List<FileSystemEntity> entries;
  try {
    entries = root.listSync(followLinks: false);
  } on FileSystemException {
    return;
  }
  final DateTime current = now != null
      ? now()
      // Safety age threshold for cleaning abandoned worker temp directories.
      // ignore: no_wall_clock_in_actions
      : DateTime.now();
  for (final entity in entries) {
    if (entity is! Directory) continue;
    if (!_slotDirPattern.hasMatch(p.basename(entity.path))) continue;
    if (_activeSlotDirs.contains(_canonicalSlotPath(entity.path))) continue;
    final lockFile = File(p.join(entity.path, '.lock'));
    final FileStat lockStat;
    try {
      lockStat = lockFile.statSync();
    } on FileSystemException {
      continue;
    }
    if (lockStat.type != FileSystemEntityType.file) continue;
    if (staleAge > Duration.zero &&
        current.difference(lockStat.modified) < staleAge) {
      continue;
    }
    final String? preToken = _readSlotToken(lockFile.path);
    if (preToken == null || preToken.startsWith('$_slotProcess:')) continue;
    final guard = File(p.join(entity.path, '.guard'));
    final guardToken = '$_slotOwner:${_slotTokens++}:cleanup';
    if (!_tryAcquireCleanupSlotGuard(guard, guardToken, current)) continue;
    var slotRemoved = false;
    try {
      final FileStat currentLockStat;
      try {
        currentLockStat = lockFile.statSync();
      } on FileSystemException {
        continue;
      }
      if (currentLockStat.type != FileSystemEntityType.file) continue;
      if (staleAge > Duration.zero &&
          current.difference(currentLockStat.modified) < staleAge) {
        continue;
      }
      final String? token = _readSlotToken(lockFile.path);
      if (token == null) continue;
      // Isolates of one process share the process's fcntl locks; their tokens
      // name the process so cleanup skips a slot another isolate still holds.
      if (token.startsWith('$_slotProcess:')) continue;
      final RandomAccessFile probe;
      try {
        probe = lockFile.openSync(mode: FileMode.append);
      } on FileSystemException {
        continue;
      }
      var locked = false;
      var closed = false;
      try {
        try {
          probe.lockSync();
          locked = true;
        } on FileSystemException {
          continue;
        }
        if (Platform.isWindows) {
          final String? current = _readOpenSlotToken(probe);
          if (current == null ||
              current != token ||
              current.startsWith('$_slotProcess:')) {
            continue;
          }
          if (!_writeAndCheckLockFile(
            entity,
            probe,
            lockFile.path,
            'cleanup:${_slotTokens++}:',
          )) {
            continue;
          }
          _closeSlotLock(probe);
          closed = true;
          slotRemoved = _deleteSlotDirBestEffort(entity);
        } else {
          // Keep this second descriptor open across the delete: closing any
          // descriptor for the file releases the process's fcntl lock on POSIX.
          final RandomAccessFile check;
          try {
            check = lockFile.openSync();
          } on FileSystemException {
            continue;
          }
          try {
            final String? current = _readOpenSlotToken(check);
            if (current == null ||
                current != token ||
                current.startsWith('$_slotProcess:')) {
              continue;
            }
            final String cleanupToken = _newSlotToken(
              'cleanup:${_slotTokens++}:',
              current.length,
            );
            try {
              probe
                ..setPositionSync(0)
                ..truncateSync(0)
                ..writeStringSync(cleanupToken)
                ..flushSync();
            } on FileSystemException {
              continue;
            }
            final FileStat after;
            try {
              after = FileStat.statSync(lockFile.path);
            } on FileSystemException {
              continue;
            }
            if (_readOpenSlotToken(check) != cleanupToken ||
                after.type != FileSystemEntityType.file ||
                after.size != cleanupToken.length ||
                !_isDirectoryNoFollow(entity.path)) {
              continue;
            }
            slotRemoved = _deleteSlotDirBestEffort(entity);
          } finally {
            _closeSlotLock(check, unlock: false);
          }
        }
      } finally {
        if (!closed) _closeSlotLock(probe, unlock: locked);
      }
    } finally {
      if (!slotRemoved) _releaseSlotGuard(guard.path, guardToken);
    }
  }
}

void _releaseLockedSlot(_LockedSlot slot) {
  try {
    if (Platform.isWindows) {
      _closeSlotLock(slot.lock);
      _deleteSlotDirBestEffort(slot.slotDir);
    } else {
      _deleteSlotDirBestEffort(slot.slotDir);
    }
  } finally {
    if (!Platform.isWindows) _closeSlotLock(slot.lock);
    _activeSlotDirs.remove(slot.canonicalSlot);
  }
}

String _canonicalSlotPath(String path) {
  try {
    return Directory(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return p.normalize(p.absolute(path));
  }
}

void _closeSlotLock(RandomAccessFile lock, {bool unlock = true}) {
  if (unlock) {
    try {
      lock.unlockSync();
    } on FileSystemException {
      // Best-effort unlock during teardown or stale probe.
    }
  }
  try {
    lock.closeSync();
  } on FileSystemException {
    // Best-effort close during teardown or stale probe.
  }
}

bool _deleteSlotDirBestEffort(Directory dir) {
  for (var attempt = 0; attempt < 20; attempt++) {
    try {
      dir.deleteSync(recursive: true);
      return true;
    } on FileSystemException {
      // Already removed with the slot directory or transient file lock
      // (especially on Windows) or an entry recreated by a concurrent probe.
      if (_isGone(dir.path)) return true;
      if (attempt > 0) sleep(const Duration(milliseconds: 1));
    }
  }
  return _isGone(dir.path);
}

void _deleteFileBestEffort(String path) {
  try {
    File(path).deleteSync();
  } on FileSystemException {
    // Already removed with the slot directory or never created.
  }
}

/// What one summarize request wrote, and the input digest and analyzer API
/// signature of each of its sources, by normalized input path.
final class SummaryRecord {
  SummaryRecord({
    required this.sources,
    required this.out,
    required this.digest,
    required this.unused,
  });

  /// Updated as later requests with equal API signatures are answered.
  final Map<String, ({Uint8List digest, Uint8List api})> sources;
  final Uint8List out;
  final String? digest;
  final String? unused;

  int get bytes =>
      out.length +
      (digest?.length ?? 0) +
      (unused?.length ?? 0) +
      sources.length * 128;
}

/// The latest [SummaryRecord] of each summarize request identity (its
/// arguments, working directory and the digests of its inputs other than its
/// sources), least recently used dropped first beyond [maxBytes].
final class SummaryRecords {
  SummaryRecords({required this.maxBytes});

  final int maxBytes;
  final Map<String, SummaryRecord> _records = <String, SummaryRecord>{};
  int _bytes = 0;

  int get length => _records.length;
  int get bytes => _bytes;

  SummaryRecord? get(String key) {
    final SummaryRecord? r = _records.remove(key);
    if (r != null) _records[key] = r;
    return r;
  }

  /// Keeps [record], unless it alone is larger than [maxBytes]; returns whether
  /// it did.
  bool put(String key, SummaryRecord record) {
    final SummaryRecord? old = _records.remove(key);
    if (old != null) _bytes -= old.bytes;
    if (record.bytes > maxBytes) return false;
    _records[key] = record;
    _bytes += record.bytes;
    trimTo(maxBytes);
    return true;
  }

  /// Evicts least recently used records until total bytes are at most
  /// [targetBytes].
  void trimTo(int targetBytes) {
    while (_bytes > targetBytes && _records.isNotEmpty) {
      _bytes -= _records.remove(_records.keys.first)!.bytes;
    }
  }

  /// Evicts every record but the most recently used one; returns how many.
  int trimToLatest() {
    final int before = _records.length;
    while (_records.length > 1) {
      _bytes -= _records.remove(_records.keys.first)!.bytes;
    }
    return before - _records.length;
  }

  void clear() {
    _records.clear();
    _bytes = 0;
  }
}

/// The URIs of the libraries the analyze requests of each salt read, the most
/// recent salts only: a request given entries of earlier ones of its salt read
/// what they did.
final class LibrariesRead {
  static const int _maxSalts = 512;

  final Map<String, Set<String>> _bySalt = {};
  final Set<String> _dropped = {};

  /// What requests with [salt] read so far, to add to.
  ///
  /// A salt seen for the first time since its set was dropped has entries
  /// nothing here accounts for, so a dropped salt is remembered as unknown.
  Set<String> of(String salt) {
    final Set<String> read =
        _bySalt.remove(salt) ?? (_dropped.contains(salt) ? {'*'} : {});
    _bySalt[salt] = read;
    while (_bySalt.length > _maxSalts) {
      final String oldest = _bySalt.keys.first;
      _bySalt.remove(oldest);
      _dropped.add(oldest);
    }
    return read;
  }

  void clear() {
    _bySalt.clear();
    _dropped.clear();
  }
}

/// What a worker keeps between requests, and how it checks itself.
final class AnalysisCache {
  AnalysisCache({
    required int maxBytes,
    this.verify = false,
    this.fineDependencies = false,
    int sessionFiles = defaultAnalysisSessionFiles,
    int sessionMinFiles = defaultAnalysisSessionMinFiles,
    this.storeMinInputs = defaultAnalysisStoreMinInputs,
    this.letGoMb = defaultAnalysisLetGoMb,
    String? sessionTempDir,
    Duration sessionStaleAge = defaultSessionStaleAge,
    DiskTier? disk,
  }) : store = AnalysisByteCache(maxBytes: maxBytes, disk: disk),
       summaryRecords = SummaryRecords(
         maxBytes: min(maxBytes ~/ 4, defaultMaxSummaryRecordsBytes),
       ),
       shortDir = AnalyzeShortDir(
         tempDir: sessionTempDir,
         staleAge: sessionStaleAge,
       ),
       sessions = sessionFiles > 0
           ? AnalysisSessions(
               maxFiles: sessionFiles,
               minFiles: sessionMinFiles,
               tempDir: sessionTempDir,
               staleAge: sessionStaleAge,
             )
           : null;

  /// What summarize requests wrote, for one whose API did not change.
  final SummaryRecords summaryRecords;

  /// The open analyze sessions, or null when they are off.
  final AnalysisSessions? sessions;

  /// This worker's short scratch directory for sessionless `analyze` requests.
  final AnalyzeShortDir shortDir;

  /// The analyzer's entries.
  final AnalysisByteCache store;

  /// The unused-inputs lists of summary requests that linked from source.
  final SummarizeMemo summarizeMemo = SummarizeMemo();

  /// The libraries analyze requests read.
  final LibrariesRead librariesRead = LibrariesRead();

  /// Whether every cached request is checked against an uncached run.
  final bool verify;

  /// Whether sessions track fine-grained dependencies (see
  /// [analysisFineDependenciesFlag]).
  final bool fineDependencies;

  /// The fewest non-summary inputs for which a request uses the store; `0`
  /// disables gating.
  final int storeMinInputs;

  /// How many MB the process grows during a request before it lets go of what
  /// it loaded; `0` never does.
  final int letGoMb;

  /// Drops what requests are found again by, but not the results in [store].
  Future<void> forgetRequests() async {
    summarizeMemo.clear();
    librariesRead.clear();
    summaryRecords.clear();
    if (sessions case final AnalysisSessions open) {
      while (await open.evictOldest()) {}
    }
  }

  /// Drops everything kept.
  Future<void> clear() async {
    store.clear();
    summarizeMemo.clear();
    librariesRead.clear();
    summaryRecords.clear();
    await sessions?.close();
    await shortDir.close();
  }
}

/// Resolves [rawDir] for [analysisCacheDirFlag] to a normalized directory path.
///
/// Absolute paths are normalized and returned as-is. Relative paths are resolved
/// against the Bazel output base inferred from [currentDirectory] (or
/// `Directory.current.path`), matching a trailing
/// `bazel-workers/worker-*/<ws>`, `sandbox/<kind>/<id>/execroot/<ws>`, or
/// `execroot/<ws>`, and must stay strictly inside that output base.
String resolveAnalysisCacheDir(
  String rawDir, {
  String? currentDirectory,
  p.Context? pathContext,
}) {
  final p.Context path = pathContext ?? p.context;
  if (rawDir.isEmpty) {
    throw const FormatException(
      'bad $analysisCacheDirFlag=: expected a directory',
    );
  }
  if (path.isRootRelative(rawDir)) {
    throw FormatException(
      'bad $analysisCacheDirFlag=$rawDir: expected an absolute or relative '
      'directory',
    );
  }
  if (path.isAbsolute(rawDir)) {
    return path.normalize(rawDir);
  }
  if (path.style == p.Style.windows && rawDir.contains(':')) {
    throw FormatException(
      'bad $analysisCacheDirFlag=$rawDir: expected an absolute or relative '
      'directory',
    );
  }
  final String cwd =
      currentDirectory ?? pathContext?.current ?? Directory.current.path;
  final String? outputBase = _bazelOutputBase(cwd, path);
  if (outputBase == null) {
    throw FormatException(
      'bad $analysisCacheDirFlag=$rawDir: relative directory requires a Bazel '
      'output base in working directory "$cwd"',
    );
  }
  final String resolved = path.normalize(path.join(outputBase, rawDir));
  if (!path.isWithin(outputBase, resolved)) {
    throw FormatException(
      'bad $analysisCacheDirFlag=$rawDir: relative directory must stay inside '
      'output base "$outputBase"',
    );
  }
  return resolved;
}

({String outputBase, String relPath})? _splitExecroot(
  String absPath,
  p.Context path,
) {
  if (!path.isAbsolute(absPath)) return null;
  final List<String> parts = path.split(path.normalize(absPath));
  for (int i = parts.length - 1; i >= 0; i--) {
    if (parts[i] == 'bazel-workers' &&
        i + 2 < parts.length &&
        parts[i + 1].startsWith('worker-')) {
      return (
        outputBase: path.joinAll(parts.sublist(0, i)),
        relPath: p.posix.joinAll(parts.sublist(i + 2)),
      );
    }
    if (parts[i] == 'execroot' && i + 1 < parts.length) {
      final String outputBase =
          i >= 3 &&
              parts[i - 3] == 'sandbox' &&
              (parts[i - 2].endsWith('-sandbox') ||
                  int.tryParse(parts[i - 1]) != null)
          ? path.joinAll(parts.sublist(0, i - 3))
          : path.joinAll(parts.sublist(0, i));
      return (
        outputBase: outputBase,
        relPath: p.posix.joinAll(parts.sublist(i + 1)),
      );
    }
  }
  return null;
}

String? _bazelOutputBase(String cwd, p.Context path) {
  final ({String outputBase, String relPath})? split = _splitExecroot(
    cwd,
    path,
  );
  if (split == null || split.relPath.contains('/')) return null;
  return split.outputBase;
}

String _saltPath(String rawPath, p.Context path) {
  final String norm = path.normalize(path.absolute(rawPath));
  return _splitExecroot(norm, path)?.relPath ?? norm;
}

/// Env var supplying the per-pool RSS eviction threshold in MB when
/// `--analysis-max-rss-mb` is not passed on the CLI.
const analysisMaxRssMbEnv = 'RULES_DART_ANALYSIS_MAX_RSS_MB';

/// Removes every [analysisMaxRssMbFlag]=N from [args], returning the last N in
/// MB (falling back to [analysisMaxRssMbEnv] in [environment], or
/// [defaultAnalysisMaxRssMb] when unset or invalid; `0` disables RSS eviction).
int takeAnalysisMaxRssMb(
  List<String> args, {
  Map<String, String>? environment,
}) {
  final String rawEnv =
      (environment ?? Platform.environment)[analysisMaxRssMbEnv] ?? '';
  final int? envMb = int.tryParse(rawEnv);
  int mb = envMb != null && envMb >= 0 ? envMb : defaultAnalysisMaxRssMb;
  final rest = <String>[];
  for (final arg in args) {
    if (arg.startsWith('$analysisMaxRssMbFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisMaxRssMbFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      mb = value;
    } else {
      rest.add(arg);
    }
  }
  args
    ..clear()
    ..addAll(rest);
  return mb;
}

/// The settings a worker's startup flags give the cache, with those flags
/// removed from [args]: `null` when the store is off.
///
/// Relative paths passed to [analysisCacheDirFlag] are resolved against the
/// Bazel output base inferred from [currentDirectory] (or
/// `Directory.current.path`).
AnalysisCache? takeAnalysisCacheFlags(
  List<String> args, {
  String? sessionTempDir,
  String? currentDirectory,
  p.Context? pathContext,
}) {
  int mb = defaultAnalysisCacheMb;
  int sessionFiles = defaultAnalysisSessionFiles;
  int sessionMinFiles = defaultAnalysisSessionMinFiles;
  int storeMinInputs = defaultAnalysisStoreMinInputs;
  int letGoMb = defaultAnalysisLetGoMb;
  int dirMb = defaultAnalysisCacheDirMb;
  String? dir;
  var verify = false;
  var fineDependencies = false;
  final rest = <String>[];
  for (final arg in args) {
    if (arg == verifyAnalysisCacheFlag) {
      verify = true;
    } else if (arg == analysisFineDependenciesFlag) {
      fineDependencies = true;
    } else if (arg == ignoredFineDependenciesFlag) {
      continue;
    } else if (arg.startsWith('$analysisCacheMbFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisCacheMbFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      mb = value;
    } else if (arg.startsWith('$analysisSessionFilesFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisSessionFilesFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      sessionFiles = value;
    } else if (arg.startsWith('$analysisSessionMinFilesFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisSessionMinFilesFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      sessionMinFiles = value;
    } else if (arg.startsWith('$analysisStoreMinInputsFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisStoreMinInputsFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      storeMinInputs = value;
    } else if (arg.startsWith('$analysisLetGoMbFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisLetGoMbFlag.length + 1),
      );
      if (value == null || value < 0) {
        throw FormatException('bad $arg: expected a non-negative integer');
      }
      letGoMb = value;
    } else if (arg.startsWith('$analysisCacheDirFlag=')) {
      final String rawDir = arg.substring(analysisCacheDirFlag.length + 1);
      dir = rawDir.isEmpty
          ? null
          : resolveAnalysisCacheDir(
              rawDir,
              currentDirectory: currentDirectory,
              pathContext: pathContext,
            );
    } else if (arg.startsWith('$analysisCacheDirMbFlag=')) {
      final int? value = int.tryParse(
        arg.substring(analysisCacheDirMbFlag.length + 1),
      );
      if (value == null || value <= 0) {
        throw FormatException('bad $arg: expected a positive integer');
      }
      dirMb = value;
    } else {
      rest.add(arg);
    }
  }
  args
    ..clear()
    ..addAll(rest);
  if (mb == 0) return null;
  return AnalysisCache(
    maxBytes: mb * 1024 * 1024,
    verify: verify,
    fineDependencies: fineDependencies,
    sessionFiles: sessionFiles,
    sessionMinFiles: sessionMinFiles,
    storeMinInputs: storeMinInputs,
    letGoMb: letGoMb,
    sessionTempDir: sessionTempDir,
    disk: dir == null ? null : DiskTier(dir, maxBytes: dirMb * 1024 * 1024),
  );
}

/// The digest of the file at [path]: the one Bazel gave in the request's
/// inputs when there is one, else the SHA-256 of its bytes. A file that does
/// not exist has the digest `missing`.
String inputDigest(String path, Map<String, Uint8List> inputDigests) {
  final String norm = p.normalize(p.absolute(path));
  final Uint8List? given = inputDigests[norm];
  if (given != null && given.isNotEmpty) return 'bazel:${_hex(given)}';
  final file = File(norm);
  if (!file.existsSync()) return 'missing';
  return 'sha256:${sha256.convert(file.readAsBytesSync())}';
}

/// The salt of one request: the digest of everything it resolves against
/// that the analyzer's keys do not cover.
///
/// [summaryPaths] are the `--summary` files, [sdkSummaryPath] the SDK
/// summary, [packageConfigPath] the package config the request reads,
/// [sdkPath] the SDK directory. [inputDigests] maps normalized absolute
/// paths to the digests of the request's inputs.
///
/// Paths inside Bazel worker/sandbox execroots (`bazel-workers/worker-*/<ws>`,
/// `sandbox/<kind>/<id>/execroot/<ws>`, `execroot/<ws>`) are relativized so
/// `--worker_sandboxing` worker respawns hit shared [DiskTier] entries.
String requestSalt({
  required String sdkPath,
  required String sdkSummaryPath,
  required List<String> summaryPaths,
  required String packageConfigPath,
  required Map<String, Uint8List> inputDigests,
  bool summaryDigests = true,
  p.Context? pathContext,
}) {
  final p.Context path = pathContext ?? p.context;
  final contextKey = '${path.style.name}\u0000${path.current}';
  final Map<String, _SummaryLine> known = _summaryLines[contextKey] ??=
      <String, _SummaryLine>{};
  if (known.length > _maxSummaryLines) known.clear();
  final lines = <({String key, Uint8List bytes})>[];
  for (final raw in summaryPaths) {
    _SummaryLine? line = known[raw];
    if (line != null) {
      final Uint8List? given = inputDigests[line.digestKey];
      if (given == null || given.isEmpty) {
        lines.add((
          key: line.key,
          bytes: _summaryLineBytes(
            line.key,
            line.abs,
            inputDigests,
            summaryDigests,
          ),
        ));
        continue;
      }
      if (!_sameBytes(given, line.digest)) {
        line = _SummaryLine(
          key: line.key,
          abs: line.abs,
          digestKey: line.digestKey,
          digest: given,
        );
        if (known.length > _maxSummaryLines) known.clear();
        known[raw] = line;
      }
    } else {
      final String key = _saltPath(raw, path);
      final String abs = path.normalize(path.absolute(raw));
      final String digestKey = p.normalize(p.absolute(abs));
      final Uint8List? given = inputDigests[digestKey];
      if (given == null || given.isEmpty) {
        lines.add((
          key: key,
          bytes: _summaryLineBytes(key, abs, inputDigests, summaryDigests),
        ));
        continue;
      }
      line = _SummaryLine(
        key: key,
        abs: abs,
        digestKey: digestKey,
        digest: given,
      );
      if (known.length > _maxSummaryLines) known.clear();
      known[raw] = line;
    }
    lines.add((
      key: line.key,
      bytes: summaryDigests ? line.withDigest : line.withoutDigest,
    ));
  }
  lines.sort((a, b) => a.key.compareTo(b.key));
  final out = _DigestSink();
  final ByteConversionSink sink = sha256.startChunkedConversion(out);
  void add(String line, {bool first = false}) {
    if (!first) sink.add(_newline);
    sink.add(utf8.encode(line));
  }

  add(_saltFormat, first: true);
  add('sdk\t${_saltPath(sdkPath, path)}');
  add('sdk-summary\t${inputDigest(sdkSummaryPath, inputDigests)}');
  for (final line in lines) {
    sink
      ..add(_newline)
      ..add(line.bytes);
  }
  final config = File(packageConfigPath);
  add(
    'packages\t${config.existsSync() ? sha256.convert(config.readAsBytesSync()) : 'missing'}',
  );
  sink.close();
  return out.value.toString();
}

Uint8List _summaryLineBytes(
  String key,
  String abs,
  Map<String, Uint8List> inputDigests,
  bool summaryDigests,
) => utf8.encode(
  summaryDigests
      ? 'summary\t$key\t${inputDigest(abs, inputDigests)}'
      : 'summary\t$key',
);

final Map<String, Map<String, _SummaryLine>> _summaryLines = {};
const int _maxSummaryLines = 200000;
final Uint8List _newline = Uint8List.fromList([10]);

final class _SummaryLine {
  _SummaryLine({
    required this.key,
    required this.abs,
    required this.digestKey,
    required Uint8List digest,
  }) : digest = Uint8List.fromList(digest);

  final String key;
  final String abs;
  final String digestKey;
  final Uint8List digest;
  Uint8List? _withDigest;
  late final Uint8List withoutDigest = utf8.encode('summary\t$key');
  Uint8List get withDigest =>
      _withDigest ??= utf8.encode('summary\t$key\tbazel:${_hex(digest)}');
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

final class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// The key of a summary request's unused-inputs list: its salt, the API
/// signature of every source it links (its own and any dependency staged as
/// source), the libraries it writes and the summaries it lists.
String summarizeMemoKey({
  required String salt,
  required Map<String, Uint8List> apiSignatures,
  required List<String> libraryUris,
  required List<String> summaryArgs,
}) {
  final lines = <String>[
    salt,
    for (final String path in apiSignatures.keys.toList()..sort())
      'api\t$path\t${_hex(apiSignatures[path]!)}',
    for (final String uri in libraryUris) 'lib\t$uri',
    for (final String arg in summaryArgs) 'arg\t$arg',
  ];
  return sha256.convert(utf8.encode(lines.join('\n'))).toString();
}

String _hex(Uint8List bytes) {
  final buffer = StringBuffer();
  for (final b in bytes) {
    buffer.write(b.toRadixString(16).padLeft(2, '0'));
  }
  return buffer.toString();
}
