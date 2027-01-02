/// `flutter_dev`: Bazel builds the app, the stock `flutter` tool does everything after that.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/android_abi.dart';
import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/defines.dart';
import 'package:flutter_dev/src/desktop_launch.dart';
import 'package:flutter_dev/src/entry.dart';
import 'package:flutter_dev/src/ide.dart';
import 'package:flutter_dev/src/ios_app.dart';
import 'package:flutter_dev/src/jsonc.dart';
import 'package:flutter_dev/src/kernel_seed.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/project_files.dart';
import 'package:flutter_dev/src/reload_compiler.dart';
import 'package:flutter_dev/src/seed.dart';
import 'package:flutter_dev/src/session.dart';
import 'package:flutter_dev/src/stock_tool.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_ide/rules_dart_ide.dart'
    hide
        IdeUsageException,
        idePackageConfig,
        linkExternalPackages,
        linkGeneratedSources,
        packageGraph,
        pubHubOf,
        resolvePathPackageRoots;

export 'src/options.dart' show Options, UsageException, usage;

/// Runs the tool; returns the exit code.
///
/// [self] is this tool's executable, [environment] its environment, [input] and [output] the
/// `--machine` client's streams, and [error] its diagnostic stream; all default to this process's.
Future<int> flutterDev(
  List<String> argv, {
  String? self,
  Map<String, String>? environment,
  Stream<List<int>>? input,
  IOSink? output,
  StringSink? error,
}) async {
  self ??= Platform.resolvedExecutable;
  environment ??= Platform.environment;
  final StringSink err = error ?? stderr;
  try {
    final options = Options.parse(<String>[...shimFlags(self), ...argv]);
    final String? command = options.command;
    if (command == 'run' || command == 'attach' || command == 'ide') {
      return await _session(options, self, environment, input, output, err);
    }
    // As an IDE's SDK shim, every other command is the stock tool's.
    if (shimRoot(self) != null) {
      final tool = StockTool.find(self: self, environment: environment);
      final Process p = await Process.start(
        tool.executable,
        argv,
        mode: ProcessStartMode.inheritStdio,
        environment: environment,
        includeParentEnvironment: false,
      );
      return await p.exitCode;
    }
    if (command == null ||
        command == 'help' ||
        argv.contains('--help') ||
        argv.contains('-h')) {
      stdout.write(usage);
      return command == null && argv.isEmpty ? 64 : 0;
    }
    throw UsageException(
      'unknown command `$command`; flutter_dev runs `run`, `attach` and `ide`.\n\n$usage',
    );
  } on UsageException catch (e) {
    err.writeln('flutter_dev: $e');
    return 64;
  } on BuildFailure catch (e) {
    err.writeln('flutter_dev: $e');
    return e.exitCode;
  }
}

