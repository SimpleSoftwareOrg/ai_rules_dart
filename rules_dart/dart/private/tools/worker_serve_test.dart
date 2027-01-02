// Tests the worker loop the build tools serve with: concurrent
// requests are answered with their own ids, a cancelled request is answered as
// cancelled, and a request id of 0 (Bazel without multiplexing) still works.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'lib/worker_protocol.dart';

/// A framed `WorkRequest` for [requestId] carrying [arguments] and [inputs];
/// [cancel] marks it a cancel message.
Uint8List _request(
  int requestId,
  List<String> arguments, {
  Map<String, Uint8List> inputs = const {},
  bool cancel = false,
}) {
  final body = WorkerWriter();
  for (final argument in arguments) {
    final Uint8List bytes = utf8.encode(argument);
    body
      ..varint((1 << 3) | 2)
      ..varint(bytes.length)
      ..raw(bytes);
  }
  for (final MapEntry<String, Uint8List> entry in inputs.entries) {
    final Uint8List pathBytes = utf8.encode(entry.key);
    final nested = WorkerWriter()
      ..varint((1 << 3) | 2)
      ..varint(pathBytes.length)
      ..raw(pathBytes)
      ..varint((2 << 3) | 2)
      ..varint(entry.value.length)
      ..raw(entry.value);
    final Uint8List nestedBytes = nested.takeBytes();
    body
      ..varint((2 << 3) | 2)
      ..varint(nestedBytes.length)
      ..raw(nestedBytes);
  }
  body
    ..varint((3 << 3) | 0)
    ..varint(requestId);
  if (cancel) {
    body
      ..varint((4 << 3) | 0)
      ..varint(1);
  }
  final Uint8List payload = body.takeBytes();
  return (WorkerWriter()
        ..varint(payload.length)
        ..raw(payload))
      .takeBytes();
}

/// [payload] behind a length prefix, whatever bytes it holds.
Uint8List _framedPayload(List<int> payload) =>
    (WorkerWriter()
          ..varint(payload.length)
          ..raw(payload))
        .takeBytes();

/// One decoded `WorkResponse`.
typedef _Answer = ({
  int requestId,
  int exitCode,
  String output,
  bool cancelled,
});

_Answer _decode(Uint8List frame) {
  final reader = WorkerReader(frame);
  var requestId = 0;
  var exitCode = 0;
  var output = '';
  var cancelled = false;
  while (!reader.isDone) {
    final int tag = reader.varint();
    switch (tag >> 3) {
      case 1:
        exitCode = reader.varint();
      case 2:
        output = reader.string();
      case 3:
        requestId = reader.varint();
      case 4:
        cancelled = reader.varint() != 0;
      default:
        reader.skip(tag & 7);
    }
  }
  return (
    requestId: requestId,
    exitCode: exitCode,
    output: output,
    cancelled: cancelled,
  );
}

/// An in-memory worker under test.
typedef _Rig = ({
  void Function(Uint8List framed) send,
  Future<void> Function(int count) waitForAnswers,
  Future<List<_Answer>> Function() finish,
});

_Rig _createRig(
  WorkHandler handle, {
  int maxConcurrent = 4,
  DateTime? started,
  WorkerSandbox? sandbox,
  Duration idleDelay = Duration.zero,
  void Function()? onWrite,
  void Function() onIdle = _noIdleStep,
  Duration clockOffset = Duration.zero,
  _Clock? clock,
  _Timers? timers,
}) {
  final input = StreamController<List<int>>();
  final output = StreamController<List<int>>();
  final outputGrew = StreamController<void>.broadcast();
  final bytes = <int>[];
  var version = 0;
  output.stream.listen((chunk) {
    bytes.addAll(chunk);
    version++;
    outputGrew.add(null);
  });
  final Future<void> done = serveWorker(
    input: input.stream,
    output: onWrite == null
        ? IOSink(output)
        : _WatchedSink(IOSink(output), onWrite),
    handle: handle,
    maxConcurrent: maxConcurrent,
    started: started,
    sandbox: sandbox,
    idleDelay: idleDelay,
    onIdle: onIdle,
    clockOffset: clockOffset,
    clock: (clock ?? _Clock()).now,
    startTimer: (timers ?? _Timers()).start,
  );
  Future<List<_Answer>> answers() =>
      WorkerFrames(Stream<List<int>>.value(List<int>.of(bytes)))
          .map(_decode)
          .toList();
  return (
    send: input.add,
    waitForAnswers: (int count) async {
      while (true) {
        final before = version;
        if ((await answers()).length >= count) return;
        if (version == before) await outputGrew.stream.first;
      }
    },
    finish: () async {
      await input.close();
      await done;
      await output.close();
      await outputGrew.close();
      return await answers();
    },
  );
}

