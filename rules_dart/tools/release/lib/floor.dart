/// The floor `rules_flutter` names on `rules_dart`, in every place it is
/// written down, including the version the initializers write into new
/// projects.
///
/// Inside the repository the number is inert: every build takes `rules_dart/`
/// through a path override. For a consumer it is the first `rules_dart`
/// release that has what `rules_flutter` loads. `rules_flutter/MODULE.bazel`
/// is the source; [checkFloor] fails when another place disagrees, and
/// [setFloor] writes one version everywhere.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// A file, and a pattern whose capture groups are all the floor.
final class FloorSite {
  /// Creates a site.
  const FloorSite(this.path, this.pattern, this.what);

  /// The file, from the repository root.
  final String path;

  /// Every capture group is a floor version.
  final String pattern;

  /// What the place is, for the messages.
  final String what;
}

/// The fixed sites. Every `rules_flutter/**/MODULE.bazel` that names
/// `ai_rules_dart` is a site too ([moduleFileSites]).
const floorSites = <FloorSite>[
  FloorSite(
    'rules_flutter/flutter/tests/dependency_floors.json',
    r'"ai_rules_dart": \{\s*"floor": "([^"]+)",\s*"current": "([^"]+)",'
        r'\s*"resolved": "([^"]+)"',
    'floor table',
  ),
  FloorSite(
    'rules_flutter/docs/dependencies.md',
    r'\| `ai_rules_dart` \(repo `rules_dart`\) \| ([0-9][^ |]*) \|',
    'dependency table',
  ),
  FloorSite(
    'rules_flutter/docs/ARCHITECTURE.md',
    r'comes from `ai_rules_dart` ([0-9][^ ,`]*),',
    'architecture note',
  ),
  FloorSite(
    'rules_flutter/README.md',
    r'Its floor is `ai_rules_dart` ([0-9][^ ,`]*)[ ,]',
    'README floor sentence',
  ),
  FloorSite(
    'rules_flutter/README.md',
    r'\| Every app \| `ai_rules_dart` ([0-9][^ `]*) ',
    'README module table',
  ),
  FloorSite(
    'rules_flutter/README.md',
    r'bazel_dep\(name = "ai_rules_dart", version = "([^"]+)"',
    'README override snippet',
  ),
  FloorSite(
    'rules_dart/dart/private/init/lib/src/defaults.dart',
    r"const String defaultRulesDartVersion = '([^']+)';",
    'Dart initializer default',
  ),
  FloorSite(
    'rules_flutter/tools/init/lib/src/defaults.dart',
    r"const String defaultRulesDartVersion = '([^']+)';",
    'Flutter initializer default',
  ),
];

/// The `bazel_dep` of a module in a module file.
RegExp _depPattern(String module) => RegExp(
  'bazel_dep\\(name = "${RegExp.escape(module)}", version = "([^"]+)"',
);

final _moduleDep = _depPattern('ai_rules_dart');

const _ownModule = 'rules_flutter/MODULE.bazel';
const _readmePath = 'rules_flutter/README.md';
const _dartModule = 'ai_rules_dart';

String _moduleDir(String module) =>
    module.startsWith('ai_') ? module.substring(3) : module;

final Map<String, RegExp> _overridePatterns = {};

RegExp _overridePattern(String module) => _overridePatterns.putIfAbsent(
  module,
  () => RegExp(
    'archive_override\\(\\s*module_name\\s*=\\s*"${RegExp.escape(module)}"'
    '[^)]*\\)',
    dotAll: true,
  ),
);

String? _callArg(String call, String name) {
  final RegExpMatch? m = RegExp('\\b$name\\s*=\\s*"([^"]*)"').firstMatch(call);
  return m?[1];
}

List<String> _callUrls(String call) {
  final RegExpMatch? m = RegExp(
    r'\burls\s*=\s*\[([^\]]*)\]',
    dotAll: true,
  ).firstMatch(call);
  if (m == null) {
    final String? single = _callArg(call, 'url');
    return single == null ? const [] : [single];
  }
  return RegExp(r'"([^"]*)"')
      .allMatches(m[1]!)
      .map((Match x) => x[1]!)
      .toList();
}

