/// Runs `bazel build` with the rules' `flutter_dev_files` aspect and reads what it produced.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/defines.dart';
import 'package:flutter_dev/src/desktop_launch.dart' show ofEndedSessions;
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/repo_name.dart';
import 'package:flutter_dev/src/seed.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart';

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

/// The target whose file says what a build is: `debug` or `release`, and `iphone` for a real one.
String get modeTarget => '$_rules//flutter/private:session_mode';

/// The target that builds the rules' reload compiler, and its description.
String get reloadCompilerTarget => '$_rules//flutter/private:reload_compiler';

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
    required this.tool,
    this.androidAbi,
    this.mayBeIphone = true,
  });

  /// The Bazel client.
  final String executable;

  /// The environment Bazel runs in: this tool's own.
  final Map<String, String> environment;

  /// A directory of the tool's own, for the build event files.
  final String scratch;

  /// This tool's executable: one built again can have other answers than it remembered.
  final String tool;

  /// The workspace directory Bazel runs in.
  final String workspace;

  /// Debug, profile or release.
  final Mode mode;

  /// `--bazel-arg` values.
  final List<String> extraArgs;

  /// Connected Android device ABI passed to debug builds, or null.
  final String? androidAbi;

  /// False when the session is on another device than an iPhone.
  final bool mayBeIphone;

  /// True when the user watches a terminal: Bazel then writes its progress there directly. In
  /// `--machine` mode stdout belongs to the protocol, so Bazel's output goes to stderr.
  final bool terminal;

  /// The arguments that choose the mode, decided once.
  ///
  /// A debug session names no mode where a build without `-c` is a debug build. Bazel throws its
  /// analysis away when the mode changes between two commands: with `-c dbg` here, the next
  /// `bazel test` would configure everything again, and so would the next session.
  late final Future<List<String>> modeArgs = switch (mode) {
    Mode.debug => _debugArgs(),
    Mode.profile => Future.value(<String>['-c', 'opt', profileFlag]),
    Mode.release => Future.value(const <String>['-c', 'opt']),
  };

  /// What an answer of Bazel depends on that this tool remembers for later sessions: the arguments,
  /// `.bazelrc` and this tool.
  List<Object> get setup => <Object>[
    ...extraArgs,
    for (final f in <File>[File(tool), File('$workspace/.bazelrc')])
      if (f.existsSync()) '${f.lastModifiedSync()}',
  ];

  Future<List<String>> _debugArgs() async {
    final abi = <String>[
      if (androidAbi != null) '$androidAbisFlag=$androidAbi',
    ];
    // A mode of the user's own: `--bazel-arg=--compilation_mode=dbg`, to debug native code.
    if (extraArgs.any(RegExp('^(-c|--compilation_mode)').hasMatch)) return abi;
    // An answer that asks for `-c dbg` is remembered while the arguments, the kind of device,
    // `.bazelrc` and this tool are the same: to ask without `-c` before each session would throw the
    // analysis away twice. Stale, it only costs a `-c dbg` that is not needed.
    final mark = File('$scratch/needs_dbg');
    final String key = jsonEncode(<Object>[mayBeIphone, ...abi, ...setup]);
    final List<String> known = mark.existsSync()
        ? utf8.decode(mark.readAsBytesSync(), allowMalformed: true).split('\n')
        : const <String>[];
    final String? reason;
    if (known.length == 2 && known.first == key) {
      reason = known.last;
    } else {
      final List<String> words = await _sessionMode(abi);
      reason = words.isEmpty
          ? 'Bazel left out $modeTarget, which says what a build without -c is'
          : !words.contains('debug')
          ? 'here a build without -c is no debug build'
          : mayBeIphone && words.contains('iphone')
          ? '.bazelrc or a --bazel-arg asks for a real iPhone'
          : null;
      if (reason != null && words.isNotEmpty) {
        mark.writeAsStringSync('$key\n$reason');
      }
    }
    if (reason == null) return abi;
    stderr.writeln('flutter_dev: builds with -c dbg: $reason.');
    return <String>['-c', 'dbg', ...abi];
  }

  /// What a build with [args] is: `debug` or `release`, and `iphone` for a real one.
  ///
  /// A small `bazel build` with the arguments of the real one answers. `bazel cquery` would read the
  /// `test` lines of `.bazelrc` too: it can answer for another build, and drop the analysis.
  Future<List<String>> _sessionMode(List<String> args) async {
    final BuildOutputs out = await build(
      <String>[modeTarget],
      groups: const <String>[],
      withDefault: true,
      mode: args,
    );
    return <String>[
      for (final String f in out.allFiles('default'))
        ...File(out.absolute(f)).readAsLinesSync(),
    ];
  }

  /// Builds [targets] with [aspect] (the `flutter_dev_files` aspect by default), asking for
  /// [groups] (with a `+`, on top of the default outputs, when [withDefault]; no aspect when
  /// [groups] is empty), and returns what the build event file says it produced. Throws a
  /// [BuildFailure] when the build fails. [mode] stands in for [modeArgs].
  ///
  /// With [leftOut], targets that Bazel cannot analyse are no failure: they go there, as
  /// [unanalyzedTargets] gives them, and the same build makes the others.
  Future<BuildOutputs> build(
    List<String> targets, {
    required List<String> groups,
    required bool withDefault,
    String? aspect,
    List<String>? mode,
    Map<String, String>? leftOut,
  }) async {
    final List<String> chosen = mode ?? await modeArgs;
    // In a debug session last: `-c dbg` wins over a `--config` that says otherwise.
    final last = this.mode == Mode.debug;
    // One for each process: a second session of the project builds at the same time.
    final folder = Directory('$scratch/build_events')
      ..createSync(recursive: true);
    for (final FileSystemEntity left in ofEndedSessions(folder, pid)) {
      try {
        left.deleteSync();
      } on FileSystemException {
        // Another session deletes it too.
      }
    }
    final events = File('${folder.path}/$pid.json');
    try {
      final args = <String>[
        'build',
        if (!last) ...chosen,
        if (groups.isNotEmpty) ...<String>[
          '--aspects=${aspect ?? devFilesAspect}',
          '--output_groups=${groups.map((String g) => withDefault ? '+$g' : g).join(',')}',
        ],
        '--build_event_json_file=${events.path}',
        if (leftOut != null) '--keep_going',
        ...extraArgs,
        if (last) ...chosen,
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
      if (code == 0) return BuildOutputs.read(events);
      // 1: a target failed. Any other code is about the whole command.
      if (code == 1 && leftOut != null && events.existsSync()) {
        leftOut.addAll(unanalyzedTargets(events.readAsLinesSync()));
        if (leftOut.isNotEmpty) {
          final outputs = BuildOutputs.read(events);
          if (outputs.failedTargets.isEmpty) return outputs;
        }
      }
      throw BuildFailure(code, targets);
    } finally {
      if (events.existsSync()) events.deleteSync();
    }
  }

  /// Returns `flutter_web_bundle` targets under [scope] via `bazel query`, or an empty list if
  /// the query fails or finds none.
  Future<List<String>> webBundleTargets(String scope) async {
    final List<({String kind, String label})> rows = await _queryLabelKind(
      'kind("^flutter_web_bundle ", $scope)',
    );
    return <String>[for (final r in rows) r.label];
  }

  /// Queries [scope] for launchable Flutter app targets, without helper targets and targets
  /// incompatible with [operatingSystem]. Falls back to `flutter_application` when none is left:
  /// an iOS app on Linux, or only the apps that `flutter_integration_test` makes.
  Future<List<String>> appTargets(
    String scope, {
    String? operatingSystem,
    void Function(String)? log,
  }) async {
    final String os = operatingSystem ?? Platform.operatingSystem;
    final List<String> platformApps = filterQueriedAppTargets(
      await _queryLabelKind(appTargetsQuery(scope)),
      operatingSystem: os,
      log: log,
    );
    if (platformApps.isNotEmpty) return platformApps;
    return filterQueriedAppTargets(
      await _queryLabelKind(flutterApplicationTargetsQuery(scope)),
      operatingSystem: os,
      log: log,
    );
  }

  Future<List<({String kind, String label})>> _queryLabelKind(
    String expr,
  ) async {
    final args = <String>[
      'query',
      '--keep_going',
      expr,
      '--output=label_kind',
    ];
    try {
      final ProcessResult result = await Process.run(
        executable,
        args,
        workingDirectory: workspace,
        environment: environment,
        includeParentEnvironment: false,
      );
      final out = <({String kind, String label})>[];
      for (final String raw in const LineSplitter().convert(
        result.stdout as String,
      )) {
        final String line = raw.trim();
        final List<String> parts = line.split(RegExp(r'\s+'));
        if (parts.length >= 3 && parts[1] == 'rule') {
          final String label = parts.last;
          if (label.startsWith('//') || label.startsWith('@')) {
            out.add((kind: parts.first, label: normalizeLabel(label)));
          }
        } else if (line.startsWith('//') || line.startsWith('@')) {
          out.add((kind: '', label: normalizeLabel(line)));
        }
      }
      return out;
    } on ProcessException {
      return const <({String kind, String label})>[];
    }
  }
}

