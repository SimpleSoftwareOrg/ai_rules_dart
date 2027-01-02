/// The bench harness: measures the flows of the plan's target table for the
/// rules and for the stock tools, writes ledger rows, checks a run against
/// baseline rows, and writes the table.
///
/// ```
/// cd rules_dart/tools
/// bazel run //perf:bench -- list
/// bazel run //perf:bench -- run --flows=dart.body.small.rules --scratch=/tmp/bench
/// bazel run //perf:bench -- run --flows=all --scratch=... --out=rows.jsonl
/// bazel run //perf:bench -- check --flows=tag:cheap --baseline=rows.jsonl --scratch=...
/// bazel run //perf:bench -- pair --base=DIR --head=DIR --flows=flutter.test1. --scratch=...
/// bazel run //perf:bench -- check --flows=tag:memgate --memory-budgets=perf/data/memgate.budgets.json --scratch=...
/// bazel run //perf:bench -- budgets --rows=a.jsonl,b.jsonl --out=budgets.json
/// bazel run //perf:bench -- disk --example=linux --scratch=... --limits=perf/data/disk.limits.json
/// bazel run //perf:bench -- agree --a=pass1.jsonl --b=pass2.jsonl
/// bazel run //perf:bench -- gate --rows=tonight.jsonl --history=nights/ --sha=SHA --out=gate-out
/// bazel run //perf:bench -- table --rows=rows.jsonl --out=table.md
/// bazel run //perf:bench -- generate --libraries=2000 --shape=deep --out=DIR [--twin=DIR]
/// bazel run //perf:bench -- generate --profile=app61k [--seed=N] [--names=v1|v2] --out=DIR
/// ```
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'src/check.dart';
import 'src/disk.dart';
import 'src/flow.dart';
import 'src/flows/catalogue.dart';
import 'src/flows/common.dart';
import 'src/flows/device.dart';
import 'src/gate.dart';
import 'src/generate.dart';
import 'src/history.dart';
import 'src/host.dart';
import 'src/insn.dart';
import 'src/ledger.dart';
import 'src/pair.dart';
import 'src/proc.dart';
import 'src/profile.dart';
import 'src/stats.dart';
import 'src/table.dart';

export 'src/check.dart';
export 'src/disk.dart';
export 'src/gate.dart';
export 'src/flow.dart';
export 'src/history.dart';
export 'src/insn.dart';
export 'src/ledger.dart';
export 'src/pair.dart';
export 'src/stats.dart';

