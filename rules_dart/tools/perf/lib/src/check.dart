/// The regression check of the merge gate: each flow against its baseline
/// row, failing on a slower median or on an action of a new kind; and the
/// memory gate: each flow's memory figures against their budgets.
library;

import 'dart:math' as math;

import 'ledger.dart';

/// The verdict on one flow.
final class Verdict {
  /// A verdict on [id]; it passes when [failures] is empty.
  const Verdict(this.id, this.failures, this.summary);

  /// The flow.
  final String id;

  /// Why it fails.
  final List<String> failures;

  /// The figures compared.
  final String summary;

  /// Whether the flow passes.
  bool get pass => failures.isEmpty;
}

/// The latest usable baseline row of each flow id in [rows]: status `ok`
/// and not noisy (a noisy row is never a baseline).
Map<String, Row> baselines(List<Row> rows) => {
  for (final r in rows)
    if (r.status == 'ok' && !r.noisy && r.runs.isNotEmpty) r.id: r,
};

String _kind(String mnemonic) => mnemonic.endsWith(' (cached)')
    ? mnemonic.substring(0, mnemonic.length - ' (cached)'.length)
    : mnemonic;

/// Compares [current] rows with [baseline] rows. A timed flow fails when
/// its median is above the baseline's by more than [margin] (a fraction)
/// and by more than [floor] seconds; a count flow fails when its count
/// grows; any flow fails when an action mnemonic appears that the baseline
/// did not have, or when it has no usable baseline.
List<Verdict> compareRows(
  List<Row> current,
  List<Row> baseline, {
  double margin = 0.25,
  double floor = 0.05,
}) {
  final base = baselines(baseline);
  return [for (final r in current) _verdict(r, base[r.id], margin, floor)];
}

Verdict _verdict(Row r, Row? b, double margin, double floor) {
  final failures = <String>[];
  if (r.status != 'ok' || r.median == null) {
    return Verdict(r.id, ['the flow did not run: ${r.notes}'], '');
  }
  if (b == null) {
    return Verdict(r.id, [
      'no baseline row (status ok, not noisy) for ${r.id}',
    ], '');
  }
  final now = r.median!;
  final then = b.median!;
  final unit = r.unit;
  final summary =
      '$now $unit against $then $unit${r.noisy ? ' (this run is noisy)' : ''}';
  if (unit == 's') {
    if (now > then * (1 + margin) && now - then > floor) {
      failures.add(
        'slower: median $now s against $then s (more than ${(margin * 100).round()}% and ${floor}s)',
      );
    }
  } else if (now > then) {
    failures.add('more $unit: $now against $then');
  }
  final had = {for (final m in b.mnemonics.keys) _kind(m)};
  final added = {
    for (final m in r.mnemonics.keys)
      if (!had.contains(_kind(m))) _kind(m),
  };
  if (added.isNotEmpty) {
    failures.add(
      'new action mnemonics: ${(added.toList()..sort()).join(', ')}',
    );
  }
  return Verdict(r.id, failures, summary);
}

/// The totals the memory gate budgets, with `setup_` for the set-up build:
/// peak and steady (after the command) PSS of the server's process tree, the
/// server's used heap after a collection, and the server's own PSS at the end
/// of an idle sample (`IdleFlow`; only its rows have it).
const memoryTotals = [
  'peak_pss_mb',
  'steady_pss_mb',
  'server_heap_used_after_gc_mb',
  'idle_server_pss_mb',
];

/// Totals of a row that are reported but not budgeted: the server's RSS at the
/// end of an idle sample.
const reportedTotals = ['idle_server_rss_mb'];

/// Roles whose peak PSS is reported and counted in the totals, but not
/// budgeted on its own: the server (its heap after GC is budgeted, and its PSS
/// after an idle wait; right after a command its PSS follows the collector,
/// 650-1,200 MB over three runs of one commit), and the short-lived processes
/// that are not a worker pool.
const reportedRoles = {'bazel_server', 'dart_child', 'other'};

/// Whether the memory gate budgets figure [name] of [memoryFigures]: a total
/// or a worker pool's peak PSS (a role's steady PSS and the peak PSS of
/// [reportedRoles] are reported only).
bool budgeted(String name) {
  final n = name.startsWith('setup_') ? name.substring(6) : name;
  if (memoryTotals.contains(n)) return true;
  if (!n.startsWith('role.') || !n.endsWith('.peak_pss_mb')) return false;
  final role = n.substring(5, n.length - '.peak_pss_mb'.length);
  return !reportedRoles.contains(role);
}

