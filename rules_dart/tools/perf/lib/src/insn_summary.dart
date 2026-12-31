/// Instruction count summary model and formatting (never renders null as `0`).
library;

import 'dart:io';
import 'dart:typed_data';

import 'stats.dart';

/// Thrown when a counter cannot be opened or read.
final class InsnUnavailable implements Exception {
  /// Creates an error with [reason].
  const InsnUnavailable(this.reason);

  /// Human-readable reason.
  final String reason;
}

/// Reading from `read(fd, buf, 24)`: `(value, enabled, running)`.
typedef PerfSample = ({int value, int enabled, int running});

/// One open counter handle.
typedef PerfHandle = ({PerfSample Function() read, void Function() close});

/// Opens a counter for [pid] (`0` = current process with `inherit=1`).
typedef PerfOpener = PerfHandle Function(int pid, {bool onExec});

/// Parses the 24-byte little-endian `QQQ` sample.
PerfSample parsePerfReadFormat(Uint8List b) {
  if (b.length < 24) throw const FormatException('short perf_event read');
  final d = ByteData.sublistView(b);
  return (
    value: d.getUint64(0, Endian.little),
    enabled: d.getUint64(8, Endian.little),
    running: d.getUint64(16, Endian.little),
  );
}

/// Parses `/proc/sys/kernel/perf_event_paranoid`, or null.
int? parsePerfEventParanoid(String s) => int.tryParse(s.trim());

/// Reads `/proc/sys/kernel/perf_event_paranoid` under [procRoot], or null.
int? readPerfEventParanoid(String procRoot) {
  try {
    return parsePerfEventParanoid(
      File('$procRoot/sys/kernel/perf_event_paranoid').readAsStringSync(),
    );
  } on Object {
    return null;
  }
}

/// Human-readable `"not counted"` reason (called only after trying the syscall).
String formatNotCountedReason({int? errno, int? paranoid, String? os}) {
  final p = os ?? Platform.operatingSystem;
  if (p != 'linux') return 'unsupported OS ($p)';
  if (errno == 1 || errno == 13) {
    return paranoid != null && paranoid > 2
        ? 'perf_event_paranoid=$paranoid too high'
        : 'perf_event_open denied (errno $errno)';
  }
  if (errno == 38) return 'ENOSYS (errno 38)';
  if (errno == 2 || errno == 19 || errno == 95) return 'no PMU (errno $errno)';
  if (errno == 3) return 'ESRCH (errno 3)';
  return errno != null ? 'errno $errno' : 'perf_event_open unavailable';
}

/// Formats an instruction count with commas, or `"not counted"`.
String formatInsn(int? n, {String? reason}) {
  if (n == null) {
    return reason == null || reason.isEmpty
        ? 'not counted'
        : 'not counted ($reason)';
  }
  final s = n.abs().toString();
  final o = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) o.write(',');
    o.write(s[i]);
  }
  return o.toString();
}

/// Sorts role counts descending by count, then role name.
Map<String, int> sortInsnRoles(Map<String, int> r) => Map.fromEntries(
  r.entries.toList()..sort(
    (a, b) => b.value != a.value
        ? b.value.compareTo(a.value)
        : a.key.compareTo(b.key),
  ),
);

/// Instruction count summary; when not counted, [total] is null (never `0`).
final class InsnSummary {
  /// A counted summary with [total] and optional [byRole] / [unreadRoles].
  const InsnSummary.counted({
    required this.total,
    this.byRole = const {},
    this.unreadRoles = const {},
  }) : counted = true,
       reason = null;

  /// A `"not counted"` summary with [reason]; [total] is always `null`.
  const InsnSummary.notCounted(this.reason)
    : counted = false,
      total = null,
      byRole = const {},
      unreadRoles = const {};

  /// Reads median [InsnSummary] from `Row.extra`.
  /// Returns `notCounted` if ANY run lacks a count.
  factory InsnSummary.fromExtra(Map<String, Object?> extra) {
    final st = extra['instructions_status'];
    final rt = extra['instructions'];
    final sts = st is List ? st : [st];
    final tots = rt is List ? rt : [rt];
    if (tots.isEmpty ||
        sts.any((s) => s == 'not counted') ||
        tots.any((t) => t is! num)) {
      final rr = extra['instructions_reason'];
      final why = rr is String && rr.isNotEmpty
          ? rr
          : rr is List
          ? rr.reversed.whereType<String>().firstWhere(
              (s) => s.isNotEmpty,
              orElse: () => 'not available',
            )
          : 'not available';
      return InsnSummary.notCounted(why);
    }
    final med = medianOf([for (final t in tots) (t as num).toDouble()]).round();
    final raw = extra['instructions_by_role'];
    final rm = (raw is List ? raw : [raw]).whereType<Map>().toList();
    final roles = {
      for (final k in {for (final m in rm) ...m.keys.map((x) => '$x')})
        k: medianOf([for (final m in rm) (m[k] as num? ?? 0).toDouble()])
            .round(),
    };
    final ur = extra['instructions_unread_roles'];
    final unread = {
      for (final m in (ur is List ? ur : [ur]).whereType<Map>())
        for (final e in m.entries) '${e.key}': '${e.value}',
    };
    for (final bad in unread.keys) {
      roles.remove(bad);
    }
    return InsnSummary.counted(
      total: med,
      byRole: sortInsnRoles(roles),
      unreadRoles: unread,
    );
  }

  /// Whether counting succeeded.
  final bool counted;

  /// Total retired user-space instructions, or `null` when not counted.
  final int? total;

  /// Optional per-role counts (informational extra).
  final Map<String, int> byRole;

  /// Roles whose counters could not be read or were shared.
  final Map<String, String> unreadRoles;

  /// Reason when [counted] is false.
  final String? reason;

  /// Percentage of [total] covered by [byRole] (`0..100`), or null without roles.
  double? get roleCoveragePct =>
      !counted || total == null || total! <= 0 || byRole.isEmpty
      ? null
      : byRole.values.fold<int>(0, (a, b) => a + b) * 100.0 / total!;

  /// One-line display; never shows `0` when not counted.
  String get display => counted
      ? '${formatInsn(total)} instructions'
      : 'not counted (${reason ?? 'not available'})';

  /// Entries to store in `Row.extra`.
  Map<String, Object?> toExtra() => !counted || total == null
      ? {
          'instructions': null,
          'instructions_status': 'not counted',
          'instructions_reason': reason ?? 'not available',
        }
      : {
          'instructions': total,
          'instructions_status': 'counted',
          if (byRole.isNotEmpty) 'instructions_by_role': sortInsnRoles(byRole),
          if (unreadRoles.isNotEmpty) 'instructions_unread_roles': unreadRoles,
        };

  /// Difference between two cumulative summaries (keeps negative role deltas).
  InsnSummary diffFrom(InsnSummary before) {
    if (!counted || total == null) return this;
    if (!before.counted || before.total == null) return before;
    final keys = {...byRole.keys, ...before.byRole.keys};
    final roles = {
      for (final k in keys)
        if ((byRole[k] ?? 0) != (before.byRole[k] ?? 0))
          k: (byRole[k] ?? 0) - (before.byRole[k] ?? 0),
    };
    return InsnSummary.counted(
      total: total! - before.total!,
      byRole: sortInsnRoles(roles),
    );
  }
}
