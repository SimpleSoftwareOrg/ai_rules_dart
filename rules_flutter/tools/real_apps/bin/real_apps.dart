/// `bazel run //tools/real_apps -- <app>`: builds a real app of `real_apps/`
/// from the release archives of both modules.
library;

import 'dart:io';

import 'package:args/args.dart';
import 'package:e2e_runner/runner.dart';
import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/archives.dart';
import 'package:real_apps/build.dart';
import 'package:real_apps/report.dart';

const String _usage = '''
Usage:
  real_apps <app> (--archives=<dir> | --commit=<sha> | --release=<tags>) [options]
      Fetches the app's commit into an empty directory, adds its overlay and
      the archive_override blocks of the two rule archives, and runs its
      e2e.yaml. Exit 0 when every command passed or a command failed as a
      known failure of app.yaml says, else 1.
  real_apps archives (--commit=<sha> | --release=<tags>) --out=<dir>
      Makes both release archives at <sha> as a release does, in a scratch
      clone (RELEASING.md, "Rehearse"), or downloads those of two releases.
  real_apps report --reports=<dir> --run-url=<url>
      Opens, updates or closes one issue per app from the reports of a run
      (needs gh and GH_REPO).
  real_apps list
      Prints the apps and their hosts.
''';

ArgParser _parser() => ArgParser()
  ..addOption('archives', help: 'A directory with both module archives.')
  ..addOption('commit', help: 'Make the archives at this commit.')
  ..addOption(
    'release',
    help:
        'Download the archives of these releases '
        '(rules_dart-vX.Y.Z,rules_flutter-vX.Y.Z).',
  )
  ..addOption('work', help: 'An empty scratch directory.')
  ..addOption('out', help: '`archives`: where the archives go.')
  ..addOption('bazel', defaultsTo: 'bazel', help: 'The Bazel client.')
  ..addOption(
    'host',
    defaultsTo: Platform.operatingSystem,
    help: "The host the commands' `os` is matched against.",
  )
  ..addMultiOption(
    'command',
    splitCommas: false,
    help: 'Run only this command of e2e.yaml (repeatable).',
  )
  ..addOption('flutter-root', help: "Stock Flutter at the app's release.")
  ..addOption('report', help: 'Write the result as JSON to this file.')
  ..addOption(
    'repo',
    defaultsTo: 'SimpleSoftwareOrg/ai_rules_dart',
    help: 'The repository whose releases --release downloads.',
  )
  ..addOption('apps', help: 'The real_apps/ directory.')
  ..addOption('reports', help: '`report`: the reports of the run.')
  ..addOption('run-url', help: '`report`: the run, for the issue text.')
  ..addFlag('help', abbr: 'h', negatable: false);

/// Runs the tool.
Future<void> main(List<String> arguments) async {
  final ArgParser parser = _parser();
  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (error) {
    stderr
      ..writeln('real_apps: ${error.message}')
      ..write(_usage);
    exitCode = 2;
    return;
  }
  if (args['help'] as bool || args.rest.length != 1) {
    (args['help'] as bool ? stdout : stderr)
      ..write(_usage)
      ..writeln(parser.usage);
    if (!(args['help'] as bool)) exitCode = 2;
    return;
  }
  try {
    exitCode = await _run(args.rest.single, args);
  } on RealAppException catch (error) {
    stderr.writeln('real_apps: $error');
    exitCode = 1;
  }
}

Future<int> _run(String what, ArgResults args) async {
  final String cwd = callerWorkingDirectory();
  String? path(String name) {
    final value = args[name] as String?;
    return value == null ? null : p.normalize(p.join(cwd, value));
  }

  final String repoRoot = await _repoRoot();
  final String appsDir = path('apps') ?? p.join(repoRoot, 'real_apps');
  String work() =>
      path('work') ??
      p.join(
        Platform.environment['RUNNER_TEMP'] ??
            Platform.environment['TMPDIR'] ??
            '/tmp',
        'real_apps_$what',
      );
  switch (what) {
    case 'list':
      for (final String name in listRealApps(appsDir)) {
        stdout.writeln('$name ${loadRealApp(appsDir, name).hosts.join(',')}');
      }
      return 0;
    case 'archives':
      final commit = args['commit'] as String?;
      final release = args['release'] as String?;
      final String? out = path('out');
      if ((commit == null) == (release == null) || out == null) {
        throw const RealAppException(
          'archives needs --out and one of --commit and --release',
        );
      }
      if (release != null) {
        await downloadReleases(
          tags: parseReleaseTags(release),
          repo: args['repo'] as String,
          outDir: out,
        );
      } else {
        await rehearseArchives(
          repoRoot: repoRoot,
          commit: commit!,
          outDir: out,
          scratchDir: work(),
        );
      }
      for (final ReleaseArchive a in findArchives(out)) {
        stdout.writeln('${p.basename(a.path)} ${a.integrity}');
      }
      return 0;
    case 'report':
      final String? reports = path('reports');
      final runUrl = args['run-url'] as String?;
      if (reports == null || runUrl == null) {
        throw const RealAppException('report needs --reports and --run-url');
      }
      final int red = await reportIssues(
        appsDir: appsDir,
        reportsDir: reports,
        runUrl: runUrl,
      );
      stdout.writeln('real_apps: $red app(s) red');
      return 0;
  }
  final RealApp app = loadRealApp(appsDir, what);
  final ArchiveSource source = (
    archives: path('archives'),
    commit: args['commit'] as String?,
    release: args['release'] as String?,
  );
  final int given = [
    source.archives,
    source.commit,
    source.release,
  ].nonNulls.length;
  if (given != 1) {
    throw const RealAppException(
      'give exactly one of --archives, --commit and --release',
    );
  }
  final BuildResult result = await buildRealApp(
    BuildOptions(
      app: app,
      source: source,
      repoRoot: repoRoot,
      workDir: work(),
      bazel: args['bazel'] as String,
      host: args['host'] as String,
      commands: args.wasParsed('command')
          ? args['command'] as List<String>
          : null,
      flutterRoot: path('flutter-root'),
      repo: args['repo'] as String,
    ),
  );
  final String? report = path('report');
  if (report != null) writeReport(report, result);
  final actions = Platform.environment['GITHUB_ACTIONS'] == 'true';
  switch (result.status) {
    case BuildStatus.ok:
      stdout.writeln('real_apps: ${app.name} on ${result.host}: built');
      for (final String issue in result.notSeen) {
        stdout.writeln(
          '${actions ? '::warning::' : ''}real_apps: the known failure of '
          '$issue did not happen; take it out of app.yaml',
        );
      }
      return 0;
    case BuildStatus.known:
      stdout.writeln(
        '${actions ? '::notice::' : ''}real_apps: ${app.name} on '
        '${result.host}: "${result.command}" failed as known '
        '(${result.knownIssue})',
      );
      return 0;
    case BuildStatus.failed:
      stderr.writeln(
        '${actions ? '::error::' : ''}real_apps: ${app.name} on '
        '${result.host}: '
        '${result.command == null ? 'failed' : '"${result.command}" failed'}'
        ':\n${result.message}',
      );
      return 1;
  }
}

/// The checkout of this repository: the parent of the module `bazel run` ran
/// in, or of the current directory.
Future<String> _repoRoot() async {
  final String start =
      Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ??
      Directory.current.path;
  final ProcessResult r = await Process.run(
    'git',
    ['-C', start, 'rev-parse', '--show-toplevel'],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (r.exitCode != 0) {
    throw RealAppException('$start is not in a git checkout: ${r.stderr}');
  }
  return p.normalize((r.stdout as String).trim());
}