/// The memory figures of [row] in MB by name, each the largest over the runs
/// that have it: [memoryTotals], [reportedTotals], `role.<role>.peak_pss_mb` and
/// `role.<role>.steady_pss_mb` for the timed runs, and the same with
/// `setup_` for the set-up build (run 0 only).
Map<String, double> memoryFigures(Row row) {
  final out = <String, double>{};
  void put(String name, Object? value) {
    if (value is! num) return;
    final v = value.toDouble();
    if (v > (out[name] ?? double.negativeInfinity)) out[name] = v;
  }

  List<Object?> perRun(Object? v) => v is List ? v : [v];
  for (final p in const ['', 'setup_']) {
    for (final t in [...memoryTotals, ...reportedTotals]) {
      for (final v in perRun(row.extra['$p$t'])) {
        put('$p$t', v);
      }
    }
    for (final roles in perRun(row.extra['${p}memory_by_role'])) {
      if (roles is! Map) continue;
      for (final e in roles.entries) {
        final m = e.value;
        if (m is! Map) continue;
        put('${p}role.${e.key}.peak_pss_mb', m['peak_pss_mb']);
        put('${p}role.${e.key}.steady_pss_mb', m['steady_pss_mb']);
      }
    }
  }
  return out;
}

/// The memory gate's reference figures of each flow, in MB, and how far a
/// figure may go over its reference: by [margin] (a fraction) and by at least
/// [floorMb], so a small role's noise does not fail the gate.
final class MemoryBudgets {
  /// Budgets of [flows] (flow id to figure name to MB).
  const MemoryBudgets({
    required this.flows,
    this.margin = 0.15,
    this.floorMb = 32,
    this.how = '',
  });

  /// Reads the form [toJson] writes.
  factory MemoryBudgets.fromJson(Map<String, Object?> j) => MemoryBudgets(
    margin: (j['margin'] as num? ?? 0.15).toDouble(),
    floorMb: (j['floor_mb'] as num? ?? 32).toDouble(),
    how: j['how'] as String? ?? '',
    flows: {
      for (final f in ((j['flows'] as Map?) ?? const {}).entries)
        f.key as String: {
          for (final e in (f.value as Map).entries)
            e.key as String: (e.value as num).toDouble(),
        },
    },
  );

  /// Flow id to figure name to its reference in MB.
  final Map<String, Map<String, double>> flows;

  /// How far over its reference a figure may go, as a fraction.
  final double margin;

  /// The least a figure may go over its reference, in MB.
  final double floorMb;

  /// How the references were taken.
  final String how;

  /// The largest figure [reference] allows.
  double limit(double reference) =>
      math.max(reference * (1 + margin), reference + floorMb);

  /// The JSON form, figures sorted by name.
  Map<String, Object?> toJson() => {
    'how': how,
    'margin': margin,
    'floor_mb': floorMb,
    'flows': {
      for (final id in flows.keys.toList()..sort())
        id: {
          for (final k in flows[id]!.keys.toList()..sort()) k: flows[id]![k],
        },
    },
  };
}

/// Budgets from repeated runs of the same commit: each budgeted figure's
/// reference is its largest value over the `ok` rows of [rows] (one row per
/// flow and repeat).
MemoryBudgets deriveBudgets(
  List<Row> rows, {
  double margin = 0.15,
  double floorMb = 32,
  String how = '',
}) {
  final flows = <String, Map<String, double>>{};
  for (final r in rows) {
    if (r.status != 'ok') continue;
    final f = flows.putIfAbsent(r.id, () => {});
    for (final e in memoryFigures(r).entries) {
      if (!budgeted(e.key)) continue;
      f[e.key] = math.max(f[e.key] ?? 0, e.value);
    }
  }
  return MemoryBudgets(
    flows: flows,
    margin: margin,
    floorMb: floorMb,
    how: how,
  );
}

