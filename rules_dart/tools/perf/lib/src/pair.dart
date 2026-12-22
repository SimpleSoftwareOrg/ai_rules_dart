/// The paired speed gate: every flow measured in two checkouts, base and head,
/// on one host in alternating order, and a verdict on the paired ratios and on
/// the actions that ran.
library;

import 'dart:math' as math;

import 'flow.dart';
import 'host.dart';
import 'ledger.dart';
import 'stats.dart';

/// The fewest pairs a verdict is given on.
const minPairs = 10;

/// The median head/base ratio above which a slower head is red.
const slowRatio = 1.10;

/// The timed runs of one pass over a flow, run i of both sides in pair i.
final class PairTiming {
  /// A pass with the runs of [base] and [head].
  PairTiming(this.base, this.head) : ratios = pairedRatios(base, head);

  /// The base runs.
  final List<double> base;

  /// The head runs.
  final List<double> head;

  /// `head[i] / base[i]`.
  final List<double> ratios;

  /// Pairs in which head was slower.
  int get slower => ratios.where((r) => r > 1).length;

  /// The median ratio.
  double get ratio => medianOf(ratios);

  /// Whether head is slower in at least 90% of the pairs and by more than
  /// [slowRatio] in the median.
  bool get red => slower * 10 >= ratios.length * 9 && ratio > slowRatio;
}

/// The mnemonics head ran that base did not, or ran more often than base, each
/// side taken at its largest count over [base] and [head] runs.
List<String> countRegressions(
  List<Map<String, int>> base,
  List<Map<String, int>> head,
) {
  final b = maxCounts(base);
  return [
    for (final MapEntry(key: name, value: n) in maxCounts(head).entries)
      if (!b.containsKey(name))
        'new mnemonic $name ($n)'
      else if (n > b[name]!)
        '$name actions: $n, base ran ${b[name]}',
  ];
}

/// The largest count of each mnemonic over [runs], cache hits left out.
Map<String, int> maxCounts(List<Map<String, int>> runs) {
  final out = <String, int>{};
  for (final run in runs) {
    for (final MapEntry(key: name, value: n) in run.entries) {
      if (name.endsWith(' (cached)')) continue;
      out[name] = math.max(out[name] ?? 0, n);
    }
  }
  return Map.fromEntries(
    out.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
  );
}

/// What the paired runs of one flow showed.
final class PairResult {
  /// The result of flow [id].
  PairResult(
    this.id, {
    this.attempts = const [],
    this.baseMnemonics = const [],
    this.headMnemonics = const [],
    this.error,
  });

  /// The flow.
  final String id;

  /// The first pass, and the second one when the first was slower.
  final List<PairTiming> attempts;

  /// What ran in each base run of every pass.
  final List<Map<String, int>> baseMnemonics;

  /// What ran in each head run of every pass.
  final List<Map<String, int>> headMnemonics;

  /// Why the flow could not be measured, or null.
  final String? error;

  /// The count regressions.
  List<String> get counts => countRegressions(baseMnemonics, headMnemonics);

  /// Whether both passes were slower.
  bool get slow => attempts.length == 2 && attempts.every((a) => a.red);

  /// Whether the flow fails the gate.
  bool get red => error == null && (slow || counts.isNotEmpty);

  /// `RED`, `PASS` or `ERROR`.
  String get verdict => error != null
      ? 'ERROR'
      : red
      ? 'RED'
      : 'PASS';

  /// The result in one line.
  String get line => [
    '$verdict $id:',
    ?error,
    for (final a in attempts)
      'median ratio ${a.ratio.toStringAsFixed(3)}, head slower in '
          '${a.slower} of ${a.ratios.length};',
    ...counts,
  ].join(' ');
}

/// One side of a flow while it is measured.
final class _Side {
  _Side(this.flow, this.ctx);

  final Flow flow;
  final Ctx ctx;
  final mnemonics = <Map<String, int>>[];
  String? _outputBase;
  var _killed = 0;

  Future<void> setUp() async {
    await flow.setUp(ctx);
    if (!flow.warm) return;
    _outputBase = await flow.server?.outputBase();
    if (_outputBase case final ob?) _killed = killedUnknown(ob);
  }

  /// Whether a warm flow lost a worker since the last call.
  bool lostWorkers() {
    final ob = _outputBase;
    if (ob == null) return false;
    final now = killedUnknown(ob);
    final grew = now > _killed;
    _killed = now;
    return grew && ctx.options['ignore_killed_unknown'] != 'true';
  }
}