bool _isTemplateOverride(String call) {
  bool placeholder(String? value) =>
      value != null && RegExp(r'<[^>]+>').hasMatch(value);
  if (placeholder(_callArg(call, 'strip_prefix')) ||
      placeholder(_callArg(call, 'integrity'))) {
    return true;
  }
  return _callUrls(call).any(placeholder);
}

String _normalizeIntegrity(
  String path,
  String module,
  String? integrity,
  String version,
) {
  final String value = integrity?.trim() ?? '';
  if (value.isEmpty) {
    throw StateError(
      '$path: the archive_override for $module needs the release integrity to '
      'set version $version (pass --integrity=sha256-...)',
    );
  }
  final String sri = value.startsWith('sha256-') ? value : 'sha256-$value';
  if (!RegExp(r'^sha256-[A-Za-z0-9+/=]+$').hasMatch(sri)) {
    throw StateError(
      '$path: the integrity for $module version $version is not a sha256 '
      'SRI value: "$value"',
    );
  }
  return sri;
}

String _replaceVersions(String text, RegExp pattern, String version) {
  return text.replaceAllMapped(pattern, (Match m) {
    // The groups come in order and the text between them is fixed, so each
    // group is found after the one before it.
    final String whole = m[0]!;
    final result = StringBuffer();
    var from = 0;
    for (var i = 1; i <= m.groupCount; i++) {
      final String group = m[i]!;
      final int at = whole.indexOf(group, from);
      result
        ..write(whole.substring(from, at))
        ..write(version);
      from = at + group.length;
    }
    return (result..write(whole.substring(from))).toString();
  });
}

String _rewriteOverride(
  String path,
  String module,
  String text,
  String version,
  String? integrity, {
  bool required = true,
}) {
  final List<RegExpMatch> matches = _overridePattern(module)
      .allMatches(text)
      .where((RegExpMatch m) => !_isTemplateOverride(m[0]!))
      .toList();
  if (matches.isEmpty) {
    if (!required) return text;
    throw StateError('$path: the archive_override for $module is gone');
  }
  final String moduleDir = _moduleDir(module);
  final String sri = _normalizeIntegrity(path, module, integrity, version);
  var out = text;
  for (final RegExpMatch m in matches.reversed) {
    var call = m[0]!;
    final RegExp strip = RegExp(r'(strip_prefix\s*=\s*")[^"]*(")');
    if (!strip.hasMatch(call)) {
      throw StateError(
        '$path: the archive_override for $module has no strip_prefix',
      );
    }
    call = call.replaceFirstMapped(
      strip,
      (Match x) => '${x[1]}$moduleDir-$version${x[2]}',
    );
    final RegExp integ = RegExp(r'(integrity\s*=\s*")[^"]*(")');
    if (!integ.hasMatch(call)) {
      throw StateError(
        '$path: the archive_override for $module has no integrity',
      );
    }
    call = call.replaceFirstMapped(integ, (Match x) => '${x[1]}$sri${x[2]}');
    final RegExp urlsAttr = RegExp(
      r'(urls\s*=\s*\[)([^\]]*)(\])',
      dotAll: true,
    );
    if (!urlsAttr.hasMatch(call)) {
      throw StateError('$path: the archive_override for $module has no urls');
    }
    call = call.replaceFirstMapped(urlsAttr, (Match x) {
      final String inner = x[2]!.replaceAllMapped(
        RegExp('(${RegExp.escape(moduleDir)}-v)([^/"]*?)(?=/|\\.tar\\.gz|")'),
        (Match u) => '${u[1]}$version',
      );
      return '${x[1]}$inner${x[3]}';
    });
    out = out.replaceRange(m.start, m.end, call);
  }
  return out;
}

