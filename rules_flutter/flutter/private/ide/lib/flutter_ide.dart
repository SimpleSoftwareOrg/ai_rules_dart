/// Runner for `bazel run @rules_flutter//flutter:ide`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_ide/src/repo_name.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart';

/// Canonical `@rules_flutter` repository prefix for Bazel labels.
String get rulesFlutterPrefix =>
    rulesFlutterRepo.isEmpty ? '@' : '@@$rulesFlutterRepo';

/// Label of the `flutter_ide_files` aspect.
String get flutterIdeAspectLabel => rulesFlutterRepo.isEmpty
    ? '//flutter:ide.bzl%flutter_ide_files'
    : '@@$rulesFlutterRepo//flutter:ide.bzl%flutter_ide_files';

/// Label of `flutter_dev_packages`, which also emits metadata for external
/// targets (unlike `flutter_ide_files`, which skips `ctx.label.workspace_root`).
String get flutterDevPackagesAspectLabel => rulesFlutterRepo.isEmpty
    ? '//flutter/internal:dev_files.bzl%flutter_dev_packages'
    : '@@$rulesFlutterRepo//flutter/internal:dev_files.bzl%flutter_dev_packages';

/// Output group emitted by `flutter_dev_packages`.
const String flutterDevPackagesGroup = 'flutter_stock_dev_packages';

/// Label of `@flutter_sky_engine//:sky_engine` exposed via `//flutter/private`.
String get flutterIdeSkyEngineLabel => rulesFlutterRepo.isEmpty
    ? '//flutter/private:ide_sky_engine'
    : '@@$rulesFlutterRepo//flutter/private:ide_sky_engine';

/// Callback that executes a metadata-only `bazel build` and returns the
/// parsed [BuildOutputs] (injectable for tests).
typedef MetadataBuildRunner = Future<BuildOutputs?> Function({
  required String bazel,
  required List<String> args,
  required String workingDirectory,
  required Map<String, String> environment,
  required StringSink err,
});

/// Runs `bazel run @rules_flutter//flutter:ide` with [argv] and returns an
/// exit code.
Future<int> flutterIde(
  List<String> argv, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
  LinkCreator? createLink,
  bool inferOutputBaseFromSelf = true,
  String? executablePath,
  String? scriptPath,
  MetadataBuildRunner? metadataBuilder,
}) {
  return dartIde(
    argv,
    aspectLabel: flutterIdeAspectLabel,
    toolName: 'flutter:ide',
    toolTarget: '@rules_flutter//flutter:ide',
    generator: 'rules_flutter',
    inferPathPackageRoots: true,
    enrichPackages:
        ({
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
        }) => enrichFlutterPackages(
          layout: layout,
          outputs: outputs,
          recordsByRoot: recordsByRoot,
          aspectLabel: flutterDevPackagesAspectLabel,
          bazel: bazel,
          bazelStartupArgs: bazelStartupArgs,
          bazelArgs: bazelArgs,
          environment: environment,
          err: err,
          inferredOutputBase: inferredOutputBase,
          metadataBuilder: metadataBuilder ?? _defaultMetadataBuild,
        ),
    environment: environment,
    out: out,
    err: err,
    createLink: createLink,
    inferOutputBaseFromSelf: inferOutputBaseFromSelf,
    executablePath: executablePath,
    scriptPath: scriptPath,
  );
}

