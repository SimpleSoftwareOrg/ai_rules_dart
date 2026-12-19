/// The files the stock tool and the IDE read from the project:
/// `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`, and
/// the generated sources at their source paths.
///
/// Delegates package-config rewriting, graph construction, external package
/// synthesis, and generated-source linking to `@rules_dart//dart:ide_lib`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart' as ide;
import 'package:rules_dart_ide/rules_dart_ide.dart'
    show BuildOutputs, GeneratedSource;

export 'package:rules_dart_ide/rules_dart_ide.dart'
    show
        pubspecDevDependencies,
        synthesizePackageDir,
        withPackages,
        writeIfChanged;

/// URI scheme used by Bazel package configs produced for Flutter apps.
const String flutterAppScheme = 'org-dartlang-app:///';

/// Tool directory under the Flutter project where `flutter_dev` keeps state
/// and synthesized external packages.
const String flutterDevToolDir = '.dart_tool/flutter_dev';

/// Rewrites the package config Bazel compiled the app with into one the stock
/// tool, the analyzer, and the debugger can read: every root a `file:` URI,
/// and `sky_engine` added.
Map<String, Object?> idePackageConfig(
  Map<String, Object?> bazelConfig, {
  required String workspace,
  required String outputBase,
  required String flutterRoot,
  Map<String, String> packageRoots = const <String, String>{},
}) => ide.idePackageConfig(
  bazelConfig,
  workspace: workspace,
  outputBase: outputBase,
  scheme: flutterAppScheme,
  generator: 'flutter_dev',
  sdkPackages: <Map<String, Object?>>[
    <String, Object?>{
      'name': 'sky_engine',
      'rootUri': Uri.directory('$flutterRoot/bin/cache/pkg/sky_engine')
          .toString(),
      'packageUri': 'lib/',
    },
  ],
  extraFields: <String, Object?>{
    'flutterRoot': Uri.file(flutterRoot).toString(),
  },
  packageRoots: packageRoots,
);

/// The canonical name of the pub hub the app's `flutter` package comes from,
/// read off its root in [bazelConfig]. Returns `null` when absent.
String? pubHubOf(Map<String, Object?> bazelConfig) =>
    ide.pubHubOf(bazelConfig, scheme: flutterAppScheme);

/// The dev dependency packages the build event files of `flutter_dev_packages`
/// list, as package config entries in `org-dartlang-app:///<root>/` form.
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

/// The `pub_packages` entries written by `flutter_dev_files` at [path], as
/// package config entries in `org-dartlang-app:///<root>/` form.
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
    'rootUri': root.isEmpty ? flutterAppScheme : '$flutterAppScheme$root/',
    'packageUri': 'lib/',
    if (version != null && version.isNotEmpty) 'languageVersion': version,
  };
}

/// The flat dependency graph pub writes, which the stock tool's plugin
/// discovery walks.
Map<String, Object?> packageGraph(
  Map<String, Object?> packageConfig,
  String rootPackage, {
  List<String> devDependencies = const <String>[],
}) => ide.packageGraph(
  packageConfig,
  <String>[rootPackage],
  devDependenciesByRoot: <String, List<String>>{rootPackage: devDependencies},
);

/// What the tool remembers between runs, in `.dart_tool/flutter_dev/state.json`.
class State {
  /// A state kept in [file].
  State(
    this.file,
    this.generators,
    List<String> links, [
    Map<String, Object?>? devPackages,
    List<String>? packages,
    Set<String>? seedApkTargets,
    List<String>? copies,
    Map<String, String>? copyHashes,
    List<String>? ideRunConfigs,
  ]) : devPackages = devPackages ?? <String, Object?>{},
       seedApkTargets = seedApkTargets ?? <String>{},
       ideRunConfigs = ideRunConfigs ?? <String>[],
       _ideState = ide.IdeState(
         file,
         links: links,
         copies: copies,
         copyHashes: copyHashes,
         packages: packages,
       );