void _noIdleStep() {}

/// A clock that only a test moves.
final class _Clock {
  _Clock([DateTime? start]) : _now = start ?? DateTime.utc(2026);

  DateTime _now;

  DateTime now() => _now;

  /// Lets [milliseconds] pass.
  void pass(int milliseconds) =>
      _now = _now.add(Duration(milliseconds: milliseconds));
}

/// The timers a worker started. They end only when a test says so.
final class _Timers {
  final List<Duration> delays = [];
  final List<_FakeTimer> started = [];
  final List<void Function()> _callbacks = [];

  Timer start(Duration delay, void Function() callback) {
    delays.add(delay);
    _callbacks.add(callback);
    started.add(_FakeTimer());
    return started.last;
  }

  /// Ends the last timer, as if its delay had run out.
  void endLast() => _callbacks.last();
}

final class _FakeTimer implements Timer {
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }

  @override
  bool get isActive => !cancelled;

  @override
  int get tick => 0;
}

/// Calls [_onWrite] when an answer is written, before it is.
final class _WatchedSink implements IOSink {
  _WatchedSink(this._sink, this._onWrite);

  final IOSink _sink;
  final void Function() _onWrite;

  @override
  void add(List<int> data) {
    _onWrite();
    _sink.add(data);
  }

  @override
  Future<void> flush() => _sink.flush();

