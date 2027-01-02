// The packs of prebuilt modules of a rules_flutter release (`release tools
// build` fills them, `release tools pack-check` proves that a consumer hits
// them). One is in the tools archive, for tests and debug applications, which
// track widget creation; each other one is an archive of its own ([OwnPack]),
// for tests that do not, and for debug web applications on modules. The
// compiler that fills them is the tools archive's: its digest is in the key.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'tools.dart';

/// The pack's path inside the tools archive.
const String packFile = 'files/flutter.pack';

/// Which module a pack holds: the build it is filled and taken with, and how
/// the module's files start. In this order `checkPack` requires that nothing
/// fetched an archive before its own build.
enum PackKind {
  /// As tests and debug applications share it, with widget creation tracking.
  tracked([_test], 'flutter.app_debug.tracked.flutter.'),

  /// As tests without it compile it.
  untracked(
    ['--no@rules_flutter//flutter:test_track_widget_creation', _test],
    'flutter.flutter.',
    own: OwnPack.untracked,
  ),

  /// As debug web applications on modules share it. Its names start as those of
  /// [untracked] do, so it is filled after it.
  web(
    ['--@rules_flutter//flutter:web_debug_compiler=dartdevc', _web],
    'flutter.flutter.web.',
    own: OwnPack.web,
    flag: 'web_module_pack',
  );

  const PackKind(
    this.build,
    this.module, {
    this.own,
    this.flag = 'module_pack',
  });

  /// The setting and the target of a build that takes or writes the pack.
  final List<String> build;

  /// How the names of the module's files start.
  final String module;

  /// The archive that holds it; null for the tools archive.
  final OwnPack? own;

  /// The flag of `//flutter/private` that names the pack a compile takes.
  final String flag;
}

const _test = '//:probe_test';
const _web = '//web_probe:probe_web';

const _ownPackFile = 'flutter.pack';
const _ownPackManifest = 'pack.json';

/// Where the locks of the filled keys are, below the repository root, in a
/// directory per Flutter version. A pack holds one key per `<name>.lock` in
/// its version's. The locks in the `check/` there fill nothing: each must find
/// the key of one of the others.
const String packLocks = 'rules_flutter/tools/module_pack';

const _merge = '@rules_dart//dart/private/tools:module_pack_merge';
const _emptyPack = 'empty.pack';

/// The host that checks everything. The key rule and `vector_math` do not
/// depend on the host; paths, extraction and the host's compiler do.
const _fullCheck = 'linux-x64';

const _fillSetting =
    '--@rules_flutter//flutter/private:module_pack_output=true';
const _noCache = ['--disk_cache=', '--remote_cache='];
const _timing = [
  '--worker_extra_flag=DartKernel=--worker-timing',
  '--worker_extra_flag=DartKernelBig=--worker-timing',
];

const _probe = '''
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a widget renders', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Text('pack')));
    expect(find.text('pack'), findsOneWidget);
  });
}
''';

const _webProbe = '''
import 'package:flutter/material.dart';

void main() => runApp(const MaterialApp(home: Text('pack')));
''';

const _webPage = '''
<!DOCTYPE html>
<html>
<head><base href="\$FLUTTER_BASE_HREF"></head>
<body><script src="flutter_bootstrap.js" async></script></body>
</html>
''';

/// Runs a program in a directory, failing the release when it fails, and
/// returns its standard output when captured.
typedef Run = Future<String> Function(
  String exe,
  List<String> args,
  String dir, {
  bool capture,
});

/// What filling and checking need of the job: the repository [root], the
/// scratch directory [work] and its consumer output base number [n].
typedef PackJob = ({
  String root,
  String work,
  int n,
  String platform,
  String bazel,
  Run run,
});

