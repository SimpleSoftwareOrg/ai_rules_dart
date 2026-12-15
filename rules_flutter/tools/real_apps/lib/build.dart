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

  /// A command failed the way a known failure says.
  known,

  /// A command failed in another way, or the build could not start.
  failed,
}

/// The result of one build of one app on one host, as the report file holds
/// it.
class BuildResult {
  /// Creates a [BuildResult].
  const BuildResult({
    required this.app,
    required this.host,
    required this.status,
    this.command,
    this.message = '',
    this.knownIssue,
    this.notSeen = const [],
  });

  /// Reads the JSON [BuildResult.toJson] writes.
  factory BuildResult.fromJson(Map<String, Object?> json) => BuildResult(
    app: json['app']! as String,
    host: json['host']! as String,
    status: BuildStatus.values.byName(json['status']! as String),
    command: json['command'] as String?,
    message: (json['message'] as String?) ?? '',
    knownIssue: json['known_issue'] as String?,
    notSeen: ((json['not_seen'] as List<Object?>?) ?? const []).cast<String>(),
  );

  /// The app's name.
  final String app;

  /// The host it was built on (`linux`, `macos`).
  final String host;

  /// How it went.
  final BuildStatus status;

  /// The command that failed, if one did.
  final String? command;

  /// What failed, the end of the output.
  final String message;

  /// The issue of the known failure it matched.
  final String? knownIssue;

  /// The known failures of commands that passed: they no longer happen.
  final List<String> notSeen;

  /// The report file's JSON.
  Map<String, Object?> toJson() => {
    'app': app,
    'host': host,
    'status': status.name,
    'command': ?command,
    'message': message,
    'known_issue': ?knownIssue,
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
  final output = StringBuffer();
  BuildResult failed(String? command, String message) => BuildResult(
    app: app.name,
    host: options.host,
    status: BuildStatus.failed,
    command: command,
    message: message,
  );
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
    if (app.pubGet.isNotEmpty) {
      final String flutter = await _stockFlutter(options);
      for (final String dir in app.pubGet) {
        await runChecked(flutter, [
          '--suppress-analytics',
          'pub',
          'get',
          '--enforce-lockfile',
        ], workingDirectory: p.join(appDir, dir));
      }
    }
    await runE2e(
      E2eRunnerOptions(
        workspacePath: appDir,
        bazelBinary: options.bazel,
        specPath: app.spec,
        commandFilter: options.commands,
        hostOs: options.host,
        runtime: (
          environment: null,
          tempParent: Directory(p.join(options.workDir, 'e2e')),
          isWindows: null,
          stdoutSink: _Tee(stdout, output),
          stderrSink: _Tee(stderr, output),
        ),
      ),
    );
  } on E2eRunnerException catch (error) {
    return judgeFailure(
      app: app,
      host: options.host,
      command: error.commandName,
      message: error.message,
      output: output.toString(),
    );
  } on RealAppException catch (error) {
    return failed(null, error.message);
  }
  return BuildResult(
    app: app.name,
    host: options.host,
    status: BuildStatus.ok,
    notSeen: [
      for (final KnownFailure known in app.knownFailures)
        if (_ranOn(app, known.command, options)) known.issue,
    ],
  );
}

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

/// The result of a build whose [command] failed with [message], after
/// [output]: a known failure of [app] when one matches, else a failure.
BuildResult judgeFailure({
  required RealApp app,
  required String host,
  required String command,
  required String message,
  required String output,
}) {
  final text = '$output\n$message';
  for (final KnownFailure known in app.knownFailures) {
    if (known.matches(command, text)) {
      return BuildResult(
        app: app.name,
        host: host,
        status: BuildStatus.known,
        command: command,
        message: _tail(message),
        knownIssue: known.issue,
      );
    }
  }
  return BuildResult(
    app: app.name,
    host: host,
    status: BuildStatus.failed,
    command: command,
    message: _tail(message),
  );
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
  await git(['fetch', '--quiet', '--depth', '1', app.repository, app.commit]);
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
  if (!Directory(root).existsSync()) {
    await runChecked('git', [
      'clone',
      '--quiet',
      '--depth',
      '1',
      '--branch',
      options.app.flutter,
      'https://github.com/flutter/flutter.git',
      root,
    ]);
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

/// Writes to [sink] and keeps the last 4 MB or so of it in [copy], where a
/// known failure is looked for.
class _Tee implements StringSink {
  _Tee(this.sink, this.copy);

  static const int _keep = 4 << 20;

  final StringSink sink;
  final StringBuffer copy;

  void _add(String text) {
    copy.write(text);
    if (copy.length > 2 * _keep) {
      final all = copy.toString();
      copy
        ..clear()
        ..write(all.substring(all.length - _keep));
    }
  }

  @override
  void write(Object? object) {
    sink.write(object);
    _add('$object');
  }

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) {
    sink.writeAll(objects, separator);
    _add(objects.join(separator));
  }

  @override
  void writeCharCode(int charCode) {
    sink.writeCharCode(charCode);
    _add(String.fromCharCode(charCode));
  }

  @override
  void writeln([Object? object = '']) {
    sink.writeln(object);
    _add('$object\n');
  }
}