  /// Reads the state of the project in [projectDir], or an empty one.
  factory State.load(String projectDir) {
    final file = File('$projectDir/$flutterDevToolDir/state.json');
    var generators = <String, List<String>>{};
    var devPackages = <String, Object?>{};
    var seedApkTargets = <String>{};
    var ideRunConfigs = <String>[];
    final ideState = ide.IdeState.load(
      projectDir,
      toolDir: flutterDevToolDir,
    );
    if (file.existsSync()) {
      try {
        final Object? decoded = jsonDecode(file.readAsStringSync());
        if (decoded is Map<String, Object?>) {
          generators = <String, List<String>>{
            for (final e
                in ((decoded['generators'] as Map<String, Object?>?) ??
                        const <String, Object?>{})
                    .entries)
              e.key: (e.value! as List<Object?>).cast<String>(),
          };
          devPackages =
              (decoded['devPackages'] as Map<String, Object?>?) ??
              <String, Object?>{};
          seedApkTargets =
              ((decoded['seedApkTargets'] as List<Object?>?) ??
                      const <Object?>[])
                  .cast<String>()
                  .toSet();
          ideRunConfigs =
              ((decoded['ideRunConfigs'] as List<Object?>?) ??
                      const <Object?>[])
                  .cast<String>();
        }
      } on FormatException {
        // A damaged state only costs one more build.
      }
    }
    return State(
      file,
      generators,
      ideState.links,
      devPackages,
      ideState.packages,
      seedApkTargets,
      ideState.copies,
      ideState.copyHashes,
      ideRunConfigs,
    );
  }

  /// Where it is kept.
  final File file;

  /// Per `--bazel-target`, the generator labels found last time: the next run
  /// builds them in the same invocation as the app.
  final Map<String, List<String>> generators;

  /// Per `--bazel-target`, the dev dependencies found last time (`names`) and
  /// their packages' entries (`packages`), so the next run need not build them
  /// again.
  final Map<String, Object?> devPackages;

  /// `--bazel-target` labels known to provide `flutter_stock_dev_seed_apk`,
  /// so subsequent debug runs skip building the plain APK.
  final Set<String> seedApkTargets;

  /// Relative `.run/*.run.xml` files written by the last `flutter_dev ide` run.
  List<String> ideRunConfigs;

  final ide.IdeState _ideState;

  /// The links the tool made, as workspace paths, so it can remove those no
  /// longer generated.
  List<String> get links => _ideState.links;
  set links(List<String> value) => _ideState.links = value;

  /// The external package directories synthesized under
  /// `.dart_tool/flutter_dev/packages/`, so stale ones are removed when their
  /// generated sources disappear.
  List<String> get packages => _ideState.packages;
  set packages(List<String> value) => _ideState.packages = value;

  /// Writes it back.
  void save() => ide.writeIfChanged(
    file.path,
    const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'generators': generators,
      'links': _ideState.links,
      if (_ideState.copies.isNotEmpty) 'copies': _ideState.copies,
      if (_ideState.copyHashes.isNotEmpty) 'copyHashes': _ideState.copyHashes,
      if (_ideState.packages.isNotEmpty) 'packages': _ideState.packages,
      if (seedApkTargets.isNotEmpty)
        'seedApkTargets': seedApkTargets.toList()..sort(),
      if (ideRunConfigs.isNotEmpty) 'ideRunConfigs': ideRunConfigs,
      'devPackages': devPackages,
    }),
  );
}

/// Links each main-repository generated source at its workspace path, pointing at
/// [targetOf] its path, delegating to `@rules_dart//dart:ide_lib`.
void linkGeneratedSources({
  required String workspace,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required Set<String> skip,
  required State state,
}) {
  try {
    ide.linkGeneratedSources(
      workspace: workspace,
      sources: sources,
      targetOf: targetOf,
      state: state._ideState,
      skip: skip,
    );
  } on ide.IdeUsageException catch (e) {
    throw UsageException(e.message);
  }
}

/// Synthesizes `.dart_tool/flutter_dev/packages/<name>/` for external packages
/// that have generated Dart sources, delegating to `@rules_dart//dart:ide_lib`.
Map<String, String> linkExternalPackages({
  required String projectDir,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  required List<GeneratedSource> sources,
  required String Function(GeneratedSource) targetOf,
  required State state,
}) => ide.linkExternalPackages(
  projectDir: projectDir,
  outputBase: outputBase,
  bazelConfig: bazelConfig,
  sources: sources,
  targetOf: targetOf,
  state: state._ideState,
  scheme: flutterAppScheme,
  toolDir: flutterDevToolDir,
);

/// Resolves workspace source directories for unpatched in-workspace hub
/// `path:` packages, delegating to `@rules_dart//dart:ide_lib`.
Map<String, String> resolvePathPackageRoots({
  required String workspace,
  required String outputBase,
  required Map<String, Object?> bazelConfig,
  Map<String, String> pathPackages = const <String, String>{},
  Set<String> excluded = const <String>{},
}) => ide.resolvePathPackageRoots(
  workspace: workspace,
  outputBase: outputBase,
  bazelConfig: bazelConfig,
  scheme: flutterAppScheme,
  pathPackages: pathPackages,
  excluded: excluded,
);