Future<int> _session(
  Options options,
  String self,
  Map<String, String> environment,
  Stream<List<int>>? input,
  IOSink? output,
  StringSink err,
) async {
  final String projectDir =
      environment['BUILD_WORKING_DIRECTORY'] ?? Directory.current.path;
  if (!File('$projectDir/pubspec.yaml').existsSync()) {
    throw UsageException(
      '$projectDir has no pubspec.yaml: run flutter_dev in the Flutter project directory.',
    );
  }
  final String workspace =
      environment['BUILD_WORKSPACE_DIRECTORY'] ?? _findWorkspace(projectDir);
  if (options.command == 'ide') {
    return await _ideSession(
      options,
      self,
      projectDir,
      workspace,
      environment,
      err,
    );
  }
  if (options.allTargets) {
    throw UsageException('--all is only supported with `flutter_dev ide`.');
  }
  if (options.targets.isEmpty) {
    throw UsageException(
      'name the app to build with --bazel-target=<label>, for example --bazel-target=//:app',
    );
  }
  if (options.targets.length > 1) {
    throw UsageException(
      'flutter_dev ${options.command} takes one --bazel-target, got: ${options.targets.join(', ')}. '
      'Use `flutter_dev ide` for multiple targets.',
    );
  }
  final String target = options.targets.single;
  // Fail immediately before invoking Bazel if no stock Flutter candidate exists anywhere.
  if (!hasAnyStockFlutterCandidate(
    flag: options.flutter,
    self: self,
    environment: environment,
  )) {
    throw UsageException(
      'cannot find the stock `flutter` tool. Fetch the pinned SDK with:\n'
      '  $fetchFlutterCommand\n'
      'Or install Flutter, put it on PATH, set FLUTTER_ROOT, or pass --bazel-flutter=<path>.',
    );
  }
  final String? androidAbi =
      options.command == 'run' &&
          options.mode == Mode.debug &&
          !options.web &&
          !hasAndroidAbisBazelArg(options.bazelArgs)
      ? await detectAndroidDeviceAbi(
          deviceId: options.deviceId,
          environment: environment,
        )
      : null;
  final bazel = Bazel(
    executable: options.bazel ?? environment['BAZEL'] ?? 'bazel',
    workspace: workspace,
    mode: options.mode,
    extraArgs: options.bazelArgs,
    terminal: !options.machine && stderr.hasTerminal,
    environment: environment,
    scratch: '$projectDir/$toolDir',
    tool: self,
    androidAbi: androidAbi,
    mayBeIphone:
        androidAbi == null &&
        !options.web &&
        !const <String>{
          'linux',
          'macos',
          'windows',
        }.contains(options.deviceId),
  );

  // 1. Build: the app (not on the web, where the stock tool compiles), the aspect's files, and the
  // generators of the generated sources in the top-level configuration, where a later
  // `bazel build <generator>` writes them.
  final state = State.load(projectDir);
  final List<String> known = state.generators[target] ?? const <String>[];
  const groups = <String>[stockDevGroup, generatedGroup];
  final bool wantsSeedApk =
      options.command == 'run' &&
      options.mode == Mode.debug &&
      !options.web &&
      !options.hasOption('--initialize-from-dill');
  final buildGroups = wantsSeedApk
      ? <String>[...groups, seedGroup, seedApkGroup]
      : <String>[...groups, seedGroup];
  // A file older than this is what the build compiled (see `writeSeed`).
  final DateTime buildStart = markBuildStart('$projectDir/$toolDir');
  bool buildWithDefault = !options.web;
  BuildOutputs out;
  if (options.web) {
    out = await bazel.build(
      <String>[target],
      groups: groups,
      withDefault: false,
    );
  } else if (wantsSeedApk && state.seedApkTargets.contains(target)) {
    buildWithDefault = false;
    out = await bazel.build(
      <String>[target, ...known],
      groups: buildGroups,
      withDefault: false,
    );
    if (_seedApkFile(out, target) == null &&
        out.files(target, 'default').isEmpty) {
      state.seedApkTargets.remove(target);
      buildWithDefault = true;
      out = await bazel.build(
        <String>[target, ...known],
        groups: <String>[...groups, seedGroup],
        withDefault: true,
      );
    }
  } else {
    out = await bazel.build(
      <String>[target, ...known],
      groups: buildGroups,
      withDefault: true,
    );
    if (wantsSeedApk && _seedApkFile(out, target) != null) {
      state.seedApkTargets.add(target);
    }
  }
  final app = AppInfo.from(out, target);
  if (app.isWeb && options.command == 'run' && !options.web) {
    throw UsageException(
      '${app.label} is a web app; pass a web device such as -d chrome or -d web-server.',
    );
  }
  // On the web the stock tool compiles the app itself.
  if (options.mode == Mode.debug && !options.web && !app.isDebug) {
    err.writeln(
      'flutter_dev: warning: ${app.label} is not a debug build, so hot reload, hot restart and the '
      'debugger do not work. A -c in --bazel-arg or the `variant` of an Android app decides that.',
    );
  }
  final stockArgs = StockArgs.parse(options.commandArgs);
  Map<String, String>? appEnvironment;
  String? appFlavor;
  if (options.command != 'ide') {
    appEnvironment = _environment(app);
    appFlavor = appFlavorOf(appEnvironment);
    validateFlavor(
      appFlavor: appFlavor,
      givenFlavor: stockArgs.flavor,
      label: app.label,
    );
  }
  if (!app.isWeb && options.command == 'run' && options.web) {
    final List<String> webTargets = await bazel.webBundleTargets(
      _queryScope(workspace, projectDir),
    );
    if (webTargets.isNotEmpty) {
      err.writeln(
        'flutter_dev: warning: $target is not a web app, so the settings of '
        '${webTargets.join(', ')} (web_defines, base_href, defines, main) are not used; '
        'pass --bazel-target=${webTargets.first} to run the web app.',
      );
    }
  }
  final tool = StockTool.find(
    flag: options.flutter,
    self: self,
    environment: environment,
    wantedVersion: app.flutterVersion,
    allowMismatch: options.allowVersionMismatch,
  );
  tool.checkVersion(
    app.flutterVersion,
    allowMismatch: options.allowVersionMismatch,
  );
  err.writeln(
    'flutter_dev: using Flutter ${tool.version ?? 'unknown'} '
    '(${tool.source.label}: ${tool.root})',
  );

  final ({Map<String, Object?> bazelConfig, Map<String, Object?> stockConfig})
  projectFiles = await _writeProjectFiles(
    bazel: bazel,
    state: state,
    apps: <AppInfo>[app],
    targets: <String>[target],
    out: out,
    projectDir: projectDir,
    workspace: workspace,
    tool: tool,
    err: err,
    topOutputs: out,
    allKnown: known.toSet(),
    buildWithDefault: buildWithDefault,
  );
  final Map<String, Object?> bazelConfig = projectFiles.bazelConfig;
  final Map<String, Object?> config = projectFiles.stockConfig;

  // The file the app starts from, for the stock tool's `--target`: it compiles `lib/main.dart`
  // otherwise, at its first compile on the web and at every hot restart elsewhere.
  final String? entry = entryPoint(
    main: app.main,
    label: app.label,
    workspace: workspace,
    projectDir: projectDir,
    given: targetOption(options.commandArgs),
  );

  // 3. Hand over: with the app's own defines, the stock compiler starting from the kernel Bazel
  // built when it can.
  final List<String> defines = appEnvironment == null
      ? const <String>[]
      : _defineArgs(appEnvironment, stockArgs);
  final isAttach = options.command == 'attach';
  final List<String> commandArgs = isAttach && stockArgs.flavor != null
      ? stripFlavorArgs(options.commandArgs)
      : options.commandArgs;
  final flavorArgs = !isAttach && appFlavor != null && stockArgs.flavor == null
      ? <String>['--flavor', appFlavor]
      : const <String>[];
  if (isAttach && appFlavor != null) {
    err.writeln(
      'flutter_dev: ${app.label} has flavor "$appFlavor", but stock `flutter attach` '
      'does not accept `--flavor`; `appFlavor` after hot reload/restart follows '
      '`default-flavor` in pubspec.yaml if set.',
    );
  }
  final String? seedApkRel = wantsSeedApk ? _seedApkFile(out, target) : null;
  final String? seedKernelRel = wantsSeedApk
      ? _seedKernelFile(out, target)
      : null;
  final stockCheckArgs = <String>[
    ...defines,
    ...flavorArgs,
    ...commandArgs,
  ];
  String? seed;
  var seededLaunch = false;
  final args = <String>[...options.globalArgs, options.command!];
  if (seedApkRel != null && seedKernelRel != null) {
    final SeedKernel? kernel = app.kernel;
    if (kernel != null && appEnvironment != null) {
      final String? mismatch = seedMismatch(
        stockCheckArgs,
        trackWidgetCreation: kernel.trackWidgetCreation,
        environment: appEnvironment,
      );
      if (mismatch != null) {
        stderr.writeln(
          'flutter_dev: the stock tool compiles the whole app, not from the kernel Bazel built: '
          '$mismatch.',
        );
      } else {
        seed = out.absolute(seedKernelRel);
        seededLaunch = true;
      }
    }
    if (!options.hasOption('--pub') && !options.hasOption('--no-pub')) {
      args.add('--no-pub');
    }
    final String apkPath = seededLaunch || out.files(target, 'default').isEmpty
        ? out.absolute(seedApkRel)
        : _appBinary(out, target);
    if (seededLaunch) {
      stderr.writeln(
        'flutter_dev: the Android app launches from the seed at $apkPath, '
        'without a post-launch hot restart',
      );
    }
    args.addAll(<String>['--use-application-binary', apkPath]);
  } else {
    seed = _seed(
      options,
      app,
      stockCheckArgs,
      appEnvironment,
      bazelConfig,
      config,
      projectDir,
      buildStart,
    );
    if (options.command == 'run') {
      if (!options.hasOption('--pub') && !options.hasOption('--no-pub')) {
        args.add('--no-pub');
      }
      if (!options.web) {
        final ({String binary, bool seeded}) handed = _handedOver(
          _appBinary(out, target),
          projectDir,
          target,
          options.deviceId,
          seed: seed,
        );
        seededLaunch = handed.seeded;
        args.addAll(<String>['--use-application-binary', handed.binary]);
      }
    }
  }
  if (entry != null && targetOption(commandArgs) == null) {
    args.addAll(<String>['--target', entry]);
  }
  args.addAll(flavorArgs);
  if (options.command == 'run' && options.web && app.isWeb) {
    final String? baseHref = app.baseHref;
    if (baseHref != null &&
        baseHref.isNotEmpty &&
        baseHref != '/' &&
        !options.hasOption('--base-href')) {
      args.add('--base-href=$baseHref');
    }
  }
  if (seed != null) args.add('--initialize-from-dill=$seed');
  final ReloadStarter? starter = options.reloadCompiler == ReloadCompiler.rules
      ? await _reloadStarter(
          options,
          bazel,
          tool,
          projectDir,
          environment,
          err,
          debugApp: app.isDebug,
        )
      : null;
  if (starter != null) args.addAll(<String>[starterOption, starter.path]);
  final bool hot = options.mode == Mode.debug && !options.noHot && !options.web;
  bool restart = hot && options.autoRestart && !seededLaunch;
  // The last thing before the stock tool starts: the edit that came after Bazel read the file, while
  // it built the app or the compiler. The stock tool compiles it as a part of the running app, and
  // only a restart brings it there.
  final String? edited = hot && options.command == 'run' && !restart
      ? sourceSince(
          buildStart,
          config: config,
          workspace: workspace,
          entry: entry == null ? null : p.join(projectDir, entry),
        )
      : null;
  if (edited != null) {
    restart = options.autoRestart && (options.machine || !Platform.isWindows);
    err.writeln(
      'flutter_dev: $edited changed after the build began: '
      '${restart ? 'one hot restart follows the launch' : 'hot restart to see it'}.',
    );
  }
  String? pidFile;
  if (!options.machine && restart && !Platform.isWindows) {
    pidFile = _option(commandArgs, '--pid-file');
    if (pidFile == null) {
      pidFile = '$projectDir/$toolDir/flutter.pid';
      args.addAll(<String>['--pid-file', pidFile]);
    }
    final f = File(pidFile);
    if (f.existsSync()) f.deleteSync();
  }
  args.addAll(defines);
  final String? versionFile = app.versionFile;
  if (versionFile != null) {
    if (isAttach ? options.mode == Mode.debug : options.webReleaseCompiler) {
      warnPubspecVersion(
        versionFile,
        File('$projectDir/pubspec.yaml').readAsStringSync(),
        err,
        attach: isAttach,
      );
    } else if (!isAttach) {
      args.addAll(appVersionArgs(versionFile, stderr));
    }
  }
  if (options.command == 'run' && options.web && app.isWeb) {
    args.addAll(appWebDefineArgs(app.webDefines, stockArgs));
  }
  args.addAll(commandArgs);
  final int code = await (options.machine
      ? runMachine(
          tool.executable,
          args,
          workingDirectory: projectDir,
          restart: restart,
          environment: environment,
          input: input,
          output: output,
        )
      : runTerminal(
          tool.executable,
          args,
          workingDirectory: projectDir,
          pidFile: pidFile,
          restart: restart,
          environment: environment,
        ));
  await removeDesktopLaunch(projectDir);
  final bool started = starter?.started ?? false;
  starter?.remove();
  if (started && code != 0) {
    err.writeln(
      'flutter_dev: the session ended with exit code $code. It compiled with the reload compiler '
      'of the rules: if the stock tool says above that the Dart compiler exited unexpectedly, run '
      'it again with --bazel-reload-compiler=stock.',
    );
  }
  return code;
}