  @override
  Never noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

/// The place of a worker that runs in no sandbox.
final _noSandbox = WorkerSandbox.at(
  Directory(['base', 'execroot', 'main'].join(Platform.pathSeparator)),
);

String _argumentOf(Uint8List frame) =>
    WorkerRequest.read(frame).arguments.single;

void main() {
  _registerMultiplexInMemoryTests();
  _registerCancelInMemoryTests();
  _registerBadFrameInMemoryTests();
  _registerIdleTests();
  _registerSandboxTests();
}

void _registerSandboxTests() {
  test('in a sandbox a request came after the answer before it', () async {
    final Directory folder = Directory.systemTemp.createTempSync('sandbox');
    addTearDown(() => folder.deleteSync(recursive: true));
    final DateTime made = folder.statSync().modified;
    final clock = _Clock(made.add(const Duration(seconds: 1)));
    final arrivals = <DateTime>[];
    final writes = <DateTime>[];
    final _Rig rig = _createRig(
      (_, _, DateTime arrival) async {
        arrivals.add(arrival);
        return (exitCode: 0, output: '');
      },
      started: clock.now(),
      sandbox: WorkerSandbox.at(folder),
      clock: clock,
      onWrite: () {
        writes.add(clock.now());
        // The program is held up while it writes.
        clock.pass(50);
      },
    );
    // Each is seen long after it was sent. The third is not even a request.
    for (final (int index, Uint8List sent) in [
      _request(0, ['first']),
      _request(0, ['second']),
      _framedPayload([0xff]),
      _request(0, ['third']),
    ].indexed) {
      rig.send(sent);
      clock.pass(50);
      await rig.waitForAnswers(index + 1);
    }
    await rig.finish();
    if (Platform.isWindows) {
      expect(arrivals, everyElement(DateTime.fromMillisecondsSinceEpoch(0)));
      return;
    }
    expect(arrivals, [made, writes[0], writes[2]]);
  });

  test('a cancelled request that ends late moves nothing', () async {
    final Directory folder = Directory.systemTemp.createTempSync('sandbox');
    addTearDown(() => folder.deleteSync(recursive: true));
    final release = Completer<void>();
    final clock = _Clock();
    final arrivals = <String, DateTime>{};
    final _Rig rig = _createRig(
      (Uint8List frame, _, DateTime arrival) async {
        arrivals[_argumentOf(frame)] = arrival;
        if (_argumentOf(frame) == 'given up') await release.future;
        return (exitCode: 0, output: '');
      },
      sandbox: WorkerSandbox.at(folder),
      clock: clock,
    );
    rig
      ..send(_request(1, ['given up']))
      ..send(_request(1, [], cancel: true));
    await rig.waitForAnswers(1);
    final DateTime sent = clock.now();
    clock.pass(50);
    release.complete();
    await pumpEventQueue();
    clock.pass(50);
    rig.send(_request(2, ['next']));
    await rig.waitForAnswers(2);
    await rig.finish();
    expect(arrivals['next']!.isAfter(sent), isFalse);
  });
}

void _registerIdleTests() {
  test('default idle delay is idleCompactDelay without waiting', () async {
    final input = StreamController<List<int>>();
    final output = StreamController<List<int>>();
    final answered = Completer<void>();
    output.stream.listen((_) {
      if (!answered.isCompleted) answered.complete();
    });
    final timers = _Timers();
    var idleSteps = 0;
    final Future<void> done = serveWorker(
      input: input.stream,
      output: IOSink(output),
      handle: (_, _, _) async => (exitCode: 0, output: ''),
      maxConcurrent: 1,
      onIdle: () => idleSteps++,
      startTimer: (Duration delay, void Function() callback) {
        final Timer timer = timers.start(delay, callback);
        timers.endLast();
        return timer;
      },
    );
    input.add(_request(1, ['first']));
    await answered.future;
    await input.close();
    await done;
    await output.close();
    expect(timers.delays, [idleCompactDelay]);
    expect(idleCompactDelay, const Duration(seconds: 30));
    expect(idleSteps, 1);
  });

  test('the environment can only shorten the wait for the idle step', () {
    Duration delay(String? value, {Duration of = idleCompactDelay}) =>
        shorterIdleDelay(
          of,
          environment: {'RULES_DART_WORKER_IDLE_MS': ?value},
        );
    expect(delay('250'), const Duration(milliseconds: 250));
    for (final String? value in [
      null,
      '',
      'soon',
      '1.5',
      '0',
      '-250',
      '30000',
      '60000',
    ]) {
      expect(delay(value), idleCompactDelay, reason: '$value');
    }
    expect(delay('250', of: Duration.zero), Duration.zero, reason: 'no step');
  });

  test('the idle step runs once per idle spell, never mid-request', () async {
    var idleSteps = 0;
    final timers = _Timers();
    final slowEntered = Completer<void>();
    final release = Completer<void>();
    final _Rig rig = _createRig(
      (Uint8List frame, _, _) async {
        if (_argumentOf(frame) == 'slow') {
          slowEntered.complete();
          await release.future;
        }
        return (exitCode: 0, output: '');
      },
      idleDelay: const Duration(milliseconds: 50),
      onIdle: () => idleSteps++,
      timers: timers,
    );
    rig.send(_request(1, ['fast']));
    await rig.waitForAnswers(1);
    await pumpEventQueue();
    expect(timers.delays, [const Duration(milliseconds: 50)]);
    rig.send(_request(2, ['slow']));
    await slowEntered.future;
    expect(timers.started.single.cancelled, isTrue);
    timers.endLast();
    expect(idleSteps, 0, reason: 'a request came before the delay ran out');
    release.complete();
    await rig.waitForAnswers(2);
    await pumpEventQueue();
    expect(timers.started, hasLength(2), reason: 'a delay after the answer');
    expect(timers.started.last.cancelled, isFalse);
    timers.endLast();
    expect(idleSteps, 1, reason: 'one step after the last answer');
    await pumpEventQueue();
    expect(
      timers.started,
      hasLength(2),
      reason: 'no second step without a new request',
    );
    await rig.finish();
  });

  test(
    'in a sandbox serveWorker uses sentAfter rather than the clock',
    () async {
      final fixed = DateTime.utc(2020, 6, 2);
      final arrivals = <DateTime>[];
      final _Rig rig = _createRig(
        (_, _, DateTime arrival) async {
          arrivals.add(arrival);
          return (exitCode: 0, output: '');
        },
        sandbox: WorkerSandbox.atTime(fixed),
        clockOffset: const Duration(hours: 1),
      );
      rig.send(_request(1, ['first']));
      await rig.finish();
      expect(arrivals, [fixed]);
    },
  );

  test('a request sent during the idle step came at its begin', () async {
    final arrivals = <DateTime>[];
    final clock = _Clock();
    final timers = _Timers();
    DateTime? idleFrom;
    late final _Rig rig;
    rig = _createRig(
      (_, _, DateTime arrival) async {
        arrivals.add(arrival);
        return (exitCode: 0, output: '');
      },
      started: clock.now(),
      sandbox: _noSandbox,
      idleDelay: const Duration(milliseconds: 50),
      clock: clock,
      timers: timers,
      onIdle: () {
        idleFrom = clock.now();
        rig.send(_request(2, ['sent while idle']));
        // The step holds the program up: the request is seen only after it.
        clock.pass(100);
      },
    );
    rig.send(_request(1, ['first']));
    await rig.waitForAnswers(1);
    await pumpEventQueue();
    clock.pass(50);
    timers.endLast();
    await rig.waitForAnswers(2);
    await rig.finish();
    expect(arrivals, hasLength(2));
    expect(arrivals.last, idleFrom);
  });

  test('compactHeap runs where the runtime exports the VM function', () {
    final void Function()? compact = lookUpHeapCompaction(
      DynamicLibrary.executable(),
    );
    if (Platform.isLinux || Platform.isMacOS) {
      expect(compact, isNotNull, reason: 'dart exports $notifyDestroyedSymbol');
    }
    compactHeap();
    compactHeap(report: true);
  });

  test('a heap more than a tenth in swap is not compacted', () {
    String status(int rssKb, int swapKb) =>
        'Name:\tdartaotruntime\nVmPeak:\t 9000000 kB\n'
        'VmRSS:\t  $rssKb kB\nRssAnon:\t  $rssKb kB\nVmSwap:\t  $swapKb kB\n';
    expect(swappedOut(status(400000, 0)), isFalse);
    expect(swappedOut(status(360000, 40000)), isFalse);
    expect(swappedOut(status(359600, 40400)), isTrue);
    expect(swappedOut(status(100000, 300000)), isTrue);
    expect(swappedOut('VmRSS:\t  1000 kB\n'), isFalse);
    expect(swappedOut(''), isFalse);
  });

  test('a runtime without the export gives no compaction and no error', () {
    expect(
      lookUpHeapCompaction(
        DynamicLibrary.executable(),
        'Dart_NoSuchExport_rules_dart_test',
      ),
      isNull,
    );
  });
}

void _registerMultiplexInMemoryTests() {
  test('two interleaved requests are answered with their own ids', () async {
    final slow = Completer<void>();
    final started = <String>[];
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      final String name = _argumentOf(frame);
      started.add(name);
      if (name == 'slow') await slow.future;
      return (exitCode: name == 'slow' ? 3 : 0, output: 'out-$name');
    });
    rig.send(_request(11, ['slow']));
    rig.send(_request(22, ['fast']));
    await rig.waitForAnswers(1);
    slow.complete();
    final List<_Answer> answers = await rig.finish();
    expect(started, ['slow', 'fast'], reason: 'both ran before either ended');
    expect(answers.map((a) => a.requestId), [22, 11]);
    expect(answers[0].output, 'out-fast');
    expect(answers[0].exitCode, 0);
    expect(answers[1].output, 'out-slow');
    expect(answers[1].exitCode, 3);
    expect(answers.any((a) => a.cancelled), isFalse);
  });

  test('request id 0 and a throwing handler are still answered', () async {
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      if (_argumentOf(frame) == 'boom') throw StateError('boom');
      return (exitCode: 0, output: '');
    });
    rig.send(_request(0, ['ok']));
    rig.send(_request(9, ['boom']));
    final List<_Answer> answers = await rig.finish();
    final _Answer boom = answers.singleWhere((a) => a.requestId == 9);
    expect(boom.exitCode, 1);
    expect(boom.output, contains('boom'));
    final _Answer ok = answers.singleWhere((a) => a.requestId == 0);
    expect(ok.exitCode, 0);
    expect(ok.cancelled, isFalse);
  });
}