/// Computes and fetches missing Flutter SDK (`flutter`, `sky_engine`,
/// `flutter_test`) and `dev_dependencies` package records per config root
/// using `flutter_dev_packages` (`--output_groups=flutter_stock_dev_packages`)
/// only, so external targets emit metadata without running kernel or app
/// actions.
Future<Map<String, List<PackageRecord>>> enrichFlutterPackages({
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
  MetadataBuildRunner metadataBuilder = _defaultMetadataBuild,
}) async {
  final targets = <String>{};
  final wantedByRoot = <String, _RootSupplementNeed>{};

  for (final MapEntry<String, List<PackageRecord>> entry
      in recordsByRoot.entries) {
    final String root = entry.key;
    final List<PackageRecord> existing = entry.value;
    final existingNames = <String>{
      for (final r in existing)
        if (r.name.isNotEmpty) r.name,
    };

    final List<PubspecInfo> members = layout.membersOfConfigRoot(root);
    final bool hasFlutter = members.any(
      (PubspecInfo m) => m.hasFlutterDependency,
    );
    final devDeps = <String>{
      for (final m in members) ...m.devDependencies,
    };
    if (!hasFlutter && devDeps.isEmpty) continue;

    final String? hubRepo = _findHubRepo(existing);
    final neededTargets = <String>{};
    if (hasFlutter) {
      if (!existingNames.contains('sky_engine')) {
        neededTargets.add(flutterIdeSkyEngineLabel);
      }
      if (hubRepo != null) {
        if (!existingNames.contains('flutter')) {
          neededTargets.add('@@$hubRepo//:flutter');
        }
        if (!existingNames.contains('flutter_test')) {
          neededTargets.add('@@$hubRepo//:flutter_test');
        }
      }
    }
    if (hubRepo != null) {
      for (final dep in devDeps) {
        if (!existingNames.contains(dep)) {
          neededTargets.add('@@$hubRepo//:$dep');
        }
      }
    }

    if (neededTargets.isEmpty) continue;
    targets.addAll(neededTargets);
    wantedByRoot[root] = _RootSupplementNeed(
      hubRepo: hubRepo,
      needsSkyEngine: neededTargets.contains(flutterIdeSkyEngineLabel),
      existingNames: existingNames,
    );
  }

  if (targets.isEmpty) return const <String, List<PackageRecord>>{};

  final List<String> sortedTargets = targets.toList()..sort();
  final args = <String>[
    if (inferredOutputBase != null) '--output_base=$inferredOutputBase',
    ...bazelStartupArgs,
    'build',
    '--aspects=$aspectLabel',
    '--output_groups=$flutterDevPackagesGroup',
    '--keep_going',
    ...bazelArgs,
    '--',
    ...sortedTargets,
  ];
  final BuildOutputs? built = await metadataBuilder(
    bazel: bazel,
    args: args,
    workingDirectory: layout.workspace,
    environment: environment,
    err: err,
  );
  if (built == null) return const <String, List<PackageRecord>>{};

  final List<PackageRecord> extraPool = _readDevPackageRecords(built);
  if (extraPool.isEmpty) return const <String, List<PackageRecord>>{};

  final result = <String, List<PackageRecord>>{};
  for (final MapEntry<String, _RootSupplementNeed> entry
      in wantedByRoot.entries) {
    final String root = entry.key;
    final _RootSupplementNeed need = entry.value;
    final added = <PackageRecord>[];
    for (final rec in extraPool) {
      if (need.existingNames.contains(rec.name)) continue;
      if (rec.name == 'sky_engine') {
        if (need.needsSkyEngine) added.add(rec);
        continue;
      }
      if (need.hubRepo != null && _belongsToHub(rec.root, need.hubRepo!)) {
        added.add(rec);
      }
    }
    if (added.isNotEmpty) {
      result[root] = added;
    }
  }
  return result;
}

class _RootSupplementNeed {
  const _RootSupplementNeed({
    required this.hubRepo,
    required this.needsSkyEngine,
    required this.existingNames,
  });

  final String? hubRepo;
  final bool needsSkyEngine;
  final Set<String> existingNames;
}

String? _findHubRepo(List<PackageRecord> records) {
  String? fallback;
  for (final rec in records) {
    final String? repo = _hubRepoPrefix(rec.root);
    if (repo == null) continue;
    if (rec.name == 'flutter') return repo;
    fallback ??= repo;
  }
  return fallback;
}

String? _hubRepoPrefix(String root) {
  final Match? m = RegExp(r'^external/([^/]+)__[^/]+(/|$)').firstMatch(root);
  return m?.group(1);
}

List<PackageRecord> _readDevPackageRecords(BuildOutputs outputs) {
  final records = <PackageRecord>[];
  for (final String f in outputs.allFiles(flutterDevPackagesGroup)) {
    if (!f.endsWith('.flutter_stock_dev_packages.json')) continue;
    final json = jsonDecode(
      File(outputs.absolute(f)).readAsStringSync(),
    ) as Map<String, Object?>;
    for (final Object? raw
        in (json['packages'] as List<Object?>?) ?? const <Object?>[]) {
      records.add(PackageRecord.fromJson(raw! as Map<String, Object?>));
    }
  }
  return records;
}

bool _belongsToHub(String root, String hubRepo) {
  return root.startsWith('external/${hubRepo}__') ||
      !root.startsWith('external/');
}

Future<BuildOutputs?> _defaultMetadataBuild({
  required String bazel,
  required List<String> args,
  required String workingDirectory,
  required Map<String, String> environment,
  required StringSink err,
}) async {
  final Directory scratch = Directory(
    _tempDirRoot(environment),
  ).createTempSync('flutter_ide_extra_');
  try {
    final eventsFile = File('${scratch.path}/build_events.json');
    final int idx = args.indexOf('--');
    final fullArgs = <String>[
      ...args.sublist(0, idx),
      '--build_event_json_file=${eventsFile.path}',
      ...args.sublist(idx),
    ];
    final Process process = await Process.start(
      bazel,
      fullArgs,
      workingDirectory: workingDirectory,
      environment: environment,
      includeParentEnvironment: false,
    );
    await Future.wait(<Future<void>>[
      process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .forEach(err.write),
      process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .forEach(err.write),
    ]);
    await process.exitCode;
    if (!eventsFile.existsSync()) return null;
    try {
      return BuildOutputs.read(eventsFile);
    } on FormatException {
      return null;
    }
  } on ProcessException {
    return null;
  } finally {
    if (scratch.existsSync()) {
      scratch.deleteSync(recursive: true);
    }
  }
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
