/// Builds one real app from the release archives and says how it went.
library;

import 'dart:convert';
import 'dart:io';

import 'package:e2e_runner/runner.dart';
import 'package:e2e_runner/spec.dart';
import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/archives.dart';
import 'package:real_apps/overlay.dart';

/// How a build went.
enum BuildStatus {
  /// Every command passed.
  ok,

  /// Every command that failed failed the way a known failure says.
  known,

  /// A command failed in another way, or the build could not start.
  failed,
}

/// One command of a build that failed, as the report file holds it.
class StepFailure {
  /// Creates a [StepFailure].
  const StepFailure({this.command, this.message = '', this.knownIssue});

  /// Reads the JSON [StepFailure.toJson] writes.
  factory StepFailure.fromJson(Map<String, Object?> json) => StepFailure(
    command: json['command'] as String?,
    message: (json['message'] as String?) ?? '',
    knownIssue: json['known_issue'] as String?,
  );

  /// The command of `e2e.yaml` that failed; null when the build failed before
  /// its commands (no archive, an overlay that replaces a file, a fetch).
  final String? command;

  /// What failed, the end of the command's output.
  final String message;

  /// The issue of the known failure it matched; null when none did.
  final String? knownIssue;

  /// The report file's JSON.
  Map<String, Object?> toJson() => {
    'command': ?command,
    'message': message,
    'known_issue': ?knownIssue,
  };
}

/// The result of one build of one app on one host, as the report file holds
/// it.
class BuildResult {
  /// Creates a [BuildResult].
  const BuildResult({
    required this.app,
    required this.host,
    this.failures = const [],
    this.notSeen = const [],
  });

  /// Reads the JSON [BuildResult.toJson] writes; throws a [FormatException]
  /// or a [TypeError] on anything else.
  factory BuildResult.fromJson(Map<String, Object?> json) => BuildResult(
    app: json['app']! as String,
    host: json['host']! as String,
    failures: [
      for (final Object? f in json['failures']! as List<Object?>)
        StepFailure.fromJson(f! as Map<String, Object?>),
    ],
    notSeen: (json['not_seen']! as List<Object?>).cast<String>().toList(),
  );

  /// The app's name.
  final String app;

  /// The host it was built on (`linux`, `macos`).
  final String host;

  /// The commands that failed, in the order they ran.
  final List<StepFailure> failures;

  /// The known failures of commands that passed: they no longer happen.
  final List<String> notSeen;

  /// How it went.
  BuildStatus get status => failures.isEmpty
      ? BuildStatus.ok
      : failures.every((f) => f.knownIssue != null)
      ? BuildStatus.known
      : BuildStatus.failed;

  /// The report file's JSON.
  Map<String, Object?> toJson() => {
    'app': app,
    'host': host,
    'status': status.name,
    'failures': [for (final StepFailure f in failures) f.toJson()],
    'not_seen': notSeen,
  };
}

/// Where the archives of a build come from: exactly one of the three.
typedef ArchiveSource = ({String? archives, String? commit, String? release});

/// What [buildRealApp] needs.
class BuildOptions {
  /// Creates [BuildOptions].
  const BuildOptions({
    required this.app,
    required this.source,
    required this.repoRoot,
    required this.workDir,
    required this.bazel,
    required this.host,
    this.commands,
    this.flutterRoot,
    this.repo = 'SimpleSoftwareOrg/ai_rules_dart',
  });

  /// The app.
  final RealApp app;

  /// Where the archives come from.
  final ArchiveSource source;

  /// The checkout of this repository (for `--commit`).
  final String repoRoot;

  /// An empty scratch directory for the app, the archives and stock Flutter.
  final String workDir;

  /// The Bazel client.
  final String bazel;

  /// The host the commands' `os` is matched against.
  final String host;

  /// The `e2e.yaml` commands to run; all when null.
  final List<String>? commands;

  /// A checkout of stock Flutter at the app's release; cloned into [workDir]
  /// when null.
  final String? flutterRoot;

  /// The repository whose releases `--release` downloads.
  final String repo;
}

