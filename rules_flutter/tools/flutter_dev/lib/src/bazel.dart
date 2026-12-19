/// Runs `bazel build` with the rules' `flutter_dev_files` aspect and reads what it produced.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/build_events.dart';
import 'package:flutter_dev/src/defines.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/repo_name.dart';
import 'package:flutter_dev/src/seed.dart';

/// The rules' repository on the `bazel build` command line: by the canonical name of the
/// repository this tool was built in, so it resolves whatever name the user's workspace gives the
/// rules. Built inside the rules' own workspace that name is empty, and the apparent name is used.
String get _rules =>
    rulesFlutterRepo.isEmpty ? '@rules_flutter' : '@@$rulesFlutterRepo';

/// The aspect that brings the application's files onto disk.
String get devFilesAspect =>
    '$_rules//flutter/internal:dev_files.bzl%flutter_dev_files';

/// The aspect that names the packages below the app's dev dependencies.
String get devPackagesAspect =>
    '$_rules//flutter/internal:dev_files.bzl%flutter_dev_packages';

/// The profile-mode flag of the rules.
String get profileFlag => '--$_rules//flutter:profile';

/// The Android debug ABI narrowing flag of the rules.
String get androidAbisFlag => '--$_rules//flutter:android_abis';

/// The output group with each application's package config and description.
const String stockDevGroup = 'flutter_stock_dev';

/// The output group with the generated Dart sources and their generators.
const String generatedGroup = 'flutter_stock_dev_generated';

/// The output group with a debug application's kernel and its defines file, which the stock
/// compiler starts from.
const String seedGroup = 'flutter_stock_dev_seed';

/// The output group with a debug Android app's seed APK and its matching seed kernel.
const String seedApkGroup = 'flutter_stock_dev_seed_apk';

/// The output group of [devPackagesAspect]: one JSON file per package.
const String devPackagesGroup = 'flutter_stock_dev_packages';

/// A `bazel build` the tool runs.
class Bazel {
  /// A build in [workspace] with [executable].
  Bazel({
    required this.executable,
    required this.workspace,
    required this.mode,
    required this.extraArgs,
    required this.terminal,
    required this.environment,
    required this.scratch,
    this.androidAbi,
  });

  /// The Bazel client.
  final String executable;

  /// The environment Bazel runs in: this tool's own.
  final Map<String, String> environment;

  /// A directory of the tool's own, for the build event file.
  final String scratch;

  /// The workspace directory Bazel runs in.
  final String workspace;

  /// Debug, profile or release.
  final Mode mode;

  /// `--bazel-arg` values.
  final List<String> extraArgs;

  /// Connected Android device ABI passed to debug builds, or null.
  final String? androidAbi;

  /// True when the user watches a terminal: Bazel then writes its progress there directly. In
  /// `--machine` mode stdout belongs to the protocol, so Bazel's output goes to stderr.
  final bool terminal;

  List<String> get _modeArgs => switch (mode) {
    Mode.debug => <String>[
      '-c',
      'dbg',
      if (androidAbi != null) '$androidAbisFlag=$androidAbi',
    ],
    Mode.profile => <String>['-c', 'opt', profileFlag],
    Mode.release => const <String>['-c', 'opt'],
  };

  /// Builds [targets] with [aspect] (the `flutter_dev_files` aspect by default), asking for
  /// [groups] (with a `+`, on top of the default outputs, when [withDefault]; no aspect when
  /// [groups] is empty), and returns what the build event file says it produced. Throws a
  /// [BuildFailure] when the build fails.
  Future<BuildOutputs> build(
    List<String> targets, {
    required List<String> groups,
    required bool withDefault,
    String? aspect,
  }) async {
    Directory(scratch).createSync(recursive: true);
    final events = File('$scratch/build_events.json');
    try {
      final args = <String>[
        'build',
        ..._modeArgs,
        if (groups.isNotEmpty) ...<String>[
          '--aspects=${aspect ?? devFilesAspect}',
          '--output_groups=${groups.map((String g) => withDefault ? '+$g' : g).join(',')}',
        ],
        '--build_event_json_file=${events.path}',
        ...extraArgs,
        '--',
        ...targets,
      ];
      stderr.writeln('flutter_dev: $executable ${args.join(' ')}');
      final int code;
      try {
        if (terminal) {
          final Process p = await Process.start(
            executable,
            args,
            workingDirectory: workspace,
            mode: ProcessStartMode.inheritStdio,
            environment: environment,
            includeParentEnvironment: false,
          );
          code = await p.exitCode;
        } else {
          final Process p = await Process.start(
            executable,
            args,
            workingDirectory: workspace,
            environment: environment,
            includeParentEnvironment: false,
          );
          await Future.wait(<Future<void>>[
            p.stdout.forEach(stderr.add),
            p.stderr.forEach(stderr.add),
          ]);
          code = await p.exitCode;
        }
      } on ProcessException catch (e) {
        throw UsageException(
          'cannot start Bazel (`$executable`): ${e.message}. Pass --bazel=<path> or set BAZEL.',
        );
      }
      if (code != 0) throw BuildFailure(code, targets);
      return BuildOutputs.read(events);
    } finally {
      if (events.existsSync()) events.deleteSync();
    }
  }

