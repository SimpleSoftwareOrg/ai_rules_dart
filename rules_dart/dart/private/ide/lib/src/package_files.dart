/// Shared IDE project-file generation (`package_config.json`,
/// `package_graph.json`, and generated-source linking) parameterized by URI
/// scheme, SDK packages, and hub layout so both `rules_dart` and `rules_flutter`
/// can use one implementation.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_ide/src/build_events.dart';
import 'package:rules_dart_ide/src/options.dart';
import 'package:yaml/yaml.dart';

/// Default Bazel multi-root scheme used by `rules_dart`.
const String dartKernelScheme = 'org-dartlang-root:///';

/// A single Dart package record collected from Bazel's `DartPackageInfo`.
class PackageRecord {
  /// Creates a [PackageRecord].
  const PackageRecord({
    required this.name,
    required this.root,
    this.languageVersion = '',
    this.version = '',
  });

  /// Parses a JSON object emitted by `dart_ide_files` (`name`, `root`,
  /// `languageVersion`, `version`).
  factory PackageRecord.fromJson(Map<String, Object?> json) => PackageRecord(
    name: json['name']! as String,
    root: json['root']! as String,
    languageVersion: (json['languageVersion'] as String?) ?? '',
    version: (json['version'] as String?) ?? '',
  );

  /// The Dart package name.
  final String name;

  /// Exec-root-relative path to the package root directory (`""` for workspace
  /// root, `external/<repo>/...` for external repositories).
  final String root;

  /// `<major>.<minor>` Dart language version, or `""` when unstated.
  final String languageVersion;

  /// Resolved pub version (e.g. `4.9.0`), or `""` when unknown.
  final String version;

  /// Encodes this record as a Bazel-config entry under [scheme].
  Map<String, Object?> toBazelEntry({String scheme = dartKernelScheme}) {
    final String normalizedScheme = _ensureTrailingSlash(scheme);
    return <String, Object?>{
      'name': name,
      'rootUri': root.isEmpty
          ? normalizedScheme
          : '$normalizedScheme${_stripTrailingSlash(root)}/',
      'packageUri': 'lib/',
      if (languageVersion.isNotEmpty) 'languageVersion': languageVersion,
    };
  }
}

/// Kind of mismatch detected when merging duplicate [PackageRecord]s.
enum PackageConflictKind {
  /// Two pub hubs resolved different package versions for one package name.
  version,

  /// Two targets stated different language versions for one package name.
  languageVersion,
}

/// A mismatch between two [PackageRecord]s sharing a [packageName].
class PackageConflict {
  /// Creates a [PackageConflict].
  const PackageConflict({
    required this.kind,
    required this.packageName,
    required this.firstValue,
    required this.firstRoot,
    required this.secondValue,
    required this.secondRoot,
  });

  /// What disagreed (`version` or `languageVersion`).
  final PackageConflictKind kind;

  /// The conflicting Dart package name.
  final String packageName;

  /// Value from the kept record.
  final String firstValue;

  /// Exec root of the kept record.
  final String firstRoot;

  /// Value from the conflicting record.
  final String secondValue;

  /// Exec root of the conflicting record.
  final String secondRoot;

  /// Human-readable warning naming the package, both values, and both hubs/roots.
  String formatWarning() {
    final String firstHub = hubOfExecRoot(firstRoot) ?? firstRoot;
    final String secondHub = hubOfExecRoot(secondRoot) ?? secondRoot;
    final what = kind == PackageConflictKind.version
        ? 'versions'
        : 'language versions';
    return 'warning: package "$packageName" has different $what from two '
        'sources: $firstValue (hub `$firstHub`, root `$firstRoot`) vs '
        '$secondValue (hub `$secondHub`, root `$secondRoot`); using $firstValue.';
  }
}