void _registerBadFrameInMemoryTests() {
  test('a truncated varint is answered, a running request kept', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      entered.complete();
      await release.future;
      return (exitCode: 0, output: 'out-${_argumentOf(frame)}');
    });
    rig.send(_request(11, ['slow']));
    await entered.future;
    rig.send(_framedPayload([0x18, 0x07, 0x18, 0x80]));
    await rig.waitForAnswers(1);
    release.complete();
    final List<_Answer> answers = await rig.finish();
    expect(answers, hasLength(2));
    final _Answer bad = answers.first;
    expect(bad.requestId, 7, reason: 'the id read before the failure');
    expect(bad.exitCode, 1);
    expect(bad.output, contains('malformed WorkRequest'));
    expect(bad.output, contains('4 bytes'));
    expect(bad.output, contains('truncated varint'));
    final _Answer good = answers.last;
    expect(good.requestId, 11);
    expect(good.exitCode, 0);
    expect(good.output, 'out-slow');
  });

  test('a payload cut off at its first varint answers request id 0', () async {
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      return (exitCode: 0, output: '');
    });
    rig.send(_framedPayload([0x18, 0x80]));
    final List<_Answer> answers = await rig.finish();
    expect(answers.single.requestId, 0);
    expect(answers.single.exitCode, 1);
    expect(answers.single.output, contains('2 bytes'));
  });

  test('an unsupported wire type is answered with exit code 1', () async {
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      return (exitCode: 0, output: '');
    });
    rig.send(_framedPayload([0x18, 0x09, 0x0b]));
    final List<_Answer> answers = await rig.finish();
    expect(answers.single.requestId, 9);
    expect(answers.single.exitCode, 1);
    expect(answers.single.output, contains('malformed WorkRequest'));
    expect(answers.single.output, contains('unsupported wire type'));
  });

  test('a valid request after a bad frame is served and serve ends', () async {
    final _Rig rig = _createRig((Uint8List frame, _, _) async {
      return (exitCode: 0, output: 'out-${_argumentOf(frame)}');
    }, maxConcurrent: 1);
    rig.send(_framedPayload([0x18, 0x80]));
    rig.send(_request(5, ['after']));
    final List<_Answer> answers = await rig.finish();
    expect(answers.map((a) => a.requestId), unorderedEquals([0, 5]));
    expect(answers.singleWhere((a) => a.requestId == 5).output, 'out-after');
    expect(answers.singleWhere((a) => a.requestId == 0).exitCode, 1);
  });
}

