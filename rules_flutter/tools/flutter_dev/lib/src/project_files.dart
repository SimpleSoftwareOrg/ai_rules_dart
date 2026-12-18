/// The files the stock tool and the IDE read from the project: `.dart_tool/package_config.json`,
/// `.dart_tool/package_graph.json`, and the generated sources at their source paths.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/build_events.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

const String _appScheme = 'org-dartlang-app:///';

/// Rewrites the package config Bazel compiled the app with into one the stock tool, the analyzer
/// and the debugger can read: every root a `file:` URI, and `sky_engine` added.
///
/// Bazel's roots are `org-dartlang-app:///<path>` with `<path>` relative to the execution root:
/// `external/<repo>/...` for an external repository (under [outputBase]) and a workspace path
/// otherwise. Workspace packages therefore point at the source tree itself, so an edit is what
/// the stock tool compiles. Packages named in [packageRoots] (e.g. external packages with
/// generated sources synthesized under `.dart_tool/flutter_dev/packages/`) point at those
/// directory paths instead.
Map<String, Object?> idePackageConfig(
  Map<String, Object?> bazelConfig, {
  required String workspace,
  required String outputBase,
  required String flutterRoot,
  Map<String, String> packageRoots = const <String, String>{},
}) {
  final config = Map<String, Object?>.of(bazelConfig);
  final packages = <Map<String, Object?>>[
    for (final pkg in (config['packages']! as List<Object?>))
      Map<String, Object?>.of(pkg! as Map<String, Object?>),
  ];
  for (final pkg in packages) {
    final name = pkg['name']! as String;
    final String? override = packageRoots[name];
    if (override != null) {
      pkg['rootUri'] = Uri.directory(override).toString();
      continue;
    }
    final root = pkg['rootUri']! as String;
    if (!root.startsWith(_appScheme)) continue;
    final String rel = root.substring(_appScheme.length);
    pkg['rootUri'] = Uri.directory(
      rel.startsWith('external/') ? '$outputBase/$rel' : _join(workspace, rel),
    ).toString();
  }
  // The analyzer finds `dart:ui` through `sky_engine`, which pub lists and the compile does not need.
  if (!packages.any((Map<String, Object?> p) => p['name'] == 'sky_engine')) {
    packages.add(<String, Object?>{
      'name': 'sky_engine',
      'rootUri': Uri.directory('$flutterRoot/bin/cache/pkg/sky_engine')
          .toString(),
      'packageUri': 'lib/',
    });
  }
  config['packages'] = packages;
  config['generator'] = 'flutter_dev';
  config['flutterRoot'] = Uri.file(flutterRoot).toString();
  return config;
}

/// The names under `dev_dependencies` in the pubspec [text], sorted.
List<String> pubspecDevDependencies(String text) {
  final Object? doc = loadYaml(text);
  final Object? dev = doc is Map ? doc['dev_dependencies'] : null;
  return dev is Map
      ? (<String>[for (final Object? k in dev.keys) '$k']..sort())
      : <String>[];
}

/// The canonical name of the pub hub the app's `flutter` package comes from, read off its root in
/// the Bazel package config ([bazelConfig]): a hub's packages live in repositories named
/// `<hub>__<package>`. Null when there is no such `flutter`.
String? pubHubOf(Map<String, Object?> bazelConfig) {
  for (final p in (bazelConfig['packages']! as List<Object?>)) {
    final package = p! as Map<String, Object?>;
    if (package['name'] != 'flutter') continue;
    final root = package['rootUri']! as String;
    final Match? m = RegExp(
      '^${RegExp.escape(_appScheme)}external/([^/]+)__flutter(/|\$)',
    ).firstMatch(root);
    return m?.group(1);
  }
  return null;
}

/// The dev dependency packages the build event files of [devPackagesAspect] list, as package
/// config entries in the Bazel config's form (`org-dartlang-app:///<root>/`).
List<Map<String, Object?>> devPackageEntries(BuildOutputs outputs) {
  final entries = <String, Map<String, Object?>>{};
  for (final String f in outputs.allFiles(devPackagesGroup)) {
    if (!f.endsWith('.flutter_stock_dev_packages.json')) continue;
    final json = jsonDecode(
      File(outputs.absolute(f)).readAsStringSync(),
    ) as Map<String, Object?>;
    for (final p in (json['packages']! as List<Object?>)) {
      _addPackageEntry(entries, p! as Map<String, Object?>);
    }
  }
  return entries.values.toList();
}