/// Deduplicates [records] by package name (first record wins for root) and
/// reports any version or language-version conflicts across hubs.
({List<PackageRecord> packages, List<PackageConflict> conflicts})
mergePackageRecords(Iterable<PackageRecord> records) {
  final byName = <String, PackageRecord>{};
  final order = <String>[];
  final conflicts = <PackageConflict>[];
  final seenConflictKeys = <String>{};

  for (final record in records) {
    if (record.name.isEmpty) continue;
    final PackageRecord? existing = byName[record.name];
    if (existing == null) {
      byName[record.name] = record;
      order.add(record.name);
      continue;
    }

    PackageRecord updated = existing;
    if (existing.version.isEmpty && record.version.isNotEmpty) {
      updated = PackageRecord(
        name: updated.name,
        root: updated.root,
        languageVersion: updated.languageVersion,
        version: record.version,
      );
    } else if (existing.version.isNotEmpty &&
        record.version.isNotEmpty &&
        existing.version != record.version) {
      final key =
          'v:${record.name}:${existing.version}:${existing.root}:'
          '${record.version}:${record.root}';
      if (seenConflictKeys.add(key)) {
        conflicts.add(
          PackageConflict(
            kind: PackageConflictKind.version,
            packageName: record.name,
            firstValue: existing.version,
            firstRoot: existing.root,
            secondValue: record.version,
            secondRoot: record.root,
          ),
        );
      }
    }

    if (updated.languageVersion.isEmpty && record.languageVersion.isNotEmpty) {
      updated = PackageRecord(
        name: updated.name,
        root: updated.root,
        languageVersion: record.languageVersion,
        version: updated.version,
      );
    } else if (existing.languageVersion.isNotEmpty &&
        record.languageVersion.isNotEmpty &&
        existing.languageVersion != record.languageVersion) {
      final key =
          'lv:${record.name}:${existing.languageVersion}:${existing.root}:'
          '${record.languageVersion}:${record.root}';
      if (seenConflictKeys.add(key)) {
        conflicts.add(
          PackageConflict(
            kind: PackageConflictKind.languageVersion,
            packageName: record.name,
            firstValue: existing.languageVersion,
            firstRoot: existing.root,
            secondValue: record.languageVersion,
            secondRoot: record.root,
          ),
        );
      }
    }

    byName[record.name] = updated;
  }

  return (
    packages: <PackageRecord>[for (final name in order) byName[name]!],
    conflicts: conflicts,
  );
}

/// Rewrites a Bazel package config into an IDE-ready `package_config.json`
/// with `file:` URIs into [workspace] and [outputBase].
///
/// Parameterized by [scheme] (defaults to [dartKernelScheme]), [generator]
/// (defaults to `'rules_dart'`), [sdkPackages] (such as Flutter's
/// `sky_engine`), and [extraFields] (such as `flutterRoot`). Packages named in
/// [packageRoots] point at those directory paths instead of [outputBase].
Map<String, Object?> idePackageConfig(
  Map<String, Object?> bazelConfig, {
  required String workspace,
  required String outputBase,
  String scheme = dartKernelScheme,
  String generator = 'rules_dart',
  List<Map<String, Object?>> sdkPackages = const <Map<String, Object?>>[],
  Map<String, Object?> extraFields = const <String, Object?>{},
  Map<String, String> packageRoots = const <String, String>{},
  bool sortPackages = false,
}) {
  final String normalizedScheme = _ensureTrailingSlash(scheme);
  final config = Map<String, Object?>.of(bazelConfig);
  final packages = <Map<String, Object?>>[
    for (final Object? pkg in (config['packages']! as List<Object?>))
      Map<String, Object?>.of(pkg! as Map<String, Object?>),
  ];

  for (final pkg in packages) {
    final name = pkg['name']! as String;
    final String? override = packageRoots[name];
    if (override != null) {
      pkg['rootUri'] = _directoryUri(override);
      continue;
    }
    final root = pkg['rootUri']! as String;
    if (!root.startsWith(normalizedScheme)) continue;
    final String rel = root.substring(normalizedScheme.length);
    pkg['rootUri'] = _directoryUri(
      rel.startsWith('external/')
          ? _join(outputBase, rel)
          : _join(workspace, rel),
    );
  }

  for (final sdkPkg in sdkPackages) {
    final sdkName = sdkPkg['name']! as String;
    if (!packages.any((Map<String, Object?> p) => p['name'] == sdkName)) {
      packages.add(Map<String, Object?>.of(sdkPkg));
    }
  }

  if (sortPackages) {
    packages.sort(
      (Map<String, Object?> a, Map<String, Object?> b) =>
          (a['name']! as String).compareTo(b['name']! as String),
    );
  }

  config['packages'] = packages;
  config['generator'] = generator;
  extraFields.forEach((String k, Object? v) {
    config[k] = v;
  });
  return config;
}

