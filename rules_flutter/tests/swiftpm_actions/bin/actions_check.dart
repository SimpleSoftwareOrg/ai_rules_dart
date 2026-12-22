/// Runs the action tests of the SwiftPM model against a real build of an app that uses it
/// (`e2e/ios_spm_model`). Run from the app's directory:
/// `bazel run //tests/swiftpm_actions:actions_check -- <command>`.
///
///   fresh        a build from an empty output base runs its actions, the same build again none
///                (every build takes its actions from the shared disk cache, `<tmp>/swiftpm_disk_cache`)
///   edit         an edit of one Swift file of a plugin (its body, then its interface)
///   package      an edit of the sources of one package of the model
///   shape        the count of actions per mnemonic, against `--budget`
///   cache        the app from two directories: equal action keys, no checkout path, home or host name
///   requirements no compile of a package of the model is kept from the remote cache
///   no-model     `--app` (an app without a model) has the action counts it has at `--base` (a git ref)
library;

import 'dart:convert';
import 'dart:io';

import 'package:swiftpm_actions/actions.dart';
import 'package:swiftpm_actions/checks.dart';
import 'package:swiftpm_actions/shape_budget.dart';

const List<String> _flags = ['-c', 'dbg', '--ios_multi_cpus=sim_arm64'];
const String _config = 'ios_sim_arm64';

/// Repositories of the app are `<module>++<extension>+<name>`.
const String _repoPrefix = 'ai_rules_flutter++flutter+';

late final Directory _app;
final List<String> _problems = [];
late Map<String, String> _args;

/// The disk cache every build of the spec shares, in the run's temporary folder (`check_app.sh` uses the
/// same): the first build of the spec fills it, so a later build from a new output base takes its actions
/// from it instead of running them.
String get _diskCache => '${Directory.systemTemp.path}/swiftpm_disk_cache';

/// Sets the exit code itself: Dart ignores what `main` returns.
Future<void> main(List<String> argv) async {
  exitCode = await _check(argv);
}

Future<int> _check(List<String> argv) async {
  if (argv.isEmpty) return _usage();
  _args = {
    for (final String a
        in argv.skip(1).where((a) => a.startsWith('--') && a.contains('=')))
      a.substring(2, a.indexOf('=')): a.substring(a.indexOf('=') + 1),
  };
  _app = Directory(
    Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ?? Directory.current.path,
  );
  switch (argv.first) {
    case 'fresh':
      await _fresh();
    case 'edit':
      await _edit();
    case 'package':
      await _package();
    case 'shape':
      await _shape();
    case 'cache':
      await _cache();
    case 'requirements':
      await _requirements();
    case 'no-model':
      await _noModel();
    default:
      return _usage();
  }
  if (_problems.isEmpty) {
    stdout.writeln('ok: ${argv.first}');
    return 0;
  }
  for (final String p in _problems) {
    stderr.writeln('FAIL: $p');
  }
  return 1;
}

int _usage() {
  stderr.writeln(
    'usage: actions_check fresh|edit|package|shape|cache|requirements|no-model [--budget=FILE] [--app=DIR --base=REF]',
  );
  return 2;
}