List<String> _checkOverride(
  String path,
  String text,
  String module,
  String version, {
  String? integrity,
}) {
  final List<String> problems = [];
  final Iterable<RegExpMatch> matches = _overridePattern(module)
      .allMatches(text)
      .where((RegExpMatch m) => !_isTemplateOverride(m[0]!));
  if (matches.isEmpty) {
    return ['$path: the archive_override for $module is gone'];
  }
  final String moduleDir = _moduleDir(module);
  for (final RegExpMatch m in matches) {
    final String call = m[0]!;
    final String? strip = _callArg(call, 'strip_prefix');
    if (strip != '$moduleDir-$version') {
      problems.add(
        '$path: the archive_override for $module says strip_prefix "$strip", '
        'not "$moduleDir-$version"',
      );
    }
    final List<String> urls = _callUrls(call);
    if (urls.isEmpty) {
      problems.add(
        '$path: the archive_override for $module has no urls for '
        '$moduleDir-v$version',
      );
    }
    for (final String url in urls) {
      if (!url.endsWith('$moduleDir-v$version/$moduleDir-v$version.tar.gz')) {
        problems.add(
          '$path: the archive_override for $module has url "$url", not '
          '$moduleDir-v$version',
        );
      }
    }
    final String? got = _callArg(call, 'integrity');
    if (got == null) {
      problems.add('$path: the archive_override for $module has no integrity');
    } else if (integrity != null) {
      final String sri = _normalizeIntegrity(path, module, integrity, version);
      if (got != sri) {
        problems.add(
          '$path: the archive_override for $module says integrity "$got", '
          'not "$sri"',
        );
      }
    }
  }
  return problems;
}

/// The `examples/*/MODULE.bazel` files (from [root]) that depend on [module],
/// as paths from [root] with `/`.
List<String> exampleModuleSites(String root, String module) {
  final Directory dir = Directory(p.join(root, 'examples'));
  if (!dir.existsSync()) return const [];
  final dep = _depPattern(module);
  final sites = <String>[];
  for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
    if (e is! Directory || p.basename(e.path).startsWith('.')) continue;
    final File moduleFile = File(p.join(e.path, 'MODULE.bazel'));
    if (!moduleFile.existsSync()) continue;
    if (!dep.hasMatch(moduleFile.readAsStringSync())) continue;
    sites.add(
      p.posix.joinAll(p.split(p.relative(moduleFile.path, from: root))),
    );
  }
  sites.sort();
  return sites;
}

/// The version all examples name for [module], or null when none names it or
/// they disagree.
String? exampleVersion(String root, String module) {
  final dep = _depPattern(module);
  String? version;
  for (final String path in exampleModuleSites(root, module)) {
    final String? got = dep
        .firstMatch(File(p.join(root, path)).readAsStringSync())
        ?.group(1);
    if (got == null) continue;
    if (version == null) {
      version = got;
    } else if (version != got) {
      return null;
    }
  }
  return version;
}

/// Every example that disagrees with [version] for [module].
List<String> checkExamples(
  String root,
  String module,
  String version, {
  String? integrity,
}) {
  final dep = _depPattern(module);
  final problems = <String>[];
  for (final String path in exampleModuleSites(root, module)) {
    final String text = File(p.join(root, path)).readAsStringSync();
    for (final RegExpMatch m in dep.allMatches(text)) {
      if (m[1] != version) {
        problems.add(
          '$path: the bazel_dep on $module says ${m[1]}, not $version',
        );
      }
    }
    problems.addAll(
      _checkOverride(path, text, module, version, integrity: integrity),
    );
  }
  return problems;
}

/// Writes [version] and the release [integrity] at every example that depends
/// on [module]. Returns the files it changed, from [root].
List<String> setExamples(
  String root,
  String module,
  String version, {
  String? integrity,
}) {
  if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
    throw FormatException('Version must look like 1.2.3, got "$version"');
  }
  final dep = _depPattern(module);
  final changed = <String>[];
  for (final String path in exampleModuleSites(root, module)) {
    final File f = File(p.join(root, path));
    final String before = f.readAsStringSync();
    if (!dep.hasMatch(before)) {
      throw StateError('$path: no bazel_dep on $module');
    }
    final String after = _rewriteOverride(
      path,
      module,
      _replaceVersions(before, dep, version),
      version,
      integrity,
    );
    if (after != before) {
      f.writeAsStringSync(after);
      changed.add(path);
    }
  }
  return changed;
}

