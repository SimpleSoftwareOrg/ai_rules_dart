/// Opens, updates or closes one issue per real app from the reports of a run.
library;

import 'dart:convert';
import 'dart:io';

import 'package:real_apps/app.dart';
import 'package:real_apps/build.dart';

/// The label of the gate's issues.
const String issueLabel = 'real-app-gate';

/// The title of [app]'s issue: one per app, whatever host failed.
String issueTitle(String app) => 'Real app gate: $app does not build';

/// What a run says about one app.
class AppVerdict {
  /// Creates an [AppVerdict].
  const AppVerdict({
    required this.app,
    required this.results,
    required this.missingHosts,
    required this.closedIssues,
  });

  /// The app.
  final RealApp app;

  /// The reports of its builds in this run.
  final List<BuildResult> results;

  /// Hosts of the app with no report: their job did not get to write one.
  final List<String> missingHosts;

  /// Issues of known failures that are not open any more.
  final List<String> closedIssues;

  /// Whether the app needs its issue: a build failed in a way no known failure
  /// covers, a job left no report, or a known failure links a closed issue.
  bool get red =>
      missingHosts.isNotEmpty ||
      closedIssues.isNotEmpty ||
      results.any((r) => r.status == BuildStatus.failed);

  /// The text of the issue or of its comment.
  String body(String runUrl) {
    final out = StringBuffer();
    if (red) {
      out.writeln(
        'The real-app gate failed for `${app.name}` '
        '(${app.repository} at `${app.commit}`). Run: $runUrl',
      );
    } else {
      out.writeln(
        'The real-app gate passed for `${app.name}` on every host. Run: '
        '$runUrl',
      );
    }
    out.writeln();
    for (final BuildResult r
        in results..sort((a, b) => a.host.compareTo(b.host))) {
      final String what = switch (r.status) {
        BuildStatus.ok => 'built, every check passed',
        BuildStatus.known => 'failed as known (${r.knownIssue})',
        BuildStatus.failed =>
          r.command == null
              ? 'failed before the build'
              : 'failed in "${r.command}"',
      };
      out.writeln('- **${r.host}**: $what');
      if (r.status == BuildStatus.failed && r.message.isNotEmpty) {
        out
          ..writeln()
          ..writeln('  ```')
          ..writeln(
            r.message.trimRight().split('\n').map((l) => '  $l').join('\n'),
          )
          ..writeln('  ```');
      }
      for (final String issue in r.notSeen) {
        out.writeln(
          '  - the known failure of $issue did not happen: take it out of '
          '`real_apps/${app.name}/app.yaml`',
        );
      }
    }
    for (final String host in missingHosts) {
      out.writeln(
        '- **$host**: no report; the job stopped before the end (time limit, '
        'a cancelled run, a runner that went away)',
      );
    }
    for (final String issue in closedIssues) {
      out.writeln(
        '- `real_apps/${app.name}/app.yaml` has a known failure of $issue, '
        'which is closed: reopen it, or take the failure out',
      );
    }
    if (red) {
      out
        ..writeln()
        ..writeln(
          'A failure that is new work for the rules gets an issue of its own '
          'and an entry in `known_failures` of `app.yaml` (see the README '
          'of `real_apps/`).',
        );
    }
    return out.toString();
  }
}

/// The reports of a run: every `*.json` under [dir].
List<BuildResult> readReports(String dir) {
  if (!Directory(dir).existsSync()) return const [];
  return [
    for (final File f in Directory(
      dir,
    ).listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.json'))
        BuildResult.fromJson(
          jsonDecode(f.readAsStringSync()) as Map<String, Object?>,
        ),
  ];
}

/// What the reports say about [app]; [isOpen] tells whether an issue (by
/// number) is open.
AppVerdict judgeApp(
  RealApp app,
  List<BuildResult> reports,
  bool Function(int issue) isOpen,
) {
  final List<BuildResult> results = reports
      .where((r) => r.app == app.name)
      .toList();
  final Set<String> reported = results.map((r) => r.host).toSet();
  return AppVerdict(
    app: app,
    results: results,
    missingHosts: [
      for (final String host in app.hosts)
        if (!reported.contains(host)) host,
    ],
    closedIssues: [
      for (final KnownFailure known in app.knownFailures)
        if (!isOpen(known.issueNumber)) known.issue,
    ],
  );
}

/// For each app under [appsDir]: a red verdict opens its issue or comments on
/// the open one; a green one closes the open one. Returns how many apps are
/// red. `gh` acts on the repository `GH_REPO` names.
Future<int> reportIssues({
  required String appsDir,
  required String reportsDir,
  required String runUrl,
  String gh = 'gh',
}) async {
  final List<BuildResult> reports = readReports(reportsDir);
  final List<_Issue> open = await _openIssues(gh);
  var red = 0;
  for (final String name in listRealApps(appsDir)) {
    final RealApp app = loadRealApp(appsDir, name);
    final states = <int, bool>{};
    for (final KnownFailure known in app.knownFailures) {
      states[known.issueNumber] = await _isOpen(gh, known.issueNumber);
    }
    final AppVerdict verdict = judgeApp(app, reports, (n) => states[n]!);
    final String title = issueTitle(name);
    final int? number = open
        .where((i) => i.title == title)
        .map((i) => i.number)
        .firstOrNull;
    final String body = verdict.body(runUrl);
    if (verdict.red) {
      red++;
      if (number != null) {
        await _gh(gh, ['issue', 'comment', '$number', '--body', body]);
      } else {
        await _gh(gh, [
          'label',
          'create',
          issueLabel,
          '--force',
          '--color',
          'D93F0B',
          '--description',
          'The weekly real-app gate fails',
        ]);
        await _gh(gh, [
          'issue',
          'create',
          '--title',
          title,
          '--label',
          issueLabel,
          '--body',
          '$body\nWritten by the real-app gate (`real-apps.yaml`).',
        ]);
      }
    } else if (number != null) {
      await _gh(gh, ['issue', 'comment', '$number', '--body', body]);
      await _gh(gh, ['issue', 'close', '$number']);
    }
    stdout.writeln(
      'real_apps: $name ${verdict.red ? 'red' : 'green'}'
      '${number == null ? '' : ' (issue #$number)'}',
    );
  }
  return red;
}

typedef _Issue = ({int number, String title});

Future<List<_Issue>> _openIssues(String gh) async {
  final String out = await _gh(gh, [
    'issue',
    'list',
    '--state',
    'open',
    '--label',
    issueLabel,
    '--limit',
    '100',
    '--json',
    'number,title',
  ]);
  return [
    for (final Map<String, Object?> item
        in (jsonDecode(out) as List<Object?>).cast<Map<String, Object?>>())
      (number: item['number']! as int, title: item['title']! as String),
  ];
}

Future<bool> _isOpen(String gh, int issue) async =>
    (await _gh(gh, [
      'issue',
      'view',
      '$issue',
      '--json',
      'state',
      '--jq',
      '.state',
    ])).trim() ==
    'OPEN';

Future<String> _gh(String gh, List<String> args) async {
  final ProcessResult r = await Process.run(
    gh,
    args,
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (r.exitCode != 0) {
    throw RealAppException(
      '$gh ${args.take(2).join(' ')} failed (${r.exitCode}): ${r.stderr}',
    );
  }
  return r.stdout as String;
}
