/// The paired instruction gate: every flow measured in two checkouts, base and
/// head, on one host in alternating order, and a verdict on the paired
/// instruction ratios (using the measured spread of the rounds, never a fixed
/// guess) and on the actions that ran.
library;

import 'dart:math' as math;

import 'flow.dart';
import 'host.dart';
import 'insn.dart';
import 'ledger.dart';
import 'stats.dart';

/// The fewest pairs a verdict is given on.
const minPairs = 10;

/// The instruction counts (or timing samples, for compatibility) of one pass
/// over a flow, run i of both sides in pair i.
final class PairTiming {
  /// A pass with the runs of [base] and [head].
  PairTiming(this.base, this.head) : ratios = pairedRatios(base, head);

  /// The base runs.
  final List<double> base;

  /// The head runs.
  final List<double> head;

  /// `head[i] / base[i]`.
  final List<double> ratios;

  /// Pairs in which head was higher (more instructions).
  int get slower => ratios.where((r) => r > 1).length;

  /// The median ratio (`double.nan` when [ratios] is empty).
  double get ratio => ratios.isEmpty ? double.nan : medianOf(ratios);

  /// The relative spread of the BASE side alone (`robustSigma(base) / median(base)`).
  double get baseSpread {
    if (base.length < 2) return 0;
    final med = medianOf(base);
    return med <= 0 ? 0 : robustSigma(base) / med;
  }

  /// The ratio limit: `1 + max(0.01, 3 * baseSpread)`.
  double get limit => 1.0 + math.max(0.01, 3.0 * baseSpread);

  /// Backward-compatible alias for [baseSpread] scaled to 3 sigmas.
  double get spread => math.max(0.01, 3.0 * baseSpread);

  /// Whether every paired round is worse by more than 2%.
  bool get allWorse2Pct => ratios.isNotEmpty && ratios.every((r) => r > 1.02);

  /// Red when the median ratio is above `1 + max(1%, 3 * baseSpread)` (in at
  /// least 90% of pairs) or when all rounds are worse by more than 2%.
  bool get red =>
      ratios.isNotEmpty &&
      ((slower * 10 >= ratios.length * 9 && ratio > limit) || allWorse2Pct);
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
    this.notCountedReason,
    this.baseInsnByRole = const [],
    this.headInsnByRole = const [],
    this.baseUnreadRoles = const {},
    this.headUnreadRoles = const {},
    this.baseUnreadByRun = const [],
    this.headUnreadByRun = const [],
    this.wallAttempts = const [],
  });

  /// The flow.
  final String id;

  /// Instruction passes (first pass, and second pass when the first was red).
  /// Empty when instructions were not counted.
  final List<PairTiming> attempts;

  /// Informational wall-time passes (never used for the verdict).
  final List<PairTiming> wallAttempts;

  /// What ran in each base run of every pass.
  final List<Map<String, int>> baseMnemonics;

  /// What ran in each head run of every pass.
  final List<Map<String, int>> headMnemonics;

  /// Per-run instruction breakdown by role for base.
  final List<Map<String, int>> baseInsnByRole;

  /// Per-run instruction breakdown by role for head.
  final List<Map<String, int>> headInsnByRole;

  /// Unread roles recorded for base.
  final Map<String, String> baseUnreadRoles;

  /// Unread roles recorded for head.
  final Map<String, String> headUnreadRoles;

  /// Per-run unread roles recorded for base.
  final List<Map<String, String>> baseUnreadByRun;

  /// Per-run unread roles recorded for head.
  final List<Map<String, String>> headUnreadByRun;

  /// Why the flow could not be measured, or null.
  final String? error;

  /// Why instructions could not be counted, or null when counted.
  final String? notCountedReason;

  /// Whether instruction counts were collected for both sides.
  bool get instructionsCounted =>
      error == null && notCountedReason == null && attempts.isNotEmpty;

  /// The count regressions.
  List<String> get counts => countRegressions(baseMnemonics, headMnemonics);

  /// Whether both instruction passes were slower beyond their measured spread.
  bool get slow =>
      instructionsCounted &&
      attempts.length == 2 &&
      attempts.every((a) => a.red);

  /// Whether the flow fails the gate (judged only by instructions and action counts).
  bool get red => error == null && (slow || counts.isNotEmpty);

  /// `ERROR`, `NOT COUNTED` (when no action regression), `RED`, or `PASS`.
  String get verdict => error != null
      ? 'ERROR'
      : red
      ? 'RED'
      : !instructionsCounted
      ? 'NOT COUNTED'
      : 'PASS';

  /// The result in one line.
  String get line => [
    '$verdict $id:',
    ?error,
    if (notCountedReason != null)
      'instructions not counted ($notCountedReason);',
    for (final a in attempts)
      'median ratio ${a.ratio.toStringAsFixed(3)} '
          '(limit ${a.limit.toStringAsFixed(3)}, spread ${(a.spread * 100).toStringAsFixed(2)}%), '
          'head higher in ${a.slower} of ${a.ratios.length};',
    ...counts,
  ].join(' ');
}