/// Writes [text] to [file] if the disk takes it.
void _remember(File file, String text) {
  try {
    file.writeAsStringSync(text);
  } on FileSystemException {
    // A full disk may be why the build failed; the next session tries again.
  }
}

/// The starter of the rules' reload compiler, which Bazel builds here, or null when the session
/// uses the stock compile server.
///
/// It is the default, so a session that cannot have it is as one without it: a line says why only
/// when the command line asked for it or when something failed. Nothing that fails here ends the
/// session, whose app is built.
Future<ReloadStarter?> _reloadStarter(
  Options options,
  Bazel bazel,
  StockTool tool,
  String projectDir,
  Map<String, String> environment,
  StringSink err, {
  required bool debugApp,
}) async {
  final asked = options.givenReloadCompiler != null;
  ReloadStarter? starter;
  StockReason? reason;
  try {
    final String? dartVersion = stockDartVersion(tool.root);
    final String? why = sessionReason(options, dartVersion, debugApp: debugApp);
    if (why != null) {
      reason = (why: why, failure: null);
    } else {
      final failed = File('$projectDir/$toolDir/reload_compiler_failed');
      final String attempt = attemptKey(
        dartVersion!,
        bazel.setup,
        environment,
      );
      if (!asked &&
          failed.existsSync() &&
          failed.readAsStringSync() == attempt) {
        err.writeln(
          'flutter_dev: the stock compile server is used: the one of the rules did not build or run '
          'in an earlier session. --bazel-reload-compiler=rules tries it again.',
        );
        return null;
      }
      (:starter, :reason) = await _builtStarter(
        dartVersion,
        bazel,
        tool,
        '$projectDir/$toolDir',
        environment,
        err,
        quiet: !asked,
      );
      if (reason?.failure == Failure.lasting) {
        _remember(failed, attempt);
      } else if (starter != null && failed.existsSync()) {
        failed.deleteSync();
      }
    }
  } on Exception catch (e) {
    // A file that is not there, not readable or not as expected.
    starter = null;
    reason = (
      why: 'the one of the rules is not usable: ${'$e'.split('\n').first}',
      failure: Failure.passing,
    );
  }
  if (reason != null && (asked || reason.failure != null)) {
    err.writeln(
      'flutter_dev: the stock compile server is used: ${reason.why}.'
      '${asked ? '' : ' --bazel-reload-compiler=stock does not try the other one.'}',
    );
  }
  return starter;
}

