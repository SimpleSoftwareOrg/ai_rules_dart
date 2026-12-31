// The modules a module-compiler worker keeps, as a least-recently-used cache
// bounded by a memory budget (see `_ModuleState` in `module_compiler.dart`),
// and the requests that say which modules are being edited.
//
// Neither holds a front-end type, so a test can drive them alone: what they
// decide is which module comes, which goes for it, and what a module costs
// is the caller's estimate, in bytes.
import 'dart:collection';

/// One kept module: what the cache holds for an id, and what it costs.
typedef LruEntry<V> = ({V value, int bytes});

/// Modules by id, least recently used first, within [budgetBytes].
///
/// A module taken out with [take] is the one in use: it is not in the cache
/// while the request compiles, and [put] puts it back as the most recently
/// used. [put] drops modules while the sum of what they cost is over the
/// budget, but keeps [atLeast] of them: first those that nobody has edited, be
/// it the one just put back, then the least recently used. With a
/// [budgetBytes] of 0 or less the cache keeps one module, as the worker did
/// before it had a budget.
class ModuleLru<V> {
  ModuleLru(this.budgetBytes, {int atLeast = 1})
    : atLeast = budgetBytes > 0 ? atLeast : 1;

  final int budgetBytes;

  /// How many modules the cache keeps whatever they cost.
  final int atLeast;
  final LinkedHashMap<String, LruEntry<V>> _entries = LinkedHashMap();
  final Set<String> _unedited = {};
  int _total = 0;

  /// The ids kept, least recently used first.
  Iterable<String> get keys => _entries.keys;

  /// Unedited ids kept, least recently used first.
  Iterable<String> get uneditedKeys => _entries.keys.where(_unedited.contains);

  /// Ids in eviction order: unedited modules go before edited ones.
  Iterable<String> get evictionOrder => [
    ...uneditedKeys,
    ..._entries.keys.where((id) => !_unedited.contains(id)),
  ];

  /// Whether [id] is kept from its first compile and has not been edited yet.
  bool isUnedited(String id) => _unedited.contains(id);

  bool get isEmpty => _entries.isEmpty;

  int get length => _entries.length;

  /// What the kept modules cost, summed.
  int get totalBytes => _total;

  /// Whether the cache keeps the module [id].
  bool contains(String id) => _entries.containsKey(id);

  /// What the kept module [id] costs, or 0.
  int bytesOf(String id) => _entries[id]?.bytes ?? 0;

  /// The module [id], if kept, which stays where it is in [evictionOrder].
  V? operator [](String id) => _entries[id]?.value;

  /// Removes and returns the module [id], if kept.
  LruEntry<V>? take(String id) {
    final LruEntry<V>? entry = _entries.remove(id);
    _unedited.remove(id);
    if (entry != null) _total -= entry.bytes;
    return entry;
  }

  /// Drops the module [id], if kept.
  void remove(String id) => take(id);

  /// Keeps [value] as the module [id], the most recently used, costing
  /// [bytes]. Returns the ids dropped to stay within the budget, unedited
  /// modules first and then least recently used first.
  List<String> put(String id, V value, int bytes, {bool unedited = false}) {
    take(id);
    _entries[id] = (value: value, bytes: bytes);
    if (unedited) _unedited.add(id);
    _total += bytes;
    final dropped = <String>[];
    while (_entries.length > atLeast && _over) {
      final String victim = _unedited.isNotEmpty
          ? _entries.keys.firstWhere(_unedited.contains)
          : _entries.keys.first;
      take(victim);
      dropped.add(victim);
    }
    return dropped;
  }

  bool get _over => budgetBytes <= 0 || _total > budgetBytes;
}

/// The last request of each module, which tells a module that is being edited
/// from one a build compiles once.
///
/// A state of a module's own costs memory, and more time than a compile on the
/// shared state, so it pays only when the module's next request finds it. A
/// clean build asks for each module once, one after the other, and an edit of a
/// dependency changes the key of every module above it: neither is worth a
/// state, but for a module that was being edited itself. A module's first
/// request that arrives alone (the first request of this worker, or after
/// [defaultAloneAfter] idle) is kept as an unconfirmed state so edit 2 already
/// finds it: a worker keeps at most one unconfirmed module, a new alone request
/// replaces it, and it goes first at every limit without edited-module
/// protection until a second request with the same key confirms it.
class ModuleEdits {
  ModuleEdits({this.aloneAfter = defaultAloneAfter, int Function()? clock})
    : _clock = clock ?? _monotonicMicros;

  /// After this long with no request in flight, the next request came alone.
  static const defaultAloneAfter = Duration(seconds: 2);

  /// The requests remembered, the oldest forgotten first.
  static const _maxModules = 4096;

  static final Stopwatch _stopwatch = Stopwatch()..start();
  static int _monotonicMicros() => _stopwatch.elapsedMicroseconds;

  /// How long without a request in flight before the next request came alone.
  final Duration aloneAfter;
  final int Function() _clock;
  int? _lastEnd;
  bool _alone = false;
  bool _keptAlone = false;

