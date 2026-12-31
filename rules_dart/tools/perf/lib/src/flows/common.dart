/// The two shapes most flows take: a Bazel command in a workspace, and a
/// stock-tool command in the stock copy of the same project.
library;

import 'dart:io';

import '../bazel.dart';
import '../flow.dart';
import '../host.dart';
import '../insn.dart';
import '../proc.dart';
import '../server_heap.dart';
import '../workspace.dart';

/// Where a flow's workspace comes from: made (copied or generated) on first
/// use and kept.
typedef WorkspaceFn = Future<String> Function(Ctx c);

/// How an edit changes a file, given a fresh number.
enum EditKind {
  /// A statement inserted after the anchor line (a body edit).
  body,

  /// A public declaration appended (an API edit).
  api,

  /// A private Kotlin function appended.
  kotlin,

  /// The anchor text replaced by [EditSpec.to] with `{n}` the number.
  replace,
}

/// One edit, applied with a new number before every run and undone at the
/// end.
final class EditSpec {
  /// An edit of [file] (relative to the workspace).
  const EditSpec(this.file, this.kind, {this.anchor, this.to});

  /// The edited file, relative to the workspace root.
  final String file;

  /// What the edit does.
  final EditKind kind;

  /// The line a body edit goes after, or the text a replace edit replaces.
  final String? anchor;

  /// What a replace edit writes, with `{n}` for the number.
  final String? to;

  /// The edit in words, for the notes.
  String get describe => switch (kind) {
    EditKind.body => 'body edit in $file (a new local after "$anchor")',
    EditKind.api => 'API edit in $file (a public function appended)',
    EditKind.kotlin => 'Kotlin edit in $file (a private function appended)',
    EditKind.replace => 'edit in $file ("$anchor" becomes "$to")',
  };
}

/// The files of one workspace an [EditSpec] list touched.
final class Edits {
  final Map<String, Edited> _files = {};

  /// Applies [spec] in [root] with the number [n].
  void apply(String root, EditSpec spec, int n) {
    final path = resolveGlob('$root/${spec.file}');
    final f = _files[path] ??= Edited(path);
    switch (spec.kind) {
      case EditKind.body:
        f.insertAfter(spec.anchor!, dartBodyLine(n));
      case EditKind.api:
        f.append(dartApiDecl(n));
      case EditKind.kotlin:
        f.append(kotlinDecl(n));
      case EditKind.replace:
        f.replace(spec.anchor!, spec.to!.replaceAll('{n}', '$n'));
    }
  }

  /// Restores every touched file.
  void restore() {
    for (final f in _files.values) {
      f.restore();
    }
    _files.clear();
  }
}

/// A Bazel command in a workspace, timed by Bazel's own "Elapsed time" (it
/// leaves out a wait for a build slot of a wrapper), with the actions that
/// ran from the execution log.
final class BazelFlow extends Flow {
  /// A Bazel flow.
  BazelFlow({
    required this.id,
    required this.tool,
    required this.corpus,
    required this.flow,
    required this.state,
    required this.tags,
    required this.workspace,
    required this.command,
    required this.targets,
    this.edits = const [],
    this.warm = false,
    this.clean = false,
    this.cleanArgs = const [],
    this.warmUp = true,
    this.setUpSteps = const [],
    this.extraPrepare,
    this.coldServer = false,
  });

  @override
  final String id;
  @override
  final String tool;
  @override
  final String corpus;
  @override
  final String flow;
  @override
  final String state;
  @override
  final Set<String> tags;
  @override
  final bool warm;

  /// Shut the Bazel server down before each run's edit, so the timed
  /// command starts a server and loads the workspace from disk.
  final bool coldServer;

  /// The workspace.
  final WorkspaceFn workspace;

  /// The command and its flags (`['build', '-c', 'dbg']`).
  final List<String> command;

  /// The targets (or query) after the flags.
  final List<String> targets;

  /// Edits made before each run.
  final List<EditSpec> edits;

  /// `bazel clean` before each run (plus [cleanArgs] on the timed command).
  final bool clean;

  /// Flags the timed command adds in a clean flow (`--disk_cache=`).
  final List<String> cleanArgs;

  /// Whether set-up builds the targets once, so the first run is warm.
  final bool warmUp;

  /// Bazel commands run once at set-up, before the warm-up.
  final List<List<String>> setUpSteps;