const _usage = '''
usage: bench <command> [options]

commands:
  list      the flows, with their tags
  run       measure flows and write rows
  check     measure flows (or read --rows) and compare them with baseline rows
            and/or memory budgets (exit 1 on a regression)
  pair      measure two checkouts in alternating pairs and report which flows
            the second is slower in (report only: exit 1 only when a flow
            could not be measured)
  budgets   memory budgets from repeated runs of one commit:
            --rows=FILE[,FILE] --out=FILE [--margin=0.15] [--floor-mb=32]
            [--how=TEXT]; each budgeted figure's reference is its largest
            value over the rows; prints each figure's spread
  disk      build an example from nothing and count what it leaves on disk:
            downloads, unpacked repositories, build outputs by kind (exit 1
            when a size is over its limit)
  agree     compare two passes of the same flows, --a=FILE --b=FILE or
            --rows=FILE (exit 1 when one disagrees)
  history   print the last --last=10 entries of a history JSONL file (--file=FILE)
            (--per-key keeps --last per (flow, role)) and mark steps > spread
  table     write the report tables from rows (instructions first, memory next, time last)
  generate  write a generated graph workspace (and its stock twin)
            (--libraries=N --shape=deep|wide --lines=N --flutter --package-test
            --binary --out=DIR [--twin=DIR] [--repo=DIR]), or
            --profile=app61k|app61k-tiny [--seed=N] [--scale=0.01..1]
            [--rules-archives=dart@0.43.0:sha256-...,flutter@0.48.0:sha256-...]
            --out=DIR: the 61k-file Flutter app (see the perf tier doc)
            [--names=v2|v1]: v2 (default) gives a package its own names plus a
            shared pool (--shared-rate 0..1, --shared-pool 1..60, v2 only);
            v1 is the first version's names, byte for byte
            [--structure=flat|real]: flat (default) is the v1 import tree;
            real adds the cycles, fan-out, re-exports and parts of real
            packages (knobs: --scc-share-big --scc-share-small
            --small-cycles --medium-cycles --mean-imports --back-edges
            --part-every --export-share --hub-share --layers)

flow selection (--flows=): comma-separated flow ids, id prefixes ("analysis.",
"dart.bin_"; an exact id wins over a longer id it prefixes), "tag:<tag>", or
"all"; an item starting with "-" removes what it matches
("analysis.,-tag:stock").

calibrate: --rows=FILE[,FILE] [--min-repeats=8]
                         repeated same-commit runs of each flow (one row per
                         repeat): prints the margin and floor the gate would
                         use and how many repeats would fail against the
                         others (exit 1 when any, or when a flow has too few)

gate options (the nightly 61k gate; design: perf-gate-61k, performance notes):
  --rows=FILE            tonight's rows (JSON lines)
  --history=DIR          the earlier nights (night-*.json, as `gate` writes them)
  --sha=SHA --date=ISO   the commit measured and the night's date
  --out=DIR              writes gate-summary.markdown, verdict.json and night.json here
  --pinned=FILE          JSON {flow id: seconds}: the reference a flow may not
                         exceed by more than --budget
  --window-json=FILE     the slot's window.json: only samples taken since its
                         started_epoch count (the file holds one night, this
                         is the second guard)
  --max-unusable-nights=N  fail the gate after N nights in a row with no usable
                         number (2)
  --samples=FILE         the perf slot's cpu-samples.jsonl: a night is unusable when
                         other processes used more than --max-foreign-cores (0.5)
                         of the perf CPUs in at least --max-polluted-fraction
                         (0.2) of the samples taken while the job ran
  --accepted=FILE        JSON {flow id: ISO date}: an accepted slowdown; the
                         flow's baseline starts again from that date
  --window=N --min-nights=N --min-margin=X --sigmas=X --min-floor=S
  --floor-fraction=X --budget=X
                         the thresholds (defaults 14, 5, 0.10, 3, 0.3, 0.05,
                         0.15); the floor in seconds is the largest of
                         --min-floor, --floor-fraction of the baseline and
                         --sigmas robust sigmas
                         exit 1 when a flow is red on 2 of the last 3 nights
                         (a flow red once is SUSPECT and exits 0)

run and check options:
  --scratch=DIR          workspaces, copies and logs (required)
  --repo=DIR             the repository with rules_dart/ and rules_flutter/
                         (default: two levels above the tools workspace)
  --bazel=CMD            the Bazel command, words split on spaces (default: bazel)
  --stock-env=FILE       a shell file whose exports make the stock tools'
                         environment (default: this process's environment)
  --runs=N               runs per flow, at least 5 for a baseline (default 5)
  --command-limit=MIN    the longest one command (set-up or timed) may run;
                         a flow that exceeds it is recorded as exceeded
                         (default 45)
  --passes=N             measure each flow N times back to back (default 1);
                         `agree --rows=FILE` compares the first two
  --arm=NAME:FLAGS       a paired run (run only; repeat for two or more arms):
                         each repeat measures every arm once, the order
                         alternating, with FLAGS (Bazel command flags split
                         on spaces, e.g. --arm=base: --arm=w:--watchfs)
                         added to the flow's command; the rows carry the
                         arm and the table the geometric mean of the paired
                         ratios to the first arm. Bazel flows only.
  --settle=SECONDS       wait up to this long before each timed run for the
                         1-minute load to fall under --noisy-load (default 0:
                         off); the row's notes say how long it waited and how
                         often the limit was reached
  --noisy-load=X         1-minute load above which a run is noisy (default:
                         a quarter of the processors); every run's load and
                         this threshold are printed and kept in the notes
  --android-bazelrc=FILE an rc file Android workspaces import
  --bazelrc-line=LINE    a line for every scratch workspace's .bazelrc.user
                         (a pub mirror); repeatable
  --option=KEY=VALUE     a setting of single flows: pub_lock, avd,
                         emulator_port, adb_port, system_image, corpus
  --reuse-scratch        keep a 10k-library (".2m.") workspace and its Bazel
                         output base from an earlier run in --scratch, so the
                         clean build is not paid again (refused for a scratch
                         of another tier; without it the tier is made fresh)
  --profile=off          do not write a Bazel profile for the timed command (rows
                         then lack the critical path, spawns, handleDiffs,
                         largest action and linked bytes)
  --keep-servers         leave the Bazel servers of the scratch workspaces
                         running (they are shut down at the end otherwise)
  --out=FILE             append the rows here
  --history=FILE         append one JSON line per (run, role) to this history file
  --ledger=FILE          also append the rows to this ledger, holding
  --ledger-lock=FILE     this lock with flock
disk options (also --scratch, which must hold no earlier count, --repo,
--bazel and --bazelrc-line):
  --example=NAME[,NAME]  linux, android (needs --bazelrc-line=
                         'common --repo_env=ANDROID_HOME=DIR'), web
                         (default: all three)
  --rules=DIR            the directory with rules_dart/ and rules_flutter/ to
                         build with (default: --repo); two unpacked release
                         archives count what a user of that release has
  --limits=FILE          check against the recorded sizes of this file
  --report=FILE          also write the tables here (markdown)
  --out=FILE             append the counts here (JSON lines)
  --counts=FILE[,FILE]   use these counts instead of building
  --record --how=TEXT    write the largest of the counts into --limits
pair options (also --scratch, which must hold no earlier pair, --flows,
--bazel, --bazelrc-line, --android-bazelrc, --option and --command-limit):
  --base=DIR, --head=DIR  repository checkouts to compare
  --pairs=N              pairs per flow, at least 10 (default 10)
  --report=FILE          write the markdown report here
  --out=FILE             append the rows here
check options:
  --baseline=FILE        rows to compare with
  --margin=X             allowed slowdown as a fraction (default 0.25)
  --floor=S              and in seconds (default 0.05)
  --memory-budgets=FILE  memory budgets (`budgets` writes them): per flow the
                         peak PSS of each role, the peak and steady PSS of the
                         server's process tree and the server's used heap after
                         GC, of the timed runs and of the set-up build; a figure
                         above its reference by more than the file's margin and
                         floor fails, and so does a role with no budget
  --memory-report=FILE   write the memory figures, references and limits here
                         (markdown)
  --memory-history=FILE[,FILE]
                         rows of earlier runs, one file per run: a figure over
                         its memory budget then fails only when it is also over
                         in one of them (2 of the last 3 with two files); a
                         file that does not parse is left out with a warning
  --rows=FILE[,FILE]     check these rows instead of measuring
''';

/// Joins all report tables with blank lines (instructions first, time last).
String renderTables(List<Row> rows) {
  final plain = rows.where((r) => r.arm == null).toList();
  return [
        instructionsTable(rows),
        pairedTable(rows),
        attributionTable(rows),
        if (plain.isNotEmpty || rows.isEmpty) planTable(rows),
      ].map((s) => s.trim()).where((s) => s.isNotEmpty).join('\n\n') +
      '\n';
}

