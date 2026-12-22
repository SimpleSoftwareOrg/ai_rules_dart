/// The decisions of a release, as functions of tags, commits and releases.
///
/// Nothing here runs git; `bin/release.dart` collects the facts.
library;

import 'package:release/modules.dart';

final _feature = RegExp(r'^feat(\([^)]+\))?!?: ');
final _breaking = RegExp(r'^[a-z]+(\([^)]+\))?!: ');

/// One commit: its subject line and its `Changelog:` trailer values.
typedef Commit = ({String subject, List<String> entries});

/// The newest version of [module]: its baseline, or a tag of its own that is
/// newer. A refused release leaves its tag in git, so its number stays used.
Version latestVersion(ReleaseModule module, Iterable<String> tags) {
  var latest = module.baseline;
  for (final tag in tags) {
    final Version? v = module.versionOfTag(tag);
    if (v != null && compareVersions(v, latest) > 0) latest = v;
  }
  return latest;
}

/// Why [version] cannot be the next release of [module], or null when it can.
String? tagProblem(
  ReleaseModule module,
  String version,
  Iterable<String> tags,
) {
  final Version? v = parseVersion(version);
  if (v == null) {
    return 'Version must look like v1.2.3, got "$version"';
  }
  final String tag = module.tagOf(v);
  if (tags.any((t) => t.trim() == tag)) return 'Tag $tag exists';
  final Version latest = latestVersion(module, tags);
  if (compareVersions(v, latest) <= 0) {
    return '$version is not newer than ${showVersion(latest)}, the latest '
        'release of ${module.name}';
  }
  return null;
}

/// The version to release after [latest] for [commits], or null when none of
/// them carries a `Changelog:` entry other than `skip`.
///
/// A `feat` or breaking (`!`) commit bumps the minor while the major is 0 (a
/// breaking one bumps the major from 1.0 on), anything else the patch.
Version? nextVersion(Version latest, List<Commit> commits) {
  final bool notable = commits.any(
    (c) => c.entries.any((e) => e.isNotEmpty && e != 'skip'),
  );
  if (!notable) return null;
  final bool breaking = commits.any((c) => _breaking.hasMatch(c.subject));
  final bool feature = commits.any((c) => _feature.hasMatch(c.subject));
  if (breaking && latest.major > 0) {
    return (major: latest.major + 1, minor: 0, patch: 0);
  }
  if (breaking || feature) {
    return (major: latest.major, minor: latest.minor + 1, patch: 0);
  }
  return (major: latest.major, minor: latest.minor, patch: latest.patch + 1);
}

final _floorEntry = RegExp(
  r'^Requires `ai_rules_dart` (\d+\.\d+\.\d+) or newer\.?$',
);

/// The version of the changelog entry of a floor commit (`chore(flutter):
/// require ai_rules_dart X`), or null for any other entry.
///
/// The floor is what rules_flutter asks of rules_dart, so the entry is news
/// for rules_flutter alone, though the commit also touches rules_dart.
Version? floorOfEntry(String entry) {
  final String? version = _floorEntry.firstMatch(entry.trim())?[1];
  return version == null ? null : parseVersion('v$version');
}

/// [commits] without the floor entries when [module] is not rules_flutter.
List<Commit> moduleEntries(ReleaseModule module, List<Commit> commits) {
  if (module.name == 'rules_flutter') return commits;
  return [
    for (final c in commits)
      (
        subject: c.subject,
        entries: [
          for (final e in c.entries)
            if (floorOfEntry(e) == null) e,
        ],
      ),
  ];
}

/// The notes git-cliff wrote for [module], with the floor lines a reader needs:
/// none for rules_dart, and only the newest floor for rules_flutter. A heading
/// whose lines are all gone goes with them.
String tidyNotes(ReleaseModule module, String notes) {
  Version? floorOf(String line) =>
      line.startsWith('- ') ? floorOfEntry(line.substring(2)) : null;

  final List<String> lines = notes.split('\n');
  Version? newest;
  if (module.name == 'rules_flutter') {
    for (final line in lines) {
      final Version? v = floorOf(line);
      if (v != null && (newest == null || compareVersions(v, newest) > 0)) {
        newest = v;
      }
    }
  }
  var kept = false;
  final out = <String>[];
  for (final line in lines) {
    final Version? v = floorOf(line);
    if (v != null) {
      if (kept || newest == null || compareVersions(v, newest) != 0) continue;
      kept = true;
    }
    out.add(line);
  }
  if (out.length == lines.length) return notes;

  var dropped = false;
  for (var i = out.length - 1; i >= 0; i--) {
    if (!out[i].startsWith('### ')) continue;
    var next = i + 1;
    while (next < out.length && out[next].isEmpty) {
      next++;
    }
    if (next < out.length && out[next].startsWith('- ')) continue;
    out.removeRange(i, next);
    dropped = true;
  }
  if (dropped && !out.any((l) => l.startsWith('### '))) {
    final int title = out.indexWhere((l) => l.startsWith('## '));
    var next = title + 1;
    while (next < out.length && out[next].isEmpty) {
      next++;
    }
    out.replaceRange(title + 1, next, ['', 'No user-facing changes.', '', '']);
  }
  return out.join('\n');
}

/// Where release notes start: the git ref of the newest published release of
/// [module], older than [before] when that is given.
///
/// [published] are the tags that have a published (not draft) release; a tag
/// the release gate refused is in git and not here, so its commits stay in the
/// notes. Without a release of its own the notes start at the module's
/// baseline commit. Returns a tag or a commit.
String notesBase(
  ReleaseModule module,
  Iterable<String> published, {
  Version? before,
}) {
  String ref = module.baselineCommit;
  var best = module.baseline;
  for (final tag in published) {
    final Version? v = module.versionOfTag(tag);
    if (v == null) continue;
    final bool older = before == null || compareVersions(v, before) < 0;
    if (older && compareVersions(v, best) > 0) {
      best = v;
      ref = tag.trim();
    }
  }
  return ref;
}