  /// Anything else to do before a run (untimed).
  final Future<void> Function(Ctx c, String ws, int run)? extraPrepare;

  late String _ws;
  Bazel? _bazel;
  final _edits = Edits();
  Arm? _arm;
  bool _armSwitched = false;
  List<String> _commandFlags = const [];
  double? _setUpBuildSeconds;
  MemorySummary? _setUpMemory;
  ServerHeap? _setUpHeap;
  String? _outputBase;

  @override
  bool get takesArms => true;

  @override
  void useArm(Arm? arm) {
    _armSwitched = arm?.name != _arm?.name;
    _arm = arm;
  }

  /// The flags of the arm in use, added after the command's own so they win.
  List<String> get _armFlags => _arm?.flags ?? const [];

  @override
  Bazel? get server => _bazel;

  @override
  String describe(Ctx c) => [
    'bazel ${[...command, if (clean) ...cleanArgs, ...targets].join(' ')}',
    if (edits.isNotEmpty)
      'before each run: ${edits.map((e) => e.describe).join(', ')} with a new number',
    if (clean)
      'before each run: bazel clean${cleanArgs.isEmpty ? '' : ' (and ${cleanArgs.join(' ')} on the build)'}',
    if (!clean && edits.isEmpty) 'nothing changed between runs',
    if (coldServer) 'before each run: bazel shutdown, then the edit',
    'time: Bazel "Elapsed time"',
  ].join('; ');

  bool _wantsMemory(Ctx c) =>
      c.profile || c.options['measure_memory'] == 'true';

  Future<ServerHeap> _readServerHeap() => readServerHeap(_bazel!);

  @override
  Future<void> setUp(Ctx c) async {
    _setUpBuildSeconds = null;
    _setUpMemory = null;
    _setUpHeap = null;
    _ws = await workspace(c);
    _commandFlags = c.commandFlags;
    final b = _bazel = c.bazelIn(_ws, id);
    if (_wantsMemory(c) ||
        (c.countInstructions &&
            (warmUp ||
                setUpSteps.isNotEmpty ||
                c.rootInsn?.active == true ||
                c.preExistingServerPids.isNotEmpty))) {
      _outputBase = await b.outputBase();
      final spid = serverPid(_outputBase!, host: c.host);
      if (c.countInstructions &&
          c.rootInsn != null &&
          c.rootInsn!.active &&
          spid != null &&
          c.preExistingServerPids.contains(spid)) {
        throw StateError(
          'a Bazel server (pid $spid) for $_outputBase was already running '
          'before the instruction counter opened; shut it down or use a fresh '
          '--output_base so no partial count is recorded',
        );
      }
    }
    for (final step in setUpSteps) {
      await b.must(step);
    }
    if (warmUp) {
      final ob = _wantsMemory(c) ? _outputBase : null;
      final sampler = ob == null
          ? null
          : (RssSampler(() => serverPid(ob, host: c.host), host: c.host)
              ..start());
      final Done built;
      try {
        built = await b.must([...command, ..._commandFlags, ...targets]);
      } finally {
        _setUpMemory = sampler?.stopSummary();
      }
      _setUpBuildSeconds = elapsedSeconds(built.stderr);
      if (ob != null) _setUpHeap = await _readServerHeap();
    }
    // Two edited builds, untimed, so the timed runs find workers that have
    // served requests already (on this machine the first DartKernelLink
    // worker of a server is destroyed when it is borrowed the second time).
    if (warm && edits.isNotEmpty) {
      for (var i = 0; i < 2; i++) {
        for (final e in edits) {
          _edits.apply(_ws, e, c.fresh());
        }
        await b.must([...command, ..._commandFlags, ...targets]);
      }
    }
  }

  @override
  Future<void> prepare(Ctx c, int run) async {
    if (clean) await _bazel!.must(['clean']);
    if (_arm != null && _armSwitched && !clean) {
      // A new arm's flags may change the configuration: build once, untimed,
      // so the timed run is an edit in the arm's own warm state.
      _armSwitched = false;
      await _bazel!.must([
        ...command,
        ..._commandFlags,
        ..._armFlags,
        ...targets,
      ]);
    }
    if (coldServer) await _bazel!.shutdown();
    for (final e in edits) {
      _edits.apply(_ws, e, c.fresh());
    }
    await extraPrepare?.call(c, _ws, run);
  }

