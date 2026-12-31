/// Compares a worker that keeps state between requests with a new process,
/// over a random series of edits and of what happens to a worker meanwhile.
library;

import 'dart:math' show Random, min;

import 'package:late_read_driver/late_read.dart' show Answer;

/// A request to a worker, with everything that decides its answer.
typedef Request = ({
  List<String> arguments,

  /// The bytes of each input, a character for each, by path from the execution
  /// root.
  Map<String, String> files,

  /// The files and folders the worker writes, by path, and whether each is a
  /// folder. A folder is emptied before each request.
  Map<String, bool> outputs,

  /// The one of [outputs] that names, a line each, the inputs that Bazel may
  /// leave out of its next look for changes; null when there is none.
  String? unusedInputs,
});

/// A worker that keeps state between requests, and what a new one answers.
abstract interface class KeptWorker {
  /// Has the kept worker answer [request]. When [seen] is given, Bazel saw
  /// that one before somebody saved the files of [request].
  ///
  /// With [old], a file that differs from [seen] was saved clearly before the
  /// worker looks at the request: its time does not give it away.
  /// With [aged], files matching [seen] are dated clearly before the request.
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  });

  /// Has a new process answer that knows of nothing stored.
  Future<Answer> fresh(Request request);

  /// How often the last answer, of [ask] or of [fresh], used something that
  /// was read before. A new process does that too, within its one request.
  int get served;

  /// Returns once the worker did what it does after a pause.
  Future<void> idle();

  /// Sends [request] and cancels it right away. When [seen] is given, Bazel
  /// saw that one before somebody saved the files of [request].
  Future<void> cancel(Request request, {Request? seen});

  /// Ends the worker's process without a clean shutdown; the next [ask] starts
  /// a new one with the same store.
  Future<void> kill();

  /// Ends the worker's process and starts another one with the same store.
  Future<void> restart();

  /// Ends the worker's process, also one that does not answer.
  Future<void> close();
}

/// The inputs of an action, and how a person edits them. It does not change:
/// [step] returns what comes next.
abstract interface class Edits {
  /// The kinds of edits. They are dealt like cards, so that each one comes; one
  /// that is here twice comes twice as often.
  List<String> get edits;

  /// The kinds of requests.
  List<String> get requests;

  /// The request for these inputs.
  Request get now;

  /// The one of [requests] that [now] is.
  String get request;

  /// The one of [edits] that led here.
  String get edit;

  /// What that edit did.
  String get what;

  /// These inputs after one more edit of this [kind], or of another one where
  /// these inputs allow none.
  Edits step(Random random, String kind);
}

/// What happens to a worker between an edit and the request after it.
enum Event {
  /// Nothing.
  none,

  /// A pause.
  idle,

  /// The worker ends, and another one starts.
  restart,

  /// A request is sent and cancelled right away.
  cancel,

  /// The worker process is killed without closing cleanly.
  die,

  /// No edit: the same request again.
  again,

  /// The last edit is taken back.
  undo,

  /// A file is saved between Bazel's look at it and the worker's read, and
  /// then stays so or is put back. That request may be the first one after a
  /// pause or a restart.
  late,

  /// The same, but the worker looks at the request only a while later. So the
  /// file is older than the request, as far as the worker can tell.
  lateUnseen,
}

/// Why a series proved a worker wrong, or proved nothing.
final class KeptStateFailure implements Exception {
  /// A failure with this [message].
  KeptStateFailure(this.message);

  /// What went wrong, with the seed and the steps that lead there.
  final String message;

  @override
  String toString() => message;
}

typedef _Step = ({int seed, Event event, List<String> edits});

/// How often each event comes in 40 steps.
const Map<Event, int> _events = {
  Event.none: 15,
  Event.idle: 6,
  Event.late: 6,
  Event.lateUnseen: 6,
  Event.restart: 2,
  Event.again: 2,
  Event.undo: 3,
};