/// Builds the compiler for [dartVersion] and writes its starter into [dir]; the reason when there is
/// none.
Future<({ReloadStarter? starter, StockReason? reason})> _builtStarter(
  String dartVersion,
  Bazel bazel,
  StockTool tool,
  String dir,
  Map<String, String> environment,
  StringSink err, {
  required bool quiet,
}) async {
  if (!ReloadStarter.isBuilt(dir, dartVersion)) {
    err.writeln(
      'flutter_dev: the first session with Dart $dartVersion builds the reload compiler of the '
      'rules: Bazel fetches its sources and compiles them, which may take some minutes. '
      '--bazel-reload-compiler=stock starts without it.',
    );
  }
  final leftOut = <String, String>{};
  final BuildOutputs out;
  try {
    // A build of its own, after the app's: one that fails costs the session only the compiler.
    out = await bazel.build(
      <String>[reloadCompilerTarget],
      groups: const <String>[],
      withDefault: true,
      leftOut: leftOut,
    );
  } on BuildFailure catch (e) {
    return (
      starter: null,
      reason: (
        why: 'the one of the rules did not build, see above',
        failure: e.exitCode == 1 ? Failure.lasting : Failure.passing,
      ),
    );
  }
  if (leftOut.isNotEmpty) {
    return (
      starter: null,
      reason: (
        why:
            'Bazel could not fetch or analyze the one of the rules: ${leftOut.values.first}',
        failure: Failure.lasting,
      ),
    );
  }
  final ReloadCompilerInfo? info = ReloadCompilerInfo.from(out);
  final ({ReloadStarter? starter, StockReason? reason}) written =
      await ReloadStarter.write(
        info: info,
        flutterRoot: tool.root,
        toolDir: dir,
        environment: environment,
        quiet: quiet,
      );
  if (written.starter != null) {
    err.writeln(
      'flutter_dev: hot reload compiles with the reload compiler of the rules (${info?.path}).',
    );
  }
  return written;
}

/// The environment [app] compiled with (`AppDefines.environment`), or null when it cannot be read.
Map<String, String>? _environment(AppInfo app) {
  try {
    return app.defines?.environment() ?? const <String, String>{};
  } on FileSystemException catch (e) {
    stderr.writeln(
      "flutter_dev: the stock tool does not get the app's defines: $e.",
    );
    return null;
  }
}

/// The `--dart-define`s that give the stock tool the app's [environment] (`appDefineArgs`).
List<String> _defineArgs(Map<String, String> environment, StockArgs given) {
  if (given.definesFromFile &&
      environment.keys.any((String k) => !stockToolDefines.contains(k))) {
    stderr.writeln(
      "flutter_dev: with --dart-define-from-file the stock tool does not get the app's own "
      'defines; put them in that file, or pass them as --dart-define.',
    );
  }
  return appDefineArgs(environment, given);
}

/// The seed of the stock compiler (`--initialize-from-dill`), written from the debug kernel of
/// [app]; null when there is none to start from, or the stock tool would not compile the kernel's
/// libraries as they are (it then compiles the whole program, and the reason is printed).
String? _seed(
  Options options,
  AppInfo app,
  List<String> stockArgs,
  Map<String, String>? environment,
  Map<String, Object?> bazelConfig,
  Map<String, Object?> stockConfig,
  String projectDir,
  DateTime buildStart,
) {
  final SeedKernel? kernel = app.kernel;
  if (kernel == null ||
      environment == null ||
      options.web ||
      options.mode != Mode.debug ||
      options.hasOption('--initialize-from-dill')) {
    return null;
  }
  try {
    final String? mismatch = seedMismatch(
      stockArgs,
      trackWidgetCreation: kernel.trackWidgetCreation,
      environment: environment,
    );
    if (mismatch != null) {
      stderr.writeln(
        'flutter_dev: the stock tool compiles the whole app, not from the kernel Bazel built: '
        '$mismatch.',
      );
      return null;
    }
    final clock = Stopwatch()..start();
    final ({String path, SeedStats? stats}) seed = writeSeed(
      kernel: kernel,
      dir: '$projectDir/$toolDir',
      bazelConfig: bazelConfig,
      stockConfig: stockConfig,
      buildStart: buildStart,
    );
    final SeedStats? stats = seed.stats;
    stderr.writeln(
      stats == null
          ? 'flutter_dev: the stock tool starts from the kernel Bazel built (${seed.path}).'
          : 'flutter_dev: the stock tool starts from the kernel Bazel built (${seed.path}: '
                '${stats.sources} sources, written in ${clock.elapsedMilliseconds} ms).',
    );
    return seed.path;
  } on KernelFormatException catch (e) {
    stderr.writeln('flutter_dev: the stock tool compiles the whole app: $e.');
  } on FileSystemException catch (e) {
    stderr.writeln('flutter_dev: the stock tool compiles the whole app: $e.');
  }
  return null;
}

