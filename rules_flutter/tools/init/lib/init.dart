/// Writes missing Bazel files for a Flutter project and prints next steps.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:rules_flutter_init/src/init_support.dart' as shared;
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:rules_flutter_init/src/options.dart';
import 'package:rules_flutter_init/src/plan.dart';
import 'package:rules_flutter_init/src/repo_name.dart';

/// Result returned by a [CommandRunner] invocation.
class CommandResult {
  /// Creates a [CommandResult].
  const CommandResult({required this.exitCode});

  /// Process exit code (`0` means success).
  final int exitCode;
}

/// Callback used to execute `bazel run` subprocesses (injectable for tests).
typedef CommandRunner = Future<CommandResult> Function(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
});

/// Canonical `@rules_flutter` repository prefix for `bazel run`.
String get rulesFlutterPrefix =>
    rulesFlutterRepo.isEmpty ? '@rules_flutter' : '@@$rulesFlutterRepo';

/// Runs the `init` command and returns an exit code.
Future<int> runInit(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? fallbackCwd,
  CommandRunner? commandRunner,
}) async {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;
  final CommandRunner runner = commandRunner ?? _defaultCommandRunner;

  final InitOptions options;
  try {
    options = InitOptions.parse(
      args,
      environment: env,
      fallbackCwd: fallbackCwd ?? Directory.current.path,
    );
  } on InitUsageException catch (e) {
    stderrSink.writeln('init: ${e.message}');
    stderrSink.writeln();
    stderrSink.writeln(
      'Usage: bazel run @rules_flutter//tools/init -- [options]',
    );
    stderrSink.writeln(e.usage);
    return 2;
  }

  if (options.help) {
    stdoutSink.writeln(
      'Usage: bazel run @rules_flutter//tools/init -- [options]',
    );
    stdoutSink.writeln();
    stdoutSink.writeln(InitOptions.usageText());
    return 0;
  }

  final ProjectLayout layout;
  try {
    layout = inspectProject(
      options.cwd,
      selectedPlatforms: options.platforms,
    );
  } on InitProjectException catch (e) {
    stderrSink.writeln('init: ${e.message}');
    return 1;
  }

  if (layout.kind == FlutterProjectKind.module) {
    stderrSink.writeln(
      'init: `flutter create -t module` (add-to-app) projects are not '
      'initialized by this tool.',
    );
    stderrSink.writeln(
      '  Build the module as an ordinary `flutter_application` and package it '
      'for the native host:',
    );
    stderrSink.writeln(
      '  iOS: flutter_ios_xcframeworks (the iOS add-to-app guide in the rules_flutter docs)',
    );
    stderrSink.writeln(
      '  Android AAR: rules_flutter/README.md#android-library-aar-for-a-native-host-app '
      '(flutter_android_aar)',
    );
    return 1;
  }

  final InitPlan plan = buildInitPlan(layout);
  final filePlan = shared.InitFilePlan(
    creates: plan.creates,
    additions: plan.additions,
  );
  final pubArgs = <String>[
    'run',
    '$rulesFlutterPrefix//flutter:pub',
    '--',
    if (layout.isSubfolder) ...<String>['-C', layout.packagePrefix],
    'get',
  ];
  final gazelleArgs = <String>[
    'run',
    plan.gazelleTargetLabel,
    if (layout.isSubfolder) ...<String>['--', layout.packagePrefix],
  ];

  if (options.dryRun) {
    _printDryRun(
      stdoutSink,
      layout: layout,
      plan: plan,
      options: options,
      pubArgs: pubArgs,
      gazelleArgs: gazelleArgs,
    );
    return 0;
  }

  filePlan.write(stdoutSink);

  bool hasLock = layout.hasPubspecLock;
  if (!hasLock && options.runPub && plan.canRunPubGet) {
    stdoutSink.writeln();
    stdoutSink.writeln('Running: ${options.bazel} ${pubArgs.join(' ')}');
    final CommandResult pubResult = await runner(
      options.bazel,
      pubArgs,
      workingDirectory: layout.workspaceRoot,
    );
    if (pubResult.exitCode != 0) {
      stderrSink.writeln(
        'init: `${options.bazel} ${pubArgs.join(' ')}` exited with '
        '${pubResult.exitCode}.',
      );
      return pubResult.exitCode;
    }
    hasLock = File(p.join(layout.projectDir, 'pubspec.lock')).existsSync();
  }

  var ranGazelle = false;
  if (hasLock && options.runGazelle && plan.gazellePreconditionsMet) {
    stdoutSink.writeln();
    stdoutSink.writeln('Running: ${options.bazel} ${gazelleArgs.join(' ')}');
    final CommandResult gazelleResult = await runner(
      options.bazel,
      gazelleArgs,
      workingDirectory: layout.workspaceRoot,
    );
    if (gazelleResult.exitCode != 0) {
      stderrSink.writeln(
        'init: `${options.bazel} ${gazelleArgs.join(' ')}` exited with '
        '${gazelleResult.exitCode}.',
      );
      return gazelleResult.exitCode;
    }
    ranGazelle = true;
  }

  if (plan.creates.isEmpty &&
      plan.additions.isEmpty &&
      hasLock &&
      !ranGazelle) {
    stdoutSink.writeln('Everything is already initialized.');
  }

  _printWarnings(stdoutSink, plan.warnings);
  _printNotes(stdoutSink, plan.notes);

  _printNextCommands(
    stdoutSink,
    layout: layout,
    plan: plan,
    options: options,
    hasLock: hasLock,
    ranGazelle: ranGazelle,
    pubArgs: pubArgs,
    gazelleArgs: gazelleArgs,
  );
  return 0;
}