/// The `pub_packages` entries written by `flutter_dev_files` at [path], as package config entries
/// in the Bazel config's form (`org-dartlang-app:///<root>/`).
List<Map<String, Object?>> pubPackageEntries(String? path) {
  if (path == null) return const <Map<String, Object?>>[];
  final entries = <String, Map<String, Object?>>{};
  for (final String line in const LineSplitter().convert(
    File(path).readAsStringSync(),
  )) {
    if (line.isEmpty) continue;
    _addPackageEntry(entries, jsonDecode(line) as Map<String, Object?>);
  }
  return entries.values.toList();
}

void _addPackageEntry(
  Map<String, Map<String, Object?>> entries,
  Map<String, Object?> package,
) {
  final name = package['name']! as String;
  final version = package['languageVersion'] as String?;
  final root = package['root']! as String;
  entries[name] ??= <String, Object?>{
    'name': name,
    'rootUri': root.isEmpty ? _appScheme : '$_appScheme$root/',
    'packageUri': 'lib/',
    if (version != null && version.isNotEmpty) 'languageVersion': version,
  };
}

/// [bazelConfig] with the [extra] entries whose package it does not hold yet.
Map<String, Object?> withPackages(
  Map<String, Object?> bazelConfig,
  List<Map<String, Object?>> extra,
) {
  final packages = <Object?>[...(bazelConfig['packages']! as List<Object?>)];
  final names = <Object?>{
    for (final p in packages) (p! as Map<String, Object?>)['name'],
  };
  return <String, Object?>{
    ...bazelConfig,
    'packages': <Object?>[
      ...packages,
      for (final e in extra)
        if (names.add(e['name'])) e,
    ],
  };
}

/// The dependency graph pub writes, which the stock tool's plugin discovery walks. A flat graph,
/// the root depending on every package, finds the same plugins: the app's whole closure is what
/// Bazel compiled. The names in [devDependencies] the config holds are the root's dev
/// dependencies, as in the pubspec.
Map<String, Object?> packageGraph(
  Map<String, Object?> packageConfig,
  String rootPackage, {
  List<String> devDependencies = const <String>[],
}) {
  final all = <String>[
    for (final p in (packageConfig['packages']! as List<Object?>))
      if ((p! as Map<String, Object?>)['name'] case final String n
          when n != rootPackage && n != 'sky_engine')
        n,
  ]..sort();
  final dev = <String>[
    for (final n in all)
      if (devDependencies.contains(n)) n,
  ];
  return <String, Object?>{
    'roots': <String>[rootPackage],
    'packages': <Object?>[
      <String, Object?>{
        'name': rootPackage,
        'version': '0.0.0',
        'dependencies': <String>[
          for (final n in all)
            if (!dev.contains(n)) n,
        ],
        'devDependencies': dev,
      },
      for (final n in all)
        <String, Object?>{
          'name': n,
          'version': '0.0.0',
          'dependencies': <String>[],
        },
    ],
    'configVersion': 1,
  };
}

/// Writes [content] to [path] unless it already holds exactly that, so watchers stay quiet.
bool writeIfChanged(String path, String content) {
  final f = File(path);
  if (f.existsSync() && f.readAsStringSync() == content) return false;
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content);
  return true;
}

/// What the tool remembers between runs, in `.dart_tool/flutter_dev/state.json`.
class State {
  /// A state kept in [file].
  State(
    this.file,
    this.generators,
    this.links, [
    Map<String, Object?>? devPackages,
    List<String>? packages,
    Set<String>? seedApkTargets,
  ]) : devPackages = devPackages ?? <String, Object?>{},
       packages = packages ?? <String>[],
       seedApkTargets = seedApkTargets ?? <String>{};