/// The package config entries of the dev dependencies the app's config lacks: from the last run
/// when they are the same and still on disk, otherwise built (their packages only, nothing
/// compiled) from the hub the app's `flutter` comes from. A dev dependency that cannot be built
/// costs a warning, not the session.
Future<List<Map<String, Object?>>> _devPackages(
  Bazel bazel,
  State state,
  String target,
  Map<String, Object?> bazelConfig,
  List<String> devDependencies,
  BuildOutputs out,
) async {
  final have = <Object?>{
    for (final p in (bazelConfig['packages']! as List<Object?>))
      (p! as Map<String, Object?>)['name'],
  };
  final missing = <String>[
    for (final n in devDependencies)
      if (!have.contains(n)) n,
  ];
  if (missing.isEmpty) return const <Map<String, Object?>>[];
  final cached = state.devPackages[target] as Map<String, Object?>?;
  if (cached != null &&
      (cached['names'] as List<Object?>?)?.join(',') == missing.join(',')) {
    final packages = <Map<String, Object?>>[
      for (final Object? p
          in (cached['packages'] as List<Object?>?) ?? const <Object?>[])
        (p! as Map<String, Object?>).cast<String, Object?>(),
    ];
    if (packages.every((Map<String, Object?> p) => _onDisk(p, out))) {
      return packages;
    }
  }
  final String? hub = pubHubOf(bazelConfig);
  if (hub == null) {
    stderr.writeln(
      'flutter_dev: the app takes `flutter` from no pub hub, so its dev_dependencies '
      '(${missing.join(', ')}) are not in the package config.',
    );
    return const <Map<String, Object?>>[];
  }
  try {
    final BuildOutputs built = await bazel.build(
      <String>[for (final n in missing) '@@$hub//:$n'],
      groups: const <String>[devPackagesGroup],
      withDefault: false,
      aspect: devPackagesAspect,
    );
    final List<Map<String, Object?>> packages = devPackageEntries(built);
    state.devPackages[target] = <String, Object?>{
      'names': missing,
      'packages': packages,
    };
    return packages;
  } on BuildFailure catch (e) {
    stderr.writeln(
      'flutter_dev: the dev_dependencies are not in the package config: $e',
    );
    return const <Map<String, Object?>>[];
  }
}

bool _onDisk(Map<String, Object?> entry, BuildOutputs out) {
  const scheme = 'org-dartlang-app:///';
  final root = entry['rootUri'] as String?;
  if (root == null || !root.startsWith(scheme)) return false;
  final String rel = root.substring(scheme.length);
  return Directory(
    rel.startsWith('external/')
        ? '${out.outputBase}/$rel'
        : '${out.execRoot}/$rel',
  ).existsSync();
}

Future<int> _ideSession(
  Options options,
  String self,
  String projectDir,
  String workspace,
  Map<String, String> environment,
  StringSink err,
) async {
  if (options.allTargets && options.targets.isNotEmpty) {
    throw UsageException('pass either --bazel-target or --all, not both.');
  }
  if (!options.allTargets && options.targets.isEmpty) {
    throw UsageException(
      'name one or more targets with --bazel-target=<label>, or pass --all.',
    );
  }
  if (!hasAnyStockFlutterCandidate(
    flag: options.flutter,
    self: self,
    environment: environment,
  )) {
    throw UsageException(
      'cannot find the stock `flutter` tool. Fetch the pinned SDK with:\n'
      '  $fetchFlutterCommand\n'
      'Or install Flutter, put it on PATH, set FLUTTER_ROOT, or pass --bazel-flutter=<path>.',
    );
  }
  final bazel = Bazel(
    executable: options.bazel ?? environment['BAZEL'] ?? 'bazel',
    workspace: workspace,
    mode: options.mode,
    extraArgs: options.bazelArgs,
    terminal: !options.machine && stderr.hasTerminal,
    environment: environment,
    scratch: '$projectDir/$toolDir',
    tool: self,
  );
  List<String> targets;
  if (options.allTargets) {
    final String scope = _queryScope(workspace, projectDir);
    targets = await bazel.appTargets(scope, log: err.writeln);
    if (targets.isEmpty) {
      throw UsageException(
        'no Flutter app targets found under $scope; pass --bazel-target=<label>.',
      );
    }
  } else {
    targets = options.targets;
  }
  final state = State.load(projectDir);
  List<String> knownOf(List<String> apps) =>
      <String>{for (final String t in apps) ...?state.generators[t]}.toList()
        ..sort();
  final wanted = <String>[...targets, ...knownOf(targets)];
  final leftOut = <String, String>{};
  final BuildOutputs out = await bazel.build(
    wanted,
    groups: const <String>[stockDevGroup, generatedGroup],
    withDefault: false,
    leftOut: options.allTargets ? leftOut : null,
  );
  for (final target in targets) {
    if (leftOut[target] case final String reason) {
      err.writeln(
        'flutter_dev: left out $target: $reason. To see it alone: '
        'flutter_dev ide --bazel-target=$target',
      );
    }
  }
  targets = <String>[
    for (final target in targets)
      if (!leftOut.containsKey(target)) target,
  ];
  final List<String> known = knownOf(targets);
  if (targets.isEmpty || known.any(leftOut.containsKey)) {
    throw BuildFailure(1, wanted);
  }
  final apps = <AppInfo>[for (final String t in targets) AppInfo.from(out, t)];
  final String? wantedVersion = apps
      .map((AppInfo a) => a.flutterVersion)
      .firstWhere((String? v) => v != null, orElse: () => null);
  final tool = StockTool.find(
    flag: options.flutter,
    self: self,
    environment: environment,
    wantedVersion: wantedVersion,
    allowMismatch: options.allowVersionMismatch,
  );
  for (final app in apps) {
    tool.checkVersion(
      app.flutterVersion,
      allowMismatch: options.allowVersionMismatch,
    );
  }
  err.writeln(
    'flutter_dev: using Flutter ${tool.version ?? 'unknown'} '
    '(${tool.source.label}: ${tool.root})',
  );
  await _writeProjectFiles(
    bazel: bazel,
    state: state,
    apps: apps,
    targets: targets,
    out: out,
    projectDir: projectDir,
    workspace: workspace,
    tool: tool,
    err: err,
    topOutputs: out,
    allKnown: known.toSet(),
    buildWithDefault: false,
  );
  final specs = <IdeLaunchTarget>[];
  for (var i = 0; i < targets.length; i++) {
    final String t = targets[i];
    final AppInfo app = apps[i];
    final String? entry = entryPoint(
      main: app.main,
      label: app.label,
      workspace: workspace,
      projectDir: projectDir,
      given: null,
    );
    final Map<String, String>? appEnv = _environment(app);
    final String? flavor = appEnv == null ? null : appFlavorOf(appEnv);
    specs.add(
      IdeLaunchTarget(
        target: t,
        program: entry ?? 'lib/main.dart',
        flags: options.ownFlagsFor(t),
        flavor: flavor,
      ),
    );
  }
  return _ide(options, self, projectDir, specs, tool, state, err);
}

