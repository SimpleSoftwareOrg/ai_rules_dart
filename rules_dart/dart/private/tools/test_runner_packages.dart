import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'test_runner_workspace.dart'
    show deleteScratchQuietly, parseManifestLine;

/// One package a `dart_test` reaches: its name and `lib_root` (the
/// `short_path`-based directory above its `lib/`), as `dart_test` lists them.
typedef PackageRoot = ({String name, String root});

/// The packages listed in a `<name>.package_roots` file, one
/// `<name>\t<lib_root>` line each. A line with no tab is not one.
List<PackageRoot> parsePackageRoots(Iterable<String> lines) {
  final roots = <PackageRoot>[];
  for (final line in lines) {
    final int tab = line.indexOf('\t');
    if (tab <= 0) continue;
    roots.add((name: line.substring(0, tab), root: line.substring(tab + 1)));
  }
  return roots;
}

/// The runfiles path of [root]'s `lib/` directory.
///
/// A `lib_root` of another repository starts with `../`; the main
/// repository's is relative to [workspace], and empty for the root package.
String libRunfilesPath(PackageRoot root, String workspace) {
  final String r = root.root;
  if (r.startsWith('../')) return '${r.substring(3)}/lib';
  return r.isEmpty ? '$workspace/lib' : '$workspace/$r/lib';
}

/// What a launcher can see of its runfiles: the directory tree, the manifest
/// lines (each `<runfiles path> <real path>`), or both.
typedef RunfilesView = ({String? directory, List<String> manifest});

/// The directory of each package in [roots] that has files staged under its
/// `lib/`, by package name; a package with none is left out.
///
/// A runfiles tree holds the directory when something was staged there. With
/// no tree (Windows, `--noenable_runfiles`) the manifest is searched for an
/// entry below `lib/` and the real directory is read off its target. The first
/// listing of a name wins.
Map<String, String> stagedLibDirs(
  List<PackageRoot> roots, {
  required String workspace,
  required RunfilesView runfiles,
}) {
  final dirs = <String, String>{};
  final String? tree = runfiles.directory;
  Map<String, String>? manifestDirs;

  for (final root in roots) {
    if (dirs.containsKey(root.name)) continue;
    final String rpath = libRunfilesPath(root, workspace);
    if (tree != null) {
      final candidate = '$tree/$rpath';
      if (Directory(candidate).existsSync()) {
        dirs[root.name] = candidate;
        continue;
      }
    }
    if (runfiles.manifest.isEmpty) continue;
    manifestDirs ??= _indexManifestLibDirs(
      runfiles.manifest,
      wanted: {
        for (final candidate in roots)
          if (!dirs.containsKey(candidate.name))
            libRunfilesPath(candidate, workspace),
      },
    );
    final String? fromManifest = manifestDirs[rpath];
    if (fromManifest != null) dirs[root.name] = fromManifest;
  }
  return dirs;
}

/// Indexes the first manifest entry for each requested `lib/` runfiles path
/// in a single pass over [manifest].
Map<String, String> _indexManifestLibDirs(
  List<String> manifest, {
  required Set<String> wanted,
}) {
  if (wanted.isEmpty) return const {};
  final dirs = <String, String>{};
  for (final line in manifest) {
    final ({String path, String real})? entry = parseManifestLine(line);
    if (entry == null) continue;
    final String key = entry.path;
    final String real = entry.real;
    var offset = 0;
    while (true) {
      final int slashLib = key.indexOf('/lib', offset);
      if (slashLib < 0) break;
      final int end = slashLib + 4;
      if (end == key.length) {
        if (!dirs.containsKey(key) &&
            wanted.contains(key) &&
            Directory(real).existsSync()) {
          dirs[key] = real;
          if (dirs.length == wanted.length) return dirs;
        }
        break;
      }
      if (key.codeUnitAt(end) == 0x2F && end + 1 < key.length) {
        final String rpath = key.substring(0, end);
        if (!dirs.containsKey(rpath) && wanted.contains(rpath)) {
          final String suffix = key.substring(end);
          final int cut = real.length - suffix.length;
          if (cut > 0 && real.substring(cut).replaceAll(r'\', '/') == suffix) {
            dirs[rpath] = real.substring(0, cut);
            if (dirs.length == wanted.length) return dirs;
          }
        }
      }
      offset = end;
    }
  }
  return dirs;
}

/// The `package_config.json` text mapping each package in [libDirs] to its
/// directory by an absolute `file:` URI, in name order.
///
/// Each package's root is the directory above its `lib/` and its `packageUri`
/// is `lib/`, as pub lays one out, so
/// `Isolate.resolvePackageUri(package:<name>/<path>)` is `<dir>/<path>`.
String packageConfigJson(Map<String, String> libDirs) {
  final List<String> names = libDirs.keys.toList()..sort();
  return const JsonEncoder.withIndent('  ').convert({
    'configVersion': 2,
    'packages': [for (final name in names) _packageEntry(name, libDirs[name]!)],
  });
}

Map<String, String> _packageEntry(String name, String libDir) {
  final Uri dir = Directory(libDir).absolute.uri;
  final List<String> segments = dir.pathSegments;
  return {
    'name': name,
    'rootUri': dir.resolve('../').toString(),
    'packageUri': '${segments[segments.length - 2]}/',
  };
}

/// Writes [json] to [target], creating its directory.
///
/// The file appears whole or not at all: it is written beside the target and
/// renamed onto it, so launchers writing the same config at once never leave a
/// half-written one. Throws [FileSystemException] when the directory cannot be
/// written.
void writePackageConfig(File target, String json) {
  target.parent.createSync(recursive: true);
  // Named for this process: shards of one test share a runfiles tree.
  final partial = File('${target.path}.$pid.partial');
  var renamed = false;
  try {
    partial.writeAsStringSync(json);
    partial.renameSync(target.path);
    renamed = true;
  } finally {
    if (!renamed) deleteScratchQuietly(partial);
  }
}

/// The package config JSON for a launcher run: the packages listed in the
/// roots file `RULES_DART_PACKAGE_ROOTS` names, less those with nothing
/// staged. Outside Bazel, with no list, it maps no package.
String runtimePackageConfig({
  required Map<String, String> env,
  required Runfiles runfiles,
  required String? manifest,
  required String? workspace,
  List<String>? manifestLines,
  List<String>? rootsKeys,
}) {
  // A group names one list per member; a single test names its own.
  final String? key = env['RULES_DART_PACKAGE_ROOTS'];
  final List<String> keys =
      rootsKeys ?? [if (key != null && key.isNotEmpty) key];
  if (keys.isEmpty || workspace == null) return packageConfigJson(const {});
  final List<PackageRoot> roots = parsePackageRoots([
    for (final k in keys) ...File(runfiles.rlocation(k)).readAsLinesSync(),
  ]);
  final String? tree = env['RUNFILES_DIR'];
  return packageConfigJson(
    stagedLibDirs(
      roots,
      workspace: workspace,
      runfiles: (
        directory: tree != null && Directory(tree).existsSync()
            ? Directory(tree).resolveSymbolicLinksSync()
            : null,
        manifest:
            manifestLines ??
            (manifest == null ? const [] : File(manifest).readAsLinesSync()),
      ),
    ),
  );
}