  @override
  Future<Measured> measure(Ctx c, int run) async {
    final execLog = '${c.scratch}/logs/$id.exec.json';
    final profile = '${c.scratch}/logs/$id.profile.json.gz';
    if (c.profile) rmrf(profile);
    // Asked for in set-up: asking now would start a stopped server.
    final ob = _wantsMemory(c) ? _outputBase : null;
    final insnOb = _outputBase;
    final spid = insnOb == null ? null : serverPid(insnOb, host: c.host);
    final rss = ob == null
        ? null
        : (RssSampler(() => serverPid(ob, host: c.host), host: c.host)
            ..start());
    final root = c.countInstructions ? c.rootInsn : null;
    final preExisting =
        c.countInstructions &&
        spid != null &&
        c.preExistingServerPids.contains(spid);
    final missingRootForLiveServer =
        c.countInstructions && root == null && spid != null;
    if (preExisting && root != null && root.active) {
      throw StateError(
        'a Bazel server (pid $spid) for $insnOb was already running before the '
        'instruction counter opened; shut it down or use a fresh --output_base',
      );
    }
    final roleSampler =
        c.countInstructions && root != null && root.active && spid != null
        ? (RoleInsnSampler(opener: c.perfOpener)..attachTree(spid, c.host))
        : null;
    final owned =
        c.countInstructions &&
            root == null &&
            !preExisting &&
            !missingRootForLiveServer
        ? RootInsnCounter.open(opener: c.perfOpener)
        : null;
    final counter = c.countInstructions ? (root ?? owned) : null;
    final beforeInsn = counter?.read();
    final Done done;
    MemorySummary? memory;
    InsnSummary? instructions;
    try {
      done = await _bazel!.run([
        ...command,
        ..._commandFlags,
        ..._armFlags,
        if (clean) ...cleanArgs,
        '--execution_log_json_file=$execLog',
        if (c.profile) '--profile=$profile',
        ...targets,
      ]);
    } finally {
      final afterInsn = counter?.read();
      final roles = roleSampler?.stop();
      owned?.close();
      memory = rss?.stopSummary();
      if (root != null && !root.active) {
        instructions = root.read();
      } else if (preExisting) {
        instructions = const InsnSummary.notCounted(
          'Bazel server already running before counter opened',
        );
      } else if (missingRootForLiveServer) {
        instructions = const InsnSummary.notCounted(
          'no root counter opened before Bazel server started',
        );
      } else if (beforeInsn != null && afterInsn != null) {
        instructions = !afterInsn.counted
            ? afterInsn
            : !beforeInsn.counted
            ? beforeInsn
            : InsnSummary.counted(
                total: afterInsn.total! - beforeInsn.total!,
                byRole: roles?.byRole ?? const {},
                unreadRoles: roles?.unreadRoles ?? const {},
              );
      }
    }
    if (!done.ok) {
      throw StateError('run ${run + 1} failed: ${done.tail()}');
    }
    final heap = ob == null ? null : await _readServerHeap();
    return Measured(
      elapsedSeconds(done.stderr) ?? done.seconds,
      mnemonics: mnemonicsOfFile(execLog),
      extra: {
        if (instructions != null) ...instructions.toExtra(),
        if (memory != null) ...memory.toExtra(),
        if (heap != null) ...heap.toExtra(),
        if (c.profile) ...profileExtra(profile),
        if (c.profile) 'linked_bytes': linkedBytes(_ws, targets),
        'client_wall_s': double.parse(done.seconds.toStringAsFixed(3)),
        // The set-up build of a workspace made fresh is its clean build.
        if (run == 0 && _setUpBuildSeconds != null)
          'setup_build_s': _setUpBuildSeconds,
        if (run == 0 && _setUpMemory != null)
          ..._setUpMemory!.toExtra(setup: true),
        if (run == 0 && _setUpHeap != null) ..._setUpHeap!.toExtra(setup: true),
      },
    );
  }

  @override
  Future<void> tearDown(Ctx c) async {
    _arm = null;
    _edits.restore();
  }
}

/// The heap figures of [b]'s server from `bazel info`, or why there are none.
Future<ServerHeap> readServerHeap(Bazel b) async {
  try {
    final info = await b.run(['info', ...serverHeapInfoKeys]);
    if (!info.ok) {
      return ServerHeap.unavailable('bazel info exited ${info.exitCode}');
    }
    return parseServerHeap(info.stdout);
  } on FormatException catch (e) {
    return ServerHeap.unavailable(e.message);
  } on Object catch (e) {
    return ServerHeap.unavailable('$e');
  }
}