/// One side of a flow while it is measured.
final class _Side {
  _Side(this.flow, this.ctx);

  final Flow flow;
  final Ctx ctx;
  final mnemonics = <Map<String, int>>[];
  final insnByRole = <Map<String, int>>[];
  final unreadByRun = <Map<String, String>>[];
  final unreadRoles = <String, String>{};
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

Map<String, int> _rolesOf(Measured m) {
  final raw = m.extra['instructions_by_role'];
  if (raw is! Map) return const {};
  return {
    for (final e in raw.entries)
      if (e.value is num) '${e.key}': (e.value as num).toInt(),
  };
}

/// Measures [base] in [baseCtx] and [head] in [headCtx], the same flow on two
/// checkouts, in [pairs] pairs whose order alternates, and once more when head
/// used more instructions than allowed by the measured spread. Both runs of a
/// pair make the same edit. A pair in which a warm side lost a worker is
/// measured again.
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
  final wallAttempts = <PairTiming>[];
  String? error;
  String? notCountedReason;
  try {
    for (final s in sides) {
      await s.setUp();
    }
    final slots = armSlots(2, pairs);
    var number = math.max(baseCtx.fresh(), headCtx.fresh());
    var discarded = 0;
    do {
      final insnRuns = [<double>[], <double>[]];
      final wallRuns = [<double>[], <double>[]];
      while (wallRuns.first.length < pairs) {
        final pair = wallRuns.first.length;
        number += 100;
        final measured = <int, Measured>{};
        var lost = false;
        for (final (side, _) in slots.sublist(2 * pair, 2 * pair + 2)) {
          final s = sides[side];
          s.ctx.numberEditsFrom(number);
          await s.flow.prepare(s.ctx, pair);
          final m = measured[side] = await s.flow.measure(s.ctx, pair);
          lost = s.lostWorkers() || lost;
          final insn = InsnSummary.fromExtra(m.extra);
          say?.call(
            '  pass ${wallAttempts.length + 1} pair ${pair + 1}/$pairs '
            '${side == 0 ? 'base' : 'head'}: ${insn.display} '
            '(${m.value.toStringAsFixed(3)} s)',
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
          final m = measured[side]!;
          wallRuns[side].add(round3(m.value));
          final insn = InsnSummary.fromExtra(m.extra);
          if (insn.counted && insn.total != null) {
            insnRuns[side].add(insn.total!.toDouble());
            s.insnByRole.add(_rolesOf(m));
            s.unreadByRun.add(Map.unmodifiable(insn.unreadRoles));
            s.unreadRoles.addAll(insn.unreadRoles);
          } else {
            notCountedReason ??= insn.reason ?? 'not available';
          }
          s.mnemonics.add(m.mnemonics);
        }
      }
      wallAttempts.add(PairTiming(wallRuns[0], wallRuns[1]));
      if (notCountedReason == null &&
          insnRuns[0].length == pairs &&
          insnRuns[1].length == pairs) {
        attempts.add(PairTiming(insnRuns[0], insnRuns[1]));
      }
    } while (notCountedReason == null &&
        attempts.length < 2 &&
        attempts.isNotEmpty &&
        attempts.last.red);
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
    attempts: notCountedReason == null ? attempts : const [],
    wallAttempts: wallAttempts,
    baseMnemonics: sides[0].mnemonics,
    headMnemonics: sides[1].mnemonics,
    baseInsnByRole: sides[0].insnByRole,
    headInsnByRole: sides[1].insnByRole,
    baseUnreadRoles: Map.unmodifiable(sides[0].unreadRoles),
    headUnreadRoles: Map.unmodifiable(sides[1].unreadRoles),
    baseUnreadByRun: sides[0].unreadByRun,
    headUnreadByRun: sides[1].unreadByRun,
    error: error,
    notCountedReason: notCountedReason,
  );
}

Map<String, String> _mergeUnread(
  List<Map<String, String>> perRun,
  Map<String, String> fallback,
) {
  if (perRun.isEmpty) return fallback;
  final out = <String, String>{};
  for (final m in perRun) {
    for (final e in m.entries) {
      out.putIfAbsent(e.key, () => e.value);
    }
  }
  return out;
}

/// The ledger rows of [result]: one per side and pass, the side as the arm.
List<Row> pairRows(PairResult result, Flow flow, Ctx base, Ctx head) {
  final passes = result.instructionsCounted
      ? result.attempts
      : result.wallAttempts;
  final unit = result.instructionsCounted ? 'instructions' : flow.unit;
  var offset = 0;
  return [
    for (final (pass, timing) in passes.indexed)
      ...() {
        final len = timing.base.length;
        final start = offset;
        offset += len;
        List<Map<String, int>> sliceRoles(List<Map<String, int>> all) =>
            all.length >= start + len
            ? all.sublist(start, start + len)
            : const [];
        List<Map<String, String>> sliceUnread(List<Map<String, String>> all) =>
            all.length >= start + len
            ? all.sublist(start, start + len)
            : const [];
        return [
          for (final (arm, ctx, runs, mnemonics, roles, unread) in [
            (
              'base',
              base,
              timing.base,
              result.baseMnemonics,
              sliceRoles(result.baseInsnByRole),
              _mergeUnread(
                sliceUnread(result.baseUnreadByRun),
                result.baseUnreadRoles,
              ),
            ),
            (
              'head',
              head,
              timing.head,
              result.headMnemonics,
              sliceRoles(result.headInsnByRole),
              _mergeUnread(
                sliceUnread(result.headUnreadByRun),
                result.headUnreadRoles,
              ),
            ),
          ])
            Row(
              date: nowIso(),
              tool: flow.tool,
              sdk: ctx.sdk,
              corpus: flow.corpus,
              flow: flow.flow,
              state: flow.state,
              id: flow.id,
              unit: unit,
              runs: runs,
              notes: '${flow.describe(ctx)}; paired run, pass ${pass + 1}',
              mnemonics: maxCounts(mnemonics),
              extra: {
                if (!result.instructionsCounted)
                  'instructions_status': 'not counted',
                if (result.notCountedReason != null)
                  'instructions_reason': result.notCountedReason,
                if (result.instructionsCounted)
                  'instructions_status': 'counted',
                if (result.instructionsCounted)
                  'instructions': runs.map((v) => v.round()).toList(),
                if (roles.isNotEmpty) 'instructions_by_role': roles,
                if (unread.isNotEmpty) 'instructions_unread_roles': unread,
              },
              commit: ctx.commit,
              arm: arm,
            ),
        ];
      }(),
  ];
}

String _runs(List<double> runs, {bool integer = false}) {
  final s = Summary(runs);
  String f(double v) => integer ? formatInsn(v.round()) : v.toStringAsFixed(3);
  final pct = s.median == 0 ? 0 : (s.max - s.min) / s.median * 100;
  return '${f(s.median)} (${f(s.min)}-${f(s.max)}, ${pct.toStringAsFixed(0)}%)';
}

Map<String, int> _medianRoles(List<Map<String, int>> runs) {
  final keys = {for (final m in runs) ...m.keys};
  final out = <String, int>{};
  for (final k in keys) {
    final vals = [for (final m in runs) (m[k] ?? 0).toDouble()];
    final med = medianOf(vals).round();
    if (med > 0) out[k] = med;
  }
  final sorted = out.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return {for (final e in sorted) e.key: e.value};
}

/// The report of [results] as markdown: instructions first (with the limit
/// derived from the measured spread of the rounds), wall time last as
/// informational only.
String pairReport(List<PairResult> results, {String? base, String? head}) {
  final md = StringBuffer()
    ..writeln('## Paired instruction gate (report only)')
    ..writeln()
    ..writeln('Base `${base ?? '?'}`, head `${head ?? '?'}`.')
    ..writeln(
      'Judged by retired user-space instructions only (never wall time). '
      'Red: median ratio above `1 + max(1%, 3 * robustSigma(base) / median(base))` '
      'in at least 90% of pairs, or all rounds worse by more than 2%, in two '
      'passes, or a new or higher action count. Values are '
      'median (min-max, range over median).',
    )
    ..writeln()
    ..writeln(
      '| flow | pass | base (instructions) | head (instructions) | '
      'median ratio | spread | limit | head higher |',
    )
    ..writeln('|---|---|---|---|---|---|---|---|');
  for (final r in results) {
    if (!r.instructionsCounted && r.error == null) {
      md.writeln('| ${r.id} | - | not counted | not counted | - | - | - | - |');
      continue;
    }
    for (final (i, a) in r.attempts.indexed) {
      md.writeln(
        '| ${r.id} | ${i + 1} | ${_runs(a.base, integer: true)} | '
        '${_runs(a.head, integer: true)} | ${a.ratio.toStringAsFixed(3)} | '
        '${(a.spread * 100).toStringAsFixed(2)}% | '
        '${a.limit.toStringAsFixed(3)} | '
        '${a.slower} of ${a.ratios.length} |',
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
    if (!r.instructionsCounted) {
      md.writeln(
        '- instructions: not counted (${r.notCountedReason ?? 'not available'})',
      );
    } else {
      for (final (i, a) in r.attempts.indexed) {
        md.writeln(
          '- pass ${i + 1} ratios: '
          '${a.ratios.map((v) => v.toStringAsFixed(3)).join(' ')} '
          '(spread ${(a.spread * 100).toStringAsFixed(2)}%, '
          'limit ${a.limit.toStringAsFixed(3)})',
        );
      }
      final lastLen = r.attempts.last.base.length;
      final lastStart = r.attempts.length > 1
          ? r.attempts
                .sublist(0, r.attempts.length - 1)
                .fold(0, (a, p) => a + p.base.length)
          : 0;
      List<T> lastSlice<T>(List<T> all) => all.length >= lastStart + lastLen
          ? all.sublist(lastStart, lastStart + lastLen)
          : all;
      final baseUnread = _mergeUnread(
        lastSlice(r.baseUnreadByRun),
        r.baseUnreadRoles,
      );
      final headUnread = _mergeUnread(
        lastSlice(r.headUnreadByRun),
        r.headUnreadRoles,
      );
      final baseRoles = _medianRoles(lastSlice(r.baseInsnByRole))
        ..removeWhere((k, _) => baseUnread.containsKey(k));
      final headRoles = _medianRoles(lastSlice(r.headInsnByRole))
        ..removeWhere((k, _) => headUnread.containsKey(k));
      String roleLine(
        String label,
        Map<String, int> roles,
        double totalMed,
        Map<String, String> unread,
      ) {
        final parts = [
          for (final e in roles.entries) '${e.key} ${formatInsn(e.value)}',
        ];
        final sum = roles.values.fold<int>(0, (a, b) => a + b);
        final cov = roles.isNotEmpty && totalMed > 0
            ? ' (roles cover ${(sum * 100.0 / totalMed).toStringAsFixed(0)} %)'
            : '';
        final ur = unread.isNotEmpty
            ? '; unread: ${unread.entries.map((e) => '${e.key} (${e.value})').join(', ')}'
            : '';
        return '- instructions by role, $label: '
            '${parts.isEmpty ? '-' : parts.join(', ')}$cov$ur';
      }

      if (baseRoles.isNotEmpty ||
          headRoles.isNotEmpty ||
          baseUnread.isNotEmpty ||
          headUnread.isNotEmpty) {
        final baseMed = medianOf(r.attempts.last.base);
        final headMed = medianOf(r.attempts.last.head);
        md
          ..writeln(roleLine('base', baseRoles, baseMed, baseUnread))
          ..writeln(roleLine('head', headRoles, headMed, headUnread));
      }
    }
    md.writeln(
      '- actions, base: ${maxCounts(r.baseMnemonics)}, '
      'head: ${maxCounts(r.headMnemonics)}',
    );
    for (final c in r.counts) {
      md.writeln('- $c');
    }
    for (final (i, w) in r.wallAttempts.indexed) {
      md.writeln(
        '- wall time (informational only), pass ${i + 1}: '
        'base ${_runs(w.base)} s, head ${_runs(w.head)} s',
      );
    }
  }
  return md.toString();
}