/// Runs the harness with [args]; returns the exit code.
Future<int> bench(List<String> args) async {
  if (args.isEmpty || args.first == '-h' || args.first == '--help') {
    stdout.write(_usage);
    return args.isEmpty ? 2 : 0;
  }
  final opts = _Opts(args.skip(1).toList());
  try {
    switch (args.first) {
      case 'list':
        for (final f in catalogue()) {
          stdout.writeln('${f.id.padRight(40)} ${f.tags.join(',')}');
        }
        return 0;
      case 'run':
        final rows = await _measure(opts);
        return rows.every((r) => r.status != 'failed') ? 0 : 1;
      case 'check':
        return await _check(opts);
      case 'pair':
        return await _pair(opts);
      case 'budgets':
        return _budgets(opts);
      case 'gate':
        return _gate(opts);
      case 'calibrate':
        return _calibrate(opts);
      case 'disk':
        return await _disk(opts);
      case 'agree':
        return _agree(opts);
      case 'history':
        return _history(opts);
      case 'table':
        final rows = [
          for (final p in opts.required('rows').split(',')) ...readRows(p),
        ];
        final md = renderTables(rows);
        final out = opts['out'];
        if (out == null) {
          stdout.write(md);
        } else {
          File(out).writeAsStringSync(md);
        }
        return 0;
      case 'generate':
        return _generate(opts);
      default:
        stderr.write(_usage);
        return 2;
    }
  } on UsageError catch (e) {
    stderr.writeln('bench: ${e.message}');
    return 2;
  }
}

/// A missing or bad option.
final class UsageError implements Exception {
  /// The problem.
  const UsageError(this.message);

  /// What is wrong.
  final String message;
}

final class _Opts {
  _Opts(List<String> args) {
    for (final a in args) {
      if (!a.startsWith('--')) throw UsageError('unexpected argument $a');
      final eq = a.indexOf('=');
      final k = eq < 0 ? a.substring(2) : a.substring(2, eq);
      final v = eq < 0 ? 'true' : a.substring(eq + 1);
      (_m[k] ??= []).add(v);
    }
  }

  final _m = <String, List<String>>{};

  String? operator [](String k) => _m[k]?.last;

  List<String> all(String k) => _m[k] ?? const [];

  String required(String k) =>
      this[k] ?? (throw UsageError('--$k is required'));
}

/// The flows [spec] selects from [flows]: comma-separated items, each an
/// id, an id prefix ending in ".", `tag:<tag>` or `all`; an item starting
/// with `-` removes what it matches.
List<Flow> selectFlows(List<Flow> flows, String spec) {
  final out = <Flow>[];
  for (final item
      in spec.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty)) {
    final remove = item.startsWith('-');
    final part = remove ? item.substring(1) : item;
    final hit = switch (part) {
      // A flow tagged on_request runs only when named or selected by tag:
      // the full-parallelism clean build, above the program's job limit.
      'all' => flows.where((f) => !f.tags.contains('on_request')),
      _ when part.startsWith('tag:') => flows.where(
        (f) => f.tags.contains(part.substring(4)),
      ),
      _ => _byName(flows, part),
    }.toList();
    if (hit.isEmpty)
      throw UsageError('no flow matches "$part" (see `bench list`)');
    if (remove) {
      out.removeWhere(hit.contains);
      continue;
    }
    for (final f in hit) {
      if (!out.contains(f)) out.add(f);
    }
  }
  return out;
}

/// The flow named [part], or else every flow whose id starts with it.
Iterable<Flow> _byName(List<Flow> flows, String part) {
  final exact = flows.where((f) => f.id == part).toList();
  return exact.isNotEmpty ? exact : flows.where((f) => f.id.startsWith(part));
}

/// `flutter-<version>+dart-<version>` of the stock tools, or `dart-<version>`
/// without Flutter, or `unknown`.
Future<String> _sdk(Map<String, String> env) async {
  try {
    final f = await runCmd(
      Cmd(['flutter', '--version', '--machine'], cwd: '/', env: env),
    );
    if (f.ok) {
      final j = jsonDecode(f.stdout.substring(f.stdout.indexOf('{')));
      return 'flutter-${j['frameworkVersion']}+dart-${(j['dartSdkVersion'] as String).split(' ').first}';
    }
  } on Object {
    // No Flutter on PATH.
  }
  try {
    final d = await runCmd(Cmd(['dart', '--version'], cwd: '/', env: env));
    final m = RegExp(r'version: (\S+)').firstMatch(d.stdout + d.stderr);
    if (m != null) return 'dart-${m.group(1)}';
  } on Object {
    // No Dart on PATH.
  }
  return 'unknown';
}

/// The repository the options name, or the one `bazel run` runs in.
String _repo(_Opts o) {
  final ws = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  return o['repo'] ??
      (ws == null
          ? throw const UsageError('--repo is required outside `bazel run`')
          : Directory('$ws/../..').resolveSymbolicLinksSync());
}

List<String> _bazel(_Opts o) =>
    (o['bazel'] ?? 'bazel').split(' ').where((s) => s.isNotEmpty).toList();

Future<Ctx> _ctx(
  _Opts o, {
  _Side? side,
  RootInsnCounter? rootInsn,
  Set<int> preExistingServerPids = const {},
}) async {
  final stockEnv = await _stockEnv(o['stock-env']);
  final scratch = side?.scratch ?? o.required('scratch');
  Directory(scratch).createSync(recursive: true);
  final repo = side?.repo ?? _repo(o);
  final runs = int.tryParse(o['runs'] ?? '5');
  if (runs == null || runs < 1)
    throw const UsageError('--runs must be at least 1');
  final limit = int.tryParse(o['command-limit'] ?? '45');
  if (limit == null || limit < 1)
    throw const UsageError('--command-limit must be at least 1 minute');
  commandLimit = Duration(minutes: limit);
  final List<Arm> arms;
  try {
    arms = parseArms(o.all('arm'));
  } on FormatException catch (e) {
    throw UsageError(e.message);
  }
  final options = <String, String>{};
  for (final kv in o.all('option')) {
    final eq = kv.indexOf('=');
    if (eq < 1) throw UsageError('--option=$kv is not KEY=VALUE');
    options[kv.substring(0, eq)] = kv.substring(eq + 1);
  }
  final commit = await runCmd(
    Cmd(['git', 'rev-parse', '--short=12', 'HEAD'], cwd: repo),
  );
  return Ctx(
    repo: repo,
    scratch: Directory(scratch).absolute.path,
    bazel: _bazel(o),
    stockEnv: stockEnv,
    sdk: await _sdk(stockEnv),
    runs: runs,
    noisyLoad:
        double.tryParse(o['noisy-load'] ?? '') ??
        Platform.numberOfProcessors / 4,
    settle: Duration(seconds: int.tryParse(o['settle'] ?? '0') ?? 0),
    bazelrcLines: o.all('bazelrc-line'),
    androidBazelrc: o['android-bazelrc'],
    options: options,
    commit: commit.ok ? commit.stdout.trim() : null,
    arms: arms,
    reuseScratch: o['reuse-scratch'] != null,
    profile: side == null && o['profile'] != 'off',
    outputBases: side == null ? null : '${Directory(scratch).absolute.path}/ob',
    // A disk or remote cache would hand one side the other side's results.
    commandFlags: side == null
        ? const []
        : const ['--disk_cache=', '--remote_cache='],
    rootInsn: rootInsn,
    preExistingServerPids: preExistingServerPids,
  );
}