/// Returns the canonical hub name for a package (e.g. `flutter`) found in
/// [bazelConfig] under [scheme], or `null` when absent.
String? pubHubOf(
  Map<String, Object?> bazelConfig, {
  String scheme = dartKernelScheme,
  String packageName = 'flutter',
}) {
  final String normalizedScheme = _ensureTrailingSlash(scheme);
  final pattern = RegExp(
    '^${RegExp.escape(normalizedScheme)}external/([^/]+)__${RegExp.escape(packageName)}(/|\$)',
  );
  for (final entry in (bazelConfig['packages']! as List<Object?>)) {
    final package = entry! as Map<String, Object?>;
    if (package['name'] != packageName) continue;
    final root = package['rootUri']! as String;
    final Match? m = pattern.firstMatch(root);
    return m?.group(1);
  }
  return null;
}

/// Extracts the pub hub name from an exec-root-relative path such as
/// `external/<hub>__<pkg>` (or `external/repo++pub+<hub>__<pkg>`), returning the
/// hub suffix when present, else `null`.
String? hubOfExecRoot(String execRoot) {
  final Match? m = RegExp(r'^external/([^/]+)__[^/]+(/|$)')
      .firstMatch(execRoot);
  if (m == null) return null;
  final String repoPrefix = m.group(1)!;
  final int plus = repoPrefix.lastIndexOf('+');
  return plus >= 0 && plus + 1 < repoPrefix.length
      ? repoPrefix.substring(plus + 1)
      : repoPrefix;
}

/// Returns the sorted `dev_dependencies` keys of pubspec [text].
List<String> pubspecDevDependencies(String text) {
  final Object? doc = loadYaml(text);
  final Object? dev = doc is Map ? doc['dev_dependencies'] : null;
  return dev is Map
      ? (<String>[for (final Object? k in dev.keys) '$k']..sort())
      : <String>[];
}