/// What a workspace's Bazel server and its workers hold when left idle, once,
/// after the flows before it in the same workspace left them running: one run
/// that waits [idle] with no command, sampling the server's process tree. The
/// totals are those over the wait (`peak_*`) and at its end (`steady_*`), with
/// the server's own PSS and RSS at the end (`idle_server_pss_mb`,
/// `idle_server_rss_mb`) and its used heap after a collection read after it.
final class IdleFlow extends Flow {
  /// An idle sample of [workspace]'s server.
  IdleFlow({
    required this.id,
    required this.tool,
    required this.corpus,
    required this.tags,
    required this.workspace,
    this.idle = const Duration(seconds: 120),
  });

  @override
  final String id;
  @override
  final String tool;
  @override
  final String corpus;
  @override
  String get flow => 'idle';
  @override
  String get state => 'idle';
  @override
  final Set<String> tags;

  /// The workspace whose server is sampled.
  final WorkspaceFn workspace;

  /// How long the server and its workers stay idle before the sample ends.
  final Duration idle;

  @override
  int? get runs => 1;

  Bazel? _bazel;
  String? _outputBase;

  @override
  Bazel? get server => _bazel;

  @override
  String describe(Ctx c) =>
      'no command: ${idle.inSeconds} s idle, the server and workers of the '
      'flows before it alive; memory sampled over the wait, the server heap '
      'read after it; time: the wait';

  @override
  Future<void> setUp(Ctx c) async {
    final b = _bazel = c.bazelIn(await workspace(c), id);
    final ob = _outputBase = await b.outputBase();
    final pid = serverPid(ob, host: c.host);
    if (pid == null || c.host.workers(pid).isEmpty) {
      throw StateError(
        'no server with workers in ${b.workspace}: $id samples the server '
        'the flows before it in the same workspace left running',
      );
    }
  }

  @override
  Future<Measured> measure(Ctx c, int run) async {
    final ob = _outputBase!;
    final sampler = RssSampler(() => serverPid(ob, host: c.host), host: c.host)
      ..start();
    MemorySummary memory;
    try {
      await Future<void>.delayed(idle);
    } finally {
      memory = sampler.stopSummary();
    }
    final heap = await readServerHeap(_bazel!);
    final server = memory.byRole['bazel_server']?.toJson();
    return Measured(
      idle.inMilliseconds / 1000,
      extra: {
        ...memory.toExtra(),
        ...heap.toExtra(),
        if (server != null) 'idle_server_pss_mb': server['steady_pss_mb'],
        if (server != null) 'idle_server_rss_mb': server['steady_rss_mb'],
      },
    );
  }
}

/// A stock-tool command in the stock copy of a project, timed by its wall
/// clock.
final class StockFlow extends Flow {
  /// A stock flow.
  StockFlow({
    required this.id,
    required this.corpus,
    required this.flow,
    required this.state,
    required this.tags,
    required this.workspace,
    required this.argv,
    this.cwd = '',
    this.edits = const [],
    this.setUpSteps = const [],
    this.prepareSteps = const [],
    this.warmUp = true,
    this.env = const {},
  });

  @override
  final String id;
  @override
  String get tool => 'stock';
  @override
  final String corpus;
  @override
  final String flow;
  @override
  final String state;
  @override
  final Set<String> tags;

  /// The stock copy.
  final WorkspaceFn workspace;

  /// The timed command.
  final List<String> argv;

  /// The directory to run in, relative to the workspace.
  final String cwd;

  /// Edits made before each run.
  final List<EditSpec> edits;

  /// Commands run once at set-up (`flutter pub get --offline`).
  final List<List<String>> setUpSteps;

  /// Commands run before each run (`flutter clean`, ...).
  final List<List<String>> prepareSteps;

  /// Whether set-up runs [argv] once.
  final bool warmUp;

  /// Variables added for every command.
  ///
  /// In these, [argv] and the steps, `{scratch}` stands for the scratch
  /// directory.
  final Map<String, String> env;

  late String _ws;
  final _edits = Edits();

  String get _dir => cwd.isEmpty ? _ws : '$_ws/$cwd';