  /// Returns `flutter_web_bundle` targets under [scope] via `bazel query`, or an empty list if
  /// the query fails or finds none.
  Future<List<String>> webBundleTargets(String scope) async {
    final args = <String>[
      'query',
      '--keep_going',
      'kind("^flutter_web_bundle ", $scope)',
      '--output=label',
    ];
    try {
      final ProcessResult result = await Process.run(
        executable,
        args,
        workingDirectory: workspace,
        environment: environment,
        includeParentEnvironment: false,
      );
      return <String>[
        for (final String line in const LineSplitter().convert(
          result.stdout as String,
        ))
          if (line.trim().startsWith('//') || line.trim().startsWith('@'))
            normalizeLabel(line.trim()),
      ];
    } on ProcessException {
      return const <String>[];
    }
  }
}

/// A failed `bazel build`.
class BuildFailure implements Exception {
  /// A build of [targets] that exited with [exitCode].
  BuildFailure(this.exitCode, this.targets);

  /// Bazel's exit code.
  final int exitCode;

  /// What was built.
  final List<String> targets;

  @override
  String toString() =>
      'the build of ${targets.join(' ')} failed (bazel exit code $exitCode); see above';
}

/// What the aspect says about the application below a target.
class AppInfo {
  /// An application or web bundle description.
  AppInfo({
    required this.label,
    required this.package,
    required this.flutterVersion,
    required this.packageConfig,
    this.pubPackagesFile,
    this.pathPackages = const <String, String>{},
    this.kernel,
    this.defines,
    this.main,
    this.isWeb = false,
    this.webDefines = const <String, String>{},
    this.baseHref,
  });

  /// Reads the one application or web bundle description among [outputs] of [target].
  factory AppInfo.from(BuildOutputs outputs, String target) {
    final infos = <AppInfo>[
      for (final f in outputs.files(target, stockDevGroup))
        if (f.endsWith('.flutter_stock_dev.json')) AppInfo._read(outputs, f),
    ];
    final labels = <String>{for (final i in infos) i.label};
    if (labels.isEmpty) {
      throw UsageException(
        '$target has no flutter_application or flutter_web_bundle below it, so there is no app to run.',
      );
    }
    if (labels.length > 1) {
      throw UsageException(
        '$target has more than one application or web bundle below it (${labels.join(', ')}); '
        'name a target with one.',
      );
    }
    return infos.first;
  }

  factory AppInfo._read(BuildOutputs outputs, String path) {
    final json = jsonDecode(
      File(outputs.absolute(path)).readAsStringSync(),
    ) as Map<String, Object?>;
    final kernel = json['kernel'] as String?;
    final defines = json['defines'] as List<Object?>?;
    final definesFile = json['definesFile'] as String?;
    final pubPackagesFile = json['pubPackagesFile'] as String?;
    final pathPackages = json['pathPackages'] as Map<String, Object?>?;
    final webDefines = json['webDefines'] as Map<String, Object?>?;
    return AppInfo(
      label: normalizeLabel(json['label']! as String),
      package: json['package'] as String?,
      flutterVersion: json['flutterVersion'] as String?,
      packageConfig: outputs.absolute(json['packageConfig']! as String),
      pubPackagesFile: pubPackagesFile == null
          ? null
          : outputs.absolute(pubPackagesFile),
      pathPackages: pathPackages == null
          ? const <String, String>{}
          : <String, String>{
              for (final MapEntry<String, Object?> e in pathPackages.entries)
                if (e.value is String) e.key: e.value! as String,
            },
      main: json['main'] as String?,
      isWeb: json['web'] == true,
      webDefines: webDefines == null
          ? const <String, String>{}
          : <String, String>{
              for (final MapEntry<String, Object?> e in webDefines.entries)
                e.key: e.value! as String,
            },
      baseHref: json['baseHref'] as String?,
      kernel: kernel == null
          ? null
          : SeedKernel(
              path: outputs.absolute(kernel),
              trackWidgetCreation: json['trackWidgetCreation'] == true,
            ),
      defines: defines == null && definesFile == null
          ? null
          : AppDefines(
              defines: <String>[
                for (final Object? d in defines ?? const <Object?>[])
                  d! as String,
              ],
              definesFile: definesFile == null
                  ? null
                  : outputs.absolute(definesFile),
            ),
    );
  }