/// Returns [bazelConfig] with [extra] package entries appended when absent.
Map<String, Object?> withPackages(
  Map<String, Object?> bazelConfig,
  List<Map<String, Object?>> extra,
) {
  final packages = <Object?>[...(bazelConfig['packages']! as List<Object?>)];
  final names = <Object?>{
    for (final Object? p in packages) (p! as Map<String, Object?>)['name'],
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

/// Builds a `.dart_tool/package_graph.json` structure for [roots] over
/// [packageConfig].
///
/// Supports both a single-package project (`roots: [pkg]`) and a pub workspace
/// (`roots: [wsMembers...]`). [devDependenciesByRoot] maps each root package name
/// to its `dev_dependencies` names; [versions] optionally supplies resolved
/// versions (defaulting to `'0.0.0'`).
Map<String, Object?> packageGraph(
  Map<String, Object?> packageConfig,
  List<String> roots, {
  Map<String, List<String>> devDependenciesByRoot =
      const <String, List<String>>{},
  Map<String, String> versions = const <String, String>{},
  Set<String> excludedPackages = const <String>{'sky_engine'},
}) {
  final Set<String> rootSet = roots.toSet();
  final sortedRoots = <String>[...rootSet]..sort();
  final all = <String>[
    for (final Object? entry in (packageConfig['packages']! as List<Object?>))
      if ((entry! as Map<String, Object?>)['name'] case final String n
          when !excludedPackages.contains(n))
        n,
  ]..sort();

  final packagesJson = <Object?>[];
  for (final root in sortedRoots) {
    final Set<String> devSet = (devDependenciesByRoot[root] ?? const <String>[])
        .toSet();
    final dev = <String>[
      for (final n in all)
        if (n != root && devSet.contains(n)) n,
    ];
    final deps = <String>[
      for (final n in all)
        if (n != root && !devSet.contains(n)) n,
    ];
    packagesJson.add(<String, Object?>{
      'name': root,
      'version': versions[root] ?? '0.0.0',
      'dependencies': deps,
      'devDependencies': dev,
    });
  }

  for (final n in all) {
    if (rootSet.contains(n)) continue;
    packagesJson.add(<String, Object?>{
      'name': n,
      'version': versions[n] ?? '0.0.0',
      'dependencies': <String>[],
    });
  }

  return <String, Object?>{
    'roots': sortedRoots,
    'packages': packagesJson,
    'configVersion': 1,
  };
}

/// Writes [content] to [path] unless it already equals [content].
///
/// When [checkOnly] is true, returns whether the file is missing or differs
/// without writing to disk.
bool writeIfChanged(String path, String content, {bool checkOnly = false}) {
  final f = File(path);
  if (f.existsSync() && f.readAsStringSync() == content) return false;
  if (checkOnly) return true;
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content);
  return true;
}

/// Callback used to create a symlink at [link] pointing to [target].
typedef LinkCreator = void Function(Link link, String target);

void _defaultCreateLink(Link link, String target) =>
    link.createSync(target, recursive: true);

/// Persistent state remembered between IDE setup runs (by default in
/// `<root>/.dart_tool/rules_dart/state.json`) so stale links, copied fallbacks,
/// and synthesized external package directories are removed on the next run.
class IdeState {
  /// Creates an [IdeState] stored in [file].
  IdeState(
    this.file, {
    List<String>? links,
    List<String>? copies,
    Map<String, String>? copyHashes,
    List<String>? packages,
  }) : links = links ?? <String>[],
       copies = copies ?? <String>[],
       copyHashes = copyHashes ?? <String, String>{},
       packages = packages ?? <String>[];

  /// Loads state from [rootDir]/[toolDir]/state.json, or an empty state when
  /// absent or unreadable.
  factory IdeState.load(
    String rootDir, {
    String toolDir = '.dart_tool/rules_dart',
  }) {
    final file = File('$rootDir/$toolDir/state.json');
    var links = <String>[];
    var copies = <String>[];
    var copyHashes = <String, String>{};
    var packages = <String>[];
    if (file.existsSync()) {
      try {
        final Object? json = jsonDecode(file.readAsStringSync());
        if (json is Map<String, Object?>) {
          links = _strings(json['links']);
          copies = _strings(json['copies']);
          packages = _strings(json['packages']);
          // A hash that is not a string is no hash: that copy counts as
          // edited, so it is kept.
          final Object? hashes = json['copyHashes'];
          if (hashes is Map<String, Object?>) {
            copyHashes = <String, String>{
              for (final MapEntry<String, Object?> e in hashes.entries)
                if (e.value is String) e.key: e.value! as String,
            };
          }
        }
      } on FormatException {
        // Damaged state recovers cleanly on the next run.
      }
    }
    return IdeState(
      file,
      links: links,
      copies: copies,
      copyHashes: copyHashes,
      packages: packages,
    );
  }

  /// Backing JSON file.
  final File file;

  /// Workspace-relative paths of generated-source symlinks written by the tool.
  List<String> links;

  /// Workspace-relative paths of generated-source regular-file copies written
  /// when symlink creation lacked privilege (e.g. unprivileged Windows).
  List<String> copies;

  /// SHA-256 (hex) of each of [copies] as the tool wrote it. A copy whose bytes
  /// differ (or that has no recorded hash) was edited by hand, so the tool
  /// never deletes or overwrites it.
  Map<String, String> copyHashes;

  /// Synthesized external package directory names under
  /// `<toolDir>/packages/`.
  List<String> packages;

  /// Persists the state to [file], returning whether the file changed.
  bool save({bool checkOnly = false}) => writeIfChanged(
    file.path,
    '${const JsonEncoder.withIndent('  ').convert(<String, Object?>{'links': links, if (copies.isNotEmpty) 'copies': copies, if (copyHashes.isNotEmpty) 'copyHashes': copyHashes, if (packages.isNotEmpty) 'packages': packages})}\n',
    checkOnly: checkOnly,
  );
}

/// A generated Dart source produced by Bazel and mapped back to its source
/// tree path.
class GeneratedSource {
  /// Creates a [GeneratedSource].
  GeneratedSource({
    required this.path,
    required this.generator,
    required this.output,
    this.packageName,
    this.packageRoot,
  });

  /// Workspace-relative path (or `external/<repo>/...`) where the stock tool
  /// and IDE expect the generated file.
  final String path;

  /// Normalized label of the rule that generated the file.
  final String generator;

  /// Exec-root-relative path to the built file in `bazel-out/`.
  final String output;

  /// Owning Dart package name for external generated sources, when recorded.
  final String? packageName;

  /// Owning Dart package root (`external/<repo>/...`) for external generated
  /// sources, when recorded.
  final String? packageRoot;

  /// Whether this generated file belongs to an external repository.
  bool get isExternal => path.startsWith('external/');
}

/// Reads generated Dart sources and stock-generator labels from [outputs] under
/// [group]. When [target] is non-null, reads only [target]'s outputs;
/// otherwise reads across all completed targets in [outputs].
///
/// When multiple configurations produced the same workspace path, a
/// non-transitioned output (`bazel-out/<cfg>/bin/...` without `-ST-`) is
/// preferred over a transitioned one.
({List<GeneratedSource> sources, Set<String> stockGenerators})
collectGeneratedSources(
  BuildOutputs outputs, {
  required String group,
  String? target,
}) {
  final List<String> files = target == null
      ? outputs.allFiles(group)
      : outputs.files(target, group);
  final owners = <String, String>{};
  final packages = <String, ({String name, String root})>{};
  final stock = <String>{};

  for (final String f in files.where(
    (String f) => f.endsWith('_generated.json'),
  )) {
    final json = jsonDecode(
      File(outputs.absolute(f)).readAsStringSync(),
    ) as Map<String, Object?>;
    final sources = json['sources'] as Map<String, Object?>?;
    if (sources != null) {
      sources.forEach(
        (String path, Object? owner) => owners[_normalizeGeneratedPath(path)] =
            normalizeLabel(owner! as String),
      );
    }
    final pkgMap = json['packages'] as Map<String, Object?>?;
    if (pkgMap != null) {
      pkgMap.forEach((String path, Object? value) {
        if (value is! Map<String, Object?>) return;
        final name = value['name'] as String?;
        final root = value['root'] as String?;
        if (name != null &&
            name.isNotEmpty &&
            root != null &&
            root.isNotEmpty) {
          packages[_normalizeGeneratedPath(path)] = (
            name: name,
            root: _stripTrailingSlash(_normalizeGeneratedPath(root)),
          );
        }
      });
    }
    if (json['stockGenerator'] != null) {
      stock.add(normalizeLabel(json['label']! as String));
    }
  }

  final byPath = <String, GeneratedSource>{};
  for (final String f in files.where((String f) => f.endsWith('.dart'))) {
    final String path = workspacePath(f);
    final String? owner = owners[path];
    if (owner == null) continue;
    final GeneratedSource? existing = byPath[path];
    if (existing != null && !_preferOutput(f, existing.output)) {
      continue;
    }
    final ({String name, String root})? pkg = packages[path];
    byPath[path] = GeneratedSource(
      path: path,
      generator: owner,
      output: f,
      packageName: pkg?.name,
      packageRoot: pkg?.root,
    );
  }

  final List<String> sortedPaths = byPath.keys.toList()..sort();
  return (
    sources: <GeneratedSource>[for (final k in sortedPaths) byPath[k]!],
    stockGenerators: stock,
  );
}

bool _preferOutput(String candidate, String current) {
  final bool candTransitioned = _isTransitionedOutput(candidate);
  final bool currTransitioned = _isTransitionedOutput(current);
  if (candTransitioned != currTransitioned) return !candTransitioned;
  return candidate.compareTo(current) < 0;
}

bool _isTransitionedOutput(String execOutput) {
  final List<String> parts = execOutput.split('/');
  return parts.length > 1 &&
      parts[0] == 'bazel-out' &&
      parts[1].contains('-ST-');
}

/// Links (or, when symlinks cannot be created, copies) each main-repository
/// generated source in [sources] at its workspace path, pointing at [targetOf].
///
/// Sources whose generator is in [skip] are not linked (and any prior link or
/// copy of ours there is removed). Stale links/copies recorded in [state] that
/// are no longer needed are removed, unless [prune] is false (a failed build
/// may have left out sources that are still wanted). A regular non-copy file in
/// the way with different bytes is never overwritten. A copy of ours that was
/// edited since we wrote it (its bytes no longer match the hash in [state]) is
/// the user's: an edited stale copy is kept, with a line on [err], and an
/// edited wanted copy is kept and stays tracked. Each of those refusals (and a
/// directory where a file is generated) throws one [IdeUsageException] naming
/// them all, after every other source is linked and [state] is saved (unless
/// [checkOnly]), so the next run sees the hashes of the copies this run wrote.
///
/// A stale entry that is the same file system entry as a wanted one (the
/// generated file was renamed by case only, on a case-insensitive file system)
/// is dropped from [state] and not deleted.
///
/// When [checkOnly] is true, modifies nothing on disk or in [state] and returns
/// a list of human-readable reasons for any missing, broken, or stale entries.
List<String> linkGeneratedSources({
  required String workspace,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required IdeState state,
  Set<String> skip = const <String>{},
  bool checkOnly = false,
  bool prune = true,
  LinkCreator createLink = _defaultCreateLink,
  StringSink? err,
}) {
  final StringSink errSink = err ?? stderr;
  final problems = <String>[];
  final wantedLinks = <String>[];
  final wantedCopies = <String>[];
  final wantedHashes = <String, String>{};
  bool untouched(String rel) {
    final String? recorded = state.copyHashes[rel];
    return recorded != null && _sha256(File(_join(workspace, rel))) == recorded;
  }

  void keepEdited(String rel) => errSink.writeln(
    'dart:ide: kept $rel: it was edited since dart:ide copied it there, so '
    'it is yours now (delete it to drop it)',
  );
  final Set<String> knownCopies = state.copies.toSet();
  final Set<String> knownLinks = state.links.toSet();
  final wantedSet = <String>{};
  final skipped = <String>{};
  final refusals = <String>[];

  for (final s in sources) {
    if (s.isExternal) continue;
    final String destPath = _join(workspace, s.path);
    final link = Link(destPath);
    if (skip.contains(s.generator)) {
      skipped.add(s.path);
      final FileSystemEntityType type = FileSystemEntity.typeSync(
        destPath,
        followLinks: false,
      );
      if (knownLinks.contains(s.path) && type == FileSystemEntityType.link) {
        if (checkOnly) {
          problems.add('${s.path}: stale link for stock generator');
        } else {
          link.deleteSync();
        }
      } else if (knownCopies.contains(s.path) &&
          type == FileSystemEntityType.file) {
        if (checkOnly) {
          problems.add('${s.path}: stale copy for stock generator');
        } else if (untouched(s.path)) {
          File(destPath).deleteSync();
        } else {
          keepEdited(s.path);
        }
      }
      continue;
    }

    wantedSet.add(s.path);
    final String target = targetOf(s);
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      destPath,
      followLinks: false,
    );

    if (type == FileSystemEntityType.directory) {
      refusals.add(
        '${s.path} is a directory in the source tree, and Bazel generates a '
        'file there (${s.generator}).',
      );
      continue;
    }

    if (type == FileSystemEntityType.link) {
      final String currentTarget = link.targetSync();
      final bool targetMatches = _samePath(currentTarget, target);
      final bool targetExists = File(destPath).existsSync();
      if (targetMatches && targetExists) {
        wantedLinks.add(s.path);
        continue;
      }
      if (checkOnly) {
        problems.add(
          targetMatches
              ? '${s.path}: broken symlink to $target'
              : '${s.path}: symlink points to $currentTarget instead of $target',
        );
        continue;
      }
      link.deleteSync();
    } else if (type == FileSystemEntityType.file) {
      final existing = File(destPath);
      final targetFile = File(target);
      final bool isTrackedCopy = knownCopies.contains(s.path);
      final bool same = _sameBytes(existing, targetFile);
      if (isTrackedCopy) {
        if (same) {
          wantedCopies.add(s.path);
          wantedHashes[s.path] = _sha256(existing);
          continue;
        }
        if (!untouched(s.path)) {
          refusals.add(
            '${s.path} was copied there by dart:ide and edited since, and '
            'Bazel generates it (${s.generator}). Move your changes to the '
            'generator, then delete the file.',
          );
          wantedCopies.add(s.path);
          final String? recorded = state.copyHashes[s.path];
          if (recorded != null) wantedHashes[s.path] = recorded;
          continue;
        }
        if (checkOnly) {
          problems.add('${s.path}: generated copy is out of date');
          continue;
        }
        existing.deleteSync();
      } else {
        if (!same) {
          refusals.add(
            '${s.path} is a file in the source tree, and Bazel generates it '
            '(${s.generator}). Remove it, or exclude it from the BUILD file '
            'and stop generating it.',
          );
          continue;
        }
        if (checkOnly) {
          // Identical bytes already on disk (not a symlink or tracked copy);
          // run without --check to replace with a symlink, or report stale.
          problems.add('${s.path}: regular file is not linked to $target');
          continue;
        }
        existing.deleteSync();
      }
    } else {
      // Not found.
      if (checkOnly) {
        problems.add('${s.path}: missing generated file');
        continue;
      }
    }

    try {
      createLink(link, target);
      wantedLinks.add(s.path);
    } on FileSystemException {
      final destFile = File(destPath);
      destFile.parent.createSync(recursive: true);
      File(target).copySync(destPath);
      wantedCopies.add(s.path);
      wantedHashes[s.path] = _sha256(destFile);
    }
  }

  final keptLinks = <String>[];
  final keptCopies = <String>[];
  final wantedByCase = <String, List<String>>{};
  for (final w in wantedSet) {
    (wantedByCase[w.toLowerCase()] ??= <String>[]).add(w);
  }
  bool exists(String rel) =>
      FileSystemEntity.typeSync(_join(workspace, rel), followLinks: false) !=
      FileSystemEntityType.notFound;
  bool sameEntryAsWanted(String old) =>
      exists(old) &&
      (wantedByCase[old.toLowerCase()] ?? const <String>[]).any(
        (String w) =>
            exists(w) &&
            FileSystemEntity.identicalSync(
              _join(workspace, old),
              _join(workspace, w),
            ),
      );

  for (final String old in state.links) {
    if (wantedSet.contains(old) || skipped.contains(old)) continue;
    final String oldPath = _join(workspace, old);
    if (sameEntryAsWanted(old)) continue;
    if (FileSystemEntity.typeSync(oldPath, followLinks: false) ==
        FileSystemEntityType.link) {
      if (checkOnly) {
        problems.add('$old: stale generated link');
      } else if (prune) {
        Link(oldPath).deleteSync();
      } else {
        keptLinks.add(old);
      }
    }
  }

  for (final String old in state.copies) {
    if (wantedSet.contains(old) || skipped.contains(old)) continue;
    final String oldPath = _join(workspace, old);
    if (sameEntryAsWanted(old)) continue;
    if (FileSystemEntity.typeSync(oldPath, followLinks: false) ==
        FileSystemEntityType.file) {
      if (!untouched(old)) {
        if (checkOnly) {
          problems.add('$old: stale generated copy, edited since');
        } else {
          keepEdited(old);
        }
      } else if (checkOnly) {
        problems.add('$old: stale generated copy');
      } else if (prune) {
        File(oldPath).deleteSync();
      } else {
        keptCopies.add(old);
        wantedHashes[old] = state.copyHashes[old]!;
      }
    }
  }

  if (!checkOnly) {
    state.links = <String>[...wantedLinks, ...keptLinks];
    state.copies = <String>[...wantedCopies, ...keptCopies];
    state.copyHashes = wantedHashes;
  }
  if (refusals.isNotEmpty) {
    if (!checkOnly) state.save();
    throw IdeUsageException(refusals.join('\n'));
  }
  return problems;
}