  /// Reads the state of the project in [projectDir], or an empty one.
  factory State.load(String projectDir) {
    final file = File('$projectDir/.dart_tool/flutter_dev/state.json');
    var generators = <String, List<String>>{};
    var links = <String>[];
    var devPackages = <String, Object?>{};
    var packages = <String>[];
    var seedApkTargets = <String>{};
    if (file.existsSync()) {
      try {
        final json =
            jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
        generators = <String, List<String>>{
          for (final e
              in ((json['generators'] as Map<String, Object?>?) ??
                      const <String, Object?>{})
                  .entries)
            e.key: (e.value! as List<Object?>).cast<String>(),
        };
        links = ((json['links'] as List<Object?>?) ?? const <Object?>[])
            .cast<String>();
        devPackages =
            (json['devPackages'] as Map<String, Object?>?) ??
            <String, Object?>{};
        packages = ((json['packages'] as List<Object?>?) ?? const <Object?>[])
            .cast<String>();
        seedApkTargets =
            ((json['seedApkTargets'] as List<Object?>?) ?? const <Object?>[])
                .cast<String>()
                .toSet();
      } on FormatException {
        // A damaged state only costs one more build.
      }
    }
    return State(
      file,
      generators,
      links,
      devPackages,
      packages,
      seedApkTargets,
    );
  }

  /// Where it is kept.
  final File file;

  /// Per `--bazel-target`, the generator labels found last time: the next run builds them in the
  /// same invocation as the app.
  final Map<String, List<String>> generators;

  /// The links the tool made, as workspace paths, so it can remove those no longer generated.
  List<String> links;

  /// Per `--bazel-target`, the dev dependencies found last time (`names`) and their packages'
  /// entries (`packages`), so the next run need not build them again.
  final Map<String, Object?> devPackages;

  /// The external package directories synthesized under `.dart_tool/flutter_dev/packages/`, so
  /// stale ones are removed when their generated sources disappear.
  List<String> packages;

  /// `--bazel-target` labels known to provide `flutter_stock_dev_seed_apk`, so subsequent debug
  /// runs skip building the plain APK.
  final Set<String> seedApkTargets;

  /// Writes it back.
  void save() => writeIfChanged(
    file.path,
    const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'generators': generators,
      'links': links,
      if (packages.isNotEmpty) 'packages': packages,
      if (seedApkTargets.isNotEmpty)
        'seedApkTargets': seedApkTargets.toList()..sort(),
      'devPackages': devPackages,
    }),
  );
}

/// Links each main-repository generated source at its workspace path, pointing at [targetOf] its
/// path. Sources whose generator the stock tool runs itself ([skip]) are not linked, and a link of
/// ours there is removed so the stock tool can write the file. Links made last time that are no
/// longer wanted are removed. A regular file in the way is replaced only when its bytes equal the
/// output; otherwise the user has to decide. External generated sources are ignored here (handled
/// by [linkExternalPackages]).
void linkGeneratedSources({
  required String workspace,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required Set<String> skip,
  required State state,
}) {
  final wanted = <String>[];
  for (final s in sources) {
    if (s.isExternal) continue;
    final link = Link(_join(workspace, s.path));
    if (skip.contains(s.generator)) {
      if (state.links.contains(s.path) && link.existsSync()) link.deleteSync();
      continue;
    }
    final String target = targetOf(s);
    wanted.add(s.path);
    if (link.existsSync()) {
      if (link.targetSync() == target) continue;
      link.deleteSync();
    } else if (File(link.path).existsSync()) {
      final f = File(link.path);
      if (!_sameBytes(f, File(target))) {
        throw UsageException(
          '${s.path} is a file in the source tree, and Bazel generates it (${s.generator}). '
          'Remove it, or exclude it from the BUILD file and stop generating it.',
        );
      }
      f.deleteSync();
    }
    link.createSync(target, recursive: true);
  }
  for (final String old in state.links) {
    if (wanted.contains(old)) continue;
    final link = Link(_join(workspace, old));
    if (link.existsSync()) link.deleteSync();
  }
  state.links = wanted;
}