  final LinkedHashMap<String, ({String key, int at, int bytes})> _last =
      LinkedHashMap();
  final Set<String> _evicted = {};

  /// The modules edited since their key last changed.
  final Set<String> _edited = {};

  /// The module last edited or kept, for `onSecondEdit`.
  String? _recent;
  int _requests = 0;

  /// Whether the last [request] was kept because it arrived alone (unconfirmed
  /// until its next request with the same key).
  bool get keptAlone => _keptAlone;

  /// Notes that a worker request begins, recording whether it arrived alone
  /// (the first request of this worker, or after at least [aloneAfter] idle).
  void beginRequest() {
    final int? lastEnd = _lastEnd;
    _alone = lastEnd == null || _clock() - lastEnd >= aloneAfter.inMicroseconds;
  }

  /// Notes that a worker request ended.
  void endRequest() {
    _lastEnd = _clock();
    _alone = false;
  }

  /// Notes a request for the module [id], which depends on [key] and its own
  /// sources, and returns whether a state of its own is worth keeping in
  /// [kept]; the modules that have to go for it are [ModuleLru.remove]d and
  /// added to [dropped].
  ///
  /// It is when the module's request before had the same key, so nothing but
  /// its own sources changed since, or when this is its first request and it
  /// arrived [alone] (defaulting to what [beginRequest] recorded), and when
  /// there is room for what it costs: what it cost last ([setCost]), or else
  /// [estimate]; [ModuleLru.atLeast] modules always have room, unless
  /// [evicted]. Room is made only from modules nobody asked for since that
  /// request, so an alone first request never evicts an edited module; it
  /// replaces any existing unconfirmed module. Else, edits that take turns
  /// between more modules than fit would each drop the state the next one
  /// needs, and every compile would start over.
  ///
  /// Where [keepAtNewKey] says so, a module kept because it was being edited is
  /// also worth keeping when its key changes, once: somebody is likely to go on
  /// editing it. A second new key without an edit between says otherwise. With
  /// [onSecondEdit], a module not yet in [kept] waits for a second edit in a
  /// row, with no other module asked for in between.
  bool request(
    String id,
    String key,
    int estimate,
    ModuleLru<Object?> kept,
    List<String> dropped, {
    bool Function()? keepAtNewKey,
    bool? alone,
    bool onSecondEdit = false,
  }) {
    _keptAlone = false;
    final ({int at, int bytes, String key})? before = _last.remove(id);
    final int bytes = before?.bytes ?? 0;
    _last[id] = (key: key, at: ++_requests, bytes: bytes);
    if (_last.length > _maxModules) {
      final String oldest = _last.keys.first;
      _last.remove(oldest);
      _evicted.remove(oldest);
      _edited.remove(oldest);
      if (_recent == oldest) _recent = null;
    }
    final bool firstAlone = before == null && (alone ?? _alone);
    if (!firstAlone && (before == null || before.key != key)) {
      final bool keeps =
          _edited.remove(id) &&
          kept.contains(id) &&
          (keepAtNewKey?.call() ?? false);
      _recent = keeps ? id : null;
      return keeps;
    }
    if (kept.contains(id)) {
      _recent = id;
      _edited.add(id);
      return true;
    }
    final bool secondEdit = _recent == id;
    _recent = id;
    if (onSecondEdit && !secondEdit) return false;
    final bool evicted = _evicted.contains(id);
    final cost = bytes > 0 ? bytes : estimate;
    final goes = <String>[];
    int room = kept.budgetBytes - kept.totalBytes;
    final int since = before?.at ?? 0;
    for (final String other in kept.evictionOrder) {
      if (!evicted &&
          (room >= cost || kept.length - goes.length < kept.atLeast)) {
        break;
      }
      if (!kept.isUnedited(other) && (_last[other]?.at ?? 0) > since) {
        return false;
      }
      goes.add(other);
      room += kept.bytesOf(other);
    }
    if (firstAlone) {
      for (final String other in kept.uneditedKeys) {
        if (!goes.contains(other)) goes.add(other);
      }
    }
    goes.forEach(kept.remove);
    dropped.addAll(goes);
    _evicted.remove(id);
    if (!firstAlone) _edited.add(id);
    _keptAlone = firstAlone;
    return true;
  }

  /// Notes that the worker dropped the module [id] because its process had
  /// grown too big: the next time it is let in only in place of all the
  /// others.
  void evicted(String id) => _evicted.add(id);

  /// Whether the module [id] is let in only in place of all the others.
  bool isEvicted(String id) => _evicted.contains(id);

  /// Lets the module [id] in like any other again.
  void readmit(String id) => _evicted.remove(id);

  /// Notes that the module [id] costs [bytes] to keep.
  void setCost(String id, int bytes) {
    if (_last[id] case (:final key, :final at, bytes: _)) {
      _last[id] = (key: key, at: at, bytes: bytes);
    }
  }
}