/// A consumer workspace of the archive [archive] of Flutter [version], in
/// `work/name`: rules_flutter is a copy of the checkout whose table lists the
/// archive and [packs], rules_dart the checkout, or the released
/// [dartVersion].
Directory _workspace(
  PackJob job,
  String name,
  List<int> archive, {
  required String version,
  Map<OwnPack, List<int>> packs = const {},
  String? dartVersion,
}) {
  final dir = Directory(p.join(job.work, name));
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  final ws = Directory(p.join(dir.path, 'ws'))..createSync(recursive: true);
  final String rules = p.join(dir.path, 'rules_flutter');
  _copy(Directory(p.join(job.root, 'rules_flutter')), rules);
  Map<String, Object?> entry(String name, List<int> archive) {
    final tar = File(p.join(dir.path, name))..writeAsBytesSync(archive);
    return {
      'url': tar.absolute.uri.toString(),
      'sha256': sha256.convert(archive).toString(),
    };
  }

  File(p.join(rules, toolSets['rules_flutter']!.table)).writeAsStringSync(
    jsonEncode({
      'tools': {
        version: {
          job.platform: {
            ...entry('tools.tar.gz', archive),
            for (final MapEntry(:key, :value) in packs.entries)
              key.id: entry('${key.id}.tar.gz', value),
          },
        },
      },
    }),
  );
  String path(String s) => s.replaceAll(r'\', '/');
  final String dart = dartVersion == null
      ? 'local_path_override(module_name = "ai_rules_dart", '
            'path = "${path('${job.root}/rules_dart')}")'
      : 'archive_override(module_name = "ai_rules_dart", '
            'strip_prefix = "rules_dart-$dartVersion", urls = ['
            '"https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/'
            'download/rules_dart-v$dartVersion/'
            'rules_dart-v$dartVersion.tar.gz"])';
  final files = {
    'MODULE.bazel':
        'module(name = "pack_probe")\n'
        'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", '
        'repo_name = "rules_flutter")\n'
        'local_path_override(module_name = "ai_rules_flutter", '
        'path = "${path(rules)}")\n'
        'bazel_dep(name = "ai_rules_dart", version = "0.0.0", '
        'repo_name = "rules_dart")\n'
        '$dart\n'
        '${flutterToolchain(version)}'
        'flutter.pub(name = "deps", lock = "//:pubspec.lock")\n'
        'use_repo(flutter, "deps", "flutter_toolchains")\n'
        'register_toolchains("@flutter_toolchains//:all")\n',
    'BUILD.bazel':
        'load("@rules_flutter//flutter:defs.bzl", "flutter_test")\n'
        'exports_files(["$_emptyPack"])\n'
        'flutter_test(name = "probe_test", package_name = "pack_probe", '
        'main = "test/probe_test.dart", '
        'deps = ["@deps//:flutter", "@deps//:flutter_test"])\n',
    '.bazelrc': 'startup --windows_enable_symlinks\ncommon --enable_runfiles\n',
    '.bazelversion': File(p.join(rules, '.bazelversion')).readAsStringSync(),
    'test/probe_test.dart': _probe,
    'web_probe/BUILD.bazel':
        'load("@rules_flutter//flutter:web.bzl", "flutter_web_bundle")\n'
        'flutter_web_bundle(name = "probe_web", package_name = "web_probe", '
        'main = "lib/main.dart", pubspec = "pubspec.yaml", '
        'pubspec_srcs = ["web/index.html"], deps = ["@deps//:flutter"])\n',
    'web_probe/pubspec.yaml': 'name: web_probe\n',
    'web_probe/lib/main.dart': _webProbe,
    'web_probe/web/index.html': _webPage,
  };
  files.forEach((name, content) {
    File(p.join(ws.path, name))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  });
  return ws;
}

void _copy(Directory from, String to) {
  Directory(to).createSync(recursive: true);
  for (final FileSystemEntity e in from.listSync(followLinks: false)) {
    final String name = p.basename(e.path);
    if (name.startsWith('bazel-') || name == 'e2e') continue;
    if (e is Directory) _copy(e, p.join(to, name));
    if (e is File) e.copySync(p.join(to, name));
  }
}

List<File> _locks(String root, String version, [String below = '']) {
  final List<File> locks =
      Directory(p.join(root, packLocks, version, below))
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.lock'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (locks.isEmpty) {
    throw StateError('no locks in $packLocks/$version/$below');
  }
  return locks;
}

Future<String> _bazel(
  PackJob job,
  Directory ws,
  List<String> command, {
  bool capture = false,
}) => job.run(
  job.bazel,
  consumerBazelArgs(job.work, job.n, command),
  ws.path,
  capture: capture,
);

/// The `bazel-out` of the consumer output base of [job].
Future<Directory> _bazelOut(PackJob job, Directory ws) async => Directory(
  p.join(
    (await _bazel(job, ws, ['info', 'execution_root'], capture: true)).trim(),
    'bazel-out',
  ),
);

