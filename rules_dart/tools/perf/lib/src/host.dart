/// What the host says while a flow runs: load, other Bazel servers, the
/// measured server's persistent workers and its killed-worker count, and the
/// resident memory of a process tree.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

/// Reads files under `/proc`; tests point it at a fixture directory.
final class Host {
  /// A host whose process table is at [procRoot].
  const Host({this.procRoot = '/proc'});

  /// Where the process table is.
  final String procRoot;

  /// The 1-minute load average, or null where `/proc/loadavg` is missing.
  double? load1() {
    try {
      final text = File('$procRoot/loadavg').readAsStringSync();
      return double.parse(text.split(' ').first);
    } on Object {
      return null;
    }
  }

  /// The process ids in the table.
  List<int> pids() {
    final dir = Directory(procRoot);
    if (!dir.existsSync()) return const [];
    // A process that exits while the table is listed makes the listing
    // fail; the next listing does not see it.
    for (var attempt = 0; ; attempt++) {
      try {
        return [
          for (final e in dir.listSync(followLinks: false))
            if (int.tryParse(e.uri.pathSegments.lastWhere((s) => s.isNotEmpty))
                case final int pid)
              pid,
        ];
      } on FileSystemException {
        if (attempt == 4) rethrow;
      }
    }
  }

  /// Where the stderr of [pid] goes (`/proc/<pid>/fd/2`), or null: a Bazel
  /// worker's is `bazel-workers/[multiplex-]worker-<id>-<Mnemonic>.log`.
  String? stderrPath(int pid) {
    try {
      return Link('$procRoot/$pid/fd/2').targetSync();
    } on Object {
      return null;
    }
  }

  /// The command line of [pid], or null when it has gone.
  List<String>? cmdline(int pid) {
    try {
      final raw = File('$procRoot/$pid/cmdline').readAsStringSync();
      if (raw.isEmpty) return null;
      final parts = raw.split('\u0000');
      if (parts.last.isEmpty) parts.removeLast();
      return parts;
    } on Object {
      return null;
    }
  }

  /// The parent of [pid], or null.
  int? parent(int pid) {
    try {
      final stat = File('$procRoot/$pid/stat').readAsStringSync();
      // The command name is in parentheses and may hold spaces.
      final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      return int.parse(fields[1]);
    } on Object {
      return null;
    }
  }

  /// Resident set of [pid] in bytes, or 0.
  int rssBytes(int pid) {
    try {
      final statm = File('$procRoot/$pid/statm').readAsStringSync();
      return int.parse(statm.split(' ')[1]) * 4096;
    } on Object {
      return 0;
    }
  }

  /// `Rss` and `Pss` in bytes from `/proc/<pid>/smaps_rollup`, or null when
  /// unavailable.
  ({int rssBytes, int pssBytes})? smapsRollup(int pid) {
    try {
      return parseSmapsRollup(
        File('$procRoot/$pid/smaps_rollup').readAsStringSync(),
      );
    } on Object {
      return null;
    }
  }

  /// `VmHWM` in bytes from `/proc/<pid>/status`, or null when unavailable.
  int? vmHwmBytes(int pid) {
    try {
      return parseStatusVmHwm(File('$procRoot/$pid/status').readAsStringSync());
    } on Object {
      return null;
    }
  }

  /// Output bases of every running Bazel server, by server pid.
  Map<int, String> bazelServers() {
    final servers = <int, String>{};
    for (final pid in pids()) {
      final args = cmdline(pid);
      if (args == null || !args.any((a) => a.endsWith('A-server.jar'))) {
        continue;
      }
      final base = args.firstWhere(
        (a) => a.startsWith('--output_base='),
        orElse: () => '--output_base=?',
      );
      servers[pid] = base.substring('--output_base='.length);
    }
    return servers;
  }

  /// The number of Bazel servers running for an output base other than
  /// [outputBase] (all of them when it is null).
  int otherBazelServers(String? outputBase) =>
      bazelServers().values.where((b) => b != outputBase).length;