/// One checkout of a paired comparison and its own scratch directory.
typedef _Side = ({String repo, String scratch});

Future<int> _pair(_Opts o) async {
  for (final k in ['arm', 'repo', 'runs', 'passes', 'settle']) {
    if (o[k] != null) throw UsageError('--$k is not an option of `pair`');
  }
  final pairs = int.tryParse(o['pairs'] ?? '$minPairs');
  if (pairs == null || pairs < minPairs) {
    throw const UsageError('--pairs must be at least $minPairs');
  }
  final scratch = o.required('scratch');
  final sides = <_Side>[];
  for (final name in ['base', 'head']) {
    final repo = Directory(o.required(name)).absolute.path;
    if (!Directory('$repo/rules_dart').existsSync()) {
      throw UsageError('--$name=$repo is not a checkout of the repository');
    }
    final dir = '$scratch/$name';
    if (Directory(dir).existsSync()) {
      throw UsageError('$dir exists: `pair` needs a new --scratch');
    }
    sides.add((repo: repo, scratch: dir));
  }
  final flows = o.required('flows');
  // A flow holds state, so each side has its own.
  final baseFlows = selectFlows(catalogue(), flows);
  final headFlows = selectFlows(catalogue(), flows);
  for (final f in baseFlows) {
    if (f is! BazelFlow) {
      throw UsageError('`pair` needs Bazel build or test flows, not ${f.id}');
    }
  }
  final preExisting = const Host().bazelServers().keys.toSet();
  final rootInsn = RootInsnCounter.open();
  final base = await _ctx(
    o,
    side: sides[0],
    rootInsn: rootInsn,
    preExistingServerPids: preExisting,
  );
  final head = await _ctx(
    o,
    side: sides[1],
    rootInsn: rootInsn,
    preExistingServerPids: preExisting,
  );
  final results = <PairResult>[];
  try {
    for (final (i, flow) in baseFlows.indexed) {
      stdout.writeln('${flow.id}: ${flow.describe(base)}');
      final result = await measurePair(
        base: flow,
        head: headFlows[i],
        baseCtx: base,
        headCtx: head,
        pairs: pairs,
        say: stdout.writeln,
      );
      results.add(result);
      stdout.writeln(result.line);
      final out = o['out'];
      if (out != null) appendRows(out, pairRows(result, flow, base, head));
      final report = o['report'];
      if (report != null) {
        File(report).writeAsStringSync(
          pairReport(results, base: base.commit, head: head.commit),
        );
      }
    }
    if (o['report'] == null) {
      stdout.write(pairReport(results, base: base.commit, head: head.commit));
    }
  } finally {
    for (final c in [base, head]) {
      for (final ws in c.workspaces) {
        await runCmd(
          Cmd([...c.bazelFor(ws), 'shutdown'], cwd: ws, env: c.stockEnv),
        );
      }
    }
    rootInsn.close();
  }
  return results.every((r) => r.error == null) ? 0 : 1;
}

/// The variables that sourcing [file] in a shell sets or changes, on top of
/// this process's environment; none without a file. Only these are passed
/// and logged, so a log never holds the inherited environment.
Future<Map<String, String>> _stockEnv(String? file) async {
  if (file == null) return const {};
  final d = await must(
    Cmd(['bash', '-c', r'. "$0" >/dev/null && env -0', file], cwd: '/'),
  );
  return {
      for (final kv in d.stdout.split('\u0000'))
        if (kv.contains('=') &&
            Platform.environment[kv.substring(0, kv.indexOf('='))] !=
                kv.substring(kv.indexOf('=') + 1))
          kv.substring(0, kv.indexOf('=')): kv.substring(kv.indexOf('=') + 1),
    }
    ..remove('_')
    ..remove('SHLVL')
    ..remove('PWD')
    ..remove('OLDPWD');
}

Future<List<Row>> _measure(_Opts o) async {
  final preExisting = const Host().bazelServers().keys.toSet();
  final rootInsn = RootInsnCounter.open();
  final c = await _ctx(
    o,
    rootInsn: rootInsn,
    preExistingServerPids: preExisting,
  );
  final flows = selectFlows(catalogue(), o.required('flows'));
  for (final f in flows) {
    if (c.arms.isNotEmpty && !f.takesArms) {
      throw UsageError(
        '--arm needs Bazel flows, and ${f.id} is not one (see `bench list`)',
      );
    }
  }
  final passes = int.tryParse(o['passes'] ?? '1') ?? 1;
  final rows = <Row>[];
  try {
    for (final f in [
      for (final f in flows)
        for (var p = 0; p < passes; p++) f,
    ]) {
      stdout.writeln('${f.id}: ${f.describe(c)}');
      final got = await measureArms(f, c, say: stdout.writeln);
      rows.addAll(got);
      for (final row in got) {
        stdout.writeln(
          '${f.id}${row.arm == null ? '' : ' [${row.arm}]'}: ${row.status}'
          '${row.noisy ? ' (noisy)' : ''}',
        );
        _printFlowSummary(row);
      }
      final out = o['out'];
      if (out != null) appendRows(out, got);
      final history = o['history'];
      if (history != null) {
        appendHistory(history, [
          for (final r in got) ...historyEntriesFromRow(r),
        ]);
      }
      final ledger = o['ledger'];
      if (ledger != null) {
        await appendToLedger(ledger, o.required('ledger-lock'), got, c.scratch);
      }
    }
    if (c.arms.isNotEmpty) stdout.write('\n${pairedTable(rows)}');
  } finally {
    await stopEmulator(c);
    if (o['keep-servers'] == null) {
      for (final ws in c.workspaces) {
        await runCmd(Cmd([...c.bazel, 'shutdown'], cwd: ws, env: c.stockEnv));
      }
    }
    rootInsn.close();
  }
  return rows;
}