/// Fetches the app, adds the overlay and the archives' overrides, runs stock
/// `flutter pub get` where the app says, and runs its `e2e.yaml`.
///
/// A [RealAppException] before the commands (no archive, an overlay that
/// replaces a file of the app, a fetch that fails) is a failed build. A
/// command that fails is a known failure when one of `app.yaml` matches it.
Future<BuildResult> buildRealApp(BuildOptions options) async {
  final RealApp app = options.app;
  final failures = <StepFailure>[];
  try {
    final work = Directory(options.workDir);
    if (work.existsSync() && work.listSync().isNotEmpty) {
      throw RealAppException('--work: ${options.workDir} is not empty');
    }
    work.createSync(recursive: true);
    final List<ReleaseArchive> archives = await _archives(options);
    for (final archive in archives) {
      stderr.writeln(
        'real_apps: ${archive.module} ${archive.version} '
        '${archive.path} ${archive.integrity}',
      );
    }
    final String appDir = p.join(options.workDir, 'app');
    await _fetch(app, appDir);
    final List<String> added = applyOverlay(
      overlayDir: app.overlay,
      appDir: appDir,
    );
    stderr.writeln('real_apps: the overlay adds ${added.join(', ')}');
    writeArchiveOverrides(p.join(appDir, 'MODULE.bazel'), archives);
    final List<StockFlutterStep> steps = stockFlutterSteps(app, options.host);
    String? flutter;
    if (steps.isNotEmpty) {
      flutter = await _stockFlutter(options);
      for (final step in steps) {
        if (step.directory != null) continue;
        await runChecked(flutter, step.arguments);
      }
    }
    // Every command runs, also after one failed: a pin that fails as known
    // must not hide the builds and checks after it. Each failure is judged on
    // the output of its own command.
    await runE2e(
      E2eRunnerOptions(
        workspacePath: appDir,
        bazelBinary: options.bazel,
        specPath: app.spec,
        commandFilter: options.commands,
        hostOs: options.host,
        beforeCommands: flutter == null
            ? null
            : (stagedWorkspace) async {
                for (final step in steps) {
                  if (step.directory == null) continue;
                  await runChecked(
                    flutter!,
                    step.arguments,
                    workingDirectory: p.join(stagedWorkspace, step.directory),
                  );
                }
              },
        runtime: (
          environment: null,
          tempParent: Directory(p.join(options.workDir, 'e2e')),
          isWindows: null,
          stdoutSink: stdout,
          stderrSink: stderr,
        ),
        onStepFailure: (error, output) {
          final StepFailure failure = judgeFailure(
            app: app,
            command: error.commandName,
            message: error.message,
            output: output,
          );
          stderr.writeln(
            'real_apps: "${error.commandName}" failed'
            '${failure.knownIssue == null ? '' : ' as known (${failure.knownIssue})'}'
            '; going on with the next command',
          );
          failures.add(failure);
        },
      ),
    );
  } on E2eRunnerException catch (error) {
    // Not a command's outcome: a spec, staging or start error.
    failures.add(
      StepFailure(command: error.commandName, message: error.message),
    );
    return BuildResult(app: app.name, host: options.host, failures: failures);
  } on RealAppException catch (error) {
    failures.add(StepFailure(message: error.message));
    return BuildResult(app: app.name, host: options.host, failures: failures);
  }
  final Set<String> failed = {for (final f in failures) ?f.command};
  return BuildResult(
    app: app.name,
    host: options.host,
    failures: failures,
    notSeen: [
      for (final KnownFailure known in app.knownFailures)
        if (!failed.contains(known.command) &&
            _ranOn(app, known.command, options))
          known.issue,
    ],
  );
}

/// A command of stock Flutter that runs before the build.
class StockFlutterStep {
  /// A step with the [arguments] of `flutter`, in [directory] of the app (the
  /// stock Flutter's own directory when null).
  const StockFlutterStep(this.arguments, {this.directory});

  /// The arguments of `flutter`.
  final List<String> arguments;

  /// Where it runs, relative to the app's root.
  final String? directory;
}