Future<ProcessResult> _run(String exe, List<String> args, {Directory? cwd}) {
  return Process.run(
    exe,
    args,
    workingDirectory: (cwd ?? _app).path,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
}

/// The output base of the build that made `bazel-bin` in the app (under `//tools/e2e_runner`, a new folder per
/// run, given to the bazel it starts): a nested `bazel` of the app must use it, not the one a `~/.bazelrc` or the
/// default of the directory names, or it works on repositories that this app's build never fetched.
List<String> get _appStartup {
  final link = Link('${_app.path}/bazel-bin');
  if (!link.existsSync()) return const [];
  final String target = link.targetSync();
  final int i = target.indexOf('/execroot/');
  return i < 0 ? const [] : ['--output_base=${target.substring(0, i)}'];
}

Future<String> _bazel(
  List<String> args, {
  Directory? cwd,
  List<String> startup = const [],
}) async {
  final List<String> base = startup.isNotEmpty
      ? startup
      : (cwd == null || cwd.path == _app.path)
      ? _appStartup
      : const <String>[];
  final ProcessResult r = await _run('bazel', [...base, ...args], cwd: cwd);
  if (r.exitCode != 0) {
    throw StateError('bazel ${args.join(' ')} failed:\n${r.stderr}');
  }
  return r.stdout as String;
}

Future<List<Action>> _aquery(
  Directory dir, {
  List<String> startup = const [],
  List<String> extra = const [],
}) async {
  final String json = await _bazel(
    [
      'aquery',
      'deps(//:app)',
      ..._flags,
      ...extra,
      '--output=jsonproto',
      '--include_commandline',
      '--include_artifacts=false',
    ],
    cwd: dir,
    startup: startup,
  );
  return parseAquery(json, configurationContains: _config);
}

Future<List<Spawn>> _build(List<String> extra) async {
  final Directory dir = Directory.systemTemp.createTempSync('execlog');
  final log = File('${dir.path}/exec.json');
  await _bazel([
    'build',
    '//:app',
    ..._flags,
    '--disk_cache=$_diskCache',
    ...extra,
    '--execution_log_json_file=${log.path}',
  ]);
  final List<Spawn> spawns = parseExecutionLog(
    log.existsSync() ? log.readAsStringSync() : '',
  );
  dir.deleteSync(recursive: true);
  // What ran, not what a cache served.
  return ranSpawns(spawns);
}

void _report(String what, List<Spawn> spawns) {
  final Map<String, int> counts = {};
  for (final s in spawns) {
    final k =
        '${s.mnemonic} ${swiftPackageOf(s.label) ?? s.label.replaceFirst(RegExp('^@@'), '')}';
    counts[k] = (counts[k] ?? 0) + 1;
  }
  stdout.writeln('$what: ${spawns.length} actions ran');
  for (final MapEntry<String, int> e
      in counts.entries.toList()..sort((a, b) => a.key.compareTo(b.key))) {
    stdout.writeln('  ${e.value} x ${e.key}');
  }
}

Future<void> _fresh() async {
  final Directory tmp = Directory.systemTemp.createTempSync('swiftpm_fresh');
  final startup = <String>['--output_base=${tmp.path}/base'];
  // With a disk cache that already holds actions (the spec's first build filled it), the first round's
  // actions are hits; with an empty one it must run them.
  final cache = Directory(_diskCache);
  final bool cold = !cache.existsSync() || cache.listSync().isEmpty;
  try {
    for (final round in [
      'a build from nothing',
      'the same build again',
    ]) {
      final log = Directory('${tmp.path}/log')..createSync();
      final file = File('${log.path}/exec.json');
      await _bazel([
        'build',
        '//:app',
        ..._flags,
        '--disk_cache=$_diskCache',
        '--execution_log_json_file=${file.path}',
      ], startup: startup);
      final List<Spawn> all = parseExecutionLog(file.readAsStringSync());
      final List<Spawn> spawns = ranSpawns(all);
      _report(round, spawns);
      if (round.startsWith('a build')) {
        stdout.writeln(
          '  ${all.length - spawns.length} of ${all.length} actions came from the disk cache',
        );
        if (all.isEmpty) {
          _problems.add('a build from an empty output base had no action');
        }
        if (cold && spawns.isEmpty) {
          _problems.add(
            'a build from an empty output base and an empty disk cache ran no action',
          );
        }
      }
      if (round.startsWith('the same')) {
        _problems.addAll(checkNothingRan(spawns));
      }
    }
  } finally {
    await _run('bazel', [...startup, 'shutdown']);
    await _run('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}

/// A copy of the external repository `<_repoPrefix><name>` the build is pointed at.
Future<Directory> _copyRepo(String name, Directory into) async {
  final String base = (await _bazel(['info', 'output_base'])).trim();
  final dest = Directory('${into.path}/$name');
  final ProcessResult r = await _run('cp', [
    '-RL',
    '$base/external/$_repoPrefix$name',
    dest.path,
  ]);
  if (r.exitCode != 0) throw StateError('cp failed: ${r.stderr}');
  await _run('chmod', ['-R', 'u+w', dest.path]);
  return dest;
}

/// Differs on every run, so an edit is never an action the shared disk cache already holds.
final String _nonce = DateTime.now().microsecondsSinceEpoch.toString();

void _append(String path, String text) {
  final f = File(path);
  if (!f.existsSync()) throw StateError('$path does not exist');
  f.writeAsStringSync(text, mode: FileMode.append);
}

Future<void> _edit() async {
  final Directory tmp = Directory.systemTemp.createTempSync('swiftpm_edit');
  try {
    final Directory copy = await _copyRepo('deps__firebase_core', tmp);
    final override =
        '--override_repository=${_repoPrefix}deps__firebase_core=${copy.path}';
    final file =
        '${copy.path}/ios/firebase_core/Sources/firebase_core/Constants.swift';
    await _build([override]);
    // A comment: the module compiles again, and its output is the same, so nothing after it runs.
    _append(file, '\n// edited without changing the interface $_nonce\n');
    List<Spawn> spawns = await _build([override]);
    _report('edit of a body', spawns);
    _problems.addAll(
      checkEdit(spawns, module: 'deps__firebase_core', interfaceChanged: false),
    );
    // A public declaration: the module's interface changes, and what imports it is built again.
    _append(file, '\npublic let swiftpmActionsProbe = $_nonce\n');
    spawns = await _build([override]);
    _report('edit of the interface', spawns);
    _problems.addAll(
      checkEdit(spawns, module: 'deps__firebase_core', interfaceChanged: true),
    );
  } finally {
    await _run('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}

Map<String, dynamic> _model() =>
    jsonDecode(File('${_app.path}/swiftpm_model.json').readAsStringSync())
        as Map<String, dynamic>;

Future<void> _package() async {
  final Map<String, dynamic> model = _model();
  final Map<String, Map<String, dynamic>> packages = (model['packages'] as Map)
      .cast<String, Map<String, dynamic>>();
  final String package = _args['package'] ?? 'promises';
  final sha = (packages[package]!['source'] as Map)['sha256'] as String;
  final Map<String, Set<String>> dependsOn = {
    for (final MapEntry<String, Map<String, dynamic>> e in packages.entries)
      e.key: {
        for (final Object? t in (e.value['targets'] as Map).values)
          for (final Map<dynamic, dynamic> d
              in ((t! as Map)['deps'] as List).cast<Map<dynamic, dynamic>>())
            if (d['package'] != null) d['package'] as String,
      },
  };
  final Directory tmp = Directory.systemTemp.createTempSync('swiftpm_package');
  try {
    final name = 'swift_${package}_$sha';
    final Directory copy = await _copyRepo(name, tmp);
    final override = '--override_repository=$_repoPrefix$name=${copy.path}';
    await _build([override]);
    // What a new version is to the build: other sources and an other public header.
    final List<File> files = copy
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    final File source = files.firstWhere(
      (f) => f.path.endsWith('FBLPromise.m'),
    );
    final File header = files.firstWhere(
      (f) =>
          f.path.endsWith('/include/FBLPromise.h') ||
          f.path.endsWith('/FBLPromise.h'),
    );
    _append(source.path, '\n// a new version $_nonce\n');
    _append(header.path, '\n// a new version $_nonce\n');
    final List<Spawn> spawns = await _build([override]);
    _report('new version of $package', spawns);
    _problems.addAll(
      checkPackageChange(
        spawns,
        package: package,
        dependents: dependentsOf(package, dependsOn),
      ),
    );
  } finally {
    await _run('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}

Future<void> _shape() async {
  final Map<String, int> budget = parseBudget(
    _args['budget'] != null
        ? File(_args['budget']!).readAsStringSync()
        : shapeBudget,
  );
  final Map<String, int> counts = countShapeActions(await _aquery(_app));
  for (final MapEntry<String, int> e
      in counts.entries.toList()..sort((a, b) => a.key.compareTo(b.key))) {
    stdout.writeln('${e.key} ${e.value}');
  }
  if (_args['write'] == 'true') return;
  for (final String line in belowBudget(counts, budget)) {
    stdout.writeln('note: $line');
  }
  _problems.addAll(checkShape(counts, budget));
}

Future<void> _requirements() async {
  final List<Action> actions = await _aquery(_app);
  stdout.writeln(
    '${actions.where((a) => swiftPackageOf(a.label) != null).length} actions of packages of the model',
  );
  // No mnemonic has a reason: none is kept from the remote cache.
  _problems.addAll(checkRemoteCacheable(actions));
}

/// A copy of the app in [into], whose local module overrides point at the original's sources.
Future<Directory> _copyApp(Directory into) async {
  final dest = Directory('${into.path}/ws')..createSync(recursive: true);
  for (final FileSystemEntity e in _app.listSync(followLinks: false)) {
    final String n = e.uri.pathSegments.where((s) => s.isNotEmpty).last;
    if (n.startsWith('bazel-') || n == '.bazelrc.user') continue;
    final ProcessResult r = await _run('cp', ['-R', e.path, '${dest.path}/$n']);
    if (r.exitCode != 0) throw StateError('cp failed: ${r.stderr}');
  }
  final module = File('${dest.path}/MODULE.bazel');
  final String root = _app.absolute.path;
  module.writeAsStringSync(
    module.readAsStringSync().replaceAllMapped(
      RegExp(r'path = "(\.\./[^"]*)"'),
      (m) =>
          'path = "${Directory('$root/${m[1]}').absolute.uri.normalizePath().toFilePath().replaceAll(RegExp(r'/$'), '')}"',
    ),
  );
  return dest;
}

Future<void> _cache() async {
  final Directory tmp = Directory.systemTemp.createTempSync('swiftpm_cache');
  try {
    final Directory a = await _copyApp(Directory('${tmp.path}/a'));
    final Directory b = await _copyApp(Directory('${tmp.path}/b'));
    final List<Action> ka = await _aquery(
      a,
      startup: ['--output_base=${tmp.path}/a/base'],
    );
    final List<Action> kb = await _aquery(
      b,
      startup: ['--output_base=${tmp.path}/b/base'],
    );
    stdout.writeln(
      '${ka.length} and ${kb.length} actions from two directories',
    );
    _problems.addAll(checkEqualKeys(ka, kb));
    final String host = (await Process.run(
      'hostname',
      [],
    )).stdout.toString().trim();
    final Map<String, String> paths = {
      'checkout of a': a.resolveSymbolicLinksSync(),
      'checkout of b': b.resolveSymbolicLinksSync(),
      'output base of a': '${tmp.path}/a/base',
      'home directory': Platform.environment['HOME'] ?? '',
    };
    final Map<String, String> hostNames = {
      'host name': host,
      'host name (short)': host.split('.').first,
    };
    for (final actions in [ka, kb]) {
      _problems.addAll(
        checkNoHostText(actions, paths: paths, hostNames: hostNames),
      );
    }
    await _run('bazel', [
      '--output_base=${tmp.path}/a/base',
      'shutdown',
    ], cwd: a);
    await _run('bazel', [
      '--output_base=${tmp.path}/b/base',
      'shutdown',
    ], cwd: b);
  } finally {
    await _run('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}

/// The `rules_flutter` the app builds against, from its `local_path_override`: the staged copy of an e2e
/// workspace has the original's absolute path there.
Directory _flutterRoot() {
  final RegExpMatch? m = RegExp(
    r'module_name = "ai_rules_flutter",\s*path = "([^"]+)"',
  ).firstMatch(File('${_app.path}/MODULE.bazel').readAsStringSync());
  if (m == null) {
    throw StateError(
      'MODULE.bazel has no local_path_override of ai_rules_flutter',
    );
  }
  final String path = m[1]!;
  return Directory(path.startsWith('/') ? path : '${_app.path}/$path').absolute;
}

Future<void> _noModel() async {
  final String app = _args['app'] ?? 'e2e/ios_path_plugin';
  final String base = _args['base'] ?? 'origin/main';
  final Directory root = _flutterRoot();
  final dir = Directory('${root.path}/$app');
  final String top = (await _run('git', [
    'rev-parse',
    '--show-toplevel',
  ], cwd: root)).stdout.toString().trim();
  final String rel = dir.resolveSymbolicLinksSync().substring(
    Directory(top).resolveSymbolicLinksSync().length + 1,
  );
  if ((await _run('git', [
        'rev-parse',
        '--verify',
        '--quiet',
        '$base^{commit}',
      ], cwd: root)).exitCode !=
      0) {
    stdout.writeln(
      'UNMEASURED: $base is not in this checkout, so the action count of $app before this change is not known',
    );
    return;
  }
  final Directory tmp = Directory.systemTemp.createTempSync('swiftpm_base');
  final tree = '${tmp.path}/base';
  try {
    final ProcessResult w = await _run('git', [
      'worktree',
      'add',
      '--detach',
      tree,
      base,
    ], cwd: root);
    if (w.exitCode != 0) {
      throw StateError('git worktree add failed: ${w.stderr}');
    }
    final Map<String, int> after = countByMnemonic(await _aquery(dir));
    final Map<String, int> before = countByMnemonic(
      await _aquery(
        Directory('$tree/$rel'),
        startup: ['--output_base=${tmp.path}/out'],
      ),
    );
    stdout.writeln(
      '$app: ${after.values.fold(0, (a, b) => a + b)} actions now, ${before.values.fold(0, (a, b) => a + b)} at $base',
    );
    _problems.addAll(checkSameCounts(before, after));
  } finally {
    await _run('bazel', [
      '--output_base=${tmp.path}/out',
      'shutdown',
    ], cwd: root);
    await _run('git', ['worktree', 'remove', '--force', tree], cwd: root);
    await _run('chmod', ['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  }
}