  /// The `flutter_application` or `flutter_web_bundle` label.
  final String label;

  /// Its Dart package name.
  final String? package;

  /// The Flutter version of the toolchain that built it.
  final String? flutterVersion;

  /// The absolute path of its package config.
  final String packageConfig;

  /// The absolute path of the JSON-lines file of `pub_packages` entries, or null when unset.
  final String? pubPackagesFile;

  /// Workspace-relative source directories of hub `path:` packages, keyed by package name.
  final Map<String, String> pathPackages;

  /// Its debug kernel; null outside a debug build or on a web bundle.
  final SeedKernel? kernel;

  /// The defines it compiled with; null from rules that do not name them.
  final AppDefines? defines;

  /// Its entry file, relative to the workspace (`../<repo>/...` in another repository); null from
  /// rules that do not name it.
  final String? main;

  /// True when this record comes from a `flutter_web_bundle` (`flutter_web_app`).
  final bool isWeb;

  /// Template variables (`--web-define`) of a web bundle.
  final Map<String, String> webDefines;

  /// Base URL path (`--base-href`) of a web bundle when set away from `/`; null otherwise.
  final String? baseHref;
}

/// A generated Dart source the app compiles.
class GeneratedSource {
  /// A generated source at [path], generated by [generator].
  GeneratedSource({
    required this.path,
    required this.generator,
    required this.output,
    this.packageName,
    this.packageRoot,
  });

  /// Its path in the workspace or external root (`external/<repo>/...`), where the stock tool and
  /// the IDE look for it.
  final String path;

  /// The label of the target that generates it.
  final String generator;

  /// The output path (relative to the execution root) the aspect reached it at.
  final String output;

  /// The owning Dart package's name when recorded by the aspect (for external packages).
  final String? packageName;

  /// The owning Dart package's root (`external/<repo>/...`) when recorded by the aspect.
  final String? packageRoot;

  /// Whether this generated source belongs to an external repository.
  bool get isExternal => path.startsWith('external/');
}

/// The generated sources below [target], and the generator labels the stock tool regenerates itself.
({List<GeneratedSource> sources, Set<String> stockGenerators}) generatedSources(
  BuildOutputs outputs,
  String target,
) {
  final List<String> files = outputs.files(target, generatedGroup);
  final owners = <String, String>{};
  final packages = <String, ({String name, String root})>{};
  final stock = <String>{};
  for (final String f in files.where(
    (String f) => f.endsWith('.flutter_stock_dev_generated.json'),
  )) {
    final json = jsonDecode(
      File(outputs.absolute(f)).readAsStringSync(),
    ) as Map<String, Object?>;
    final sources = json['sources'] as Map<String, Object?>?;
    if (sources != null) {
      sources.forEach(
        (String path, Object? owner) =>
            owners[_normalizeGeneratedPath(path)] = normalizeLabel(
              owner! as String,
            ),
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
  final result = <GeneratedSource>[];
  for (final String f in files.where((String f) => f.endsWith('.dart'))) {
    final String path = workspacePath(f);
    final String? owner = owners[path];
    if (owner == null || result.any((GeneratedSource s) => s.path == path)) {
      continue;
    }
    final ({String name, String root})? pkg = packages[path];
    result.add(
      GeneratedSource(
        path: path,
        generator: owner,
        output: f,
        packageName: pkg?.name,
        packageRoot: pkg?.root,
      ),
    );
  }
  return (sources: result, stockGenerators: stock);
}

String _normalizeGeneratedPath(String path) =>
    path.startsWith('../') ? 'external/${path.substring(3)}' : path;

String _stripTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

/// The workspace path of an output path: `bazel-out/<configuration>/bin/<path>`.
String workspacePath(String output) {
  final List<String> parts = output.split('/');
  if (parts.length > 3 && parts[0] == 'bazel-out' && parts[2] == 'bin') {
    return parts.sublist(3).join('/');
  }
  return output;
}