/// The stock Flutter commands that run before the build of [app] on [host], in
/// order.
///
/// The iOS pin (CocoaPods, on macOS) reads the Flutter iOS artifacts of the
/// stock Flutter, which a fresh checkout does not have: `flutter precache
/// --ios` fetches them into that checkout (inside the work directory, nowhere
/// shared) and fails the build when it cannot. Then `flutter pub get` runs
/// where the app says, which the pin steps read.
List<StockFlutterStep> stockFlutterSteps(RealApp app, String host) => [
  if (host == 'macos' && app.hosts.contains('macos'))
    const StockFlutterStep([
      '--suppress-analytics',
      'precache',
      '--ios',
      '--no-android',
      '--no-web',
      '--no-linux',
      '--no-macos',
      '--no-windows',
      '--no-fuchsia',
    ]),
  for (final String dir in app.pubGet)
    StockFlutterStep(const [
      '--suppress-analytics',
      'pub',
      'get',
      '--enforce-lockfile',
    ], directory: dir),
];

/// Whether [command] of [app]'s `e2e.yaml` ran in a build with [options].
bool _ranOn(RealApp app, String command, BuildOptions options) {
  if (options.commands != null && !options.commands!.contains(command)) {
    return false;
  }
  final CommandSpec spec = loadE2eSpec(
    app.spec,
  ).commands.firstWhere((c) => c.name == command);
  return spec.runsOn(options.host);
}

/// The failure of [command], which failed with [message] after printing
/// [output] (its own output only): known when a known failure of [app]
/// matches it.
StepFailure judgeFailure({
  required RealApp app,
  required String command,
  required String message,
  required String output,
}) {
  final text = '$output\n$message';
  for (final KnownFailure known in app.knownFailures) {
    if (known.matches(command, text)) {
      return StepFailure(
        command: command,
        message: _tail(message),
        knownIssue: known.issue,
      );
    }
  }
  return StepFailure(command: command, message: _tail(message));
}

String _tail(String text) =>
    text.length <= 4000 ? text : '...${text.substring(text.length - 4000)}';

Future<List<ReleaseArchive>> _archives(BuildOptions options) async {
  final ArchiveSource source = options.source;
  if (source.archives != null) return findArchives(source.archives!);
  final String dir = p.join(options.workDir, 'archives');
  if (source.release != null) {
    await downloadReleases(
      tags: parseReleaseTags(source.release!),
      repo: options.repo,
      outDir: dir,
    );
  } else {
    await rehearseArchives(
      repoRoot: options.repoRoot,
      commit: source.commit!,
      outDir: dir,
      scratchDir: options.workDir,
    );
  }
  return findArchives(dir);
}

/// Fetches [app]'s commit into the empty [appDir] with git, no history.
Future<void> _fetch(RealApp app, String appDir) async {
  Directory(appDir).createSync(recursive: true);
  Future<void> git(List<String> args) =>
      runChecked('git', ['-C', appDir, ...args]);
  await git(['init', '--quiet']);
  await retried(
    () => git(['fetch', '--quiet', '--depth', '1', app.repository, app.commit]),
  );
  await git(['checkout', '--quiet', '--detach', 'FETCH_HEAD']);
  final ProcessResult head = await Process.run(
    'git',
    ['-C', appDir, 'rev-parse', 'HEAD'],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if ((head.stdout as String).trim() != app.commit) {
    throw RealAppException(
      '${app.repository}: fetched ${(head.stdout as String).trim()}, not '
      '${app.commit}',
    );
  }
}

/// The `flutter` of stock Flutter at the app's release.
Future<String> _stockFlutter(BuildOptions options) async {
  final String root =
      options.flutterRoot ??
      p.join(options.workDir, 'flutter-${options.app.flutter}');
  final clone = Directory(root);
  if (!clone.existsSync()) {
    await retried(
      () => runChecked('git', [
        'clone',
        '--quiet',
        '--depth',
        '1',
        '--branch',
        options.app.flutter,
        'https://github.com/flutter/flutter.git',
        root,
      ]),
      undo: () {
        if (clone.existsSync()) clone.deleteSync(recursive: true);
      },
    );
  }
  return p.join(root, 'bin', Platform.isWindows ? 'flutter.bat' : 'flutter');
}

/// Writes [result] to [path] as JSON.
void writeReport(String path, BuildResult result) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(result.toJson())}\n',
    );
}