/// The files below [out] that are `package:flutter`'s module of [kind] or its
/// pack, by their path below [out]; not Bazel's params files, which name the pack. Only
/// the module's own directories are walked: the runfiles trees beside them
/// have paths Windows cannot list.
Map<String, File> _moduleFiles(Directory out, PackKind kind) {
  final String root = _long(out.path);
  final files = <String, File>{};
  void add(FileSystemEntity e) {
    if (e is Directory) {
      e.listSync(followLinks: false).forEach(add);
    } else if (!e.path.endsWith('.params')) {
      files[e.path.substring(root.length + 1)] = File(e.path);
    }
  }

  for (final Directory config in Directory(
    root,
  ).listSync().whereType<Directory>()) {
    final external = Directory(p.join(config.path, 'bin', 'external'));
    if (!external.existsSync()) continue;
    for (final Directory repo in external.listSync().whereType<Directory>()) {
      repo
          .listSync(followLinks: false)
          .where((e) => p.basename(e.path).startsWith(kind.module))
          .forEach(add);
    }
  }
  return files;
}

/// [path], in the form that lets Windows go past 260 characters.
String _long(String path) => Platform.isWindows
    ? '\\\\?\\${p.windows.normalize(p.absolute(path))}'
    : path;

Future<void> _mergePacks(
  PackJob job,
  Directory ws,
  File out,
  List<File> packs,
) => _bazel(job, ws, [
  'run',
  ..._noCache,
  _merge,
  '--',
  out.absolute.path,
  for (final File pack in packs) pack.absolute.path,
]);

/// [files], a rules_flutter tool set, with the packs its own compiler makes of
/// `package:flutter` for each lock: one named in `tools.json`, and each
/// [OwnPack] in its directory.
Future<SetFiles> addPack(PackJob job, SetFiles files) async {
  final manifest =
      jsonDecode(utf8.decode(files['tools.json']!)) as Map<String, Object?>;
  final version = manifest['flutter_version']! as String;
  final Directory ws = _workspace(
    job,
    'pack-fill-${job.n}',
    tarGz(files),
    version: version,
  );
  final packs = <PackKind, Uint8List>{
    for (final kind in PackKind.values)
      kind: await _fill(job, ws, version, kind),
  };
  // For `checkPack`, whose released rules_dart may have no merge tool.
  await _mergePacks(job, ws, File(p.join(job.work, _emptyPack)), const []);
  await _bazel(job, ws, ['shutdown']);
  List<int> json(Map<String, Object?> content) =>
      utf8.encode('${const JsonEncoder.withIndent('  ').convert(content)}\n');
  return {
    ...files,
    packFile: packs[PackKind.tracked]!,
    'tools.json': json({...manifest, 'module_pack': packFile}),
    for (final MapEntry(key: kind, value: pack) in packs.entries)
      if (kind.own case final OwnPack own) ...{
        '${own.dir}$_ownPackFile': pack,
        '${own.dir}$_ownPackManifest': json({
          'flutter_version': version,
          'module_pack': _ownPackFile,
        }),
      },
  };
}

/// The pack of [kind] with the module for each lock of Flutter [version].
Future<Uint8List> _fill(
  PackJob job,
  Directory ws,
  String version,
  PackKind kind,
) async {
  final packs = <File>[];
  for (final File lock in _locks(job.root, version)) {
    final watch = Stopwatch()..start();
    lock.copySync(p.join(ws.path, 'pubspec.lock'));
    await _bazel(job, ws, ['build', ..._noCache, _fillSetting, ...kind.build]);
    final List<File> made = [
      for (final MapEntry(:key, :value) in _moduleFiles(
        await _bazelOut(job, ws),
        kind,
      ).entries)
        if (key.endsWith('.module_pack')) value,
    ];
    if (made.length != 1) {
      throw StateError('${lock.path} filled ${made.length} packs, not 1');
    }
    packs.add(
      made.single.copySync(
        p.join(ws.parent.path, '${kind.name}-${packs.length}'),
      ),
    );
    stdout.writeln(
      'tools: ${kind.name} pack of ${p.basename(lock.path)}: ${packs.last.lengthSync()} '
      'bytes, ${watch.elapsed.inSeconds} s',
    );
  }
  final merged = File(p.join(ws.parent.path, '${kind.name}.pack'));
  final watch = Stopwatch()..start();
  await _mergePacks(job, ws, merged, packs);
  stdout.writeln(
    'tools: ${kind.name} pack of all locks: ${merged.lengthSync()} bytes, '
    '${watch.elapsed.inSeconds} s',
  );
  return merged.readAsBytesSync();
}

