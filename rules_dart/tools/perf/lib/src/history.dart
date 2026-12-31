/// JSON-lines history of perf runs: one line per `(run, role)` with commit,
/// flow, role, instructions, peak PSS, and action count.
///
/// Prints the last ten entries and marks a step greater than the measured
/// spread of earlier entries of the same `(flow, role)`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'insn.dart';
import 'ledger.dart';
import 'stats.dart';

/// One JSON line in the perf history ledger.
final class HistoryEntry {
  /// Creates one history entry.
  const HistoryEntry({
    required this.commit,
    required this.flow,
    required this.role,
    required this.instructions,
    required this.peakPssMb,
    required this.actions,
    this.instructionsReason,
    this.date,
  });

  /// Reads one entry written by [toJson].
  factory HistoryEntry.fromJson(Map<String, Object?> j) => HistoryEntry(
    commit: j['commit'] as String? ?? 'unknown',
    flow: j['flow'] as String? ?? '',
    role: j['role'] as String? ?? 'total',
    instructions: (j['instructions'] as num?)?.toInt(),
    instructionsReason: j['instructions_reason'] as String?,
    peakPssMb: (j['peak_pss_mb'] as num?)?.toDouble(),
    actions: (j['actions'] as num?)?.toInt() ?? 0,
    date: j['date'] as String?,
  );

  /// The measured commit SHA (or `'unknown'`).
  final String commit;

  /// Flow id.
  final String flow;

  /// Process role (`'total'`, `'DartKernel'`, `'DartAnalyze'`, `'bazel_server'`, ...).
  final String role;

  /// Retired user-space instructions, or `null` when not counted (never `0`).
  final int? instructions;

  /// Reason when [instructions] is `null`.
  final String? instructionsReason;

  /// Peak PSS in MB for this role (or total), or `null` when unavailable.
  final double? peakPssMb;

  /// Number of actions that ran (cache hits excluded).
  final int actions;

  /// Optional ISO timestamp.
  final String? date;

  /// Whether instructions were counted for this entry.
  bool get counted => instructions != null;

  /// JSON object for one history line.
  Map<String, Object?> toJson() => {
    'commit': commit,
    'flow': flow,
    'role': role,
    'instructions': instructions,
    'instructions_status': counted ? 'counted' : 'not counted',
    if (!counted && instructionsReason != null)
      'instructions_reason': instructionsReason,
    'peak_pss_mb': peakPssMb,
    'actions': actions,
    if (date != null) 'date': date,
  };
}

/// Counts non-cached actions from a row's `mnemonics` map.
int actionCount(Map<String, int> mnemonics) => mnemonics.entries
    .where((e) => !e.key.endsWith(' (cached)'))
    .fold(0, (sum, e) => sum + e.value);

double? _medianNum(Object? v) {
  final vals = <double>[
    if (v is num) v.toDouble(),
    if (v is List)
      for (final e in v)
        if (e is num) e.toDouble(),
  ];
  return vals.isEmpty ? null : medianOf(vals);
}

double? _rolePeakPss(Object? memoryByRole, String role) {
  final maps = <Map<Object?, Object?>>[
    if (memoryByRole is Map) memoryByRole,
    if (memoryByRole is List)
      for (final e in memoryByRole)
        if (e is Map) e,
  ];
  final vals = <double>[];
  for (final m in maps) {
    final entry = m[role];
    if (entry is Map && entry['peak_pss_mb'] is num) {
      vals.add((entry['peak_pss_mb'] as num).toDouble());
    }
  }
  return vals.isEmpty ? null : medianOf(vals);
}

/// Converts a measured [Row] into one [HistoryEntry] for `'total'` plus one
/// per observed process role (sorted descending by instruction count).
List<HistoryEntry> historyEntriesFromRow(Row row) {
  final commit = row.commit ?? 'unknown';
  final actions = actionCount(row.mnemonics);
  final summary = InsnSummary.fromExtra(row.extra);
  final notCounted = !summary.counted;
  final totalInsn = summary.total;
  final reason = notCounted ? (summary.reason ?? 'not available') : null;
  final totalPss = _medianNum(row.extra['peak_pss_mb']);
  final insnByRole = notCounted ? const <String, int>{} : summary.byRole;
  final roles = <String>{...insnByRole.keys};
  final rawMemRoles = row.extra['memory_by_role'];
  if (rawMemRoles is Map) {
    roles.addAll(rawMemRoles.keys.map((k) => '$k'));
  } else if (rawMemRoles is List) {
    for (final m in rawMemRoles) {
      if (m is Map) roles.addAll(m.keys.map((k) => '$k'));
    }
  }
  final sortedRoles = roles.toList()
    ..sort((a, b) {
      final byInsn = (insnByRole[b] ?? -1).compareTo(insnByRole[a] ?? -1);
      return byInsn != 0 ? byInsn : a.compareTo(b);
    });
  return [
    HistoryEntry(
      commit: commit,
      flow: row.id,
      role: 'total',
      instructions: totalInsn,
      instructionsReason: reason,
      peakPssMb: totalPss,
      actions: actions,
      date: row.date.isEmpty ? null : row.date,
    ),
    for (final role in sortedRoles)
      HistoryEntry(
        commit: commit,
        flow: row.id,
        role: role,
        instructions: notCounted ? null : insnByRole[role],
        instructionsReason: reason,
        peakPssMb: _rolePeakPss(rawMemRoles, role),
        actions: actions,
        date: row.date.isEmpty ? null : row.date,
      ),
  ];
}