void _printFlowSummary(Row row) {
  final hasInsn =
      row.extra.containsKey('instructions') ||
      row.extra.containsKey('instructions_status');
  if (hasInsn) {
    final insn = InsnSummary.fromExtra(row.extra);
    final pct = insn.roleCoveragePct;
    final cov = pct == null ? '' : ' (roles cover ${pct.toStringAsFixed(0)} %)';
    stdout.writeln('  instructions: ${insn.display}$cov');
    if (insn.counted) {
      for (final e in insn.byRole.entries) {
        stdout.writeln('    ${e.key}: ${formatInsn(e.value)} instructions');
      }
      for (final e in insn.unreadRoles.entries) {
        stdout.writeln('    ${e.key}: unread (${e.value})');
      }
    }
  }
  _printMemorySummary(row);
  if (row.median != null) {
    stdout.writeln(
      '  time: median ${row.median} ${row.unit}, '
      'range ${row.runs.reduce((a, b) => a < b ? a : b)}-'
      '${row.runs.reduce((a, b) => a > b ? a : b)}',
    );
  }
}

int _history(_Opts o) {
  final file = o.required('file');
  final last = int.tryParse(o['last'] ?? '10');
  if (last == null || last < 1) {
    throw const UsageError('--last must be at least 1');
  }
  final entries = File(file).existsSync()
      ? readHistory(file)
      : <HistoryEntry>[];
  stdout.write(
    formatHistoryLast(
      entries,
      count: last,
      flow: o['flow'],
      role: o['role'],
      perKey: o['per-key'] != null,
    ),
  );
  return 0;
}

void _printMemorySummary(Row row) {
  void show(
    String label,
    Object? rssList,
    Object? pssList,
    Object? hwmList,
    Object? steadyRssList,
    Object? steadyPssList,
    Object? byRoleList,
    Object? heapUsedList,
    Object? heapGcList,
    Object? heapMaxList,
  ) {
    num? lastNum(Object? v) {
      if (v is! List) return null;
      for (final e in v.reversed) {
        if (e is num && e > 0) return e;
      }
      return null;
    }

    final rss = lastNum(rssList);
    if (rss == null) return;
    final pss = lastNum(pssList);
    final hwm = lastNum(hwmList);
    final steadyRss = lastNum(steadyRssList);
    final steadyPss = lastNum(steadyPssList);
    final heapUsed = lastNum(heapUsedList);
    final heapGc = lastNum(heapGcList);
    final heapMax = lastNum(heapMaxList);
    final parts = <String>[
      'peak RSS ${rss.toStringAsFixed(1)} MB',
      if (pss != null) 'peak PSS ${pss.toStringAsFixed(1)} MB',
      if (hwm != null) 'peak VmHWM ${hwm.toStringAsFixed(1)} MB',
      if (steadyRss != null) 'steady RSS ${steadyRss.toStringAsFixed(1)} MB',
      if (steadyPss != null) 'steady PSS ${steadyPss.toStringAsFixed(1)} MB',
      if (heapUsed != null || heapGc != null || heapMax != null)
        'server heap ${heapUsed?.toStringAsFixed(0) ?? '?'}/'
            '${heapGc?.toStringAsFixed(0) ?? '?'}/'
            '${heapMax?.toStringAsFixed(0) ?? '?'} MB (used/gc/max)',
    ];
    stdout.writeln('  $label: ${parts.join(', ')}');
    if (byRoleList is List) {
      for (final entry in byRoleList.reversed) {
        if (entry is Map && entry.isNotEmpty) {
          for (final e in entry.entries) {
            final v = e.value;
            if (v is Map) {
              stdout.writeln(
                '    ${e.key} (x${v['pids']}): '
                'peak RSS ${v['peak_rss_mb']} MB, '
                'PSS ${v['peak_pss_mb']} MB, '
                'VmHWM ${v['peak_vm_hwm_mb']} MB, '
                'steady RSS ${v['steady_rss_mb']} MB',
              );
            }
          }
          break;
        }
      }
    }
  }

  show(
    'setup memory',
    row.extra['setup_peak_rss_mb'],
    row.extra['setup_peak_pss_mb'],
    row.extra['setup_peak_vm_hwm_mb'],
    row.extra['setup_steady_rss_mb'],
    row.extra['setup_steady_pss_mb'],
    row.extra['setup_memory_by_role'],
    row.extra['setup_server_heap_used_mb'],
    row.extra['setup_server_heap_used_after_gc_mb'],
    row.extra['setup_server_heap_max_mb'],
  );
  show(
    'memory',
    row.extra['peak_rss_mb'],
    row.extra['peak_pss_mb'],
    row.extra['peak_vm_hwm_mb'],
    row.extra['steady_rss_mb'],
    row.extra['steady_pss_mb'],
    row.extra['memory_by_role'],
    row.extra['server_heap_used_mb'],
    row.extra['server_heap_used_after_gc_mb'],
    row.extra['server_heap_max_mb'],
  );
}

List<Night> _readNights(String dir) => [
  for (final f
      in Directory(dir).listSync().whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path)))
    if (f.uri.pathSegments.last.startsWith('night-') &&
        f.path.endsWith('.json'))
      Night.fromJson(
        (jsonDecode(f.readAsStringSync()) as Map).cast<String, Object?>(),
      ),
];

int? _windowStart(_Opts o) {
  final w = o['window-json'];
  if (w == null) return null;
  final f = File(w);
  if (!f.existsSync()) throw UsageError('--window-json $w does not exist');
  final e = (jsonDecode(f.readAsStringSync()) as Map)['started_epoch'];
  if (e is! num) {
    throw UsageError('$w has no started_epoch: the slot that wrote it is old');
  }
  return e.toInt();
}

