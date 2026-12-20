/// Runner for `bazel run @rules_dart//dart:ide`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_ide/src/build_events.dart';
import 'package:rules_dart_ide/src/options.dart';
import 'package:rules_dart_ide/src/package_files.dart';
import 'package:rules_dart_ide/src/pubspec.dart';

/// Output group carrying per-target package metadata emitted by
/// `dart_ide_files`.
const String idePackagesGroup = 'dart_ide_packages';

/// Output group carrying generated `.dart` files and manifests emitted by
/// `dart_ide_files`.
const String ideGeneratedGroup = 'dart_ide_generated';

/// Callback to fetch extra metadata-only package records (such as Flutter SDK
/// packages or `dev_dependencies` from a pub hub) per config root without
/// building kernels or executables.
typedef IdePackageEnricher = Future<Map<String, List<PackageRecord>>> Function({
  required WorkspaceLayout layout,
  required BuildOutputs outputs,
  required Map<String, List<PackageRecord>> recordsByRoot,
  required String aspectLabel,
  required String bazel,
  required List<String> bazelStartupArgs,
  required List<String> bazelArgs,
  required Map<String, String> environment,
  required StringSink err,
  String? inferredOutputBase,
});

/// Runs the `dart:ide` (or `flutter:ide`) CLI with [argv] and returns the process
/// exit code.
///
/// Writes `.dart_tool/package_config.json`, `.dart_tool/package_graph.json`,
/// and generated `.dart` links for every package (or pub workspace) covered by
/// the requested Bazel targets, without building kernels or apps.
Future<int> dartIde(
  List<String> argv, {
  required String aspectLabel,
  String toolName = 'dart:ide',
  String toolTarget = '@rules_dart//dart:ide',
  String generator = 'rules_dart',
  String scheme = dartKernelScheme,
  String toolDir = '.dart_tool/rules_dart',
  bool inferPathPackageRoots = false,
  Map<String, Object?> extraFields = const <String, Object?>{},
  IdePackageEnricher? enrichPackages,
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
  LinkCreator? createLink,
  bool inferOutputBaseFromSelf = true,
  String? executablePath,
  String? scriptPath,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  try {
    final options = IdeOptions.parse(argv);
    if (options.help) {
      stdoutSink.write(
        ideUsage.replaceFirst('@rules_dart//dart:ide', toolTarget),
      );
      return 0;
    }
    final String? workspace = _resolveWorkspace(env);
    if (workspace == null) {
      throw IdeUsageException(
        'cannot find the Bazel workspace root (run from inside a workspace '
        'or via `bazel run $toolTarget`).',
      );
    }
    final String bazel = options.bazel ?? env['BAZEL'] ?? 'bazel';
    final Map<String, String> cleanEnv = _withoutRulesDartControls(env);

    final Directory scratch = Directory(_tempDirRoot(env))
        .createTempSync('rules_dart_ide_');
    try {
      final eventsFile = File('${scratch.path}/build_events.json');
      final String? inferredOutputBase =
          inferOutputBaseFromSelf &&
              !_hasOutputBaseOverride(options.bazelStartupArgs)
          ? inferOutputBaseFromPaths(<String?>[
              executablePath ?? Platform.resolvedExecutable,
              scriptPath ?? _currentScriptPath(),
              env['RUNFILES_DIR'],
            ])
          : null;
      final args = <String>[
        if (inferredOutputBase != null) '--output_base=$inferredOutputBase',
        ...options.bazelStartupArgs,
        'build',
        '--aspects=$aspectLabel',
        '--output_groups=$idePackagesGroup,$ideGeneratedGroup',
        '--keep_going',
        '--build_event_json_file=${eventsFile.path}',
        ...options.bazelArgs,
        '--',
        ...options.targets,
      ];
      stderrSink.writeln('$toolName: $bazel ${args.join(' ')}');
      final int bazelCode;
      try {
        final Process process = await Process.start(
          bazel,
          args,
          workingDirectory: workspace,
          environment: cleanEnv,
          includeParentEnvironment: false,
        );
        await Future.wait(<Future<void>>[
          process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .forEach(stderrSink.write),
          process.stderr
              .transform(const Utf8Decoder(allowMalformed: true))
              .forEach(stderrSink.write),
        ]);
        bazelCode = await process.exitCode;
      } on ProcessException catch (e) {
        throw IdeUsageException(
          'cannot start Bazel (`$bazel`): ${e.message}. Pass --bazel=<path> '
          'or set BAZEL.',
        );
      }

      if (!eventsFile.existsSync()) {
        stderrSink.writeln(
          '$toolName: Bazel exited with code $bazelCode and wrote no build '
          'event file.',
        );
        return bazelCode == 0 ? 1 : bazelCode;
      }

      final BuildOutputs outputs;
      try {
        outputs = BuildOutputs.read(eventsFile);
      } on FormatException catch (e) {
        stderrSink.writeln('$toolName: failed to read build events: $e');
        return bazelCode == 0 ? 1 : bazelCode;
      }

      var extraRecordsByRoot = const <String, List<PackageRecord>>{};
      if (enrichPackages != null) {
        final layout = WorkspaceLayout(workspace);
        final Map<String, List<PackageRecord>> collected =
            readPackageRecordsByRoot(outputs, layout);
        extraRecordsByRoot = await enrichPackages(
          layout: layout,
          outputs: outputs,
          recordsByRoot: collected,
          aspectLabel: aspectLabel,
          bazel: bazel,
          bazelStartupArgs: options.bazelStartupArgs,
          bazelArgs: options.bazelArgs,
          environment: cleanEnv,
          inferredOutputBase: inferredOutputBase,
          err: stderrSink,
        );
      }

      final int applyCode = applyIdeOutputs(
        workspace: workspace,
        outputs: outputs,
        checkOnly: options.check,
        cleanAllRoots: options.targets.contains('//...'),
        prune: bazelCode == 0,
        toolName: toolName,
        generator: generator,
        scheme: scheme,
        toolDir: toolDir,
        inferPathPackageRoots: inferPathPackageRoots,
        extraFields: extraFields,
        extraRecordsByRoot: extraRecordsByRoot,
        out: stdoutSink,
        err: stderrSink,
        createLink: createLink,
      );
      if (applyCode != 0) return applyCode;
      if (bazelCode != 0) {
        final failedSummary = outputs.failedTargets.isEmpty
            ? ''
            : ' Failed: ${outputs.failedTargets.join(', ')}.';
        stderrSink.writeln(
          '$toolName: Bazel exited with code $bazelCode (--keep_going kept '
          'healthy packages up to date).$failedSummary',
        );
        return bazelCode;
      }
      return 0;
    } finally {
      if (scratch.existsSync()) {
        scratch.deleteSync(recursive: true);
      }
    }
  } on IdeUsageException catch (e) {
    stderrSink.writeln('$toolName: $e');
    return 64;
  }
}

/// Reads and groups all [PackageRecord]s emitted in [outputs] by config root
/// (without reading workspace `pubspec.yaml` member stubs).
Map<String, List<PackageRecord>> readPackageRecordsByRoot(
  BuildOutputs outputs,
  WorkspaceLayout layout,
) {
  final List<_TargetMetadata> targets = _readTargets(outputs);
  final grouped = <String, List<PackageRecord>>{};
  for (final target in targets) {
    final String? configRoot = _configRootForTarget(layout, target);
    if (configRoot == null) continue;
    grouped.putIfAbsent(configRoot, () => <PackageRecord>[])
      ..addAll(target.owned)
      ..addAll(_readPackagesJsonl(outputs.absolute(target.packagesFile)));
  }
  return grouped;
}

/// Reads all [PackageRecord]s present in [outputs] across every target.
List<PackageRecord> readAllPackageRecords(BuildOutputs outputs) {
  final records = <PackageRecord>[];
  for (final _TargetMetadata target in _readTargets(outputs)) {
    records.addAll(target.owned);
    records.addAll(_readPackagesJsonl(outputs.absolute(target.packagesFile)));
  }
  return records;
}

String? _configRootForTarget(WorkspaceLayout layout, _TargetMetadata target) {
  final String? direct = layout.configRootForPackageDir(target.bazelPackage);
  if (direct != null) return direct;
  for (final PackageRecord owned in target.owned) {
    if (!owned.root.startsWith('external/')) {
      final String? fromOwned = layout.configRootForPackageDir(owned.root);
      if (fromOwned != null) return fromOwned;
    }
  }
  return null;
}

/// Applies collected [outputs] to [workspace] (or checks staleness when
/// [checkOnly] is true). Returns `0` on success, `1` when [checkOnly] finds
/// stale or missing files. With [prune] false (the build failed, so a failed
/// generator's sources are missing from [outputs]), links and copies that are
/// no longer listed are kept, and roots the build did not reach are left
/// alone.
int applyIdeOutputs({
  required String workspace,
  required BuildOutputs outputs,
  bool checkOnly = false,
  bool cleanAllRoots = false,
  bool prune = true,
  String toolName = 'dart:ide',
  String generator = 'rules_dart',
  String scheme = dartKernelScheme,
  String toolDir = '.dart_tool/rules_dart',
  bool inferPathPackageRoots = false,
  Map<String, Object?> extraFields = const <String, Object?>{},
  Map<String, List<PackageRecord>> extraRecordsByRoot =
      const <String, List<PackageRecord>>{},
  StringSink? out,
  StringSink? err,
  LinkCreator? createLink,
}) {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final layout = WorkspaceLayout(workspace);
  final List<_TargetMetadata> targets = _readTargets(outputs);
  final ({List<GeneratedSource> sources, Set<String> stockGenerators})
  generated = collectGeneratedSources(outputs, group: ideGeneratedGroup);

  final targetsByRoot = <String, List<_TargetMetadata>>{};
  for (final target in targets) {
    final String? configRoot = _configRootForTarget(layout, target);
    if (configRoot == null) continue;
    targetsByRoot
        .putIfAbsent(configRoot, () => <_TargetMetadata>[])
        .add(target);
  }
  for (final String extraRoot in extraRecordsByRoot.keys) {
    targetsByRoot.putIfAbsent(extraRoot, () => <_TargetMetadata>[]);
  }

  // Group main-repository generated sources under the deepest matching
  // config root, and external generated sources into each config root that
  // references them.
  final List<String> allRoots = targetsByRoot.keys.toList()
    ..sort((String a, String b) => b.length.compareTo(a.length));
  final genByRoot = <String, List<GeneratedSource>>{
    for (final r in allRoots) r: <GeneratedSource>[],
  };
  final unownedGenerated = <GeneratedSource>[];
  for (final GeneratedSource source in generated.sources) {
    if (source.isExternal) continue;
    String? ownerRoot;
    for (final r in allRoots) {
      if (r.isEmpty || source.path == r || source.path.startsWith('$r/')) {
        ownerRoot = r;
        break;
      }
    }
    if (ownerRoot != null) {
      genByRoot[ownerRoot]!.add(source);
    } else {
      unownedGenerated.add(source);
    }
  }
  final externalSources = <GeneratedSource>[
    for (final s in generated.sources)
      if (s.isExternal) s,
  ];

  final staleProblems = <String>[];
  final List<String> sortedRoots = allRoots.toList()..sort();
  for (final configRoot in sortedRoots) {
    final configRootAbs = configRoot.isEmpty
        ? workspace
        : '$workspace/$configRoot';
    final List<PubspecInfo> members = layout.membersOfConfigRoot(configRoot);
    final rawRecords = <PackageRecord>[];
    for (final _TargetMetadata target in targetsByRoot[configRoot]!) {
      rawRecords.addAll(target.owned);
      rawRecords.addAll(
        _readPackagesJsonl(outputs.absolute(target.packagesFile)),
      );
    }
    final List<PackageRecord>? extraRecords = extraRecordsByRoot[configRoot];
    if (extraRecords != null) {
      rawRecords.addAll(extraRecords);
    }
    for (final member in members) {
      if (member.name.isEmpty || member.name == '_') continue;
      rawRecords.add(
        PackageRecord(
          name: member.name,
          root: member.dir,
          languageVersion: member.languageVersion,
        ),
      );
    }

    final ({List<PackageRecord> packages, List<PackageConflict> conflicts})
    merged = mergePackageRecords(rawRecords);
    for (final PackageConflict conflict in merged.conflicts) {
      stderrSink.writeln('$toolName: ${conflict.formatWarning()}');
    }

    final state = IdeState.load(configRootAbs, toolDir: toolDir);
    final bazelConfig = <String, Object?>{
      'configVersion': 2,
      'packages': <Object?>[
        for (final pkg in merged.packages) pkg.toBazelEntry(scheme: scheme),
      ],
    };

    final Map<String, String> packageRoots = linkExternalPackages(
      projectDir: configRootAbs,
      outputBase: outputs.outputBase,
      bazelConfig: bazelConfig,
      sources: externalSources,
      targetOf: (GeneratedSource s) => outputs.absolute(s.output),
      state: state,
      scheme: scheme,
      toolDir: toolDir,
      checkOnly: checkOnly,
      createLink: createLink ?? _defaultLink,
    );
    final Map<String, String> pathRoots = inferPathPackageRoots
        ? resolvePathPackageRoots(
            workspace: workspace,
            outputBase: outputs.outputBase,
            bazelConfig: bazelConfig,
            scheme: scheme,
            excluded: packageRoots.keys.toSet(),
          )
        : const <String, String>{};

    final Map<String, Object?> ideConfig = idePackageConfig(
      bazelConfig,
      workspace: workspace,
      outputBase: outputs.outputBase,
      scheme: scheme,
      generator: generator,
      extraFields: extraFields,
      packageRoots: <String, String>{...pathRoots, ...packageRoots},
      sortPackages: true,
    );

    final rootNames = <String>[
      for (final member in members)
        if (member.name.isNotEmpty && member.name != '_') member.name,
    ];
    if (rootNames.isEmpty) {
      final seenOwned = <String>{};
      for (final _TargetMetadata target in targetsByRoot[configRoot]!) {
        for (final PackageRecord owned in target.owned) {
          if (seenOwned.add(owned.name)) rootNames.add(owned.name);
        }
      }
    }
    final devByRoot = <String, List<String>>{
      for (final member in members)
        if (member.name.isNotEmpty && member.name != '_')
          member.name: member.devDependencies,
    };
    final versions = <String, String>{
      for (final pkg in merged.packages)
        if (pkg.version.isNotEmpty) pkg.name: pkg.version,
    };
    final Map<String, Object?> graph = packageGraph(
      ideConfig,
      rootNames,
      devDependenciesByRoot: devByRoot,
      versions: versions,
    );

    final configPath = '$configRootAbs/.dart_tool/package_config.json';
    final graphPath = '$configRootAbs/.dart_tool/package_graph.json';
    const encoder = JsonEncoder.withIndent('  ');
    final bool configChanged = writeIfChanged(
      configPath,
      '${encoder.convert(ideConfig)}\n',
      checkOnly: checkOnly,
    );
    final bool graphChanged = writeIfChanged(
      graphPath,
      '${encoder.convert(graph)}\n',
      checkOnly: checkOnly,
    );
    if (checkOnly) {
      if (configChanged) {
        staleProblems.add(
          '${_relPath(configRoot, '.dart_tool/package_config.json')}: '
          'missing or out of date',
        );
      }
      if (graphChanged) {
        staleProblems.add(
          '${_relPath(configRoot, '.dart_tool/package_graph.json')}: '
          'missing or out of date',
        );
      }
    }

    staleProblems.addAll(
      linkGeneratedSources(
        workspace: workspace,
        sources: genByRoot[configRoot]!,
        targetOf: (GeneratedSource s) => outputs.absolute(s.output),
        state: state,
        checkOnly: checkOnly,
        prune: prune,
        createLink: createLink ?? _defaultLink,
        err: stderrSink,
      ),
    );
    if (!checkOnly) {
      state.save();
    }
  }

  // Handle generated sources outside any pubspec folder, and clean up stale
  // links from previously-managed roots when running over //...
  if (!targetsByRoot.containsKey('') &&
      (unownedGenerated.isNotEmpty ||
          (cleanAllRoots &&
              File('$workspace/$toolDir/state.json').existsSync()))) {
    final fallbackState = IdeState.load(workspace, toolDir: toolDir);
    staleProblems.addAll(
      linkGeneratedSources(
        workspace: workspace,
        sources: unownedGenerated,
        targetOf: (GeneratedSource s) => outputs.absolute(s.output),
        state: fallbackState,
        checkOnly: checkOnly,
        prune: prune,
        createLink: createLink ?? _defaultLink,
        err: stderrSink,
      ),
    );
    if (!checkOnly &&
        (unownedGenerated.isNotEmpty || fallbackState.file.existsSync())) {
      fallbackState.save();
    }
  }

  if (!prune && !checkOnly) {
    stderrSink.writeln(
      '$toolName: the build failed, so generated links and copies it no '
      'longer lists are kept until a build succeeds.',
    );
  }

  if (cleanAllRoots && prune) {
    final Set<String> visitedSet = sortedRoots.toSet();
    for (final String stateRoot in layout.existingStateRoots(
      toolDir: toolDir,
    )) {
      if (stateRoot.isEmpty || visitedSet.contains(stateRoot)) continue;
      final stateAbs = '$workspace/$stateRoot';
      final staleState = IdeState.load(stateAbs, toolDir: toolDir);
      staleProblems.addAll(
        linkGeneratedSources(
          workspace: workspace,
          sources: const <GeneratedSource>[],
          targetOf: (GeneratedSource s) => outputs.absolute(s.output),
          state: staleState,
          checkOnly: checkOnly,
          createLink: createLink ?? _defaultLink,
          err: stderrSink,
        ),
      );
      if (!checkOnly) {
        staleState.save();
      }
    }
  }

  if (checkOnly && staleProblems.isNotEmpty) {
    for (final problem in staleProblems) {
      stderrSink.writeln('$toolName: stale: $problem');
    }
    return 1;
  }

  if (sortedRoots.isEmpty && unownedGenerated.isEmpty) {
    stdoutSink.writeln('$toolName: no Dart packages found.');
  } else if (checkOnly) {
    stdoutSink.writeln(
      '$toolName: ${sortedRoots.length} package(s) up to date.',
    );
  } else {
    stdoutSink.writeln(
      '$toolName: configured ${sortedRoots.length} package(s).',
    );
  }
  return 0;
}

void _defaultLink(Link link, String target) =>
    link.createSync(target, recursive: true);

class _TargetMetadata {
  _TargetMetadata({
    required this.label,
    required this.bazelPackage,
    required this.owned,
    required this.packagesFile,
    required this.targetFile,
  });

  final String label;
  final String bazelPackage;
  final List<PackageRecord> owned;
  final String packagesFile;
  final String targetFile;
}

List<_TargetMetadata> _readTargets(BuildOutputs outputs) {
  final byLabel = <String, _TargetMetadata>{};
  for (final String f in outputs.allFiles(idePackagesGroup)) {
    if (!f.endsWith('.dart_ide_target.json')) continue;
    final json = jsonDecode(
      File(outputs.absolute(f)).readAsStringSync(),
    ) as Map<String, Object?>;
    final String label = normalizeLabel(json['label']! as String);
    final _TargetMetadata? existing = byLabel[label];
    if (existing != null && !_preferTargetFile(f, existing.targetFile)) {
      continue;
    }
    final owned = <PackageRecord>[
      for (final Object? raw
          in (json['owned'] as List<Object?>?) ?? const <Object?>[])
        PackageRecord.fromJson(raw! as Map<String, Object?>),
    ];
    byLabel[label] = _TargetMetadata(
      label: label,
      bazelPackage: (json['bazelPackage'] as String?) ?? '',
      owned: owned,
      packagesFile: json['packagesFile']! as String,
      targetFile: f,
    );
  }
  final List<String> labels = byLabel.keys.toList()..sort();
  return <_TargetMetadata>[for (final l in labels) byLabel[l]!];
}

bool _preferTargetFile(String candidate, String current) {
  final bool candTransitioned = _isTransitioned(candidate);
  final bool currTransitioned = _isTransitioned(current);
  if (candTransitioned != currTransitioned) return !candTransitioned;
  return candidate.compareTo(current) < 0;
}

bool _isTransitioned(String path) {
  final List<String> parts = path.split('/');
  return parts.length > 1 &&
      parts[0] == 'bazel-out' &&
      parts[1].contains('-ST-');
}

List<PackageRecord> _readPackagesJsonl(String path) {
  final file = File(path);
  if (!file.existsSync()) return const <PackageRecord>[];
  final records = <PackageRecord>[];
  for (final String line in const LineSplitter().convert(
    file.readAsStringSync(),
  )) {
    if (line.trim().isEmpty) continue;
    records.add(
      PackageRecord.fromJson(jsonDecode(line) as Map<String, Object?>),
    );
  }
  return records;
}

String? _resolveWorkspace(Map<String, String> env) {
  final String? fromEnv = env['BUILD_WORKSPACE_DIRECTORY'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  Directory dir = Directory.current;
  while (true) {
    for (final marker in const <String>[
      'MODULE.bazel',
      'REPO.bazel',
      'WORKSPACE.bazel',
      'WORKSPACE',
    ]) {
      if (File('${dir.path}/$marker').existsSync()) {
        return dir.path;
      }
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) return null;
    dir = parent;
  }
}

Map<String, String> _withoutRulesDartControls(Map<String, String> env) =>
    <String, String>{
      for (final MapEntry<String, String> e in env.entries)
        if (!e.key.startsWith('RULES_DART_')) e.key: e.value,
    };

String _relPath(String root, String tail) =>
    root.isEmpty ? tail : '$root/$tail';

/// Extracts Bazel's `--output_base` from a binary or runfiles path inside
/// `<output_base>/execroot/<repo>/bazel-out/...`, or `null` otherwise.
String? inferOutputBase(String path) {
  if (path.isEmpty) return null;
  final String normalized = path.replaceAll(r'\', '/');
  final int execIdx = normalized.indexOf('/execroot/');
  if (execIdx <= 0) return null;
  final String afterExec = normalized.substring(execIdx + '/execroot/'.length);
  final int repoSlash = afterExec.indexOf('/');
  if (repoSlash <= 0) return null;
  final String underRepo = afterExec.substring(repoSlash + 1);
  if (!underRepo.startsWith('bazel-out/')) return null;
  return path.substring(0, execIdx);
}

/// Returns the first non-null output base inferred from [paths].
String? inferOutputBaseFromPaths(Iterable<String?> paths) {
  for (final p in paths) {
    if (p == null) continue;
    final String? ob = inferOutputBase(p);
    if (ob != null) return ob;
  }
  return null;
}

bool _hasOutputBaseOverride(List<String> startupArgs) {
  for (final arg in startupArgs) {
    if (arg == '--output_base' ||
        arg.startsWith('--output_base=') ||
        arg == '--output_user_root' ||
        arg.startsWith('--output_user_root=')) {
      return true;
    }
  }
  return false;
}

String _tempDirRoot(Map<String, String> env) {
  for (final key in const <String>['TEST_TMPDIR', 'TMPDIR', 'TEMP', 'TMP']) {
    final String? value = env[key];
    if (value != null && value.isNotEmpty) return value;
  }
  return Platform.isWindows
      ? '${env['SystemRoot'] ?? r'C:\Windows'}\\Temp'
      : '/tmp';
}

String? _currentScriptPath() {
  final Uri script = Platform.script;
  return script.scheme == 'file' ? script.toFilePath() : null;
}
