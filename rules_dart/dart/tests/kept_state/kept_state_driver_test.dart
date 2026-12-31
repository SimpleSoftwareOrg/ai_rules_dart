/// Shows that the driver of `kept_state.dart` finds a worker that serves what
/// it should not, and takes no series for a proof that proves nothing.
library;

import 'dart:math' show Random;

import 'package:late_read_driver/kept_state.dart';
import 'package:late_read_driver/late_read.dart' show Answer;
import 'package:test/test.dart';

/// Files with numbers. The action copies all but `extra`.
final class _Numbers implements Edits {
  _Numbers(this._files, {this.edit = 'start', this.missing, this.more});

  final Map<String, String> _files;

  /// An edit that does nothing.
  final String? missing;

  /// A kind of request that is never made.
  final String? more;

  @override
  List<String> get edits => [..._files.keys, ?missing];

  @override
  List<String> get requests => ['copy', ?more];

  @override
  String get request => 'copy';

  @override
  final String edit;

  @override
  String get what => '$edit is ${_files[edit]}';

  @override
  Request get now => (
    arguments: const ['copy'],
    files: _files,
    outputs: const {'out': false, 'unused': false},
    unusedInputs: 'unused',
  );

  @override
  Edits step(Random random, String kind) => _Numbers(
    {..._files, if (kind != missing) kind: '${random.nextInt(1000)}'},
    edit: kind,
    missing: missing,
    more: more,
  );
}

/// The edits of a person who only saves what no action reads.
final class _Extras extends _Numbers {
  _Extras(super._files);

  @override
  Edits step(Random random, String kind) =>
      _Extras({..._files, 'extra': '${random.nextInt(1000)}'});
}

enum _Fault {
  /// Serves a file without a look at its digest.
  digest,

  /// Keeps a file that is not what Bazel saw.
  late,

  /// Serves a file of long ago after a pause.
  idle,

  /// Serves a file of long ago after a restart.
  restart,

  /// Says that nobody reads `a`.
  unused,

  /// None: the list of unused inputs tells what is in them, which it may.
  longList,

  /// Keeps nothing.
  nothing,

  /// Keeps nothing over a pause.
  nothingAfterIdle,

  /// Keeps a file that is not what Bazel saw, if it looks older than the
  /// request.
  lateUnseen,

  /// Keeps a file that is not what Bazel saw, in its first request.
  lateAtStart,

  /// Keeps a file that is not what Bazel saw, in the first request after a
  /// pause.
  lateAfterIdle,

  /// Does not end when it is told to.
  survives,

  /// Keeps what a cancelled request read.
  lateOnCancel,

  /// Keeps state across a sudden kill.
  survivesKill,

  /// Ends in the middle of a request.
  dies,

  /// Fails, and a new process does, too.
  fails,

  /// Fails later on, and a new process does, too.
  failsLater,
}

final class _Fake implements KeptWorker {
  _Fake(this._fault);

  final _Fault? _fault;
  final Map<String, ({String digest, String text})> _kept = {};
  final Map<String, ({String digest, String text})> _first = {};
  bool _old = false;
  bool _isFirst = true;
  bool _isAfterIdle = false;
  bool _inCancel = false;

  @override
  int served = 0;

  @override
  Future<Answer> ask(
    Request request, {
    Request? seen,
    bool old = false,
    bool aged = false,
  }) async {
    served = 0;
    if (_fault == _Fault.dies && int.parse(request.files['a']!) > 800) {
      throw StateError('ended with 3');
    }
    final read = <String, String>{};
    for (final MapEntry(key: path, value: text) in request.files.entries) {
      final String digest = (seen ?? request).files[path]!;
      final ({String digest, String text})? kept = _kept[path];
      if (kept != null && (kept.digest == digest || _fault == _Fault.digest)) {
        served++;
        read[path] = kept.text;
        continue;
      }
      read[path] = text;
      if (text == digest ||
          !old && _fault == _Fault.late ||
          old && _fault == _Fault.lateUnseen ||
          _inCancel && _fault == _Fault.lateOnCancel ||
          _isFirst && _fault == _Fault.lateAtStart ||
          _isAfterIdle && _fault == _Fault.lateAfterIdle) {
        _kept[path] = (digest: digest, text: text);
        _first[path] ??= _kept[path]!;
      }
    }
    if (_old) read['a'] = _first['a']!.text;
    if (_fault == _Fault.nothing) _kept.clear();
    _isFirst = _isAfterIdle = false;
    // What it looks at twice in one request is no use of what it kept.
    served++;
    return _answer(read);
  }

  @override
  Future<Answer> fresh(Request request) async {
    served = 1;
    return _answer(request.files);
  }