({String? reason, String? note}) _pollution(_Opts o) {
  final f = File(o['samples']!);
  if (!f.existsSync()) {
    throw UsageError('--samples ${f.path} does not exist');
  }
  try {
    return pollution(
      [
        for (final line in f.readAsLinesSync())
          if (line.trim().startsWith('{'))
            (jsonDecode(line) as Map).cast<String, Object?>(),
      ],
      maxForeignCores: double.parse(o['max-foreign-cores'] ?? '0.5'),
      maxFraction: double.parse(o['max-polluted-fraction'] ?? '0.2'),
      since: _windowStart(o),
    );
  } on StateError catch (e) {
    throw UsageError('${f.path}: ${e.message}');
  }
}

int _calibrate(_Opts o) {
  final rows = [for (final p in o.required('rows').split(',')) ...readRows(p)];
  final lines = calibrate(rows, minRepeats: int.parse(o['min-repeats'] ?? '8'));
  final ids = {for (final r in rows) r.id};
  final left = ids.difference({for (final c in lines) c.id});
  stdout.write(calibrationTable(lines));
  if (left.isNotEmpty) {
    stdout.writeln(
      '\nToo few usable repeats: ${(left.toList()..sort()).join(', ')}',
    );
  }
  return lines.any((c) => c.falseReds > 0 || c.tooManyDropped) ||
          left.isNotEmpty
      ? 1
      : 0;
}

int _gate(_Opts o) {
  final sha = o.required('sha');
  final tonight = Night(
    date: o['date'] ?? DateTime.now().toIso8601String(),
    sha: sha,
    rows: readRows(o.required('rows')),
  );
  final history = o['history'] == null ? <Night>[] : _readNights(o['history']!);
  final pinned = o['pinned'] == null
      ? <String, double>{}
      : {
          for (final e in (jsonDecode(
            File(o['pinned']!).readAsStringSync(),
          ) as Map).entries)
            e.key as String: (e.value as num).toDouble(),
        };
  final accepted = o['accepted'] == null
      ? <String, String>{}
      : {
          for (final e in (jsonDecode(
            File(o['accepted']!).readAsStringSync(),
          ) as Map).entries)
            e.key as String: e.value as String,
        };
  final sampled = o['samples'] == null
      ? (reason: null as String?, note: null as String?)
      : _pollution(o);
  double d(String k, double dflt) => double.parse(o[k] ?? '$dflt');
  final verdicts = judge(
    tonight,
    history,
    pinned: pinned,
    accepted: accepted,
    polluted: sampled.reason,
    config: GateConfig(
      window: int.parse(o['window'] ?? '14'),
      minNights: int.parse(o['min-nights'] ?? '5'),
      minMargin: d('min-margin', 0.10),
      sigmas: d('sigmas', 3.0),
      minFloorSeconds: d('min-floor', 0.3),
      floorFraction: d('floor-fraction', 0.05),
      budget: d('budget', 0.15),
    ),
  );
  final allPass = lastAllPassSha(history);
  final streak = unusableStreak({
    for (final v in verdicts) v.id: v.outcome,
  }, history);
  final alert = streak >= int.parse(o['max-unusable-nights'] ?? '2');
  final md = summaryTable(
    verdicts,
    sha: sha,
    allPass: allPass,
    creepChecked: pinned.isNotEmpty,
    notes: [
      if (sampled.note != null) sampled.note!,
      if (alert)
        'ALERT: $streak nights in a row gave no usable number (polluted, noisy or failed): there is no gate until that stops.',
    ],
  );
  final out = Directory(o.required('out'))..createSync(recursive: true);
  File('${out.path}/gate-summary.markdown').writeAsStringSync(md);
  File('${out.path}/verdict.json').writeAsStringSync(
    verdictJson(verdicts, sha: sha, allPass: allPass, unusableNights: streak),
  );
  File('${out.path}/night.json')
      .writeAsStringSync(jsonEncode(recorded(tonight, verdicts).toJson()));
  stdout.write(md);
  return verdicts.any((v) => v.red) || alert ? 1 : 0;
}

Future<int> _check(_Opts o) async {
  if (o.all('arm').isNotEmpty) {
    throw const UsageError(
      '--arm is for `run`; `check` compares each flow with its baseline row',
    );
  }
  final baselineFile = o['baseline'];
  final budgetsFile = o['memory-budgets'];
  if (baselineFile == null && budgetsFile == null) {
    throw const UsageError('--baseline or --memory-budgets is required');
  }
  final baseline = baselineFile == null ? null : readRows(baselineFile);
  final budgets = budgetsFile == null
      ? null
      : MemoryBudgets.fromJson(
          (jsonDecode(File(budgetsFile).readAsStringSync()) as Map)
              .cast<String, Object?>(),
        );
  final given = o['rows'];
  final rows = given == null
      ? await _measure(o)
      : [for (final p in given.split(',')) ...readRows(p)];
  final verdicts = [
    if (baseline != null)
      ...compareRows(
        rows,
        baseline,
        margin: double.parse(o['margin'] ?? '0.25'),
        floor: double.parse(o['floor'] ?? '0.05'),
      ),
    if (budgets != null)
      ...checkMemory(
        rows,
        budgets,
        history: readRowFiles(
          (o['memory-history'] ?? '').split(',').where((p) => p.isNotEmpty),
          (w) => stderr.writeln('warning: --memory-history $w'),
        ),
      ),
  ];
  if (budgets != null) {
    final report = memoryReport(rows, budgets);
    final out = o['memory-report'];
    if (out == null) {
      stdout.write(report);
    } else {
      File(out).writeAsStringSync(report);
    }
  }
  for (final v in verdicts) {
    stdout.writeln('${v.pass ? 'PASS' : 'FAIL'} ${v.id}: ${v.summary}');
    for (final f in v.failures) {
      stdout.writeln('     $f');
    }
  }
  return verdicts.every((v) => v.pass) ? 0 : 1;
}