Future<({Map<String, Object?> bazelConfig, Map<String, Object?> stockConfig})>
_writeProjectFiles({
  required Bazel bazel,
  required State state,
  required List<AppInfo> apps,
  required List<String> targets,
  required BuildOutputs out,
  required String projectDir,
  required String workspace,
  required StockTool tool,
  required StringSink err,
  BuildOutputs? topOutputs,
  Set<String>? allKnown,
  bool buildWithDefault = true,
}) async {
  final allSources = <GeneratedSource>[];
  final seenSourcePaths = <String>{};
  final allStockGenerators = <String>{};
  final mergedPathPackages = <String, String>{};
  var mergedConfig = jsonDecode(
    File(apps.first.packageConfig).readAsStringSync(),
  ) as Map<String, Object?>;

  for (var i = 0; i < targets.length; i++) {
    final String t = targets[i];
    final AppInfo app = apps[i];
    if (i > 0) {
      final extraConfig = jsonDecode(
        File(app.packageConfig).readAsStringSync(),
      ) as Map<String, Object?>;
      mergedConfig = withPackages(
        mergedConfig,
        <Map<String, Object?>>[
          for (final p in (extraConfig['packages']! as List<Object?>))
            (p! as Map<String, Object?>),
        ],
      );
    }
    mergedConfig = withPackages(
      mergedConfig,
      pubPackageEntries(app.pubPackagesFile),
    );
    for (final MapEntry<String, String> e in app.pathPackages.entries) {
      mergedPathPackages.putIfAbsent(e.key, () => e.value);
    }
    final ({List<GeneratedSource> sources, Set<String> stockGenerators})
    generated = generatedSources(out, t);
    allStockGenerators.addAll(generated.stockGenerators);
    for (final GeneratedSource s in generated.sources) {
      if (seenSourcePaths.add(s.path)) allSources.add(s);
    }
  }

  final List<String> devDependencies = pubspecDevDependencies(
    File('$projectDir/pubspec.yaml').readAsStringSync(),
  );
  mergedConfig = withPackages(
    mergedConfig,
    await _devPackages(
      bazel,
      state,
      targets.first,
      mergedConfig,
      devDependencies,
      out,
    ),
  );

  final bool ownL10n = File('$projectDir/l10n.yaml').existsSync();
  final skip = ownL10n ? allStockGenerators : const <String>{};
  for (var i = 0; i < targets.length; i++) {
    final ({List<GeneratedSource> sources, Set<String> stockGenerators}) g =
        generatedSources(out, targets[i]);
    state.generators[targets[i]] = <String>{
      for (final s in g.sources)
        if (s.isExternal || !skip.contains(s.generator)) s.generator,
    }.toList()..sort();
  }
  final List<String> generators = <String>{
    for (final s in allSources)
      if (s.isExternal || !skip.contains(s.generator)) s.generator,
  }.toList()..sort();
  final Set<String> knownSet = allKnown ?? const <String>{};
  BuildOutputs top = topOutputs ?? out;
  if (generators.isNotEmpty &&
      (!buildWithDefault || !generators.every(knownSet.contains))) {
    top = await bazel.build(
      generators,
      groups: const <String>[],
      withDefault: true,
    );
  }
  String targetOf(GeneratedSource s) => top.absolute(
    top
        .files(s.generator, 'default')
        .firstWhere(
          (String f) => workspacePath(f) == s.path,
          orElse: () => s.output,
        ),
  );
  final Map<String, String> packageRoots = linkExternalPackages(
    projectDir: projectDir,
    outputBase: out.outputBase,
    bazelConfig: mergedConfig,
    sources: allSources,
    targetOf: targetOf,
    state: state,
  );
  final Map<String, String> pathRoots = resolvePathPackageRoots(
    workspace: workspace,
    outputBase: out.outputBase,
    bazelConfig: mergedConfig,
    pathPackages: mergedPathPackages,
    excluded: packageRoots.keys.toSet(),
  );
  final Map<String, Object?> config = idePackageConfig(
    mergedConfig,
    workspace: workspace,
    outputBase: out.outputBase,
    flutterRoot: tool.root,
    packageRoots: <String, String>{...pathRoots, ...packageRoots},
  );
  final String? package = apps
      .map((AppInfo a) => a.package)
      .firstWhere((String? p) => p != null, orElse: () => null);
  if (package == null) {
    throw UsageException('${apps.first.label} has no package_name.');
  }
  writeIfChanged(
    '$projectDir/.dart_tool/package_config.json',
    const JsonEncoder.withIndent('  ').convert(config),
  );
  writeIfChanged(
    '$projectDir/.dart_tool/package_graph.json',
    const JsonEncoder.withIndent('  ').convert(
      packageGraph(config, package, devDependencies: devDependencies),
    ),
  );
  linkGeneratedSources(
    workspace: workspace,
    sources: allSources,
    targetOf: targetOf,
    skip: skip,
    state: state,
  );
  state.save();
  if (generators.isNotEmpty) {
    stderr.writeln(
      'flutter_dev: generated sources are linked from Bazel. After editing an input of '
      '${generators.join(' ')}, run `${<String>[bazel.executable, 'build', ...await bazel.modeArgs, ...generators].join(' ')}`, '
      'then hot reload.',
    );
  }
  if (ownL10n && allStockGenerators.isNotEmpty) {
    stderr.writeln(
      'flutter_dev: this project has l10n.yaml, so the stock tool runs gen-l10n itself, '
      'at start and before each reload, into the source tree.',
    );
  }
  return (bazelConfig: mergedConfig, stockConfig: config);
}