/// Synthesizes `.dart_tool/flutter_dev/packages/<name>/` for every external package that has
/// generated Dart sources, combining the external repository's checked-in files (under
/// [outputBase]) with the generated outputs ([targetOf]).
///
/// Nothing inside `<outputBase>/external/` is written or modified. External packages without
/// generated sources are untouched and continue to point directly at `<outputBase>/external/...`.
/// Returns a map from package name to its synthesized directory path for [idePackageConfig].
Map<String, String> linkExternalPackages({
  required String projectDir,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required State state,
}) {
  final externalConfigPackages = <({String name, String root})>[
    for (final entry in (bazelConfig['packages']! as List<Object?>))
      for (final pkg in <Map<String, Object?>>[entry! as Map<String, Object?>])
        if ((pkg['rootUri']! as String).startsWith('${_appScheme}external/'))
          (
            name: pkg['name']! as String,
            root: _stripTrailingSlash(
              (pkg['rootUri']! as String).substring(_appScheme.length),
            ),
          ),
  ]..sort((a, b) => b.root.length.compareTo(a.root.length));

  final byPackage =
      <String, ({String root, Map<String, String> generatedFiles})>{};
  for (final s in sources) {
    if (!s.isExternal) continue;
    final ({String name, String root})? owner = _resolveExternalPackage(
      s,
      externalConfigPackages,
    );
    if (owner == null || !_isValidPackageName(owner.name)) continue;
    final String rel = s.path.substring(owner.root.length + 1);
    final ({String root, Map<String, String> generatedFiles}) group = byPackage
        .putIfAbsent(
          owner.name,
          () => (root: owner.root, generatedFiles: <String, String>{}),
        );
    group.generatedFiles[rel] = targetOf(s);
  }

  final packagesRoot = '$projectDir/.dart_tool/flutter_dev/packages';
  final overrides = <String, String>{};
  for (final MapEntry<
        String,
        ({String root, Map<String, String> generatedFiles})
      >
      entry
      in byPackage.entries) {
    final String pkgName = entry.key;
    final pkgDir = '$packagesRoot/$pkgName';
    synthesizePackageDir(
      packageDir: pkgDir,
      sourceDir: '$outputBase/${entry.value.root}',
      generatedFiles: entry.value.generatedFiles,
    );
    overrides[pkgName] = pkgDir;
  }

  for (final String old in state.packages) {
    if (overrides.containsKey(old) || !_isValidPackageName(old)) continue;
    _deleteEntity('$packagesRoot/$old');
  }
  final rootDir = Directory(packagesRoot);
  if (FileSystemEntity.typeSync(packagesRoot, followLinks: false) ==
      FileSystemEntityType.directory) {
    for (final FileSystemEntity existing in rootDir.listSync(
      followLinks: false,
    )) {
      final String name = p.basename(existing.path);
      if (!overrides.containsKey(name)) {
        _deleteEntity(existing.path);
      }
    }
    if (overrides.isEmpty) {
      _deleteEntity(packagesRoot);
    }
  }
  state.packages = overrides.keys.toList()..sort();
  return overrides;
}

const Set<String> _bazelRepoRootFiles = <String>{
  'REPO.bazel',
  'WORKSPACE',
  'WORKSPACE.bazel',
  'flutter_test_package.bzl',
  'apple_unbuildable.bzl',
};

