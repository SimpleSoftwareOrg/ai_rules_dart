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
import 'dart:math' show min;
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

/// The default of [analysisMaxRssMbFlag].
const int defaultAnalysisMaxRssMb = 1536;

/// Independent RAM cap on [SummaryRecords] (`min(maxBytes ~/ 4, 128 MB)`).
const int defaultMaxSummaryRecordsBytes = 128 * 1024 * 1024;

/// The startup flag that checks every cached request against one run without
/// the store, and fails the request when the two differ.
const String verifyAnalysisCacheFlag = '--verify-analysis-cache';

/// The startup flag that turns on the analyzer's fine-grained dependencies
/// in analyze requests and in the sessions of summarize requests: a library
/// whose files did not change keeps its diagnostics, and a cycle its link,
/// while the API it uses did not change, not only while its dependencies' API
/// did not.
const String analysisFineDependenciesFlag = '--analysis-fine-dependencies';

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

/// Bumped whenever what goes into a salt changes meaning.
const String _saltFormat = 'rules_dart-analysis-cache-3';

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
/// entry, named by the SHA-256 of its key, holding the SHA-256 of the value
/// and the value. An entry is written to a temporary file and renamed into
/// place, so a reader sees all of it or none; one whose checksum does not
/// match is deleted and read as missing. The keys are the analyzer's, which
/// name content, and the salts of `analysis_cache.dart`, so an entry is a
/// cache and never an input.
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

  static const int _maxInFlight = 16;
  final List<(String, Uint8List)> _queue = [];
  final Set<String> _queued = {};
  int _inFlight = 0;
  Completer<void>? _idle;

  String _path(String key) {
    final h = sha256.convert(utf8.encode(key)).toString();
    return p.join(dir, h.substring(0, 2), h);
  }

  Uint8List? get(String key) {
    if (_disabled) return null;
    final file = File(_path(key));
    final Uint8List bytes;
    try {
      bytes = file.readAsBytesSync();
    } on FileSystemException {
      return null;
    }
    if (bytes.length < 32) return _drop(file);
    final value = Uint8List.sublistView(bytes, 32);
    final List<int> sum = sha256.convert(value).bytes;
    for (var i = 0; i < 32; i++) {
      if (sum[i] != bytes[i]) return _drop(file);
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
      await tmp.writeAsBytes([...sha256.convert(value).bytes, ...value]);
      await tmp.rename(path);
    } on FileSystemException {
      _drop(tmp);
      return;
    }
    _written += value.length + 32;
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

/// How a request may read the store.
enum CacheReads {
  /// Every entry the request asks for.
  all,

  /// Parsed units only: linking and resolution start from source. The
  /// request still writes what it computes.
  unlinkedOnly,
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

  /// The contents of every file of the library whose diagnostics the
  /// request is reading or writing, when it has more than one; see
  /// [librarySalt].
  String library = '';

  String _key(String key) {
    if (key.endsWith(_unlinkedSuffix)) return key;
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
    }
    return value;
  }

  int get _maxReplacedKept => _cache.disk != null ? 1 : _replacedKept;

  @override
  Uint8List putGet(String key, Uint8List bytes) {
    puts++;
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
  final int _instance = _slotInstances++;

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
  final int _instance = _slotInstances++;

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

final Set<String> _activeSlotDirs = {};
final RegExp _slotDirPattern = RegExp(r'^(?:[0-9a-f]{16}|s)\.\d+(?:\.\d+)?$');
int _slotInstances = 0;

String _analyzeRootDir(String? tempDir) => p.join(
  // Worker state, not action output: no output names this directory,
  // and printed paths are mapped back to the request's project.
  // ignore: no_wall_clock_in_actions
  tempDir ?? Directory.systemTemp.path,
  'rules_dart_analyze',
);

_LockedSlot _acquireLockedSlot(String rootDir, String prefix, int instance) {
  final String base = p.join(rootDir, prefix);
  for (var slot = 0; ; slot++) {
    // Registries of one process (tests make several) share its locks.
    final dir = Directory('$base.$slot${instance == 0 ? '' : '.$instance'}')
      ..createSync(recursive: true);
    final RandomAccessFile lock = File(p.join(dir.path, '.lock'))
        .openSync(mode: FileMode.append);
    try {
      lock.lockSync();
    } on FileSystemException {
      _closeSlotLock(lock, unlock: false);
      continue;
    }
    final String canonicalSlot = _canonicalSlotPath(dir.path);
    final String resolvedPath;
    try {
      for (final FileSystemEntity e in dir.listSync()) {
        if (p.basename(e.path) != '.lock') e.deleteSync(recursive: true);
      }
      resolvedPath = dir.resolveSymbolicLinksSync();
    } catch (_) {
      _closeSlotLock(lock);
      rethrow;
    }
    _activeSlotDirs.add(canonicalSlot);
    return (
      slotDir: dir,
      canonicalSlot: canonicalSlot,
      lock: lock,
      resolvedPath: resolvedPath,
    );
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
    final RandomAccessFile probe;
    try {
      probe = lockFile.openSync(mode: FileMode.append);
    } on FileSystemException {
      continue;
    }
    var locked = false;
    try {
      try {
        probe.lockSync();
        locked = true;
      } on FileSystemException {
        continue;
      }
      if (Platform.isWindows) {
        _closeSlotLock(probe);
        _deleteSlotDirBestEffort(entity);
      } else {
        _deleteSlotDirBestEffort(entity);
      }
    } finally {
      if (!Platform.isWindows || !locked) {
        _closeSlotLock(probe, unlock: locked);
      }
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

void _deleteSlotDirBestEffort(Directory dir) {
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  } on FileSystemException {
    // Transient file lock (especially on Windows); leave for next startup.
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

  void put(String key, SummaryRecord record) {
    final SummaryRecord? old = _records.remove(key);
    if (old != null) _bytes -= old.bytes;
    if (record.bytes > maxBytes) return;
    _records[key] = record;
    _bytes += record.bytes;
    trimTo(maxBytes);
  }

  /// Evicts least recently used records until total bytes are at most
  /// [targetBytes].
  void trimTo(int targetBytes) {
    while (_bytes > targetBytes && _records.isNotEmpty) {
      _bytes -= _records.remove(_records.keys.first)!.bytes;
    }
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

  /// Whether analyze requests track fine-grained dependencies (see
  /// [analysisFineDependenciesFlag]).
  final bool fineDependencies;

  /// The fewest non-summary inputs for which a request uses the store; `0`
  /// disables gating.
  final int storeMinInputs;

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

const int _maxCachedSaltLines = 200000;
final Uint8List _emptyBytes = Uint8List(0);
final Uint8List _newlineBytes = Uint8List.fromList([10]);
final Uint8List _nulByte = Uint8List(1);
final Uint8List _hexDigits = ascii.encode('0123456789abcdef');
final Uint8List _saltFormatBytes = ascii.encode(_saltFormat);

typedef _IdentityLine = ({Uint8List digest, Uint8List bytes});

/// Single-digest consumer for chunked [sha256] conversion.
final class DigestSink implements Sink<Digest> {
  late Digest value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

final class _SummaryLine {
  _SummaryLine({
    required this.key,
    required this.abs,
    required this.digest,
    required this.withDigest,
  });

  final String key;
  final String abs;
  final Uint8List digest;
  final Uint8List withDigest;
  late final Uint8List withoutDigest = utf8.encode('summary\t$key');
}

/// Cached `requestSalt` summary lines keyed by working directory and raw
/// `--summary` argument path while the request's Bazel digest matches.
final Map<String, Map<String, _SummaryLine>> _summaryLines = {};
int _summaryLinesCount = 0;

/// The number of cached `requestSalt` summary lines across working directories.
int get summaryLineCacheLengthForTesting => _summaryLinesCount;

/// Clears cached `requestSalt` summary lines.
void clearSummaryLineCacheForTesting() {
  _summaryLines.clear();
  _summaryLinesCount = 0;
}

/// Cached `summaryIdentityKey` lines keyed by normalized input path while the
/// request's Bazel digest matches.
final Map<String, _IdentityLine> _identityLines = {};

/// The number of cached `summaryIdentityKey` input lines.
int get identityLineCacheLengthForTesting => _identityLines.length;

/// Clears cached `summaryIdentityKey` input lines.
void clearIdentityLineCacheForTesting() => _identityLines.clear();

bool _sameLineBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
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
  final canCache = pathContext == null;
  Map<String, _SummaryLine>? known;
  if (canCache) {
    final String cwd = path.current;
    known = _summaryLines[cwd] ??= {};
  }
  final summaries = <_SummaryLine>[];
  for (final raw in summaryPaths) {
    if (known != null) {
      final _SummaryLine? cached = known[raw];
      final Uint8List? given = cached == null ? null : inputDigests[cached.abs];
      if (cached != null &&
          given != null &&
          _sameLineBytes(given, cached.digest)) {
        summaries.add(cached);
        continue;
      }
    }
    final String abs = path.normalize(path.absolute(raw));
    final String key = _splitExecroot(abs, path)?.relPath ?? abs;
    final Uint8List? given = inputDigests[abs];
    if (known != null && given != null && given.isNotEmpty) {
      if (_summaryLinesCount >= _maxCachedSaltLines) {
        _summaryLines.clear();
        _summaryLinesCount = 0;
        known = _summaryLines[path.current] = {};
      }
      final line = _SummaryLine(
        key: key,
        abs: abs,
        digest: Uint8List.fromList(given),
        withDigest: utf8.encode('summary\t$key\tbazel:${_hex(given)}'),
      );
      if (!known.containsKey(raw)) _summaryLinesCount++;
      known[raw] = line;
      summaries.add(line);
      continue;
    }
    if (known != null && known.remove(raw) != null) {
      _summaryLinesCount--;
    }
    summaries.add(
      _SummaryLine(
        key: key,
        abs: abs,
        digest: _emptyBytes,
        withDigest: utf8.encode(
          summaryDigests
              ? 'summary\t$key\t${inputDigest(abs, inputDigests)}'
              : '',
        ),
      ),
    );
  }
  summaries.sort((a, b) => a.key.compareTo(b.key));
  final out = DigestSink();
  final ByteConversionSink sink = sha256.startChunkedConversion(out);
  sink
    ..add(_saltFormatBytes)
    ..add(_newlineBytes)
    ..add(utf8.encode('sdk\t${_saltPath(sdkPath, path)}'))
    ..add(_newlineBytes)
    ..add(
      utf8.encode('sdk-summary\t${inputDigest(sdkSummaryPath, inputDigests)}'),
    );
  for (final s in summaries) {
    sink
      ..add(_newlineBytes)
      ..add(summaryDigests ? s.withDigest : s.withoutDigest);
  }
  final config = File(packageConfigPath);
  sink
    ..add(_newlineBytes)
    ..add(
      utf8.encode(
        'packages\t${config.existsSync() ? sha256.convert(config.readAsBytesSync()) : 'missing'}',
      ),
    )
    ..close();
  return out.value.toString();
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

/// The key of a summarize request's recorded identity apart from the text of
/// its [sources]: the working directory [cwd], its [rawArgs], and the digest
/// of every non-source input in [inputDigests].
String summaryIdentityKey({
  required String cwd,
  required List<String> rawArgs,
  required Set<String> sources,
  required Map<String, Uint8List> inputDigests,
}) {
  // Sorting paths keeps the same order as sorting `'path\thex'`: `\t` is 9,
  // before every printable path character, and every `inputDigests` key is unique.
  final others = <String>[
    for (final path in inputDigests.keys)
      if (!sources.contains(path)) path,
  ]..sort();
  final out = DigestSink();
  final ByteConversionSink sink = sha256.startChunkedConversion(out);
  sink.add(utf8.encode(cwd));
  for (final arg in rawArgs) {
    sink
      ..add(_nulByte)
      ..add(utf8.encode(arg));
  }
  sink.add(_nulByte);
  for (final path in others) {
    final Uint8List digest = inputDigests[path]!;
    _IdentityLine? line = _identityLines[path];
    if (line == null || !_sameLineBytes(line.digest, digest)) {
      if (_identityLines.length >= _maxCachedSaltLines) _identityLines.clear();
      line = _identityLines[path] = (
        digest: Uint8List.fromList(digest),
        bytes: utf8.encode('$path\t${_hex(digest)}'),
      );
    }
    sink
      ..add(_nulByte)
      ..add(line.bytes);
  }
  sink.close();
  return out.value.toString();
}

String _hex(Uint8List bytes) {
  final codes = Uint8List(bytes.length * 2);
  for (var i = 0; i < bytes.length; i++) {
    codes[2 * i] = _hexDigits[bytes[i] >> 4];
    codes[2 * i + 1] = _hexDigits[bytes[i] & 15];
  }
  return String.fromCharCodes(codes);
}