/// Runs [steps] steps drawn from [seed]: each edits, lets something happen to
/// the worker, and compares its answer with that of a new process.
///
/// Throws a [KeptStateFailure] when an answer differs. Also when the series
/// proved too little: where an edit changed the answer, the worker must have
/// used what it keeps from earlier requests in a third of the steps, and
/// [atLeast] times each after a pause and after a late save. Three in four
/// requests must succeed, and the first one.
///
/// Each kind of edit and of request must come [atLeast] times where the answer
/// changed and the worker used what it keeps. It prints how often each did.
///
/// A worker that [stores] finds again after a restart what it kept. Another one
/// must not.
///
/// Without [restarts], one process serves the whole series: some faults show
/// only after a long life.
///
/// A failing series is run again without some of its steps, to report a short
/// one, until [shorten] is over.
Future<void> sameAsFresh({
  required Future<KeptWorker> Function() start,
  required Edits Function() edits,
  required int seed,
  int steps = 40,
  int atLeast = 3,
  bool stores = false,
  bool restarts = true,
  bool cancels = false,
  bool dies = false,
  bool allowUnused = false,
  int maxFailPercent = 25,
  int minServedPercent = 33,
  bool dropsOnLate = false,
  bool dropsOnCancel = false,
  Set<String> freshEdits = const {},
  Duration shorten = const Duration(minutes: 1),
}) async {
  final random = Random(seed);
  final _Deck<Event> events = _Deck([
    for (final MapEntry(key: event, value: count) in _events.entries)
      for (var i = 0; i < count; i++) event,
    if (cancels)
      for (var i = 0; i < 4; i++) Event.cancel,
    if (dies)
      for (var i = 0; i < 2; i++) Event.die,
  ], random);
  final Edits first = edits();
  final _Deck<String> kinds = _Deck(first.edits, random);
  _Step draw() {
    final Event event = events.draw();
    return (
      seed: random.nextInt(1 << 32),
      event: (event == Event.restart || event == Event.die) && !restarts
          ? Event.none
          : event,
      edits: [
        if (event != Event.again && event != Event.undo)
          for (int left = 1 + random.nextInt(3); left > 0; left--) kinds.draw(),
      ],
    );
  }

  var series = <_Step>[for (var i = 0; i < steps; i++) draw()];

  final counts = _Counts(first);
  _Difference? found = await _run(
    start,
    edits,
    series,
    counts,
    stores: stores,
    restarts: restarts,
    allowUnused: allowUnused,
  );
  if (found == null) {
    // For the log of the test.
    // ignore: avoid_print
    print('seed $seed: $counts');
    final String? little = counts.tooLittle(
      atLeast,
      cancels: cancels,
      maxFailPercent: maxFailPercent,
      minServedPercent: minServedPercent,
      dropsOnLate: dropsOnLate,
      dropsOnCancel: dropsOnCancel,
      freshEdits: freshEdits,
    );
    if (little == null) return;
    throw KeptStateFailure('seed $seed: this series proves nothing: $little');
  }
  series = series.sublist(0, found.length);
  final clock = Stopwatch()..start();
  for (int size = series.length ~/ 2; size > 0; size ~/= 2) {
    for (var at = 0; at < series.length && clock.elapsed < shorten;) {
      final less = <_Step>[
        ...series.take(at),
        ...series.skip(min(at + size, series.length)),
      ];
      final _Difference? still = await _run(
        start,
        edits,
        less,
        _Counts(first),
        stores: stores,
        restarts: restarts,
        allowUnused: allowUnused,
      );
      if (still == null) {
        at += size;
      } else {
        found = still;
        series = less.sublist(0, still.length);
      }
    }
  }
  throw KeptStateFailure(
    'seed $seed fails after these steps:\n'
    '${found!.steps.map((step) => '  $step\n').join()}${found.what}',
  );
}

/// What was wrong after the first `length` steps, and what these did.
typedef _Difference = ({int length, List<String> steps, String what});

/// Cards that are dealt until none is left, and then again.
final class _Deck<T> {
  _Deck(this._cards, this._random);

  final List<T> _cards;
  final Random _random;
  final List<T> _left = [];

  T draw() {
    if (_left.isEmpty) _left.addAll([..._cards]..shuffle(_random));
    return _left.removeLast();
  }
}

final class _Counts {
  _Counts(Edits first)
    : edits = {for (final kind in first.edits) kind: 0},
      requests = {for (final kind in first.requests) kind: 0};

  /// How often each kind came where the answer changed and the worker used what
  /// it keeps. An edit that leaves the request as it was is none.
  final Map<String, int> edits;
  final Map<String, int> changedEdits = {};
  final Map<String, int> requests;

  int steps = 0;
  int changed = 0;
  int served = 0;
  int failed = 0;
  final Map<Event, int> servedAfter = {};