/// Bazel query selecting launchable platform app targets under [scope].
///
/// `manual` does not leave a target out: most apps have that tag, so that `bazel test //...` does
/// not compile them for release. [filterQueriedAppTargets] drops the targets that a macro makes
/// for itself.
String appTargetsQuery(String scope) =>
    'kind("^(rdf_apk|ios_application|_ios_device_debug_app|macos_application|'
    'flutter_linux_bundle_rule|flutter_windows_bundle_rule|'
    'flutter_web_bundle) ", $scope)';

/// Fallback Bazel query selecting `flutter_application` targets under [scope].
String flutterApplicationTargetsQuery(String scope) =>
    'kind("^_?flutter_application(_rule)? ", $scope)';

/// Filters queried `(kind, label)` targets for `flutter_dev ide --all`.
List<String> filterQueriedAppTargets(
  List<({String kind, String label})> rows, {
  required String operatingSystem,
  void Function(String)? log,
}) {
  final rawLabels = <String>{for (final r in rows) r.label};
  const abiSuffixes = <String>[
    '_arm64_v8a',
    '_armeabi_v7a',
    '_x86_64',
    '_x86',
    '_arm64-v8a',
    '_armeabi-v7a',
  ];
  final selected = <String>[];
  for (final r in rows) {
    final String kind = r.kind;
    final String label = r.label;
    // The app that `flutter_integration_test` builds around a test: `__<name>_app`, `__<name>_ios`.
    if (label.substring(label.lastIndexOf(':') + 1).startsWith('__')) continue;
    if (kind == 'rdf_apk') {
      if (label.endsWith('_seed') ||
          label.endsWith('_base') ||
          label.contains('_split_')) {
        continue;
      }
      final bool isAbiSplit = abiSuffixes.any(
        (String s) =>
            label.endsWith(s) &&
            rawLabels.contains(label.substring(0, label.length - s.length)),
      );
      if (isAbiSplit) continue;
    }
    String? requiredOs;
    if (kind == 'ios_application' ||
        kind == '_ios_device_debug_app' ||
        kind == 'macos_application') {
      requiredOs = 'macos';
    } else if (kind == 'flutter_linux_bundle_rule') {
      requiredOs = 'linux';
    } else if (kind == 'flutter_windows_bundle_rule') {
      requiredOs = 'windows';
    }
    if (requiredOs != null && operatingSystem != requiredOs) {
      log?.call('flutter_dev: skipping $label ($kind requires $requiredOs)');
      continue;
    }
    if (!selected.contains(label)) selected.add(label);
  }
  return selected;
}