int _budgets(_Opts o) {
  final rows = [for (final p in o.required('rows').split(',')) ...readRows(p)];
  final budgets = deriveBudgets(
    rows,
    margin: double.parse(o['margin'] ?? '0.15'),
    floorMb: double.parse(o['floor-mb'] ?? '32'),
    how: o['how'] ?? '',
  );
  if (budgets.flows.isEmpty) {
    throw const UsageError('no ok rows with memory figures in --rows');
  }
  File(o.required('out')).writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(budgets.toJson())}\n',
  );
  for (final id in budgets.flows.keys) {
    stdout.writeln(id);
    final values = <String, List<double>>{};
    for (final r in rows) {
      if (r.id != id || r.status != 'ok') continue;
      for (final e in memoryFigures(r).entries) {
        if (budgeted(e.key)) (values[e.key] ??= []).add(e.value);
      }
    }
    for (final k in values.keys.toList()..sort()) {
      final v = values[k]!;
      final lo = v.reduce(math.min);
      final hi = v.reduce(math.max);
      stdout.writeln(
        '  $k: ${lo.toStringAsFixed(1)}-${hi.toStringAsFixed(1)} MB '
        'over ${v.length} rows (spread ${lo == 0 ? '-' : '${((hi / lo - 1) * 100).toStringAsFixed(0)}%'}), '
        'limit ${budgets.limit(budgets.flows[id]![k]!).toStringAsFixed(1)} MB',
      );
    }
  }
  return 0;
}

Future<int> _disk(_Opts o) async {
  final counts = <DiskCount>[];
  final earlier = o['counts'];
  if (earlier != null) {
    counts.addAll([
      for (final path in earlier.split(','))
        for (final line in File(path).readAsLinesSync())
          DiskCount.fromJson((jsonDecode(line) as Map).cast<String, Object?>()),
    ]);
  } else {
    final repo = _repo(o);
    final names =
        o['example']?.split(',') ?? [for (final e in diskExamples) e.id];
    final examples = [
      for (final name in names)
        diskExamples.firstWhere(
          (e) => e.id == name,
          orElse: () => throw UsageError('no example is named $name'),
        ),
    ];
    for (final example in examples) {
      final count = await measureDisk(
        example,
        repo: repo,
        rules: o['rules'] ?? repo,
        scratch: Directory(o.required('scratch')).absolute.path,
        bazel: _bazel(o),
        rcLines: o.all('bazelrc-line'),
      );
      counts.add(count);
      final out = o['out'];
      if (out != null) {
        File(out)
            .writeAsStringSync('${jsonEncode(count)}\n', mode: FileMode.append);
      }
    }
  }
  final file = o['limits'];
  final limits = file == null
      ? null
      : DiskLimits.fromJson(
          (jsonDecode(File(file).readAsStringSync()) as Map)
              .cast<String, Object?>(),
        );
  if (o['record'] != null) {
    if (limits == null) throw const UsageError('--record needs --limits');
    final recorded = limits.record(counts, how: o.required('how'));
    File(file!).writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(recorded)}\n',
    );
    return 0;
  }
  final report = counts.map((c) => diskReport(c, limits)).join('\n');
  stdout.write(report);
  final reportFile = o['report'];
  if (reportFile != null) File(reportFile).writeAsStringSync(report);
  if (limits == null) return 0;
  // GitHub shows a line of this form on the run's page.
  String mark(String level) =>
      Platform.environment['GITHUB_ACTIONS'] == 'true' ? '::$level::' : '';
  var failed = false;
  for (final c in counts) {
    final (:over, :under) = checkDisk(c, limits);
    for (final row in over) {
      failed = true;
      stdout.writeln('${mark('error')}FAIL ${c.id}: over the limit: $row');
    }
    for (final row in under) {
      stdout.writeln(
        '${mark('warning')}${c.id}: lower the recorded size in $file: $row',
      );
    }
  }
  return failed ? 1 : 0;
}

int _agree(_Opts o) {
  final Map<String, Row> a;
  final Map<String, Row> b;
  final both = o['rows'];
  if (both != null) {
    // One file with two passes of each flow: the first row of an id
    // against the second.
    a = {};
    b = {};
    for (final r in readRows(both)) {
      if (!a.containsKey(r.id)) {
        a[r.id] = r;
      } else {
        b.putIfAbsent(r.id, () => r);
      }
    }
  } else {
    a = {for (final r in readRows(o.required('a'))) r.id: r};
    b = {for (final r in readRows(o.required('b'))) r.id: r};
  }
  var ok = true;
  for (final id in a.keys) {
    final x = a[id]!;
    final y = b[id];
    if (y == null || x.runs.isEmpty || y.runs.isEmpty) {
      stdout.writeln('SKIP $id: not in both runs with numbers');
      continue;
    }
    final sx = Summary(x.runs);
    final sy = Summary(y.runs);
    final good = agree(sx, sy);
    ok &= good;
    stdout.writeln(
      '${good ? 'AGREE' : 'DIFFER'} $id: ${sx.median} (${sx.min}-${sx.max}) and '
      '${sy.median} (${sy.min}-${sy.max})${x.noisy || y.noisy ? ' (noisy)' : ''}',
    );
  }
  return ok ? 0 : 1;
}

/// One `--structure=real` knob: its flag, whether it is a whole number, and its allowed range.
typedef _Knob = ({String flag, bool whole, num min, num max});

const _knobs = <_Knob>[
  (flag: 'scc-share-big', whole: false, min: 0, max: 1),
  (flag: 'scc-share-small', whole: false, min: 0, max: 1),
  (flag: 'small-cycles', whole: false, min: 0, max: 1),
  (flag: 'medium-cycles', whole: false, min: 0, max: 1),
  (flag: 'mean-imports', whole: false, min: 0, max: 50),
  (flag: 'back-edges', whole: false, min: 0, max: 10),
  (flag: 'part-every', whole: true, min: 2, max: 100000),
  (flag: 'export-share', whole: false, min: 0, max: 1),
  (flag: 'hub-share', whole: false, min: 0, max: 1),
  (flag: 'layers', whole: true, min: 1, max: 1000),
];