  /// [root] and every process below it.
  Set<int> tree(int root) {
    final children = <int, List<int>>{};
    for (final pid in pids()) {
      final p = parent(pid);
      if (p != null) (children[p] ??= []).add(pid);
    }
    final out = <int>{};
    final todo = [root];
    while (todo.isNotEmpty) {
      final pid = todo.removeLast();
      if (out.add(pid)) todo.addAll(children[pid] ?? const []);
    }
    return out;
  }

  /// Persistent workers under the server [serverPid].
  Set<int> workers(int serverPid) => {
    for (final pid in tree(serverPid))
      if (pid != serverPid &&
          (cmdline(pid)?.contains('--persistent_worker') ?? false))
        pid,
  };
}

int? _parseProcSizeBytes(String raw) {
  final match = RegExp(
    r'^(\d+)\s*(kB|KB|MB|GB|B)?$',
    caseSensitive: false,
  ).firstMatch(raw.trim());
  if (match == null) return null;
  final factor = switch (match.group(2)?.toLowerCase()) {
    'kb' => 1 << 10,
    'mb' => 1 << 20,
    'gb' => 1 << 30,
    _ => 1,
  };
  return int.parse(match.group(1)!) * factor;
}

/// Parses `Rss` and `Pss` in bytes from `/proc/<pid>/smaps_rollup` contents,
/// or null if `Rss` or `Pss` is missing.
({int rssBytes, int pssBytes})? parseSmapsRollup(String text) {
  int? rss;
  int? pss;
  for (final line in text.split('\n')) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final key = line.substring(0, colon).trim();
    if (key == 'Rss') {
      rss = _parseProcSizeBytes(line.substring(colon + 1));
    } else if (key == 'Pss') {
      pss = _parseProcSizeBytes(line.substring(colon + 1));
    }
  }
  if (rss == null || pss == null) return null;
  return (rssBytes: rss, pssBytes: pss);
}

/// Parses `VmHWM` in bytes from `/proc/<pid>/status` contents, or null when
/// absent.
int? parseStatusVmHwm(String text) {
  for (final line in text.split('\n')) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    if (line.substring(0, colon).trim() == 'VmHWM') {
      return _parseProcSizeBytes(line.substring(colon + 1));
    }
  }
  return null;
}