int _ide(
  Options options,
  String self,
  String projectDir,
  List<IdeLaunchTarget> specs,
  StockTool tool,
  State state,
  StringSink err,
) {
  final String installed = installTool(projectDir, self);

  // 1. `.vscode/settings.json` (printed first, merged non-destructively).
  final Map<String, Object?> recommended = vscodeRecommendedSettings(tool.root);
  final String recommendedText = const JsonEncoder.withIndent('  ')
      .convert(recommended);
  final settingsFile = File('$projectDir/.vscode/settings.json');
  final String? existingSettings = settingsFile.existsSync()
      ? settingsFile.readAsStringSync()
      : null;
  final SettingsMergeResult settingsResult = mergeVscodeSettingsJson(
    existingSettings,
    recommended,
  );
  if (!settingsResult.valid) {
    stdout.writeln(recommendedText);
    throw UsageException(
      'cannot parse ${settingsFile.path} as JSONC; add the settings printed above manually.',
    );
  }
  if (settingsResult.changed) {
    writeIfChanged(settingsFile.path, settingsResult.content);
    err.writeln(
      existingSettings == null
          ? 'flutter_dev: wrote .vscode/settings.json'
          : 'flutter_dev: updated .vscode/settings.json '
                '(added ${settingsResult.addedKeys.join(', ')})',
    );
  }
  if (settingsResult.keptKeys.isNotEmpty) {
    err.writeln(
      'flutter_dev: .vscode/settings.json already sets '
      '${settingsResult.keptKeys.join(', ')}; kept existing values:',
    );
    stdout.writeln(recommendedText);
  }

  // 2. `.vscode/launch.json` (byte-preserving merge of `flutter_dev*` configs).
  final desiredConfigs = <Map<String, Object?>>[
    for (final s in specs) ...vscodeLaunchConfigsForTarget(s),
  ];
  final launchFile = File('$projectDir/.vscode/launch.json');
  final String? existingLaunch = launchFile.existsSync()
      ? launchFile.readAsStringSync()
      : null;
  final LaunchMergeResult launchResult = mergeVscodeLaunchJson(
    existingLaunch,
    desiredConfigs,
  );
  if (!launchResult.valid) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(vscodeLaunch(specs)),
    );
    throw UsageException(
      'cannot parse ${launchFile.path} as JSONC; add the configurations printed above manually.',
    );
  }
  if (launchResult.changed) {
    writeIfChanged(launchFile.path, launchResult.content);
    err.writeln(
      'flutter_dev: ${existingLaunch == null ? 'wrote' : 'updated'} '
      '.vscode/launch.json (${desiredConfigs.length} configurations)',
    );
  }

  // 3. IntelliJ `.run/*.run.xml` (one per target) + shared SDK shim.
  final desiredRunConfigs = <String, String>{};
  for (final s in specs) {
    String relPath = intellijRunConfigPath(s.target);
    if (desiredRunConfigs.containsKey(relPath)) {
      var n = 2;
      final String base = relPath.substring(
        0,
        relPath.length - '.run.xml'.length,
      );
      while (desiredRunConfigs.containsKey('${base}_$n.run.xml')) {
        n++;
      }
      relPath = '${base}_$n.run.xml';
    }
    desiredRunConfigs[relPath] = intellijRunConfiguration(
      target: s.target,
      program: s.program,
      flavor: s.flavor,
    );
  }
  for (final String prev in state.ideRunConfigs) {
    if (!desiredRunConfigs.containsKey(prev) &&
        prev.startsWith('.run/flutter_dev') &&
        prev.endsWith('.run.xml') &&
        !prev.substring('.run/'.length).contains('/') &&
        !prev.contains('..')) {
      final stale = File('$projectDir/$prev');
      if (stale.existsSync()) stale.deleteSync();
    }
  }
  for (final MapEntry<String, String> e in desiredRunConfigs.entries) {
    if (writeIfChanged('$projectDir/${e.key}', e.value)) {
      err.writeln('flutter_dev: wrote ${e.key}');
    }
  }
  state.ideRunConfigs = desiredRunConfigs.keys.toList()..sort();
  state.save();

  final String shim = writeSdkShim(
    projectDir: projectDir,
    tool: installed,
    flutterRoot: tool.root,
    sharedFlags: options.sharedFlags,
  );
  err.writeln(
    'flutter_dev: IntelliJ and Android Studio: set the Flutter SDK path of this project to $shim; '
    'its bin/flutter is flutter_dev, everything else is ${tool.root}.',
  );
  return 0;
}