/// The module files under `rules_flutter/` (from [root]) that depend on
/// `ai_rules_dart`, as paths from [root] with `/`; the module's own is first.
///
/// A workspace that declares version `0.0.0` (the number of a module that a
/// path override takes, as the test workspaces of `rules_dart` do) names no
/// floor and is left out.
List<String> moduleFileSites(String root) {
  final sites = <String>[];
  void walk(Directory dir) {
    for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
      final String name = p.basename(e.path);
      if (e is Directory) {
        if (name.startsWith('.') ||
            name.startsWith('bazel-') ||
            name == 'node_modules') {
          continue;
        }
        walk(e);
      } else if (e is File && name == 'MODULE.bazel') {
        final String? version = _moduleDep
            .firstMatch(e.readAsStringSync())
            ?.group(1);
        if (version != null && version != '0.0.0') {
          sites.add(p.posix.joinAll(p.split(p.relative(e.path, from: root))));
        }
      }
    }
  }

  walk(Directory(p.join(root, 'rules_flutter')));
  sites.sort((a, b) {
    if (a == _ownModule) return -1;
    if (b == _ownModule) return 1;
    return a.compareTo(b);
  });
  return sites;
}

/// The floor `rules_flutter/MODULE.bazel` declares.
String declaredFloor(String root) {
  final String text = File(p.join(root, _ownModule)).readAsStringSync();
  final RegExpMatch? m = _moduleDep.firstMatch(text);
  if (m == null) {
    throw StateError('$_ownModule has no bazel_dep on ai_rules_dart');
  }
  return m[1]!;
}

/// Every place that disagrees with [declaredFloor] or has lost its text.
List<String> checkFloor(String root, {String? integrity}) {
  final String floor = declaredFloor(root);
  final problems = <String>[];
  void check(String path, RegExp pattern, String what) {
    final String text = File(p.join(root, path)).readAsStringSync();
    final Iterable<RegExpMatch> matches = pattern.allMatches(text);
    if (matches.isEmpty) {
      problems.add('$path: the $what is gone (${pattern.pattern})');
    }
    for (final m in matches) {
      for (var i = 1; i <= m.groupCount; i++) {
        if (m[i] != floor) {
          problems.add('$path: the $what says ${m[i]}, not $floor');
        }
      }
    }
  }

  for (final s in floorSites) {
    check(s.path, RegExp(s.pattern), s.what);
  }
  for (final path in moduleFileSites(root)) {
    check(path, _moduleDep, 'bazel_dep on ai_rules_dart');
  }
  for (final path in exampleModuleSites(root, _dartModule)) {
    final String text = File(p.join(root, path)).readAsStringSync();
    for (final RegExpMatch m in _moduleDep.allMatches(text)) {
      if (m[1] != floor) {
        problems.add(
          '$path: the bazel_dep on ai_rules_dart says ${m[1]}, not $floor',
        );
      }
    }
    problems.addAll(
      _checkOverride(path, text, _dartModule, floor, integrity: integrity),
    );
  }
  final File readme = File(p.join(root, _readmePath));
  if (readme.existsSync()) {
    problems.addAll(
      _checkOverride(
        _readmePath,
        readme.readAsStringSync(),
        _dartModule,
        floor,
        integrity: integrity,
      ),
    );
  }
  return problems;
}

/// Writes [version] (`0.29.0`, no `v`) at every site, including the version
/// constants new Dart and Flutter projects get. Returns the files it changed,
/// from [root].
///
/// [integrity] is the release archive's sha256 SRI value, needed to rewrite
/// the `archive_override` for `ai_rules_dart` in the README quick start.
List<String> setFloor(String root, String version, {String? integrity}) {
  if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
    throw FormatException('Floor must look like 1.2.3, got "$version"');
  }
  final File readmeFile = File(p.join(root, _readmePath));
  final String readmeBefore = readmeFile.existsSync()
      ? readmeFile.readAsStringSync()
      : '';
  if (readmeBefore.isNotEmpty) {
    if (!_overridePattern(_dartModule).hasMatch(readmeBefore)) {
      throw StateError(
        '$_readmePath: the archive_override for ai_rules_dart is gone',
      );
    }
    _normalizeIntegrity(_readmePath, _dartModule, integrity, version);
  }
  final changed = <String>[];
  void rewrite(String path, RegExp pattern, String what) {
    final File f = File(p.join(root, path));
    final String text = f.readAsStringSync();
    if (!pattern.hasMatch(text)) {
      throw StateError('$path: the $what is gone (${pattern.pattern})');
    }
    final String out = _replaceVersions(text, pattern, version);
    if (out != text) {
      f.writeAsStringSync(out);
      if (!changed.contains(path)) changed.add(path);
    }
  }

  for (final s in floorSites) {
    rewrite(s.path, RegExp(s.pattern), s.what);
  }
  for (final path in moduleFileSites(root)) {
    rewrite(path, _moduleDep, 'bazel_dep on ai_rules_dart');
  }
  for (final String path in exampleModuleSites(root, _dartModule)) {
    final File f = File(p.join(root, path));
    final String before = f.readAsStringSync();
    final String after = _rewriteOverride(
      path,
      _dartModule,
      _replaceVersions(before, _moduleDep, version),
      version,
      integrity,
    );
    if (after != before) {
      f.writeAsStringSync(after);
      if (!changed.contains(path)) changed.add(path);
    }
  }
  if (readmeBefore.isNotEmpty) {
    final String readmeAfter = readmeFile.readAsStringSync();
    final String updated = _rewriteOverride(
      _readmePath,
      _dartModule,
      readmeAfter,
      version,
      integrity,
    );
    if (updated != readmeAfter) {
      readmeFile.writeAsStringSync(updated);
      if (!changed.contains(_readmePath)) changed.add(_readmePath);
    }
  }
  return changed;
}