void _printDryRun(
  StringSink out, {
  required ProjectLayout layout,
  required InitPlan plan,
  required InitOptions options,
  required List<String> pubArgs,
  required List<String> gazelleArgs,
}) {
  out.writeln('Dry run in ${layout.projectDir} (no files written):');
  if (layout.isSubfolder) {
    out.writeln(
      'Workspace root: ${layout.workspaceRoot} (${layout.packagePrefix})',
    );
  }

  if (plan.creates.isEmpty && plan.additions.isEmpty && layout.hasPubspecLock) {
    out.writeln('Everything is already initialized.');
  }

  final filePlan = shared.InitFilePlan(
    creates: plan.creates,
    additions: plan.additions,
  );
  filePlan.printDryRun(out);

  if (!layout.hasPubspecLock && options.runPub) {
    out.writeln();
    out.writeln(
      plan.canRunPubGet
          ? 'Would run: ${options.bazel} ${pubArgs.join(' ')}'
          : 'pubspec.lock is missing; run: ${options.bazel} ${pubArgs.join(' ')}',
    );
  }

  final bool willHaveLock =
      layout.hasPubspecLock || (options.runPub && plan.canRunPubGet);
  if (willHaveLock && options.runGazelle && plan.gazellePreconditionsMet) {
    out.writeln('Would run: ${options.bazel} ${gazelleArgs.join(' ')}');
  }

  _printWarnings(out, plan.warnings);
  _printNotes(out, plan.notes);

  _printNextCommands(
    out,
    layout: layout,
    plan: plan,
    options: options,
    hasLock: layout.hasPubspecLock,
    ranGazelle: false,
    pubArgs: pubArgs,
    gazelleArgs: gazelleArgs,
  );
}

void _printWarnings(StringSink out, List<String> warnings) {
  if (warnings.isEmpty) return;
  out.writeln();
  for (final warning in warnings) {
    out.writeln('Warning: $warning');
  }
}

void _printNotes(StringSink out, List<String> notes) {
  if (notes.isEmpty) return;
  out.writeln();
  for (final note in notes) {
    out.writeln('Note: $note');
  }
}

void _printNextCommands(
  StringSink out, {
  required ProjectLayout layout,
  required InitPlan plan,
  required InitOptions options,
  required bool hasLock,
  required bool ranGazelle,
  required List<String> pubArgs,
  required List<String> gazelleArgs,
}) {
  out.writeln();
  out.writeln('Next commands:');
  if (plan.moduleCreatedFromTemplate) {
    out.writeln(
      '  1. Add the ai_rules_flutter / ai_rules_dart archive_override blocks '
      'from the release notes to MODULE.bazel',
    );
  } else if (plan.additions.isNotEmpty) {
    out.writeln(
      '  # Apply the snippets above to: '
      '${plan.additions.map((ExistingFileAddition a) => a.displayPath).join(', ')}',
    );
  }
  final bool needsNativePluginMetadata =
      !layout.hasPluginsDependencies &&
      (layout.localPlatforms.contains('android') ||
          layout.localPlatforms.contains('ios') ||
          layout.localPlatforms.contains('macos'));
  if (!hasLock && (!plan.canRunPubGet || !options.runPub || options.dryRun)) {
    out.writeln('  ${options.bazel} ${pubArgs.join(' ')}');
  }
  if (needsNativePluginMetadata) {
    out.writeln(
      '  flutter pub get  # writes .flutter-plugins-dependencies for pins',
    );
  }
  for (final String pinTarget in plan.pinCommands) {
    out.writeln('  ${options.bazel} run $pinTarget');
    if (pinTarget.endsWith('swiftpm_pin')) {
      out.writeln(
        '  # Then add `flutter.swiftpm_model(model = "//${layout.isSubfolder ? '${layout.packagePrefix}:' : ':'}swiftpm_model.json")` and `swiftpm_model = ...` to flutter.pub in MODULE.bazel',
      );
    } else if (pinTarget.endsWith('swiftpm_pin_macos')) {
      out.writeln(
        '  # Then add `flutter.swiftpm_model(model = "//${layout.isSubfolder ? '${layout.packagePrefix}:' : ':'}swiftpm_model_macos.json")` and `swiftpm_model_macos = ...` to flutter.pub in MODULE.bazel',
      );
    }
  }
  if (!ranGazelle &&
      (plan.needsManualGazelleRun || !options.runGazelle || options.dryRun)) {
    out.writeln('  ${options.bazel} ${gazelleArgs.join(' ')}');
  }
  for (final String buildArgs in plan.buildCommands) {
    out.writeln('  ${options.bazel} build $buildArgs');
  }
  final checkTarget = layout.isSubfolder
      ? '//${layout.packagePrefix}/...'
      : '//...';
  if (plan.hasTests) {
    out.writeln('  ${options.bazel} test $checkTarget');
  } else if (plan.application != null) {
    // The wildcard passes over an app with a tag, so the check names it.
    out.writeln(
      '  ${options.bazel} build -c dbg ${plan.application} $checkTarget',
    );
  } else {
    out.writeln('  ${options.bazel} build $checkTarget');
  }
  if (plan.releaseBuildCommands.isNotEmpty) {
    out.writeln(
      '  # Release builds, only when you want one: each compiles the whole app, '
      'which takes more time and memory',
    );
    for (final String buildArgs in plan.releaseBuildCommands) {
      out.writeln('  ${options.bazel} build $buildArgs');
    }
  }
}

Future<CommandResult> _defaultCommandRunner(
  String executable,
  List<String> arguments, {
  required String workingDirectory,
}) async {
  final Process process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    environment: Map<String, String>.of(Platform.environment),
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return CommandResult(exitCode: await process.exitCode);
}