/// The knobs of `--names=v2` and `--seed`, checked the same way (they are not `--structure=real` knobs).
const _nameKnobs = <_Knob>[
  (flag: 'shared-rate', whole: false, min: 0, max: 1),
  (flag: 'shared-pool', whole: true, min: 1, max: 60),
  (flag: 'seed', whole: true, min: 0, max: 0x7fffffff),
  (flag: 'scale', whole: false, min: 0.01, max: 1),
];

/// The value of knob [flag] in [o], or [fallback] when it is not given; a value that is not a number of the right
/// kind or is out of range is an error naming the flag.
num _knob(_Opts o, String flag, num fallback) {
  final k = [..._knobs, ..._nameKnobs].firstWhere((k) => k.flag == flag);
  final text = o[flag];
  if (text == null) return fallback;
  final value = k.whole ? int.tryParse(text) : double.tryParse(text);
  final kind = k.whole ? 'a whole number' : 'a number';
  if (value == null || !value.isFinite) {
    throw UsageError('--$flag=$text is not $kind');
  }
  if (value < k.min || value > k.max) {
    throw UsageError('--$flag=$text is out of range (${k.min} to ${k.max})');
  }
  return value;
}

/// The import structure `--structure=flat|real` and its knobs ask for (flat, the v1 tree, by default).
Structure _structure(_Opts o) {
  final kind = o['structure'] ?? 'flat';
  if (kind == 'flat') {
    for (final k in _knobs) {
      if (o[k.flag] != null) {
        throw UsageError('--${k.flag} needs --structure=real');
      }
    }
    return const Structure.v1();
  }
  if (kind != 'real') {
    throw UsageError('unknown --structure=$kind (flat, real)');
  }
  const real = Structure.v3();
  final small = _knob(o, 'small-cycles', real.smallCycleShare).toDouble();
  final medium = _knob(o, 'medium-cycles', real.mediumCycleShare).toDouble();
  if (small + medium > 1) {
    throw UsageError('--small-cycles plus --medium-cycles is more than 1');
  }
  return Structure.v3(
    sccShareBig: _knob(o, 'scc-share-big', real.sccShareBig).toDouble(),
    sccShareSmall: _knob(o, 'scc-share-small', real.sccShareSmall).toDouble(),
    smallCycleShare: small,
    mediumCycleShare: medium,
    meanImports: _knob(o, 'mean-imports', real.meanImports).toDouble(),
    coreBackEdges: _knob(o, 'back-edges', real.coreBackEdges).toDouble(),
    partEvery: _knob(o, 'part-every', real.partEvery).toInt(),
    exportShare: _knob(o, 'export-share', real.exportShare).toDouble(),
    hubShare: _knob(o, 'hub-share', real.hubShare).toDouble(),
    layers: _knob(o, 'layers', real.layers).toInt(),
  );
}

/// The names `--names=v1|v2` asks for (v2, a package's own names, by default); the shared-name knobs are v2's.
NameStyle _names(_Opts o) {
  final kind = o['names'] ?? 'v2';
  if (kind == 'v1') {
    for (final flag in ['shared-rate', 'shared-pool']) {
      if (o[flag] != null) throw UsageError('--$flag needs --names=v2');
    }
    return NameStyle.colliding;
  }
  if (kind != 'v2') throw UsageError('unknown --names=$kind (v1, v2)');
  return NameStyle.unique;
}

int _generateProfile(_Opts o, String repo) {
  final name = o['profile']!;
  if (name != 'app61k' && name != 'app61k-tiny') {
    throw UsageError('unknown --profile=$name (app61k, app61k-tiny)');
  }
  final base = name == 'app61k' ? const AppProfile() : const AppProfile.tiny();
  final scale = _knob(o, 'scale', 1).toDouble();
  final seeded = (scale == 1 ? base : base.scaled(scale)).withSeed(
    _knob(o, 'seed', base.seed).toInt(),
  );
  final profile = seeded
      .withStructure(_structure(o))
      .withNames(
        _names(o),
        rate: _knob(o, 'shared-rate', seeded.sharedRate).toDouble(),
        pool: _knob(o, 'shared-pool', seeded.sharedPool).toInt(),
      );
  final plan = planApp(profile);
  final archives = o['rules-archives'];
  writeApp(
    plan,
    o.required('out'),
    repo,
    lock: '$repo/rules_dart/tools/perf/data/app61k.pubspec.lock',
    archives: archives == null ? const {} : parseRuleArchives(archives),
  );
  stdout.writeln(
    'wrote ${profile.name}: ${plan.totalFiles} files, '
    '${plan.packages.length} packages, ${plan.totalTests} tests',
  );
  return 0;
}

int _generate(_Opts o) {
  final n = int.parse(o['libraries'] ?? '2000');
  final shape = Shape.values.byName(o['shape'] ?? 'deep');
  final lines = int.tryParse(o['lines'] ?? '');
  final s = GraphSpec(
    libraries: n,
    shape: shape,
    flutter: o['flutter'] == 'true',
    packageTest: o['package-test'] == 'true',
    binary: o['binary'] == 'true',
    methods: lines == null ? 0 : GraphSpec.methodsFor(lines, n),
  );
  final ws = Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  final repo =
      o['repo'] ??
      (ws == null ? null : Directory('$ws/../..').resolveSymbolicLinksSync());
  if (repo == null)
    throw const UsageError('--repo is required outside `bazel run`');
  if (o['profile'] != null) return _generateProfile(o, repo);
  final hub = s.flutter || s.packageTest;
  writeBazelGraph(
    s,
    o.required('out'),
    repo,
    lock: !hub
        ? null
        : s.flutter
        ? '$repo/rules_flutter/e2e/linux_example/pubspec.lock'
        : '$repo/rules_dart/tools/e2e_runner/pubspec.lock',
  );
  final twin = o['twin'];
  if (twin != null) writeStockTwin(s, twin);
  stdout.writeln('wrote ${s.name}: ${s.layers} layers x ${s.width} libraries');
  return 0;
}