/// The `prebuilt` facts in what was written to the worker logs [after] (path
/// to content) since [before]. A restarted Bazel server reuses the names of
/// its old logs, so a log counts from the end of its old content only if it
/// still starts with that.
Set<String> prebuiltFacts(
  Map<String, Uint8List> before,
  Map<String, Uint8List> after,
) {
  final facts = <String>{};
  after.forEach((path, bytes) {
    final String log = latin1.decode(bytes);
    final String old = latin1.decode(before[path] ?? Uint8List(0));
    final String written = log.startsWith(old)
        ? log.substring(old.length)
        : log;
    for (final Match m in RegExp(r'prebuilt=(\w+)').allMatches(written)) {
      facts.add(m[1]!);
    }
  });
  return facts;
}

/// Runs the probe of [kind] in [ws] with an empty cache and [flags], requires every `prebuilt` fact of the compiler's timing lines to be
/// [fact], and returns the SHA-256 of each file of the module.
Future<Map<String, String>> _probeRun(
  PackJob job,
  Directory ws,
  PackKind kind,
  String fact, [
  List<String> flags = const [],
]) async {
  final watch = Stopwatch()..start();
  // Also stops the workers: the next compile starts in a new one.
  await _bazel(job, ws, ['clean']);
  final String base = (await _bazel(job, ws, [
    'info',
    'output_base',
  ], capture: true)).trim();
  final logs = Directory(p.join(base, 'bazel-workers'));
  List<File> workerLogs() =>
      logs.existsSync() ? logs.listSync().whereType<File>().toList() : const [];
  Map<String, Uint8List> contents() => {
    for (final File f in workerLogs()) f.path: f.readAsBytesSync(),
  };
  final Map<String, Uint8List> before = contents();
  await _bazel(job, ws, [
    // `bazel test` fails without a test.
    if (kind == PackKind.web) 'build' else 'test',
    ..._noCache,
    '--test_output=errors',
    ..._timing,
    ...flags,
    ...kind.build,
  ]);
  final Set<String> facts = prebuiltFacts(before, contents());
  if (facts.length != 1 || facts.single != fact) {
    throw StateError(
      'the ${kind.name} compile of package:flutter says prebuilt=$facts, '
      'not $fact',
    );
  }
  stdout.writeln(
    'tools: ${kind.name} pack check of ${job.platform}: prebuilt=$fact, '
    '${watch.elapsed.inSeconds} s',
  );
  return {
    for (final MapEntry(:key, :value) in _moduleFiles(
      await _bazelOut(job, ws),
      kind,
    ).entries)
      key: sha256.convert(value.readAsBytesSync()).toString(),
  };
}

/// Requires a hit of [lock] in [ws] with the module's bytes of a compile.
Future<void> _compare(
  PackJob job,
  Directory ws,
  PackKind kind,
  File lock,
) async {
  lock.copySync(p.join(ws.path, 'pubspec.lock'));
  final Map<String, String> taken = await _probeRun(job, ws, kind, 'hit');
  final Map<String, String> compiled = await _probeRun(job, ws, kind, 'miss', [
    '--@rules_flutter//flutter/private:${kind.flag}=//:$_emptyPack',
  ]);
  final List<String> differ = [
    for (final String name in {...taken.keys, ...compiled.keys})
      if (taken[name] != compiled[name]) name,
  ];
  if (taken.isEmpty || differ.isNotEmpty) {
    throw StateError(
      '${taken.length} module files, ${differ.length} of them differ from '
      'a compile: ${differ.take(5).join(', ')}',
    );
  }
  stdout.writeln(
    'tools: ${kind.name}, ${p.basename(lock.path)}: ${taken.length} module '
    'files as compiled',
  );
}