/// Synthesizes `<projectDir>/<toolDir>/packages/<name>/` for external packages
/// that have generated Dart sources in [sources].
///
/// Never writes inside [outputBase]/external/. Returns a map from package name
/// to synthesized directory path for [idePackageConfig].
Map<String, String> linkExternalPackages({
  required String projectDir,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required IdeState state,
  String scheme = dartKernelScheme,
  String toolDir = '.dart_tool/rules_dart',
  bool checkOnly = false,
  LinkCreator createLink = _defaultCreateLink,
}) {
  final String normalizedScheme = _ensureTrailingSlash(scheme);
  final extSchemePrefix = '${normalizedScheme}external/';
  final externalConfigPackages = <({String name, String root})>[
    for (final entry in (bazelConfig['packages']! as List<Object?>))
      for (final pkg in <Map<String, Object?>>[entry! as Map<String, Object?>])
        if ((pkg['rootUri']! as String).startsWith(extSchemePrefix))
          (
            name: pkg['name']! as String,
            root: _stripTrailingSlash(
              (pkg['rootUri']! as String).substring(normalizedScheme.length),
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

  final packagesRoot = '$projectDir/$toolDir/packages';
  final overrides = <String, String>{};
  for (final MapEntry<
        String,
        ({String root, Map<String, String> generatedFiles})
      >
      entry
      in byPackage.entries) {
    final String pkgName = entry.key;
    final pkgDir = '$packagesRoot/$pkgName';
    overrides[pkgName] = pkgDir;
    if (!checkOnly) {
      synthesizePackageDir(
        packageDir: pkgDir,
        sourceDir: '$outputBase/${entry.value.root}',
        generatedFiles: entry.value.generatedFiles,
        createLink: createLink,
      );
    }
  }

  if (!checkOnly) {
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
  }
  return overrides;
}

/// Synthesizes [packageDir] by combining checked-in entries from [sourceDir]
/// with [generatedFiles] (package-relative POSIX paths to absolute files).
void synthesizePackageDir({
  required String packageDir,
  required String? sourceDir,
  required Map<String, String> generatedFiles,
  LinkCreator createLink = _defaultCreateLink,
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
    createLink: createLink,
  );
}

void _reconcilePackageDir({
  required String destDir,
  required String? sourceDir,
  required String relPrefix,
  required Map<String, String> generatedFiles,
  required Set<String> ancestors,
  required LinkCreator createLink,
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
          createLink: createLink,
        );
      case _LinkEntry(:final String target):
        final FileSystemEntityType type = FileSystemEntity.typeSync(
          childPath,
          followLinks: false,
        );
        if (type == FileSystemEntityType.link) {
          if (_samePath(Link(childPath).targetSync(), target)) continue;
          Link(childPath).deleteSync();
        } else if (type != FileSystemEntityType.notFound) {
          _deleteEntity(childPath);
        }
        try {
          createLink(Link(childPath), target);
        } on FileSystemException {
          if (FileSystemEntity.isDirectorySync(target)) {
            _copyDirectory(target, childPath);
          } else {
            File(target).copySync(childPath);
          }
        }
    }
  }
}

void _copyDirectory(String srcDir, String dstDir) {
  Directory(dstDir).createSync(recursive: true);
  for (final FileSystemEntity entity in Directory(srcDir).listSync()) {
    final String name = p.basename(entity.path);
    final dstChild = '$dstDir/$name';
    if (entity is Directory) {
      _copyDirectory(entity.path, dstChild);
    } else if (entity is File) {
      entity.copySync(dstChild);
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

/// Resolves workspace source directories for unpatched in-workspace hub
/// `path:` packages.
///
/// A hub `path:` package normally lives in Bazel's spoke under
/// `<outputBase>/external/<spoke>`, mirrored file-by-file, so edits in the
/// source tree would otherwise sit outside that spoke. When the source tree
/// lies inside [workspace] and the spoke holds no patched, overlaid, or extra
/// non-Bazel files compared to that source tree, this maps the package name to
/// its workspace source directory for [idePackageConfig].
///
/// Packages already listed in [excluded] (such as external packages with
/// generated Dart sources synthesized by [linkExternalPackages]), packages
/// outside [workspace], and spokes whose files differ from their source tree
/// keep their existing root.
Map<String, String> resolvePathPackageRoots({
  required String workspace,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  String scheme = dartKernelScheme,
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

  final extSchemePrefix = '${_ensureTrailingSlash(scheme)}external/';
  final roots = <String, String>{};
  for (final entry in (bazelConfig['packages']! as List<Object?>)) {
    final pkg = entry! as Map<String, Object?>;
    final name = pkg['name']! as String;
    if (excluded.contains(name)) continue;
    final root = pkg['rootUri']! as String;
    if (!root.startsWith(extSchemePrefix)) continue;
    final String spokeRel = _stripTrailingSlash(
      root.substring(_ensureTrailingSlash(scheme).length),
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

const Set<String> _bazelRepoRootFiles = <String>{
  'REPO.bazel',
  'WORKSPACE',
  'WORKSPACE.bazel',
  'flutter_test_package.bzl',
  'apple_unbuildable.bzl',
};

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
    final String realSource = Directory(candidateDir)
        .resolveSymbolicLinksSync();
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
          final String spokeTarget = Link(entity.path)
              .resolveSymbolicLinksSync();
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

/// Returns the workspace-relative path of a `bazel-out/<cfg>/bin/<path>`
/// output, or [output] unchanged otherwise.
String workspacePath(String output) {
  final List<String> parts = output.split('/');
  if (parts.length > 3 && parts[0] == 'bazel-out' && parts[2] == 'bin') {
    return parts.sublist(3).join('/');
  }
  return output;
}

String _normalizeGeneratedPath(String path) =>
    path.startsWith('../') ? 'external/${path.substring(3)}' : path;

bool _isValidPackageName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains(r'\');

String _stripTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

String _ensureTrailingSlash(String s) => s.endsWith('/') ? s : '$s/';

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

List<String> _strings(Object? raw) =>
    raw is List<Object?> ? raw.whereType<String>().toList() : <String>[];

String _sha256(File file) => sha256.convert(file.readAsBytesSync()).toString();

bool _sameBytes(File a, File b) {
  if (!b.existsSync() || a.lengthSync() != b.lengthSync()) return false;
  final Uint8List x = a.readAsBytesSync();
  final Uint8List y = b.readAsBytesSync();
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

bool _samePath(String a, String b) =>
    p.normalize(a) == p.normalize(b) ||
    p.normalize(a.replaceAll(r'\', '/')) ==
        p.normalize(b.replaceAll(r'\', '/'));

String _directoryUri(String path) {
  final String normalized = p.normalize(path);
  return Uri.directory(normalized).toString();
}

String _join(String dir, String rel) => rel.isEmpty ? dir : '$dir/$rel';