/// Measures [base] in [baseCtx] and [head] in [headCtx], the same flow on two
/// checkouts, in [pairs] pairs whose order alternates, and once more when head
/// was slower. Both runs of a pair make the same edit. A pair in which a warm
/// side lost a worker is measured again.
Future<PairResult> measurePair({
  required Flow base,
  required Flow head,
  required Ctx baseCtx,
  required Ctx headCtx,
  required int pairs,
  void Function(String)? say,
}) async {
  final sides = [_Side(base, baseCtx), _Side(head, headCtx)];
  final attempts = <PairTiming>[];
  String? error;
  try {
    for (final s in sides) {
      await s.setUp();
    }
    final slots = armSlots(2, pairs);
    var number = math.max(baseCtx.fresh(), headCtx.fresh());
    var discarded = 0;
    do {
      final runs = [<double>[], <double>[]];
      while (runs.first.length < pairs) {
        final pair = runs.first.length;
        number += 100;
        final measured = <int, Measured>{};
        var lost = false;
        for (final (side, _) in slots.sublist(2 * pair, 2 * pair + 2)) {
          final s = sides[side];
          s.ctx.numberEditsFrom(number);
          await s.flow.prepare(s.ctx, pair);
          final m = measured[side] = await s.flow.measure(s.ctx, pair);
          lost = s.lostWorkers() || lost;
          say?.call(
            '  pass ${attempts.length + 1} pair ${pair + 1}/$pairs '
            '${side == 0 ? 'base' : 'head'}: ${m.value.toStringAsFixed(3)} s',
          );
        }
        if (lost) {
          say?.call('  pair ${pair + 1} discarded: a warm worker was lost');
          if (++discarded > maxDiscarded) {
            throw StateError(
              'more than $maxDiscarded pairs lost their warm workers',
            );
          }
          continue;
        }
        for (final (side, s) in sides.indexed) {
          runs[side].add(round3(measured[side]!.value));
          s.mnemonics.add(measured[side]!.mnemonics);
        }
      }
      attempts.add(PairTiming(runs[0], runs[1]));
    } while (attempts.length < 2 && attempts.last.red);
  } on Object catch (e) {
    error = '$e';
  } finally {
    for (final s in sides) {
      try {
        await s.flow.tearDown(s.ctx);
      } on Object catch (e) {
        error ??= 'tear-down failed: $e';
      }
    }
  }
  return PairResult(
    base.id,
    attempts: attempts,
    baseMnemonics: sides[0].mnemonics,
    headMnemonics: sides[1].mnemonics,
    error: error,
  );
}

/// The ledger rows of [result]: one per side and pass, the side as the arm.
List<Row> pairRows(PairResult result, Flow flow, Ctx base, Ctx head) => [
  for (final (pass, timing) in result.attempts.indexed)
    for (final (arm, ctx, runs, mnemonics) in [
      ('base', base, timing.base, result.baseMnemonics),
      ('head', head, timing.head, result.headMnemonics),
    ])
      Row(
        date: nowIso(),
        tool: flow.tool,
        sdk: ctx.sdk,
        corpus: flow.corpus,
        flow: flow.flow,
        state: flow.state,
        id: flow.id,
        unit: flow.unit,
        runs: runs,
        notes: '${flow.describe(ctx)}; paired run, pass ${pass + 1}',
        mnemonics: maxCounts(mnemonics),
        commit: ctx.commit,
        arm: arm,
      ),
];

String _runs(List<double> runs) {
  final s = Summary(runs);
  return '${s.median.toStringAsFixed(3)} '
      '(${s.min.toStringAsFixed(3)}-${s.max.toStringAsFixed(3)}, '
      '${((s.max - s.min) / s.median * 100).toStringAsFixed(0)}%)';
}

/// The report of [results] as markdown.
String pairReport(List<PairResult> results, {String? base, String? head}) {
  final md = StringBuffer()
    ..writeln('## Paired speed gate (report only)')
    ..writeln()
    ..writeln('Base `${base ?? '?'}`, head `${head ?? '?'}`.')
    ..writeln(
      'Red: head slower in at least 90% of the pairs and a median ratio over '
      '${slowRatio.toStringAsFixed(2)} in two passes, or a new or higher '
      'action count. Times are median seconds (range, range over median).',
    )
    ..writeln()
    ..writeln('| flow | pass | base | head | median ratio | head slower |')
    ..writeln('|---|---|---|---|---|---|');
  for (final r in results) {
    for (final (i, a) in r.attempts.indexed) {
      md.writeln(
        '| ${r.id} | ${i + 1} | ${_runs(a.base)} | ${_runs(a.head)} | '
        '${a.ratio.toStringAsFixed(3)} | ${a.slower} of ${a.ratios.length} |',
      );
    }
  }
  for (final r in results) {
    md
      ..writeln()
      ..writeln('### ${r.verdict} ${r.id}')
      ..writeln();
    if (r.error case final error?) {
      md.writeln('```\n$error\n```');
      continue;
    }
    for (final (i, a) in r.attempts.indexed) {
      md.writeln(
        '- pass ${i + 1} ratios: '
        '${a.ratios.map((v) => v.toStringAsFixed(3)).join(' ')}',
      );
    }
    md.writeln(
      '- actions, base: ${maxCounts(r.baseMnemonics)}, '
      'head: ${maxCounts(r.headMnemonics)}',
    );
    for (final c in r.counts) {
      md.writeln('- $c');
    }
  }
  return md.toString();
}