/// Requires that the consumer output base of [job] has fetched the archives of
/// [packs] up to [kind]'s, and no later one: Bazel must not download the pack of
/// a setting that is not in force.
Future<void> _requireFetched(
  PackJob job,
  Directory ws,
  PackKind kind,
  Iterable<OwnPack> packs,
) async {
  final String base = (await _bazel(job, ws, [
    'info',
    'output_base',
  ], capture: true)).trim();
  final List<String> repositories = [
    for (final FileSystemEntity e in Directory(
      p.join(base, 'external'),
    ).listSync())
      if (!p.basename(e.path).startsWith('@')) p.basename(e.path),
  ];
  for (final PackKind other in PackKind.values) {
    final OwnPack? pack = other.own;
    if (pack == null || !packs.contains(pack)) continue;
    final bool found = repositories.any(
      (name) => name.contains('rules_flutter_${pack.id}_'),
    );
    if (found != other.index <= kind.index) {
      throw StateError(
        'after the ${kind.name} build the archive ${pack.id} is '
        '${found ? '' : 'not '}fetched',
      );
    }
  }
}

/// Requires that a debug web application that dart2wasm compiles names the
/// archives no more than the builds before it, those up to [PackKind.untracked].
Future<void> _requireNoneForWasm(
  PackJob job,
  Directory ws,
  Iterable<OwnPack> packs,
) async {
  await _bazel(job, ws, ['build', '--nobuild', _web]);
  await _requireFetched(job, ws, PackKind.untracked, packs);
}

/// Proves that a consumer of the archives [archive] and [packs] (one that does
/// not ship is not in it) takes `package:flutter` from the pack of its setting,
/// with the bytes of a compile, and fetches a pack of its own with that setting
/// only: a test and a web application that dart2wasm compiles fetch nothing of
/// the web's. Every host does so for
/// the version's first lock with the released rules_dart rules_flutter names,
/// as a consumer has it (for Flutter 3.47 the one most projects have: `meta`
/// 1.18.3 with `vector_math` 2.4.0 is in 258 of the 508 public locks counted on
/// 2026-12-22, the next pair in 110); [_fullCheck] instead compares every
/// filled lock with the checkout's rules_dart, requires a hit for the locks in
/// `check/`, and one with the released rules_dart.
Future<void> checkPack(
  PackJob job,
  List<int> archive,
  Map<OwnPack, List<int>> packs,
) async {
  final SetFiles files = untarGz(archive);
  final manifest =
      jsonDecode(utf8.decode(files['tools.json']!)) as Map<String, Object?>;
  if (manifest['module_pack'] != packFile || !files.containsKey(packFile)) {
    throw StateError('the archive has no pack');
  }
  final version = manifest['flutter_version']! as String;
  final String dartVersion =
      RegExp('name = "ai_rules_dart", version = "([^"]+)"').firstMatch(
        File(p.join(job.root, 'rules_flutter/MODULE.bazel')).readAsStringSync(),
      )![1]!;
  Directory workspace(String name, [String? released]) {
    final Directory ws = _workspace(
      job,
      name,
      archive,
      version: version,
      packs: packs,
      dartVersion: released,
    );
    File(p.join(job.work, _emptyPack)).copySync(p.join(ws.path, _emptyPack));
    return ws;
  }

  final List<PackKind> kinds = [
    for (final kind in PackKind.values)
      if (kind.own == null || packs.containsKey(kind.own)) kind,
  ];
  final bool full = job.platform == _fullCheck;
  if (full) {
    final Directory ws = workspace('pack-check');
    for (final kind in kinds) {
      if (kind == PackKind.web) await _requireNoneForWasm(job, ws, packs.keys);
      for (final File lock in _locks(job.root, version)) {
        await _compare(job, ws, kind, lock);
      }
      for (final File lock in _locks(job.root, version, 'check')) {
        lock.copySync(p.join(ws.path, 'pubspec.lock'));
        stdout.writeln('tools: ${p.basename(lock.path)} fills nothing:');
        await _probeRun(job, ws, kind, 'hit');
      }
      await _requireFetched(job, ws, kind, packs.keys);
    }
    await _bazel(job, ws, ['shutdown']);
  }
  final Directory released = workspace('pack-check-released', dartVersion);
  final File common = _locks(job.root, version).first;
  for (final kind in kinds) {
    if (full) {
      common.copySync(p.join(released.path, 'pubspec.lock'));
      await _probeRun(job, released, kind, 'hit');
    } else {
      if (kind == PackKind.web) {
        await _requireNoneForWasm(job, released, packs.keys);
      }
      await _compare(job, released, kind, common);
      await _requireFetched(job, released, kind, packs.keys);
    }
  }
  await _bazel(job, released, ['shutdown']);
}