/// Resolves workspace source directories for unpatched in-workspace hub `path:` packages.
///
/// A hub `path:` package normally lives in Bazel's spoke under `<outputBase>/external/<spoke>`,
/// mirrored file-by-file, so files added during a `flutter_dev` session would be invisible to
/// the stock compiler and the IDE. When the source directory lies inside [workspace] and the
/// spoke holds no patched, overlaid, or extra non-Bazel files compared to that source tree,
/// this maps the package name to its workspace source directory for [idePackageConfig].
///
/// Packages already listed in [excluded] (such as external packages with generated Dart sources
/// synthesized by [linkExternalPackages]), packages outside [workspace], and spokes whose files
/// differ from their source tree keep their existing root.
Map<String, String> resolvePathPackageRoots({
  required String workspace,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  Map<String, String> pathPackages = const <String, String>{},
  Set<String> excluded = const <String>{},
}) {
  if (!Directory(workspace).existsSync()) return const <String, String>{};
  final String realWorkspace;
  try {
    realWorkspace = Directory(workspace).resolveSymbolicLinksSync();
  } on FileSystemException {
    return const <String, String>{};
  }

  final roots = <String, String>{};
  for (final entry in (bazelConfig['packages']! as List<Object?>)) {
    final pkg = entry! as Map<String, Object?>;
    final name = pkg['name']! as String;
    if (excluded.contains(name)) continue;
    final root = pkg['rootUri']! as String;
    if (!root.startsWith('${_appScheme}external/')) continue;
    final String spokeRel = _stripTrailingSlash(
      root.substring(_appScheme.length),
    );
    final spokeDir = '$outputBase/$spokeRel';
    if (!Directory(spokeDir).existsSync()) continue;

    final String? sourceDir = _candidatePathSourceDir(
      name: name,
      spokeRel: spokeRel,
      spokeDir: spokeDir,
      workspace: workspace,
      realWorkspace: realWorkspace,
      pathPackages: pathPackages,
    );
    if (sourceDir == null) continue;
    if (_spokeMatchesSourceTree(spokeDir: spokeDir, sourceDir: sourceDir)) {
      roots[name] = p.normalize(sourceDir);
    }
  }
  return roots;
}

String? _candidatePathSourceDir({
  required String name,
  required String spokeRel,
  required String spokeDir,
  required String workspace,
  required String realWorkspace,
  required Map<String, String> pathPackages,
}) {
  final String candidateDir;
  if (pathPackages.containsKey(name)) {
    final String raw = pathPackages[name]!;
    if (_isAbsolutePath(raw)) return null;
    final String relPath = _normalizeRelPath(raw);
    if (relPath.isEmpty) return null;
    candidateDir = _join(workspace, relPath);
  } else {
    if (!_isHubSpokeRoot(spokeRel)) return null;
    final pubspecLink = '$spokeDir/pubspec.yaml';
    if (FileSystemEntity.typeSync(pubspecLink, followLinks: false) !=
        FileSystemEntityType.link) {
      return null;
    }
    final String resolvedPubspec;
    try {
      resolvedPubspec = Link(pubspecLink).resolveSymbolicLinksSync();
    } on FileSystemException {
      return null;
    }
    final String resolvedDir = p.dirname(resolvedPubspec);
    if (!p.isWithin(realWorkspace, resolvedDir)) return null;
    final String relFromWs = p.relative(resolvedDir, from: realWorkspace);
    candidateDir = p.join(workspace, relFromWs);
  }

  if (!Directory(candidateDir).existsSync()) return null;
  try {
    final String realSource = Directory(
      candidateDir,
    ).resolveSymbolicLinksSync();
    if (!p.isWithin(realWorkspace, realSource)) return null;
  } on FileSystemException {
    return null;
  }
  return candidateDir;
}

bool _isHubSpokeRoot(String spokeRel) {
  if (!spokeRel.startsWith('external/')) return false;
  final String repo = spokeRel.substring('external/'.length).split('/').first;
  return repo.contains('__');
}