  /// Why these counts prove too little, or null when they do not.
  String? tooLittle(
    int atLeast, {
    bool cancels = false,
    int maxFailPercent = 25,
    int minServedPercent = 33,
    bool dropsOnLate = false,
    bool dropsOnCancel = false,
    Set<String> freshEdits = const {},
  }) {
    if (failed * 100 > steps * maxFailPercent) {
      return '$failed of $steps requests fail';
    }
    if (changed * 3 < steps) {
      return 'only $changed of $steps steps changed the answer';
    }
    if (served == 0) return 'what the worker keeps was never used';
    if (served * 100 < changed * minServedPercent) {
      return 'what the worker keeps was used in $served of $changed steps '
          'that changed the answer';
    }
    for (final Event event in [
      Event.idle,
      if (!dropsOnLate) Event.late,
      if (!dropsOnLate) Event.lateUnseen,
      if (cancels && !dropsOnCancel) Event.cancel,
    ]) {
      final int count = servedAfter[event] ?? 0;
      if (count < atLeast) {
        return 'what the worker keeps was used $count times after '
            '${event.name}, not $atLeast';
      }
    }
    for (final (String what, Map<String, int> kinds) in [
      ('request', requests),
      ('edit', edits),
    ]) {
      for (final MapEntry(key: kind, value: count) in kinds.entries) {
        if (what == 'edit' && freshEdits.contains(kind)) {
          final int seen = changedEdits[kind] ?? 0;
          if (seen < atLeast) {
            return 'the edit "$kind" changed the answer $seen times, not '
                '$atLeast. That says nothing about the worker: take another '
                'seed or more steps, or have this kind come more often';
          }
          continue;
        }
        if (count < atLeast) {
          return 'the $what "$kind" changed the answer $count times where the '
              'worker used what it keeps, not $atLeast. That says nothing '
              'about the worker: take another seed or more steps, or have '
              'this kind come more often';
        }
      }
    }
    return null;
  }

  @override
  String toString() =>
      '$changed of $steps steps changed the answer, $failed failed. Of the '
      '$served that also used what the worker keeps:\n'
      '  after ${_list({for (final MapEntry(:key, :value) in servedAfter.entries) key.name: value})}\n'
      '  requests: ${_list(requests)}\n'
      '  edits: ${_list(edits)}';

  static String _list(Map<String, int> counts) => [
    for (final MapEntry(key: name, value: count) in counts.entries)
      '$name $count',
  ].join(', ');
}

/// Runs [series] with a worker of its own and returns the first difference.
Future<_Difference?> _run(
  Future<KeptWorker> Function() start,
  Edits Function() edits,
  List<_Step> series,
  _Counts counts, {
  required bool stores,
  required bool restarts,
  required bool allowUnused,
}) async {
  final KeptWorker worker = await start();
  final steps = <String>['first request'];
  var length = 0;
  try {
    Edits state = edits();
    var before = state;
    Answer kept = await worker.ask(state.now);
    Answer fresh = await worker.fresh(state.now);
    String? wrong = _difference(kept, fresh);
    if (fresh.exitCode != 0) wrong ??= 'the request fails: ${fresh.log}';
    for (final step in series) {
      if (wrong != null) break;
      length++;
      final Request asked = state.now;
      final String? unused = asked.unusedInputs;
      final Set<String> skipped = unused == null
          ? const {}
          : {...?kept.outputs[unused]?.split('\n')};
      final lastAnswer = fresh;

      final random = Random(step.seed);
      Event event = step.event;
      final last = state;
      if (event == Event.undo) state = before;
      before = last;
      final what = <String>[if (event == Event.undo) 'to the request before'];
      final kinds = <String>{};
      for (final String kind in step.edits) {
        final Edits next = state.step(random, kind);
        what.add(next.what);
        if (_isOther(state.now, next.now)) kinds.add(next.edit);
        state = next;
      }
      steps.add('${event.name}: ${what.join(', ')}');
      switch (step.event) {
        case Event.idle:
          await worker.idle();
        case Event.restart:
          await worker.restart();
        case Event.die:
          await worker.kill();
        case Event.cancel:
          final Edits? late = random.nextBool()
              ? _savedLate(before, state, random)
              : null;
          if (late != null) {
            steps.add('  with late save: ${late.what}');
            await worker.cancel(
              _with(state.now, late.now.files),
              seen: state.now,
            );
          } else {
            await worker.cancel(state.now);
          }
        case Event.late || Event.lateUnseen:
          final Edits? late = _savedLate(before, state, random);
          if (late == null) {
            event = Event.none;
            break;
          }
          final int drawn = random.nextInt(3);
          final first = drawn == 1 && !restarts ? 2 : drawn;
          if (first == 0) await worker.idle();
          if (first == 1) await worker.restart();
          if (first < 2) {
            steps.add('  after a ${first == 0 ? 'pause' : 'restart'}');
          }
          await worker.ask(
            _with(state.now, late.now.files),
            seen: state.now,
            old: step.event == Event.lateUnseen,
          );
          final stays = random.nextInt(3) == 0;
          steps.add('  ${stays ? 'and stays' : 'put back'}: ${late.what}');
          if (stays) state = late;
        case Event.none || Event.again || Event.undo:
      }
      // Make half of requests have files clearly older than the request clock.
      kept = await worker.ask(state.now, aged: random.nextBool());
      final int served = worker.served;
      fresh = await worker.fresh(state.now);
      final bool used = served > worker.served;
      wrong = _difference(kept, fresh);
      if (used && (event == Event.restart || event == Event.die) && !stores) {
        wrong ??= 'the worker still has what it kept before its restart';
      }
      if (fresh.exitCode != 0) counts.failed++;
      final changed = _difference(lastAnswer, fresh, except: unused) != null;
      if (changed &&
          wrong == null &&
          !allowUnused &&
          _isSkipped(asked, state.now, skipped)) {
        wrong =
            'Bazel would not even ask: the list of unused inputs of the '
            'request before names every file that this step changed.';
      }
      counts.steps++;
      if (!changed) continue;
      counts.changed++;
      for (final kind in kinds) {
        _count(counts.changedEdits, kind);
      }
      if (!used) continue;
      counts.served++;
      _count(counts.servedAfter, event);
      _count(counts.requests, state.request);
      for (final kind in kinds) {
        _count(counts.edits, kind);
      }
    }
    if (wrong == null) return null;
    return (length: length, steps: steps, what: wrong);
  } on Object catch (error) {
    // It ended or hangs. The steps that lead there are what one needs.
    return (length: length, steps: steps, what: 'no answer: $error');
  } finally {
    await worker.close();
  }
}