/// Appends [entries] to [path] as JSON lines (creating the file if needed).
void appendHistory(String path, List<HistoryEntry> entries) {
  File(path).writeAsStringSync(
    entries.map((e) => '${jsonEncode(e.toJson())}\n').join(),
    mode: FileMode.append,
    flush: true,
  );
}

/// Reads history entries from a JSON-lines file; skips blank or non-object lines.
List<HistoryEntry> readHistory(String path) => [
  for (final line in File(path).readAsLinesSync())
    if (line.trim().startsWith('{'))
      HistoryEntry.fromJson(jsonDecode(line) as Map<String, Object?>),
];

/// A step verdict for one history entry compared to earlier entries of the
/// same `(flow, role)`.
final class HistoryStep {
  /// Creates a step verdict.
  const HistoryStep({
    required this.entry,
    this.isStep = false,
    this.delta,
    this.spread,
  });

  /// The entry evaluated.
  final HistoryEntry entry;

  /// Whether [entry.instructions] differs from the prior median by more than [spread].
  final bool isStep;

  /// Signed instruction difference from the prior median, or null.
  final double? delta;

  /// Measured spread (`3 * robustSigma`) of the prior runs, or null.
  final double? spread;
}

/// Evaluates every entry in [entries] against the measured spread of earlier
/// counted entries of the same `(flow, role)`.
List<HistoryStep> evaluateHistorySteps(List<HistoryEntry> entries) {
  final prior = <(String, String), List<double>>{};
  final out = <HistoryStep>[];
  for (final e in entries) {
    final key = (e.flow, e.role);
    final seen = prior[key] ?? const [];
    final val = e.instructions;
    if (val == null || seen.length < 2) {
      out.add(HistoryStep(entry: e));
    } else {
      final base = medianOf(seen);
      final spread = math.max(base.abs() * 0.01, measuredSpread(seen));
      final delta = val - base;
      final isStep = delta.abs() > spread;
      out.add(
        HistoryStep(entry: e, isStep: isStep, delta: delta, spread: spread),
      );
    }
    if (val != null) {
      (prior[key] ??= []).add(val.toDouble());
    }
  }
  return out;
}

/// Formats the last [count] (default 10) entries (optionally filtered by [flow]
/// and/or [role], or last [count] per `(flow, role)` when [perKey] is true)
/// with step marks against each `(flow, role)`'s measured spread.
String formatHistoryLast(
  List<HistoryEntry> entries, {
  int count = 10,
  String? flow,
  String? role,
  bool perKey = false,
}) {
  final filtered = [
    for (final s in evaluateHistorySteps(entries))
      if ((flow == null || s.entry.flow == flow) &&
          (role == null || s.entry.role == role))
        s,
  ];
  if (filtered.isEmpty) return 'no history entries\n';
  final List<HistoryStep> tail;
  if (perKey) {
    final byKey = <(String, String), List<HistoryStep>>{};
    for (final s in filtered) {
      (byKey[(s.entry.flow, s.entry.role)] ??= []).add(s);
    }
    tail = [
      for (final list in byKey.values)
        ...list.length > count ? list.sublist(list.length - count) : list,
    ];
  } else {
    tail = filtered.length > count
        ? filtered.sublist(filtered.length - count)
        : filtered;
  }
  final b = StringBuffer()
    ..writeln(
      'commit | flow | role | instructions | peak PSS (MB) | actions | note',
    )
    ..writeln('---|---|---|---|---|---|---');
  for (final s in tail) {
    final e = s.entry;
    final insn = e.counted
        ? formatInsn(e.instructions)
        : formatInsn(null, reason: e.instructionsReason);
    final pss = e.peakPssMb == null ? '-' : e.peakPssMb!.toStringAsFixed(1);
    final note = !e.counted
        ? 'not counted'
        : s.isStep
        ? _formatStepNote(s)
        : '-';
    b.writeln(
      '${e.commit} | ${e.flow} | ${e.role} | $insn | $pss | ${e.actions} | $note',
    );
  }
  return b.toString();
}

String _formatStepNote(HistoryStep s) {
  final d = s.delta ?? 0;
  final sign = d >= 0 ? '+' : '';
  final spread = s.spread ?? 0;
  return 'STEP ($sign${d.round()} > spread ${spread.round()})';
}