/// The top-level targets that Bazel did not analyse, each with the reason in one line of Bazel's
/// words, from the [lines] of a build event file.
///
/// Empty when Bazel did not even know one of the targets.
Map<String, String> unanalyzedTargets(Iterable<String> lines) {
  final reasons = <String, String>{};
  final causes = <String, String?>{};
  for (final line in lines) {
    if (!line.contains('"aborted"')) continue;
    final event = jsonDecode(line) as Map<String, Object?>;
    final aborted = event['aborted'] as Map<String, Object?>?;
    final id = event['id'] as Map<String, Object?>?;
    if (aborted == null || id == null) continue;
    if (id.containsKey('pattern')) return const <String, String>{};
    if (id case {'configuredLabel': {'label': final String label}}) {
      if (aborted['description'] case final String text) {
        reasons[normalizeLabel(label)] = _reasonLine(text);
      }
    }
    // Bazel writes this one twice, and only once with the target that is the cause.
    if (id case {'targetConfigured': {'label': final String label}}) {
      final String target = normalizeLabel(label);
      causes.putIfAbsent(target, () => null);
      for (final Object? child
          in event['children'] as List<Object?>? ?? const <Object?>[]) {
        if (child case {'configuredLabel': {'label': final String cause}}) {
          causes[target] ??= normalizeLabel(cause);
        }
      }
    }
  }
  return <String, String>{
    for (final MapEntry(key: target, value: cause) in causes.entries)
      target: reasons[cause ?? target] ?? "Bazel's message above says why",
  };
}

/// [text] on one line: of a Starlark failure only the message, which follows the traceback.
String _reasonLine(String text) {
  final int message = text.indexOf(RegExp(r'^Error\b', multiLine: true));
  return text
      .substring(message < 0 ? 0 : message)
      .replaceFirst('Error in fail: ', '')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'\.$'), '');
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
    this.versionFile,
    this.main,
    this.isDebug = true,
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
    final versionFile = json['versionFile'] as String?;
    final pubPackagesFile = json['pubPackagesFile'] as String?;
    final pathPackages = json['pathPackages'] as Map<String, Object?>?;
    final webDefines = json['webDefines'] as Map<String, Object?>?;
    return AppInfo(
      label: normalizeLabel(json['label']! as String),
      package: json['package'] as String?,
      isDebug: json['debug'] != false,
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
      versionFile: versionFile == null ? null : outputs.absolute(versionFile),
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

  /// The absolute path of the JSON of the version it compiled with; null when it had none.
  final String? versionFile;

  /// Its entry file, relative to the workspace (`../<repo>/...` in another repository); null from
  /// rules that do not name it.
  final String? main;

  /// Whether the application was built in debug mode. The build decides, or the application (the
  /// `variant` of an Android app).
  final bool isDebug;

  /// True when this record comes from a `flutter_web_bundle` (`flutter_web_app`).
  final bool isWeb;

  /// Template variables (`--web-define`) of a web bundle.
  final Map<String, String> webDefines;

  /// Base URL path (`--base-href`) of a web bundle when set away from `/`; null otherwise.
  final String? baseHref;
}

/// The generated sources below [target], and the generator labels the stock
/// tool regenerates itself.
({List<GeneratedSource> sources, Set<String> stockGenerators}) generatedSources(
  BuildOutputs outputs,
  String target,
) => collectGeneratedSources(outputs, group: generatedGroup, target: target);