bool _isAbsolutePath(String raw) =>
    raw.isEmpty ||
    raw.startsWith('/') ||
    raw.startsWith(r'\') ||
    RegExp('^[A-Za-z]:').hasMatch(raw) ||
    p.isAbsolute(raw);

bool _spokeMatchesSourceTree({
  required String spokeDir,
  required String sourceDir,
}) {
  final int? count = _verifySpokeDir(
    spokeSubdir: Directory(spokeDir),
    sourceDir: sourceDir,
    relPrefix: '',
  );
  return count != null && count > 0;
}

int? _verifySpokeDir({
  required Directory spokeSubdir,
  required String sourceDir,
  required String relPrefix,
}) {
  var matched = 0;
  final List<FileSystemEntity> entries;
  try {
    entries = spokeSubdir.listSync(followLinks: false);
  } on FileSystemException {
    return null;
  }
  for (final entity in entries) {
    final String base = p.basename(entity.path);
    final rel = relPrefix.isEmpty ? base : '$relPrefix/$base';
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      entity.path,
      followLinks: false,
    );
    switch (type) {
      case FileSystemEntityType.directory:
        if (!Directory('$sourceDir/$rel').existsSync()) return null;
        final int? subMatched = _verifySpokeDir(
          spokeSubdir: Directory(entity.path),
          sourceDir: sourceDir,
          relPrefix: rel,
        );
        if (subMatched == null) return null;
        matched += subMatched;
      case FileSystemEntityType.link:
        if (base == 'BUILD' || base == 'BUILD.bazel') continue;
        final sourceEntry = '$sourceDir/$rel';
        if (FileSystemEntity.typeSync(sourceEntry) ==
            FileSystemEntityType.notFound) {
          return null;
        }
        try {
          final String spokeTarget = Link(
            entity.path,
          ).resolveSymbolicLinksSync();
          final String sourceTarget = _resolveEntityPath(sourceEntry);
          if (spokeTarget != sourceTarget) return null;
        } on FileSystemException {
          return null;
        }
        matched++;
      case FileSystemEntityType.file:
        if (_isBazelOnlySpokeFile(rel, base)) continue;
        return null;
      case FileSystemEntityType.notFound:
      case FileSystemEntityType.unixDomainSock:
      case FileSystemEntityType.pipe:
        return null;
    }
  }
  return matched;
}

bool _isBazelOnlySpokeFile(String rel, String base) =>
    base == 'BUILD' ||
    base == 'BUILD.bazel' ||
    (!rel.contains('/') && _bazelRepoRootFiles.contains(base));

String _resolveEntityPath(String path) => Directory(path).existsSync()
    ? Directory(path).resolveSymbolicLinksSync()
    : File(path).resolveSymbolicLinksSync();

/// Synthesizes a package directory at [packageDir] combining checked-in entries from [sourceDir]
/// (when present) with [generatedFiles] (each mapping a package-relative POSIX path such as
/// `lib/gen.dart` to an absolute generated file path).
///
/// Nothing inside [sourceDir] is modified. Existing links in [packageDir] whose target already
/// matches are preserved so watchers stay quiet; stale entries are removed.
void synthesizePackageDir({
  required String packageDir,
  required String? sourceDir,
  required Map<String, String> generatedFiles,
}) {
  final normalized = <String, String>{};
  final ancestors = <String>{''};
  for (final MapEntry<String, String> entry in generatedFiles.entries) {
    final String rel = _normalizeRelPath(entry.key);
    if (rel.isEmpty) continue;
    normalized[rel] = entry.value;
    final List<String> parts = rel.split('/');
    for (var i = 1; i < parts.length; i++) {
      ancestors.add(parts.sublist(0, i).join('/'));
    }
  }
  _reconcilePackageDir(
    destDir: packageDir,
    sourceDir: sourceDir,
    relPrefix: '',
    generatedFiles: normalized,
    ancestors: ancestors,
  );
}