String _argvBasename(String arg) {
  final slash = arg.lastIndexOf('/');
  final backslash = arg.lastIndexOf(r'\');
  final at = math.max(slash, backslash);
  return at < 0 ? arg : arg.substring(at + 1);
}

bool _matchesTool(String base, String tool) =>
    base == tool || base.startsWith('$tool.') || base.startsWith('${tool}_');

bool _isDartExecutable(String base) => const {
  'dart',
  'dart.exe',
  'dartaotruntime',
  'dartaotruntime.exe',
  'dartvm',
  'dartvm.exe',
  'flutter_tester',
  'flutter_tester.exe',
}.contains(base);

/// Classifies a process from its `/proc/<pid>/cmdline` arguments into a concise
/// role or action mnemonic (`bazel_server`, `DartAnalyzeBig`,
/// `DartAnalyzerSummaryBig`, `DartAnalyze`, `DartAnalyzerSummary`,
/// `DartKernelBig`, `DartKernel`, `DartKernelLink`, `DartFormat`,
/// `DartBuildRunner`, `AndroidTool`, `dart_child`, or `other`).
///
/// A Bazel worker is classified by the mnemonic in the name of its log
/// ([stderrPath], `worker-<id>-<Mnemonic>.log`), which is the pool it runs
/// in; its flags are only a fallback, since a `.bazelrc` can give any pool any
/// flag (`--keep-module-min-sources=0` is on every `DartKernel` worker since
/// 1.1.0, and was read as `DartKernelBig`).
String classifyProcess(List<String>? cmdline, {String? stderrPath}) {
  final log = stderrPath == null
      ? null
      : RegExp(r'(?:^|[/\\])(?:multiplex-)?worker-\d+-(\w+)\.log$')
            .firstMatch(stderrPath);
  if (log != null) return log[1]!;
  if (cmdline == null || cmdline.isEmpty) return 'other';
  if (cmdline.any((a) => a.endsWith('A-server.jar'))) {
    return 'bazel_server';
  }
  if (cmdline.any(
    (a) =>
        a == 'rules_flutter.android.AndroidTool' ||
        a.endsWith('/AndroidTool.jar') ||
        a.endsWith(r'\AndroidTool.jar'),
  )) {
    return 'AndroidTool';
  }
  final bases = [for (final a in cmdline) _argvBasename(a)];
  if (bases.any((b) => b == 'build_runner' || b.startsWith('build_runner.'))) {
    return 'DartBuildRunner';
  }
  if (bases.any((b) => _matchesTool(b, 'format_runner'))) {
    return 'DartFormat';
  }
  if (bases.any((b) => _matchesTool(b, 'kernel_link'))) {
    return 'DartKernelLink';
  }
  if (bases.any((b) => _matchesTool(b, 'module_compiler'))) {
    final big = cmdline.any(
      (a) =>
          a.startsWith('--keep-module-min-sources=') &&
          a != '--keep-module-min-sources=0',
    );
    return big ? 'DartKernelBig' : 'DartKernel';
  }
  if (bases.any((b) => _matchesTool(b, 'analyze_runner'))) {
    return 'DartAnalyze';
  }
  if (bases.any((b) => _matchesTool(b, 'analyzer_summary'))) {
    final hasCacheDir = cmdline.any(
      (a) => a.startsWith('--analysis-cache-dir='),
    );
    final hasBigFlags = cmdline.any(
      (a) =>
          a.startsWith('--analysis-cache-mb=') ||
          a.startsWith('--analysis-session-files=') ||
          a.startsWith('--experimental-analysis-fine-dependencies'),
    );
    if (hasCacheDir) return 'DartAnalyzeBig';
    if (hasBigFlags) return 'DartAnalyzerSummaryBig';
    if (cmdline.contains('analyze')) return 'DartAnalyze';
    return 'DartAnalyzerSummary';
  }
  if (bases.any(_isDartExecutable)) {
    return 'dart_child';
  }
  return 'other';
}

String? _summarizeCmd(List<String>? cmdline) {
  if (cmdline == null || cmdline.isEmpty) return null;
  final parts = <String>[
    _argvBasename(cmdline.first),
    for (final a in cmdline.skip(1))
      if (a.startsWith('-'))
        a
      else if (a.contains('/') || a.contains(r'\'))
        _argvBasename(a)
      else
        a,
  ];
  final joined = parts.join(' ');
  return joined.length <= 160 ? joined : '${joined.substring(0, 157)}...';
}

double _round1Mb(int bytes) =>
    double.parse((bytes / (1 << 20)).toStringAsFixed(1));

/// Memory statistics recorded for one individual process PID.
final class ProcessMemory {
  /// Creates a per-process memory record.
  const ProcessMemory({
    required this.pid,
    required this.role,
    required this.peakRssBytes,
    required this.peakPssBytes,
    required this.peakVmHwmBytes,
    required this.steadyRssBytes,
    required this.steadyPssBytes,
    this.cmd,
  });

  /// Process ID.
  final int pid;

  /// Classified role or mnemonic.
  final String role;

  /// Peak sampled RSS in bytes.
  final int peakRssBytes;

  /// Peak sampled PSS in bytes.
  final int peakPssBytes;

  /// Peak sampled `VmHWM` in bytes.
  final int peakVmHwmBytes;

  /// Post-command steady RSS in bytes (0 if exited before command end).
  final int steadyRssBytes;

  /// Post-command steady PSS in bytes (0 if exited before command end).
  final int steadyPssBytes;

  /// Concise command summary, or null when unavailable.
  final String? cmd;

  /// JSON form in MB for `Row.extra`.
  Map<String, Object?> toJson() => {
    'pid': pid,
    'role': role,
    'peak_rss_mb': _round1Mb(peakRssBytes),
    'peak_pss_mb': _round1Mb(peakPssBytes),
    'peak_vm_hwm_mb': _round1Mb(peakVmHwmBytes),
    'steady_rss_mb': _round1Mb(steadyRssBytes),
    'steady_pss_mb': _round1Mb(steadyPssBytes),
    if (cmd != null) 'cmd': cmd,
  };
}

/// Aggregated memory statistics for one process role.
final class RoleMemory {
  /// Creates a per-role memory summary.
  const RoleMemory({
    required this.role,
    required this.pidCount,
    required this.peakRssBytes,
    required this.peakPssBytes,
    required this.peakVmHwmBytes,
    required this.steadyRssBytes,
    required this.steadyPssBytes,
  });

  /// Role name.
  final String role;

  /// Distinct PIDs observed in this role.
  final int pidCount;

  /// Peak simultaneous RSS across PIDs of this role, in bytes.
  final int peakRssBytes;

  /// Peak simultaneous PSS across PIDs of this role, in bytes.
  final int peakPssBytes;

  /// Peak simultaneous `VmHWM` across live PIDs of this role, in bytes.
  final int peakVmHwmBytes;

  /// Steady post-command RSS across live PIDs of this role, in bytes.
  final int steadyRssBytes;

  /// Steady post-command PSS across live PIDs of this role, in bytes.
  final int steadyPssBytes;

  /// JSON form in MB for `Row.extra`.
  Map<String, Object?> toJson() => {
    'pids': pidCount,
    'peak_rss_mb': _round1Mb(peakRssBytes),
    'peak_pss_mb': _round1Mb(peakPssBytes),
    'peak_vm_hwm_mb': _round1Mb(peakVmHwmBytes),
    'steady_rss_mb': _round1Mb(steadyRssBytes),
    'steady_pss_mb': _round1Mb(steadyPssBytes),
  };
}

/// Aggregated memory summary of a process tree across a command.
final class MemorySummary {
  /// Creates a tree memory summary.
  const MemorySummary({
    required this.peakRssBytes,
    required this.peakPssBytes,
    required this.peakVmHwmBytes,
    required this.steadyRssBytes,
    required this.steadyPssBytes,
    required this.sampleCount,
    required this.byRole,
    required this.processes,
  });

  /// Peak simultaneous total RSS in bytes.
  final int peakRssBytes;

  /// Peak simultaneous total PSS in bytes.
  final int peakPssBytes;

  /// Peak simultaneous total `VmHWM` in bytes.
  final int peakVmHwmBytes;

  /// Post-command steady total RSS in bytes.
  final int steadyRssBytes;

  /// Post-command steady total PSS in bytes.
  final int steadyPssBytes;

  /// Number of samples collected while a root PID existed.
  final int sampleCount;

  /// Aggregated figures grouped by role, sorted by peak RSS descending.
  final Map<String, RoleMemory> byRole;

  /// Observed individual processes, sorted by peak RSS descending.
  final List<ProcessMemory> processes;

  /// Peak simultaneous total RSS in MB.
  double get peakRssMb => peakRssBytes / (1 << 20);

  /// Peak simultaneous total PSS in MB.
  double get peakPssMb => peakPssBytes / (1 << 20);

  /// Peak simultaneous total `VmHWM` in MB.
  double get peakVmHwmMb => peakVmHwmBytes / (1 << 20);

  /// Post-command steady total RSS in MB.
  double get steadyRssMb => steadyRssBytes / (1 << 20);

  /// Post-command steady total PSS in MB.
  double get steadyPssMb => steadyPssBytes / (1 << 20);

  /// Entries to store in `Row.extra` (keeping `peak_rss_mb` intact).
  Map<String, Object?> toExtra({bool setup = false, int topLimit = 20}) {
    final prefix = setup ? 'setup_' : '';
    return {
      '${prefix}peak_rss_mb': _round1Mb(peakRssBytes),
      '${prefix}peak_pss_mb': _round1Mb(peakPssBytes),
      '${prefix}peak_vm_hwm_mb': _round1Mb(peakVmHwmBytes),
      '${prefix}steady_rss_mb': _round1Mb(steadyRssBytes),
      '${prefix}steady_pss_mb': _round1Mb(steadyPssBytes),
      '${prefix}memory_by_role': {
        for (final e in byRole.entries) e.key: e.value.toJson(),
      },
      '${prefix}memory_top_pids': [
        for (final p in processes.take(topLimit)) p.toJson(),
      ],
    };
  }
}

/// Lines in the server's `java.log` files that say a worker was destroyed
/// because the server could not tell its state (the failure that kept every
/// worker on this machine cold until 2026-11-23).
int killedUnknown(String outputBase) {
  var n = 0;
  final dir = Directory(outputBase);
  if (!dir.existsSync()) return 0;
  for (final e in dir.listSync(followLinks: false)) {
    final name = e.uri.pathSegments.last;
    if (e is! File || !name.startsWith('java.log.')) continue;
    try {
      for (final line in e.readAsLinesSync()) {
        if (line.contains('KILLED_UNKNOWN')) n++;
      }
    } on FileSystemException {
      // A log rotated away between listing and reading.
    }
  }
  return n;
}

/// The pid of the server of [outputBase], or null when none runs.
int? serverPid(String outputBase, {Host host = const Host()}) {
  try {
    final pid = int.parse(
      File('$outputBase/server/server.pid.txt').readAsStringSync().trim(),
    );
    return Directory('${host.procRoot}/$pid').existsSync() ? pid : null;
  } on Object {
    return null;
  }
}

final class _PidAcc {
  _PidAcc(this.pid, this.role, this.cmd);

  final int pid;
  final String role;
  final String? cmd;
  int peakRssBytes = 0;
  int peakPssBytes = 0;
  int peakVmHwmBytes = 0;
  int steadyRssBytes = 0;
  int steadyPssBytes = 0;
}

/// Samples the resident, proportional and high-water-mark memory of a process
/// tree until stopped.
final class RssSampler {
  /// Samples the tree under the pid [root] returns, every [every].
  RssSampler(
    this._root, {
    this.host = const Host(),
    this.every = const Duration(milliseconds: 200),
  });

  final int? Function() _root;

  /// The process table.
  final Host host;

  /// The sampling interval.
  final Duration every;

  Timer? _timer;
  int _peakRss = 0;
  int _peakPss = 0;
  int _peakVmHwm = 0;
  int _steadyRss = 0;
  int _steadyPss = 0;
  int _samples = 0;
  final Map<int, _PidAcc> _byPid = {};
  final Map<String, int> _rolePeakRss = {};
  final Map<String, int> _rolePeakPss = {};
  final Map<String, int> _rolePeakVmHwm = {};

  /// Starts sampling.
  void start() {
    _sample();
    _timer = Timer.periodic(every, (_) => _sample());
  }

  void _sample({bool isFinal = false}) {
    final root = _root();
    if (root == null) {
      if (isFinal) {
        _steadyRss = 0;
        _steadyPss = 0;
        for (final acc in _byPid.values) {
          acc.steadyRssBytes = 0;
          acc.steadyPssBytes = 0;
        }
      }
      return;
    }
    _samples++;
    final pids = host.tree(root);
    if (isFinal) {
      for (final acc in _byPid.values) {
        acc.steadyRssBytes = 0;
        acc.steadyPssBytes = 0;
      }
    }
    var sumRss = 0;
    var sumPss = 0;
    var sumVmHwm = 0;
    final roleRss = <String, int>{};
    final rolePss = <String, int>{};
    final roleVmHwm = <String, int>{};
    for (final pid in pids) {
      var acc = _byPid[pid];
      if (acc == null) {
        final args = host.cmdline(pid);
        acc = _byPid[pid] = _PidAcc(
          pid,
          classifyProcess(args, stderrPath: host.stderrPath(pid)),
          _summarizeCmd(args),
        );
      }
      final smaps = host.smapsRollup(pid);
      final rss = smaps?.rssBytes ?? host.rssBytes(pid);
      final pss = smaps?.pssBytes ?? 0;
      final vmHwm = host.vmHwmBytes(pid) ?? rss;
      if (rss > acc.peakRssBytes) acc.peakRssBytes = rss;
      if (pss > acc.peakPssBytes) acc.peakPssBytes = pss;
      if (vmHwm > acc.peakVmHwmBytes) acc.peakVmHwmBytes = vmHwm;
      if (isFinal) {
        acc.steadyRssBytes = rss;
        acc.steadyPssBytes = pss;
      }
      sumRss += rss;
      sumPss += pss;
      sumVmHwm += vmHwm;
      roleRss[acc.role] = (roleRss[acc.role] ?? 0) + rss;
      rolePss[acc.role] = (rolePss[acc.role] ?? 0) + pss;
      roleVmHwm[acc.role] = (roleVmHwm[acc.role] ?? 0) + vmHwm;
    }
    if (sumRss > _peakRss) _peakRss = sumRss;
    if (sumPss > _peakPss) _peakPss = sumPss;
    if (sumVmHwm > _peakVmHwm) _peakVmHwm = sumVmHwm;
    if (isFinal) {
      _steadyRss = sumRss;
      _steadyPss = sumPss;
    }
    for (final entry in roleRss.entries) {
      final role = entry.key;
      _rolePeakRss[role] = math.max(_rolePeakRss[role] ?? 0, entry.value);
      _rolePeakPss[role] = math.max(
        _rolePeakPss[role] ?? 0,
        rolePss[role] ?? 0,
      );
      _rolePeakVmHwm[role] = math.max(
        _rolePeakVmHwm[role] ?? 0,
        roleVmHwm[role] ?? 0,
      );
    }
  }

  /// Stops sampling and returns the full per-process and per-role summary.
  MemorySummary stopSummary() {
    _timer?.cancel();
    _timer = null;
    _sample(isFinal: true);
    final processes =
        [
          for (final a in _byPid.values)
            ProcessMemory(
              pid: a.pid,
              role: a.role,
              peakRssBytes: a.peakRssBytes,
              peakPssBytes: a.peakPssBytes,
              peakVmHwmBytes: a.peakVmHwmBytes,
              steadyRssBytes: a.steadyRssBytes,
              steadyPssBytes: a.steadyPssBytes,
              cmd: a.cmd,
            ),
        ]..sort((a, b) {
          final byRss = b.peakRssBytes.compareTo(a.peakRssBytes);
          return byRss != 0 ? byRss : a.pid.compareTo(b.pid);
        });
    final roleCounts = <String, int>{};
    final roleSteadyRss = <String, int>{};
    final roleSteadyPss = <String, int>{};
    for (final p in processes) {
      roleCounts[p.role] = (roleCounts[p.role] ?? 0) + 1;
      roleSteadyRss[p.role] = (roleSteadyRss[p.role] ?? 0) + p.steadyRssBytes;
      roleSteadyPss[p.role] = (roleSteadyPss[p.role] ?? 0) + p.steadyPssBytes;
    }
    final roles =
        [
          for (final role in roleCounts.keys)
            RoleMemory(
              role: role,
              pidCount: roleCounts[role]!,
              peakRssBytes: _rolePeakRss[role] ?? 0,
              peakPssBytes: _rolePeakPss[role] ?? 0,
              peakVmHwmBytes: _rolePeakVmHwm[role] ?? 0,
              steadyRssBytes: roleSteadyRss[role] ?? 0,
              steadyPssBytes: roleSteadyPss[role] ?? 0,
            ),
        ]..sort((a, b) {
          final byRss = b.peakRssBytes.compareTo(a.peakRssBytes);
          return byRss != 0 ? byRss : a.role.compareTo(b.role);
        });
    return MemorySummary(
      peakRssBytes: _peakRss,
      peakPssBytes: _peakPss,
      peakVmHwmBytes: _peakVmHwm,
      steadyRssBytes: _steadyRss,
      steadyPssBytes: _steadyPss,
      sampleCount: _samples,
      byRole: {for (final r in roles) r.role: r},
      processes: processes,
    );
  }

  /// Stops sampling and returns the peak RSS in MB.
  double stop() => stopSummary().peakRssMb;
}