/// Checks [rows] against [budgets]: a flow fails when it did not run, has no
/// budget, lacks a total it is budgeted for, has a figure above its limit,
/// has a role with no budget whose peak PSS is above the floor, or measured
/// none of the worker pools it has budgets for (a classifier that lost them
/// must not pass silently); a budgeted flow with no row fails too. A pool that
/// no longer runs passes while another budgeted pool still does.
///
/// [history] holds the rows of earlier runs, one list per run (the nightly
/// passes the last two). An earlier run counts for a flow only with an `ok`
/// row of it. A figure above its limit then fails only when it is also above
/// that limit in at least one counted run, so it fails in 2 of the last 3; one
/// noisy run is reported in the summary, not failed. With no counted run (no
/// history, or earlier runs that did not measure the flow) the run alone
/// decides.
List<Verdict> checkMemory(
  List<Row> rows,
  MemoryBudgets budgets, {
  List<List<Row>> history = const [],
}) {
  final seen = <String>{};
  final verdicts = <Verdict>[];
  for (final r in rows) {
    seen.add(r.id);
    final budget = budgets.flows[r.id];
    if (r.status != 'ok') {
      verdicts.add(Verdict(r.id, ['the flow did not run: ${r.notes}'], ''));
      continue;
    }
    if (budget == null) {
      verdicts.add(Verdict(r.id, ['no memory budget for ${r.id}'], ''));
      continue;
    }
    final now = memoryFigures(r);
    final failures = <String>[];
    final once = <String>[];
    for (final e in budget.entries) {
      final got = now[e.key];
      if (got == null) {
        if (!e.key.contains('role.')) {
          failures.add('${e.key}: not measured');
        }
        continue;
      }
      final limit = budgets.limit(e.value);
      if (got <= limit) continue;
      final measured = [
        for (final run in history)
          if (_okRows(run, r.id).isNotEmpty) _okRows(run, r.id),
      ];
      final earlier = measured
          .where((rs) => rs.any((x) => (memoryFigures(x)[e.key] ?? 0) > limit))
          .length;
      if (measured.isNotEmpty && earlier == 0) {
        once.add(e.key);
        continue;
      }
      failures.add(
        '${e.key}: ${_mb(got)} MB, over the limit ${_mb(limit)} MB '
        '(reference ${_mb(e.value)} MB)'
        '${measured.isEmpty ? '' : ', also in $earlier of ${measured.length} earlier runs'}',
      );
    }
    final pools = budget.keys.where(_isPool).toList();
    if (pools.isNotEmpty && !now.keys.any(_isPool)) {
      failures.add(
        'no budgeted worker pool measured (${pools.length} budgeted): '
        'were the workers classified?',
      );
    }
    for (final e in now.entries) {
      if (!budgeted(e.key) || budget.containsKey(e.key)) continue;
      if (e.value > budgets.floorMb) {
        failures.add('${e.key}: ${_mb(e.value)} MB, a role with no budget');
      }
    }
    String fig(String k) => [
      now[k] == null ? '?' : _mb(now[k]!),
      if (budget[k] != null) _mb(budgets.limit(budget[k]!)),
    ].join('/');
    verdicts.add(
      Verdict(
        r.id,
        failures,
        'peak PSS ${fig('peak_pss_mb')} MB, steady ${fig('steady_pss_mb')} MB, '
        'set-up peak ${fig('setup_peak_pss_mb')} MB (now/limit)'
        '${once.isEmpty ? '' : '; over in this run only (2 of 3 fail): ${once.join(', ')}'}',
      ),
    );
  }
  for (final id in budgets.flows.keys) {
    if (!seen.contains(id)) {
      verdicts.add(Verdict(id, ['budgeted but not measured'], ''));
    }
  }
  return verdicts;
}

/// A markdown report of [rows] against [budgets]: per flow, every figure of
/// [memoryFigures] (peak and steady PSS per role, the totals, the heap) with
/// its reference and limit when it has one.
String memoryReport(List<Row> rows, MemoryBudgets budgets) {
  final out = StringBuffer('## Memory gate\n');
  for (final r in rows) {
    final budget = budgets.flows[r.id] ?? const {};
    out
      ..write('\n### ${r.id}${r.status == 'ok' ? '' : ' (${r.status})'}\n\n')
      ..write('| figure | now (MB) | reference (MB) | limit (MB) | |\n')
      ..write('|---|---:|---:|---:|---|\n');
    final now = memoryFigures(r);
    for (final k in {...now.keys, ...budget.keys}.toList()..sort()) {
      final got = now[k];
      final ref = budget[k];
      final limit = ref == null ? null : budgets.limit(ref);
      final mark = !budgeted(k)
          ? ''
          : got == null
          ? (k.contains('role.') ? 'gone' : 'MISSING')
          : limit == null
          ? (got > budgets.floorMb ? 'NO BUDGET' : '')
          : got > limit
          ? 'OVER'
          : 'ok';
      out.write(
        '| $k | ${got == null ? '' : _mb(got)} | '
        '${ref == null ? '' : _mb(ref)} | '
        '${limit == null ? '' : _mb(limit)} | $mark |\n',
      );
    }
  }
  return out.toString();
}

bool _isPool(String name) => budgeted(name) && name.contains('role.');

List<Row> _okRows(List<Row> run, String id) => [
  for (final r in run)
    if (r.id == id && r.status == 'ok') r,
];

String _mb(double v) => v.toStringAsFixed(1);