void _registerCancelInMemoryTests() {
  test('a cancelled running request is answered as cancelled once', () async {
    final entered = Completer<void>();
    final never = Completer<void>();
    final _Rig rig = _createRig((
      Uint8List frame,
      Future<void> cancelled,
      _,
    ) async {
      entered.complete();
      await Future.any([never.future, cancelled]);
      return (exitCode: 0, output: 'late');
    });
    rig.send(_request(5, ['stuck']));
    await entered.future;
    rig.send(_request(5, const [], cancel: true));
    await rig.waitForAnswers(1);
    never.complete();
    final List<_Answer> answers = await rig.finish();
    expect(answers, hasLength(1));
    expect(answers.single.requestId, 5);
    expect(answers.single.cancelled, isTrue);
    expect(answers.single.output, isEmpty);
  });

  test(
    'a cancelled request keeps its slot until its handler returns',
    () async {
      final firstEntered = Completer<void>();
      final release = Completer<void>();
      final ran = <String>[];
      var running = 0;
      var mostAtOnce = 0;
      final _Rig rig = _createRig(maxConcurrent: 1, (
        Uint8List frame,
        _,
        _,
      ) async {
        final String name = _argumentOf(frame);
        ran.add(name);
        running++;
        if (running > mostAtOnce) mostAtOnce = running;
        // A handler that does not stop on cancel, as the module compiler's.
        if (name == 'first') {
          firstEntered.complete();
          await release.future;
        }
        running--;
        return (exitCode: 0, output: name);
      });
      rig.send(_request(1, ['first']));
      await firstEntered.future;
      rig.send(_request(1, const [], cancel: true));
      await rig.waitForAnswers(1);
      rig.send(_request(2, ['second']));
      await pumpEventQueue();
      expect(ran, ['first']);
      release.complete();
      final List<_Answer> answers = await rig.finish();
      expect(ran, ['first', 'second']);
      expect(mostAtOnce, 1);
      expect(answers.map((a) => (a.requestId, a.cancelled)), [
        (1, true),
        (2, false),
      ]);
    },
  );

  test('a request that waited behind others came when they began', () async {
    final clock = _Clock();
    final DateTime started = clock.now();
    clock.pass(1000);
    final arrivals = <String, DateTime>{};
    final begun = <String, DateTime>{};
    final _Rig rig = _createRig(
      maxConcurrent: 1,
      started: started,
      sandbox: _noSandbox,
      clock: clock,
      (Uint8List frame, _, DateTime arrival) async {
        final String name = _argumentOf(frame);
        arrivals[name] = arrival;
        begun[name] = clock.now();
        // Nothing is read meanwhile, as in a compile or a link.
        clock.pass(60);
        return (exitCode: 0, output: name);
      },
    );
    rig.send(_request(1, ['first']));
    await rig.waitForAnswers(1);
    await pumpEventQueue();
    clock.pass(100);
    rig
      ..send(_request(2, ['second']))
      ..send(_request(3, ['third']))
      ..send(_request(4, ['fourth']));
    await rig.finish();
    expect(arrivals['first'], started);
    expect(arrivals['second']!.isAfter(begun['first']!), isTrue);
    for (final name in ['second', 'third', 'fourth']) {
      expect(arrivals[name], begun['second'], reason: name);
    }
  });

  test('a cancelled queued request never runs', () async {
    final firstEntered = Completer<void>();
    final release = Completer<void>();
    final ran = <String>[];
    final _Rig rig = _createRig(maxConcurrent: 1, (
      Uint8List frame,
      _,
      _,
    ) async {
      final String name = _argumentOf(frame);
      ran.add(name);
      if (name == 'first') {
        firstEntered.complete();
        await release.future;
      }
      return (exitCode: 0, output: name);
    });
    rig.send(_request(1, ['first']));
    rig.send(_request(2, ['queued']));
    await firstEntered.future;
    rig.send(_request(2, const [], cancel: true));
    await rig.waitForAnswers(1);
    release.complete();
    final List<_Answer> answers = await rig.finish();
    expect(ran, ['first']);
    expect(answers.map((a) => (a.requestId, a.cancelled)), [
      (2, true),
      (1, false),
    ]);
  });
}