void _count<T>(Map<T, int> counts, T what) =>
    counts[what] = (counts[what] ?? 0) + 1;

/// [state] after one more edit of a file that is new since [before], as the
/// worker reads no other. Null when none came up.
///
/// The file is drawn first: else the one that most edits change is always it.
Edits? _savedLate(Edits before, Edits state, Random random) {
  final Map<String, String> old = before.now.files;
  final Map<String, String> files = state.now.files;
  final List<String> paths = [
    for (final path in files.keys)
      if (old[path] != files[path]) path,
  ]..shuffle(random);
  for (final String path in paths.take(4)) {
    for (var i = 0; i < 100; i++) {
      final List<String> kinds = state.edits;
      final Edits late = state.step(
        random,
        kinds[random.nextInt(kinds.length)],
      );
      if ((late.now.files[path] ?? files[path]) != files[path]) return late;
    }
  }
  return null;
}

/// [request] with the text that [saved] has for its files.
Request _with(Request request, Map<String, String> saved) => (
  arguments: request.arguments,
  files: {
    for (final MapEntry(key: path, value: text) in request.files.entries)
      path: saved[path] ?? text,
  },
  outputs: request.outputs,
  unusedInputs: request.unusedInputs,
);

/// Whether Bazel leaves out the request [now] after [before], whose answer
/// named [unused].
bool _isSkipped(Request before, Request now, Set<String> unused) =>
    unused.isNotEmpty && !_isOther(before, now, except: unused);

/// Whether [now] is another request than [before], but for the text of the
/// files [except].
bool _isOther(Request before, Request now, {Set<String> except = const {}}) =>
    before.arguments.join('\n') != now.arguments.join('\n') ||
    {...before.files.keys, ...now.files.keys}.any(
      (path) => before.files[path] != now.files[path] && !except.contains(path),
    );

/// How [kept] is not [fresh], or null when it is, but for the output [except].
String? _difference(Answer kept, Answer fresh, {String? except}) {
  if (kept.exitCode != fresh.exitCode) {
    return 'exit code ${kept.exitCode}, not ${fresh.exitCode}\n'
        'kept: ${kept.log}\nfresh: ${fresh.log}';
  }
  if (kept.log != fresh.log) {
    return 'messages\nkept: ${kept.log}\nfresh: ${fresh.log}';
  }
  for (final String path in {...kept.outputs.keys, ...fresh.outputs.keys}) {
    final String? a = kept.outputs[path];
    final String? b = fresh.outputs[path];
    if (a == b || path == except) continue;
    if (a == null || b == null) {
      return '$path: only the ${a == null ? 'new process' : 'kept worker'} '
          'wrote it';
    }
    var at = 0;
    while (at < a.length && at < b.length && a[at] == b[at]) {
      at++;
    }
    String near(String text) =>
        text.substring(at, min(at + 80, text.length)).replaceAll('\n', r'\n');
    return '$path, from byte $at\nkept: ${near(a)}\nfresh: ${near(b)}';
  }
  return null;
}