  @override
  String describe(Ctx c) => [
    argv.join(' '),
    if (cwd.isNotEmpty) 'in $cwd',
    if (prepareSteps.isNotEmpty)
      'before each run: ${prepareSteps.map((s) => s.join(' ')).join(', ')}',
    if (edits.isNotEmpty)
      'before each run: ${edits.map((e) => e.describe).join(', ')} with a new number',
    'stock environment of --stock-env; time: wall clock of the command',
  ].join('; ');

  Future<Done> _run(Ctx c, List<String> a, {bool count = false}) {
    String sub(String s) => s.replaceAll('{scratch}', c.scratch);
    return runCmd(
      c.stock(
        [for (final s in a) sub(s)],
        _dir,
        env: env.map((k, v) => MapEntry(k, sub(v))),
      ),
      log: c.log(id),
      countInstructions: count && c.countInstructions,
      rootInsn: c.rootInsn,
      perfOpener: c.perfOpener,
    );
  }

  Future<void> _must(Ctx c, List<String> a) async {
    final d = await _run(c, a);
    if (!d.ok) throw StateError('${a.join(' ')} failed: ${d.tail()}');
  }

  @override
  Future<void> setUp(Ctx c) async {
    _ws = await workspace(c);
    for (final s in setUpSteps) {
      await _must(c, s);
    }
    if (warmUp) await _must(c, argv);
  }

  @override
  Future<void> prepare(Ctx c, int run) async {
    for (final s in prepareSteps) {
      await _must(c, s);
    }
    for (final e in edits) {
      _edits.apply(_ws, e, c.fresh());
    }
  }

  @override
  Future<Measured> measure(Ctx c, int run) async {
    final d = await _run(c, argv, count: true);
    if (!d.ok) throw StateError('run ${run + 1} failed: ${d.tail()}');
    return Measured(
      d.seconds,
      extra: {if (d.instructions != null) ...d.instructions!.toExtra()},
    );
  }

  @override
  Future<void> tearDown(Ctx c) async => _edits.restore();
}

/// A flow this host cannot run (iOS, Linux desktop with the stock tool).
final class UnavailableFlow extends Flow {
  /// A row that says why [id] cannot run here.
  UnavailableFlow({
    required this.id,
    required this.tool,
    required this.corpus,
    required this.flow,
    required this.state,
    required this.reason,
  });

  @override
  final String id;
  @override
  final String tool;
  @override
  final String corpus;
  @override
  final String flow;
  @override
  final String state;

  /// Why not.
  final String reason;

  @override
  Set<String> get tags => const {'unavailable'};

  @override
  String describe(Ctx c) => 'not run';

  @override
  Future<void> setUp(Ctx c) async => throw NotAvailable(reason);

  @override
  Future<Measured> measure(Ctx c, int run) async => throw NotAvailable(reason);
}

/// [path] with each segment holding `*` replaced by the first matching
/// entry of its directory (a versioned directory name, say).
String resolveGlob(String path) {
  final parts = path.split('/');
  var out = parts.first;
  for (final part in parts.skip(1)) {
    if (!part.contains('*')) {
      out = '$out/$part';
      continue;
    }
    final re = RegExp('^${RegExp.escape(part).replaceAll(r'\*', '.*')}\$');
    final names = [
      for (final e in Directory(out).listSync())
        e.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ]..sort();
    final hit = names.firstWhere(
      re.hasMatch,
      orElse: () => throw StateError('nothing in $out matches $part'),
    );
    out = '$out/$hit';
  }
  return out;
}

/// Deletes [path] if it exists.
void rmrf(String path) {
  final t = FileSystemEntity.typeSync(path, followLinks: false);
  if (t == FileSystemEntityType.notFound) return;
  if (t == FileSystemEntityType.directory) {
    // Bazel leaves its output directories read-only.
    Process.runSync('chmod', ['-R', 'u+w', path]);
    Directory(path).deleteSync(recursive: true);
  } else {
    File(path).deleteSync();
  }
}

/// The bytes of the files the `bazel-bin` symlink holds for [targets]
/// (`//pkg:name` is `bazel-bin/pkg/name`), or null when none of them is a
/// file there (a test, a target of another kind).
int? linkedBytes(String workspace, List<String> targets) {
  int? total;
  for (final t in targets) {
    final m = RegExp(r'^//([^:]*):(.+)$').firstMatch(t);
    if (m == null) continue;
    final f = File('$workspace/bazel-bin/${m.group(1)}/${m.group(2)}');
    if (f.existsSync()) total = (total ?? 0) + f.lengthSync();
  }
  return total;
}