/// What the stock tool gets of [binary]: for an iOS app, the copy `stageIosApp` makes, whose file
/// dates follow the content, so that an install over the app installed before takes every changed
/// file (see `ios_app.dart`); for a debug desktop bundle when [seed] is available, and for each one
/// on Windows, the app in a launch folder from `stageDesktopLaunch` (see `desktop_launch.dart`).
/// With the [seed] breakpoints bind without a post-launch hot restart. An app of [target] for the
/// simulator is not handed over when [deviceId] is an iPhone's.
({String binary, bool seeded}) _handedOver(
  String binary,
  String projectDir,
  String target,
  String? deviceId, {
  String? seed,
}) {
  final watch = Stopwatch()..start();
  final String? app = stageIosApp(binary, projectDir);
  if (app != null) {
    final String? wrong = simulatorAppForPhone(app, target, deviceId);
    if (wrong != null) throw UsageException(wrong);
    stderr.writeln(
      'flutter_dev: the iOS app, with file dates that follow the content, is $app '
      '(${watch.elapsedMilliseconds} ms)',
    );
    return (binary: app, seeded: false);
  }
  final String? launch = stageDesktopLaunch(binary, projectDir, seed: seed);
  if (launch != null) {
    stderr.writeln(
      'flutter_dev: the desktop app launches '
      '${seed == null ? 'from its copy' : 'from the seed'} at $launch'
      '${seed == null ? '' : ', without a post-launch hot restart'} '
      '(${watch.elapsedMilliseconds} ms)',
    );
  }
  return (binary: launch ?? binary, seeded: launch != null && seed != null);
}

/// The seed APK in `flutter_stock_dev_seed_apk` of [target], or null when absent.
String? _seedApkFile(BuildOutputs out, String target) {
  for (final String f in out.files(target, seedApkGroup)) {
    if (f.endsWith('.apk')) return f;
  }
  return null;
}

/// The seed kernel `.dill` in `flutter_stock_dev_seed_apk` of [target], or null when absent.
String? _seedKernelFile(BuildOutputs out, String target) {
  for (final String f in out.files(target, seedApkGroup)) {
    if (f.endsWith('.dill')) return f;
  }
  return null;
}

/// The application binary the stock tool takes with `--use-application-binary`.
String _appBinary(BuildOutputs out, String target) {
  final files = <String>[
    for (final String f in out.files(target, 'default'))
      f.replaceAll(r'\', '/'),
  ];
  final String name = target.substring(target.lastIndexOf(RegExp('[:/]')) + 1);
  for (final suffix in <String>['.apk', '.ipa']) {
    for (final f in files) {
      if (f.endsWith(suffix)) return out.absolute(f);
    }
  }
  for (final f in files) {
    final int app = f.indexOf('.app/');
    if (f.endsWith('.app')) return out.absolute(f);
    if (app >= 0) return out.absolute(f.substring(0, app + 4));
  }
  for (final f in files) {
    if (f.endsWith('.zip')) {
      return out.absolute(f); // a macOS bundle, as rules_apple archives it
    }
  }
  final String? desktop = _desktopProgram(files, name, target);
  if (desktop != null) return out.absolute(desktop);
  throw UsageException(
    '$target built no app the stock tool can run: expected an .apk, .ipa, .app, .zip, '
    'an executable named $name, or a desktop bundle '
    '<target name>/<app_name>/<app_name>[.exe]; '
    'it built: ${files.take(5).join(', ')}${files.length > 5 ? ', ...' : ''}',
  );
}

/// The program of a desktop app in [files], relative to the execution root.
///
/// A bundle program has the layout `<target name>/<app_name>/<app_name>[.exe]`.
/// A plain executable named like [target] is kept for `cc_binary`-like targets.
String? _desktopProgram(List<String> files, String targetName, String target) {
  bool isAsset(String path) =>
      path.startsWith('data/flutter_assets/') ||
      path.contains('/data/flutter_assets/');
  bool isBundleProgram(String path) {
    final List<String> parts = path.split('/');
    if (parts.length < 3) return false;
    final String file = parts.last;
    final String program = file.endsWith('.exe')
        ? file.substring(0, file.length - '.exe'.length)
        : file;
    return program == parts[parts.length - 2] &&
        parts[parts.length - 3] == targetName;
  }

  bool isTargetExecutable(String path) {
    final String base = path.substring(path.lastIndexOf('/') + 1);
    return base == targetName || base == '$targetName.exe';
  }

  final bundled = <String>[
    for (final String f in files)
      if (!isAsset(f) && isBundleProgram(f)) f,
  ];
  final plain = <String>[
    for (final String f in files)
      if (!isAsset(f) && isTargetExecutable(f)) f,
  ];
  final candidates = bundled.isNotEmpty ? bundled : plain;
  if (candidates.isEmpty) return null;
  final int depth = candidates
      .map((String f) => f.split('/').length)
      .reduce((int a, int b) => a < b ? a : b);
  final nearest = <String>[
    for (final String f in candidates)
      if (f.split('/').length == depth) f,
  ];
  if (nearest.length > 1) {
    throw UsageException(
      '$target built more than one desktop app program '
      '(expected <target name>/<app_name>/<app_name>[.exe]): '
      '${nearest.join(', ')}',
    );
  }
  return nearest.single;
}

String? _option(List<String> args, String name) {
  for (var i = 0; i < args.length; i++) {
    if (args[i] == name && i + 1 < args.length) return args[i + 1];
    if (args[i].startsWith('$name=')) return args[i].substring(name.length + 1);
  }
  return null;
}

String _findWorkspace(String from) {
  Directory dir = Directory(from).absolute;
  while (true) {
    for (final marker in <String>[
      'MODULE.bazel',
      'REPO.bazel',
      'WORKSPACE.bazel',
      'WORKSPACE',
    ]) {
      if (File('${dir.path}/$marker').existsSync()) return dir.path;
    }
    if (dir.parent.path == dir.path) {
      throw UsageException(
        '$from is not inside a Bazel workspace (no MODULE.bazel above it).',
      );
    }
    dir = dir.parent;
  }
}

String _queryScope(String workspace, String projectDir) {
  final String realWs = Directory(workspace).resolveSymbolicLinksSync();
  final String realProject = Directory(projectDir).resolveSymbolicLinksSync();
  if (p.equals(realWs, realProject) || !p.isWithin(realWs, realProject)) {
    return '//...';
  }
  final String rel = p.split(p.relative(realProject, from: realWs)).join('/');
  return '//$rel/...';
}
