/// Opens, updates or closes one issue per real app from the reports of a run.
library;

import 'dart:convert';
import 'dart:io';

import 'package:e2e_runner/spec.dart';
import 'package:path/path.dart' as p;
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
    this.badReports = const [],
  });

  /// The app.
  final RealApp app;

  /// The reports of its builds in this run.
  final List<BuildResult> results;

  /// Hosts of the app with no report: their job did not get to write one.
  final List<String> missingHosts;

  /// Issues of known failures that are not open any more.
  final List<String> closedIssues;

  /// Report files of the app that could not be read, with why.
  final List<String> badReports;

  /// Whether the app needs its issue: a build failed in a way no known failure
  /// covers, a job left no report or a bad one, or a known failure links a
  /// closed issue.
  bool get red =>
      missingHosts.isNotEmpty ||
      closedIssues.isNotEmpty ||
      badReports.isNotEmpty ||
      results.any((r) => r.status == BuildStatus.failed);

  /// The text of the issue or of its comment. What a build printed is
  /// shown only through [quoteOutput].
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
      if (r.failures.isEmpty) {
        out.writeln('- **${r.host}**: built, every check passed');
      }
      for (final StepFailure f in r.failures) {
        final step = f.command == null
            ? 'failed before its commands'
            : 'failed in "${f.command}"';
        if (f.knownIssue != null) {
          out.writeln('- **${r.host}**: $step as known (${f.knownIssue})');
          continue;
        }
        out.writeln('- **${r.host}**: $step');
        if (f.message.isNotEmpty) {
          out
            ..writeln()
            ..writeln(quoteOutput(f.message, indent: '  '));
        }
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
    for (final String bad in badReports) {
      out.writeln('- a report that could not be read: $bad');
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

/// The most characters of a build's output an issue shows: the end of it.
const int maxQuotedOutput = 3000;

/// [text], which a build of someone else's code printed, as a code block that
/// it cannot leave: the fence is longer than any run of backticks in it, and
/// it holds the last [maxQuotedOutput] characters only, with no control
/// characters, no mention (`@` gets a zero-width space after it) and no link
/// (nor `://` nor `www.` stays whole). Each line starts with [indent].
String quoteOutput(String text, {String indent = ''}) {
  String t = text.trimRight();
  if (t.length > maxQuotedOutput) {
    t = '...${t.substring(t.length - maxQuotedOutput)}';
  }
  t = t
      .replaceAll(
        RegExp(r'[\x00-\x08\x0B-\x1F\x7F\u202A-\u202E\u2066-\u2069]'),
        '?',
      )
      .replaceAll('@', '@\u200B')
      .replaceAll('://', ':\u200B//')
      .replaceAll(RegExp(r'www\.', caseSensitive: false), 'www\u200B.');
  var longest = 0;
  for (final Match m in RegExp('`+').allMatches(t)) {
    if (m.group(0)!.length > longest) longest = m.group(0)!.length;
  }
  final String fence = '`' * (longest < 3 ? 3 : longest + 1);
  return [
    '$indent$fence',
    for (final String line in t.split('\n')) '$indent$line',
    '$indent$fence',
  ].join('\n');
}

/// The reports of a run, from every `*.json` under a directory: those read,
/// and the files that could not be, each with why.
typedef Reports = ({List<BuildResult> results, Map<String, String> bad});

/// Reads the reports under [dir]. A file that is not a report is put in
/// `bad` and the others are still read.
Reports readReports(String dir) {
  final results = <BuildResult>[];
  final bad = <String, String>{};
  if (!Directory(dir).existsSync()) return (results: results, bad: bad);
  final List<File> files =
      Directory(dir)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    try {
      results.add(
        BuildResult.fromJson(
          jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
        ),
      );
    } on Object catch (error) {
      final String why = error.toString().split('\n').first;
      bad[p.basename(file.path)] = why.length > 200
          ? '${why.substring(0, 200)}...'
          : why;
    }
  }
  return (results: results, bad: bad);
}

/// Why [r] cannot be a report of [app], or null: a host, a command, or an
/// issue that `app.yaml` and `e2e.yaml` do not name.
String? _invalid(BuildResult r, RealApp app) {
  if (!app.hosts.contains(r.host)) return 'host "${r.host}" is no host of it';
  final Set<String> commands = loadE2eSpec(
    app.spec,
  ).commands.map((c) => c.name).toSet();
  final Set<String> issues = {for (final k in app.knownFailures) k.issue};
  for (final StepFailure f in r.failures) {
    if (f.command != null && !commands.contains(f.command)) {
      return 'command "${f.command}" is no command of its e2e.yaml';
    }
    if (f.knownIssue != null && !issues.contains(f.knownIssue)) {
      return 'issue ${f.knownIssue} is no known failure of it';
    }
  }
  if (!r.notSeen.every(issues.contains)) {
    return 'not_seen names an issue that is no known failure of it';
  }
  return null;
}

/// What [reports] say about [app]; [isOpen] tells whether an issue (by
/// number) is open. A report file named `<app>-...` that could not be read,
/// or that names what the app does not have, makes the app red.
AppVerdict judgeApp(
  RealApp app,
  Reports reports,
  bool Function(int issue) isOpen,
) {
  final results = <BuildResult>[];
  final badReports = <String>[
    for (final MapEntry<String, String> e in reports.bad.entries)
      if (e.key.startsWith('${app.name}-')) '`${e.key}`: ${e.value}',
  ];
  for (final BuildResult r in reports.results.where((r) => r.app == app.name)) {
    final String? why = _invalid(r, app);
    if (why == null) {
      results.add(r);
    } else {
      badReports.add('a report of ${app.name}: $why');
    }
  }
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
    badReports: badReports,
  );
}

/// For each app under [appsDir]: a red verdict opens its issue or comments on
/// the open one; a green one closes the open one. Returns how many apps are
/// red; throws a [RealAppException] after the others when acting on one app
/// failed. `gh` acts on the repository `GH_REPO` names.
Future<int> reportIssues({
  required String appsDir,
  required String reportsDir,
  required String runUrl,
  String gh = 'gh',
}) async {
  final Reports reports = readReports(reportsDir);
  for (final MapEntry<String, String> e in reports.bad.entries) {
    stderr.writeln('real_apps: ${e.key} is no report: ${e.value}');
  }
  final List<_Issue> open = await _openIssues(gh);
  var red = 0;
  final failed = <String>[];
  for (final String name in listRealApps(appsDir)) {
    try {
      red += await _reportApp(gh, appsDir, name, reports, open, runUrl);
    } on Object catch (error) {
      // One app's trouble (its app.yaml, a gh call) leaves the others be.
      failed.add(name);
      stderr.writeln('real_apps: $name: the report failed: $error');
    }
  }
  if (failed.isNotEmpty) {
    throw RealAppException('the report failed for ${failed.join(', ')}');
  }
  return red;
}

/// Acts on [name]'s issue; returns 1 when the app is red, else 0.
Future<int> _reportApp(
  String gh,
  String appsDir,
  String name,
  Reports reports,
  List<_Issue> open,
  String runUrl,
) async {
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
  return verdict.red ? 1 : 0;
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