void _reconcilePackageDir({
  required String destDir,
  required String? sourceDir,
  required String relPrefix,
  required Map<String, String> generatedFiles,
  required Set<String> ancestors,
}) {
  final FileSystemEntityType destType = FileSystemEntity.typeSync(
    destDir,
    followLinks: false,
  );
  if (destType != FileSystemEntityType.notFound &&
      destType != FileSystemEntityType.directory) {
    _deleteEntity(destDir);
  }
  Directory(destDir).createSync(recursive: true);

  final desired = <String, _PackageDirEntry>{};
  if (sourceDir != null && FileSystemEntity.isDirectorySync(sourceDir)) {
    for (final FileSystemEntity entity in Directory(
      sourceDir,
    ).listSync(followLinks: false)) {
      final String name = p.basename(entity.path);
      final relChild = relPrefix.isEmpty ? name : '$relPrefix/$name';
      if (generatedFiles.containsKey(relChild)) continue;
      if (ancestors.contains(relChild)) {
        desired[name] = _SubdirEntry(
          FileSystemEntity.isDirectorySync(entity.path) ? entity.path : null,
        );
      } else {
        desired[name] = _LinkEntry(entity.path);
      }
    }
  }

  for (final ancestor in ancestors) {
    if (ancestor.isEmpty || _parentRel(ancestor) != relPrefix) continue;
    final String name = ancestor.split('/').last;
    desired.putIfAbsent(name, () => const _SubdirEntry(null));
  }

  for (final MapEntry<String, String> entry in generatedFiles.entries) {
    if (_parentRel(entry.key) != relPrefix) continue;
    final String name = entry.key.split('/').last;
    desired[name] = _LinkEntry(entry.value);
  }

  for (final FileSystemEntity existing in Directory(
    destDir,
  ).listSync(followLinks: false)) {
    final String name = p.basename(existing.path);
    if (!desired.containsKey(name)) {
      _deleteEntity(existing.path);
    }
  }

  for (final MapEntry<String, _PackageDirEntry> entry in desired.entries) {
    final childPath = '$destDir/${entry.key}';
    final String relChild = relPrefix.isEmpty
        ? entry.key
        : '$relPrefix/${entry.key}';
    switch (entry.value) {
      case _SubdirEntry(:final String? sourceDir):
        _reconcilePackageDir(
          destDir: childPath,
          sourceDir: sourceDir,
          relPrefix: relChild,
          generatedFiles: generatedFiles,
          ancestors: ancestors,
        );
      case _LinkEntry(:final String target):
        final FileSystemEntityType type = FileSystemEntity.typeSync(
          childPath,
          followLinks: false,
        );
        if (type == FileSystemEntityType.link) {
          if (Link(childPath).targetSync() == target) continue;
          Link(childPath).deleteSync();
        } else if (type != FileSystemEntityType.notFound) {
          _deleteEntity(childPath);
        }
        Link(childPath).createSync(target);
    }
  }
}

sealed class _PackageDirEntry {
  const _PackageDirEntry();
}

final class _SubdirEntry extends _PackageDirEntry {
  const _SubdirEntry(this.sourceDir);

  final String? sourceDir;
}

final class _LinkEntry extends _PackageDirEntry {
  const _LinkEntry(this.target);

  final String target;
}

({String name, String root})? _resolveExternalPackage(
  GeneratedSource s,
  List<({String name, String root})> externalConfigPackages,
) {
  if (s.packageName != null &&
      s.packageName!.isNotEmpty &&
      s.packageRoot != null &&
      s.packageRoot!.isNotEmpty) {
    final String root = _stripTrailingSlash(s.packageRoot!);
    if (s.path.startsWith('$root/')) {
      return (name: s.packageName!, root: root);
    }
  }
  for (final pkg in externalConfigPackages) {
    if (s.path.startsWith('${pkg.root}/')) {
      return pkg;
    }
  }
  return null;
}

bool _isValidPackageName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains(r'\');

String _stripTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

String _normalizeRelPath(String path) {
  final parts = <String>[
    for (final String part in path.replaceAll(r'\', '/').split('/'))
      if (part.isNotEmpty && part != '.') part,
  ];
  if (parts.any((String part) => part == '..')) return '';
  return parts.join('/');
}

String _parentRel(String rel) {
  final int slash = rel.lastIndexOf('/');
  return slash < 0 ? '' : rel.substring(0, slash);
}

void _deleteEntity(String path) {
  final FileSystemEntityType type = FileSystemEntity.typeSync(
    path,
    followLinks: false,
  );
  switch (type) {
    case FileSystemEntityType.notFound:
      return;
    case FileSystemEntityType.link:
      Link(path).deleteSync();
    case FileSystemEntityType.directory:
      Directory(path).deleteSync(recursive: true);
    case FileSystemEntityType.file:
    case FileSystemEntityType.unixDomainSock:
    case FileSystemEntityType.pipe:
      File(path).deleteSync();
  }
}

bool _sameBytes(File a, File b) {
  if (!b.existsSync() || a.lengthSync() != b.lengthSync()) return false;
  final Uint8List x = a.readAsBytesSync();
  final Uint8List y = b.readAsBytesSync();
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

String _join(String dir, String rel) => rel.isEmpty ? dir : '$dir/$rel';