List<int> _triple(String v) => [for (final x in v.split('.')) int.parse(x)];

bool _newer(String a, String b) {
  final List<int> x = _triple(a);
  final List<int> y = _triple(b);
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i] > y[i];
  }
  return false;
}

/// Runs [executable] in [dir] and returns its raw standard output; throws a
/// [StateError] with its standard error when it fails.
Future<Uint8List> _run(
  String dir,
  String executable,
  List<String> args, [
  Map<String, String>? environment,
]) async {
  final ProcessResult r = await Process.run(
    executable,
    args,
    workingDirectory: dir,
    environment: environment,
    stdoutEncoding: null,
    stderrEncoding: utf8,
  );
  if (r.exitCode != 0) {
    throw StateError(
      '$executable ${args.join(' ')} failed (${r.exitCode}): ${r.stderr}',
    );
  }
  return Uint8List.fromList(r.stdout as List<int>);
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<bool> _hasTree(String root, String spec) async {
  final ProcessResult r = await Process.run('git', [
    'rev-parse',
    '--verify',
    '--quiet',
    spec,
  ], workingDirectory: root);
  return r.exitCode == 0;
}

/// Whether the change from commit [base] to commit [head] of the repository at
/// [root] is exactly the floor change `floor set [version]` makes, and nothing
/// else: the problems, empty when it is.
///
/// The check does not read the diff for a shape. It writes the floor on a copy
/// of `rules_flutter/`, `rules_dart/` and `examples/` as [base] has them, with
/// [setFloor], and demands that [head] changes exactly the files that wrote
/// (each one an ordinary file that was modified, not added, deleted, renamed
/// or given another mode) and that every one of them has the bytes [setFloor]
/// produced. A line that rides along in one of those files, or one more file,
/// fails it.
Future<List<String>> verifyFloorDiff(
  String root, {
  required String base,
  required String head,
  required String version,
  String? integrity,
}) async {
  if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
    throw FormatException('Floor must look like 1.2.3, got "$version"');
  }
  // `-z` records: `:old-mode new-mode old-sha new-sha STATUS` NUL path NUL.
  final List<String> raw = utf8
      .decode(
        await _run(root, 'git', [
          'diff',
          '--raw',
          '--no-renames',
          '-z',
          base,
          head,
        ]),
      )
      .split('\x00')
      .where((s) => s.isNotEmpty)
      .toList();
  final problems = <String>[];
  final touched = <String>{};
  for (var i = 0; i + 1 < raw.length; i += 2) {
    final List<String> f = raw[i].substring(1).split(' ');
    final String path = raw[i + 1];
    touched.add(path);
    if (f[4] != 'M' || f[0] != '100644' || f[1] != '100644') {
      problems.add('$path: not a plain modification (${raw[i]})');
    }
  }
  if (touched.isEmpty) return ['no file differs between $base and $head'];
  final Directory tmp = Directory.systemTemp.createTempSync('floor_verify');
  try {
    // Not `git archive`: it leaves out what .gitattributes marks export-ignore
    // (the e2e workspaces are), and the floor is written there too.
    final String tree = p.join(tmp.path, 'tree');
    Directory(tree).createSync();
    final env = {'GIT_INDEX_FILE': p.join(tmp.path, 'index')};
    await _run(root, 'git', [
      'read-tree',
      '--prefix=rules_flutter/',
      '$base:rules_flutter',
    ], env);
    await _run(root, 'git', [
      'read-tree',
      '--prefix=rules_dart/',
      '$base:rules_dart',
    ], env);
    if (await _hasTree(root, '$base:examples')) {
      await _run(root, 'git', [
        'read-tree',
        '--prefix=examples/',
        '$base:examples',
      ], env);
    }
    // No line-ending conversion: the bytes compared below are the blobs'.
    await _run(root, 'git', [
      '-c',
      'core.autocrlf=false',
      'checkout-index',
      '-a',
      '--prefix=${p.join(tree, '')}/',
    ], env);
    final String was = declaredFloor(tree);
    if (!_newer(version, was)) {
      problems.add('the floor $version is not newer than the base floor $was');
    }
    final Set<String> expected = setFloor(
      tree,
      version,
      integrity: integrity,
    ).toSet();
    problems.addAll(checkFloor(tree, integrity: integrity));
    for (final String path in touched.difference(expected)) {
      problems.add(
        '$path: changed, but `floor set $version` does not write it',
      );
    }
    for (final String path in expected.difference(touched)) {
      problems.add('$path: `floor set $version` writes it, the diff does not');
    }
    for (final String path in touched.intersection(expected)) {
      final Uint8List got = await _run(root, 'git', ['show', '$head:$path']);
      if (!_sameBytes(got, File(p.join(tree, path)).readAsBytesSync())) {
        problems.add('$path: differs from what `floor set $version` writes');
      }
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  problems.sort();
  return problems;
}

/// Whether the change from commit [base] to commit [head] of the repository at
/// [root] is exactly the examples change `examples set` makes for [module] at
/// [version], and nothing else: the problems, empty when it is.
Future<List<String>> verifyExamplesDiff(
  String root, {
  required String base,
  required String head,
  required String module,
  required String version,
  String? integrity,
}) async {
  if (!RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version)) {
    throw FormatException('Version must look like 1.2.3, got "$version"');
  }
  final List<String> raw = utf8
      .decode(
        await _run(root, 'git', [
          'diff',
          '--raw',
          '--no-renames',
          '-z',
          base,
          head,
        ]),
      )
      .split('\x00')
      .where((s) => s.isNotEmpty)
      .toList();
  final problems = <String>[];
  final touched = <String>{};
  for (var i = 0; i + 1 < raw.length; i += 2) {
    final List<String> f = raw[i].substring(1).split(' ');
    final String path = raw[i + 1];
    touched.add(path);
    if (f[4] != 'M' || f[0] != '100644' || f[1] != '100644') {
      problems.add('$path: not a plain modification (${raw[i]})');
    }
  }
  if (touched.isEmpty) return ['no file differs between $base and $head'];
  if (!await _hasTree(root, '$base:examples')) {
    return ['$base has no examples directory'];
  }
  final Directory tmp = Directory.systemTemp.createTempSync('examples_verify');
  try {
    final String tree = p.join(tmp.path, 'tree');
    Directory(tree).createSync();
    final env = {'GIT_INDEX_FILE': p.join(tmp.path, 'index')};
    await _run(root, 'git', [
      'read-tree',
      '--prefix=examples/',
      '$base:examples',
    ], env);
    await _run(root, 'git', [
      '-c',
      'core.autocrlf=false',
      'checkout-index',
      '-a',
      '--prefix=${p.join(tree, '')}/',
    ], env);
    final Set<String> expected = setExamples(
      tree,
      module,
      version,
      integrity: integrity,
    ).toSet();
    problems.addAll(checkExamples(tree, module, version, integrity: integrity));
    for (final String path in touched.difference(expected)) {
      problems.add(
        '$path: changed, but `examples set $version` does not write it',
      );
    }
    for (final String path in expected.difference(touched)) {
      problems.add(
        '$path: `examples set $version` writes it, the diff does not',
      );
    }
    for (final String path in touched.intersection(expected)) {
      final Uint8List got = await _run(root, 'git', ['show', '$head:$path']);
      if (!_sameBytes(got, File(p.join(tree, path)).readAsBytesSync())) {
        problems.add('$path: differs from what `examples set $version` writes');
      }
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  problems.sort();
  return problems;
}