  Answer _answer(Map<String, String> files) => (
    exitCode: switch (_fault) {
      _Fault.fails => 1,
      _Fault.failsLater when files['a'] != '1' => 1,
      _ => 0,
    },
    log: '',
    outputs: {
      'out': '${files['a']} ${files['b']} ${files['c']}',
      'unused': switch (_fault) {
        _Fault.unused => 'a\nextra',
        _Fault.longList => 'extra\n${files['extra']}',
        _ => 'extra',
      },
    },
  );

  @override
  Future<void> idle() async {
    _isAfterIdle = true;
    if (_fault == _Fault.idle) _old = true;
    if (_fault == _Fault.nothingAfterIdle) _kept.clear();
  }

  @override
  Future<void> cancel(Request request, {Request? seen}) async {
    if (_fault == _Fault.lateOnCancel) {
      _inCancel = true;
      try {
        await ask(request, seen: seen);
      } finally {
        _inCancel = false;
      }
    }
  }

  @override
  Future<void> kill() async {
    if (_fault == _Fault.survivesKill) return;
    _kept.clear();
    _isFirst = true;
  }

  @override
  Future<void> restart() async {
    if (_fault == _Fault.survives) return;
    _kept.clear();
    _isFirst = true;
    if (_fault == _Fault.restart) _old = true;
  }

  @override
  Future<void> close() async {}
}

const Map<String, String> _start = {'a': '1', 'b': '2', 'c': '3', 'extra': ''};

Future<void> _run(
  _Fault? fault, {
  Edits Function()? edits,
  Duration shorten = const Duration(minutes: 1),
  int steps = 40,
  bool cancels = false,
  bool dies = false,
}) => sameAsFresh(
  start: () async => _Fake(fault),
  edits: edits ?? () => _Numbers(_start),
  seed: 1,
  steps: steps,
  cancels: cancels,
  dies: dies,
  shorten: shorten,
);

Matcher _fails(String why) => throwsA(
  isA<KeptStateFailure>().having((e) => e.message, 'message', contains(why)),
);

void main() {
  test('a worker that does it right passes', () => _run(null));

  test('another list of unused inputs is no other answer', () {
    return _run(_Fault.longList);
  });

  for (final (fault, why) in const [
    (_Fault.digest, 'out, from byte'),
    (_Fault.late, 'late: '),
    (_Fault.lateUnseen, 'lateUnseen: '),
    (_Fault.idle, 'kept: 1 '),
    (_Fault.restart, 'kept: 1 '),
    (_Fault.unused, 'Bazel would not even ask'),
    (_Fault.nothing, 'was never used'),
    (_Fault.nothingAfterIdle, 'used 0 times after idle, not 3'),
    (_Fault.lateAtStart, 'after a restart'),
    (_Fault.lateAfterIdle, 'after a pause'),
    (_Fault.survives, 'still has what it kept before its restart'),
    (_Fault.dies, 'no answer: Bad state: ended with 3'),
    (_Fault.fails, 'the request fails'),
    (_Fault.failsLater, 'requests fail'),
  ]) {
    test(
      'finds ${fault.name}',
      () => expect(_run(fault, steps: 120), _fails(why)),
    );
  }

  test('finds lateOnCancel', () {
    expect(
      _run(_Fault.lateOnCancel, steps: 120, cancels: true),
      _fails('cancel: '),
    );
  });

  test('finds survivesKill', () {
    expect(
      _run(_Fault.survivesKill, steps: 120, dies: true),
      _fails('still has what it kept before its restart'),
    );
  });

  test('a series that changes nothing proves nothing', () {
    expect(
      _run(null, edits: () => _Extras(_start)),
      _fails('0 of 40 steps changed the answer'),
    );
  });

  test('an edit that does nothing proves nothing', () {
    expect(
      _run(null, edits: () => _Numbers(_start, missing: 'd')),
      _fails('the edit "d" changed the answer 0 times'),
    );
  });

  test('a series without a kind of request proves nothing', () {
    expect(
      _run(null, edits: () => _Numbers(_start, more: 'move')),
      _fails('the request "move" changed the answer 0 times'),
    );
  });

  test('reports in time what it cannot make shorter', () {
    expect(
      _run(_Fault.digest, shorten: Duration.zero),
      _fails('out, from byte'),
    );
  });

  test('reports a short series', () async {
    try {
      await _run(_Fault.late);
      fail('not found');
    } on KeptStateFailure catch (e) {
      // The title, the first request, one late save and its end, the difference.
      expect(e.message.split('\n'), hasLength(lessThan(9)), reason: e.message);
      printOnFailure(e.message);
    }
  });
}
