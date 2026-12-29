/// Bazel's test protocol, for a suite `flutter_test_runner.dart` runs by
/// walking `package:test`'s tree itself.
///
/// `dart_test` gets the same behaviour by running `package:test`'s own runner
/// (`--name`, `--total-shards`/`--shard-index`, a JSON reporter converted to
/// JUnit). `flutter_test` speaks the `RemoteListener` protocol directly, so it
/// applies those rules here, the way that runner applies them:
///
/// - `TESTBRIDGE_TEST_ONLY` (`--test_filter`) is a regular expression matched
///   against each test's full name, as `--name` is.
/// - `FLUTTER_TEST_EXCLUDE_TAGS` drops every test matching any of its
///   selectors, as `flutter test --exclude-tags` does. `FLUTTER_TEST_TAGS`
///   keeps only tests matching all of its selectors, as `--tags` does: several
///   entries (or comma-separated values) name the intersection, and each entry
///   is a `package:test` boolean selector (`a && b`, `a || b`, `!a`,
///   parentheses). Tags are each entry's `metadata` tags as `package:test`
///   sends them, inherited down the tree, so library-level `@Tags` on the root
///   group reach every test. Exclusion wins over inclusion.
///
///   A `--test_env` value for either key overrides the rule's `include_tags` /
///   `exclude_tags` attribute, which the rule forwards under the `_ATTR` names
///   below: Bazel lets a rule-set variable win over `--test_env` for the same
///   key, so sharing one key would make the attribute shadow the flag.
///   Presence decides — even an empty `--test_env=FLUTTER_TEST_TAGS=` clears
///   the attribute — because only presence survives the merge.
///
///   An `include_tags` attribute selection that matches no test in the suite
///   fails the run: across one target a tag name nobody carries is a typo, and
///   a suite that silently runs nothing hides it. A selection that comes only
///   from `--test_env` — one flag value applied across many targets — still
///   passes with a note when it matches nothing, as does a `--test_filter`
///   that matches nothing: most of those targets were never meant to match.
/// - `TEST_TOTAL_SHARDS`/`TEST_SHARD_INDEX` give each shard a contiguous share
///   of the tests the filter left, as `--total-shards`/`--shard-index` do.
/// - A group left with no test is dropped, and its `setUpAll`/`tearDownAll`
///   with it.
/// - Each case goes to `XML_OUTPUT_FILE` as JUnit XML, in the shape
///   `dart_test` writes.
library;

import 'dart:convert';
import 'dart:io';

import 'package:boolean_selector/boolean_selector.dart';

/// Which of a suite's tests this run executes.
class TestSelection {
  TestSelection({
    this.filter,
    this.totalShards = 1,
    this.shardIndex = 0,
    this.includeSelectors = const [],
    this.excludeSelectors = const [],
    this.includeFromAttribute = false,
  }) {
    if (totalShards < 1 || shardIndex < 0 || shardIndex >= totalShards) {
      throw FormatException(
        'shard $shardIndex of $totalShards is not a shard Bazel would ask for',
      );
    }
  }

  /// Reads Bazel's variables out of [env].
  ///
  /// `FLUTTER_TEST_TAGS` / `FLUTTER_TEST_EXCLUDE_TAGS` come from `--test_env`
  /// and override the rule's attributes, which arrive under
  /// `FLUTTER_TEST_TAGS_ATTR` / `FLUTTER_TEST_EXCLUDE_TAGS_ATTR` (see the
  /// class doc): presence decides, so an empty `--test_env` value clears the
  /// attribute rather than falling back to it.
  ///
  /// Throws [FormatException] for a filter that is not a regular expression, a
  /// tag entry that is not a boolean selector, or shard numbers that are not
  /// numbers: a run that guessed would report a selection that never happened.
  factory TestSelection.fromEnvironment(
    Map<String, String> env, {
    bool allShards = false,
  }) {
    final String? pattern = env['TESTBRIDGE_TEST_ONLY'];
    RegExp? filter;
    if (pattern != null && pattern.isNotEmpty) {
      try {
        filter = RegExp(pattern);
      } on FormatException catch (e) {
        throw FormatException(
          '--test_filter "$pattern" is not a regular expression: ${e.message}',
        );
      }
    }
    final ({bool fromAttribute, List<BooleanSelector> selectors}) include =
        _tagSelection(env, 'FLUTTER_TEST_TAGS');
    final ({bool fromAttribute, List<BooleanSelector> selectors}) exclude =
        _tagSelection(env, 'FLUTTER_TEST_EXCLUDE_TAGS');
    final String? total = allShards ? null : env['TEST_TOTAL_SHARDS'];
    if (total == null) {
      return TestSelection(
        filter: filter,
        includeSelectors: include.selectors,
        excludeSelectors: exclude.selectors,
        includeFromAttribute: include.fromAttribute,
      );
    }
    final int? totalShards = int.tryParse(total);
    final int? shardIndex = int.tryParse(env['TEST_SHARD_INDEX'] ?? '');
    if (totalShards == null || shardIndex == null) {
      throw FormatException(
        'TEST_TOTAL_SHARDS "$total" and TEST_SHARD_INDEX '
        '"${env['TEST_SHARD_INDEX']}" must both be numbers',
      );
    }
    return TestSelection(
      filter: filter,
      totalShards: totalShards,
      shardIndex: shardIndex,
      includeSelectors: include.selectors,
      excludeSelectors: exclude.selectors,
      includeFromAttribute: include.fromAttribute,
    );
  }

  final RegExp? filter;
  final int totalShards;
  final int shardIndex;

  /// Only tests matching all of these `package:test` boolean selectors run,
  /// as `flutter test --tags` keeps them. Empty means tags keep everything.
  final List<BooleanSelector> includeSelectors;

  /// Tests matching any of these `package:test` boolean selectors never run,
  /// as `flutter test --exclude-tags` drops them. Wins over
  /// [includeSelectors].
  final List<BooleanSelector> excludeSelectors;

  /// Whether the include selection came from the rule's `include_tags`
  /// attribute rather than `--test_env`: the attribute names one target's
  /// tags, so a selection matching nothing is a typo and [select] fails
  /// instead of passing an empty suite. A `--test_env` value names tags
  /// across many targets, so matching nothing there still passes.
  final bool includeFromAttribute;

  /// Whether this run asked for less than the whole suite. A selection that
  /// matches nothing is then a pass, not a failure — unless it is an
  /// attribute include selection (see [includeFromAttribute]):
  /// `bazel test //... --test_filter=x` has to pass every target the filter
  /// does not touch, and a shard can draw no case at all.
  bool get narrows =>
      filter != null ||
      totalShards > 1 ||
      includeSelectors.isNotEmpty ||
      excludeSelectors.isNotEmpty;

  /// [root], a `RemoteListener` group tree, cut down to the tests this run
  /// executes. Null when none is left.
  ///
  /// Throws [FormatException] when the include selection came from the rule's
  /// attribute and no test in the suite matches it: a tag name nobody carries
  /// is a typo, and passing an empty suite would hide it. The check runs
  /// before sharding, so a shard that draws no share of a matching selection
  /// still passes.
  Map<String, dynamic>? select(Map<String, dynamic> root) {
    final found = <_Candidate>[];
    _collect(root, const {}, found);
    final List<Map<Object?, Object?>> matching = [
      for (final candidate in found)
        if (_keptByTags(candidate.tags) &&
            (filter?.hasMatch(candidate.test['name'] as String? ?? '') ?? true))
          candidate.test,
    ];
    if (matching.isEmpty &&
        includeFromAttribute &&
        !found.any((candidate) => _keptByInclude(candidate.tags))) {
      throw FormatException(
        'include_tags ${includeSelectors.map((s) => '"$s"').join(', ')} '
        'matches no test in this suite; check the tag spelling',
      );
    }
    final double share = matching.length / totalShards;
    final int start = (share * shardIndex).round();
    final int end = (share * (shardIndex + 1)).round();
    // By identity, and over the entries as decoded: a `cast` view is a new
    // object each time, so two walks would never find each other's.
    final chosen = Set<Map<Object?, Object?>>.identity()
      ..addAll(matching.sublist(start, end));
    return _prune(root, chosen);
  }

  /// Whether a test carrying [tags] survives this run's include selection:
  /// every include selector must match, as `flutter test --tags` intersects
  /// them.
  bool _keptByInclude(Set<String> tags) =>
      includeSelectors.every((s) => s.evaluate(tags.contains));

  /// Whether a test carrying [tags] survives this run's tag selection:
  /// dropped when any exclude selector matches, kept only when every include
  /// selector matches. Exclusion wins, as `flutter test` resolves it.
  bool _keptByTags(Set<String> tags) {
    if (excludeSelectors.any((s) => s.evaluate(tags.contains))) return false;
    if (!_keptByInclude(tags)) return false;
    return true;
  }

  /// One comma-separated tag selection as `package:test` boolean selectors:
  /// entries split on commas, whitespace trimmed, empty entries dropped, so
  /// `golden, slow` and `golden,,slow,` select the same intersection.
  /// Several entries mean ALL of them, each a boolean selector (`a && b`,
  /// `a || b`, `!a`, parentheses), as `flutter test --tags` intersects them.
  ///
  /// Throws [FormatException] naming [key] and the offending entry when one
  /// is not a boolean selector.
  static List<BooleanSelector> _parseTagSelectors(String? raw, String key) {
    if (raw == null || raw.isEmpty) return const [];
    final selectors = <BooleanSelector>[];
    for (final String part in raw.split(',')) {
      final String expression = part.trim();
      if (expression.isEmpty) continue;
      try {
        selectors.add(BooleanSelector.parse(expression));
      } on FormatException catch (e) {
        throw FormatException(
          '$key "$expression" is not a boolean tag selector: ${e.message}',
        );
      }
    }
    return selectors;
  }

  /// The tag selection for [key] (`FLUTTER_TEST_TAGS` or
  /// `FLUTTER_TEST_EXCLUDE_TAGS`): the `--test_env` value when present, else
  /// the rule's attribute under `<key>_ATTR`. Presence decides, so an empty
  /// `--test_env` value clears the attribute.
  static ({List<BooleanSelector> selectors, bool fromAttribute}) _tagSelection(
    Map<String, String> env,
    String key,
  ) {
    if (env.containsKey(key)) {
      return (
        selectors: _parseTagSelectors(env[key], key),
        fromAttribute: false,
      );
    }
    final List<BooleanSelector> selectors = _parseTagSelectors(
      env['${key}_ATTR'],
      key,
    );
    return (selectors: selectors, fromAttribute: selectors.isNotEmpty);
  }

  /// The `tags` `package:test` reports in [entry]'s `metadata`, or none when
  /// the entry carries none. Groups and tests alike carry them; the caller
  /// unions them down the tree.
  static Set<String> _tagsOf(Map<Object?, Object?> entry) {
    final Object? metadata = entry['metadata'];
    if (metadata is! Map) return const {};
    final dynamic tags = metadata['tags'];
    if (tags is! List) return const {};
    return {
      for (final tag in tags)
        if (tag is String) tag,
    };
  }

  static void _collect(
    Map<Object?, Object?> group,
    Set<String> inherited,
    List<_Candidate> into,
  ) {
    final Set<String> own = {...inherited, ..._tagsOf(group)};
    for (final Map<Object?, Object?> m
        in (group['entries'] as List? ?? const [])
            .cast<Map<Object?, Object?>>()) {
      if (m['type'] == 'group') {
        _collect(m, own, into);
      } else {
        into.add(_Candidate(m, {...own, ..._tagsOf(m)}));
      }
    }
  }

  /// Whether [root] contains at least one test entry before filtering, tags,
  /// or sharding are applied.
  static bool suiteHasTests(Map<String, dynamic> root) => _hasTestEntry(root);

  static bool _hasTestEntry(Map<Object?, Object?> group) {
    for (final Map<Object?, Object?> m
        in (group['entries'] as List? ?? const [])
            .cast<Map<Object?, Object?>>()) {
      if (m['type'] == 'group') {
        if (_hasTestEntry(m)) return true;
      } else {
        return true;
      }
    }
    return false;
  }

  static Map<String, dynamic>? _prune(
    Map<Object?, Object?> group,
    Set<Map<Object?, Object?>> chosen,
  ) {
    final kept = <Object?>[];
    for (final Map<Object?, Object?> m
        in (group['entries'] as List? ?? const [])
            .cast<Map<Object?, Object?>>()) {
      if (m['type'] == 'group') {
        final Map<String, dynamic>? child = _prune(m, chosen);
        if (child != null) kept.add(child);
      } else if (chosen.contains(m)) {
        kept.add(m);
      }
    }
    if (kept.isEmpty) return null;
    return {...group.cast<String, dynamic>(), 'entries': kept};
  }
}

/// Selects tests in [root] using [selection], or reports why none run.
///
/// When `null` is returned:
/// - invalid or unmatched `include_tags` attributes invoke [onError],
/// - a suite that discovered zero tests before narrowing invokes [onError]
///   (even under `--test_filter`, tags, or sharding), and
/// - a non-empty suite narrowed to empty by [selection] invokes
///   [onEmptySelection] so the run passes cleanly.
Map<String, dynamic>? selectSuiteTests({
  required TestSelection selection,
  required Map<String, dynamic> root,
  required String runnerName,
  required void Function(String message) onError,
  required void Function() onEmptySelection,
  void Function(String line)? log,
}) {
  try {
    final Map<String, dynamic>? selected = selection.select(root);
    if (selected != null) return selected;
  } on FormatException catch (e) {
    onError(e.message);
    return null;
  }
  if (!TestSelection.suiteHasTests(root)) {
    onError('test suite contains zero tests.');
  } else if (selection.narrows) {
    onEmptySelection();
    final void Function(String) writeLine = log ?? stdout.writeln;
    writeLine(
      "$runnerName: no test case in this suite matches this run's "
      '--test_filter, tags or shard.',
    );
  }
  return null;
}

/// One test in a `RemoteListener` tree with the tags it inherits: its own
/// `metadata` tags plus every enclosing group's, root included.
class _Candidate {
  _Candidate(this.test, this.tags);

  final Map<Object?, Object?> test;
  final Set<String> tags;
}

/// The suite's library-level `@Tags`, extracted at build time over the test's
/// `main` (`extract_library_tags.dart`) and named by `FLUTTER_TEST_LIBRARY_TAGS`.
///
/// The runner sends these in the `RemoteListener` initial message, where they
/// become the root group's metadata and every test inherits them — the way
/// `test_core` hands `parseMetadata`'s result to the test isolate. Empty when
/// the rule sets no file, so a hand-run runner still works.
///
/// Throws [FormatException] when the file is missing or malformed: a run that
/// guessed at the suite's tags would report a selection that never happened.
Set<String> readLibraryTags(
  Map<String, String> env,
  String Function(String) rlocation,
) {
  final String? key = env['FLUTTER_TEST_LIBRARY_TAGS'];
  if (key == null || key.isEmpty) return const {};
  final file = File(rlocation(key));
  if (!file.existsSync()) {
    throw FormatException(
      'FLUTTER_TEST_LIBRARY_TAGS names "$key", which is not in runfiles',
    );
  }
  final dynamic decoded = json.decode(file.readAsStringSync());
  if (decoded is! Map || decoded['tags'] is! List) {
    throw FormatException(
      'FLUTTER_TEST_LIBRARY_TAGS names "$key", which does not hold '
      '{"tags": [...]}',
    );
  }
  return {
    for (final tag in decoded['tags'] as List)
      if (tag is String) tag,
  };
}

/// Snapshot filenames `FlutterTestSnapshot` writes inside
/// `FLUTTER_TEST_SNAPSHOT`, passed to `flutter_tester` under
/// `--snapshot-asset-path`.
const vmSnapshotDataFile = 'vm_snapshot_data.bin';
const vmSnapshotInstrFile = 'vm_snapshot_instructions.bin';
const isolateSnapshotDataFile = 'isolate_snapshot_data.bin';
const isolateSnapshotInstrFile = 'isolate_snapshot_instructions.bin';

/// The files `flutter_tester` takes for its four snapshot flags, relative to
/// the snapshot directory.
typedef SnapshotFiles = ({
  String vmData,
  String vmInstr,
  String isolateData,
  String isolateInstr,
});

/// The framework's core snapshot as `gen_snapshot` writes it on Flutter 3.47
/// and later: two files that hold the VM and the isolate snapshot together,
/// so the isolate flags name the VM files too (#1358).
const SnapshotFiles sharedCoreSnapshot = (
  vmData: vmSnapshotDataFile,
  vmInstr: vmSnapshotInstrFile,
  isolateData: vmSnapshotDataFile,
  isolateInstr: vmSnapshotInstrFile,
);

/// The framework's core snapshot as `gen_snapshot` writes it on Flutter 3.44:
/// the isolate snapshot in two files of its own.
const SnapshotFiles splitCoreSnapshot = (
  vmData: vmSnapshotDataFile,
  vmInstr: vmSnapshotInstrFile,
  isolateData: isolateSnapshotDataFile,
  isolateInstr: isolateSnapshotInstrFile,
);

/// The runfiles the `flutter_test` rule hands the runner, resolved to paths.
///
/// `tester`, `icu` and `dill` are always set. `snapshotDir` and
/// `snapshotFiles` are set when the rule runs from the framework's core
/// snapshot (`FLUTTER_TEST_SNAPSHOT`).
/// `baseDill` is set when the rule shares a base dill the runner combines the
/// test kernel with; null means a whole-program kernel or snapshot run.
/// `part` is set when the rule links against a shared library part
/// (`FLUTTER_TEST_PART`); null means no shared part.
/// `assetsDir` is set when the bundle ships a Flutter assets tree.
typedef TestRunfiles = ({
  String tester,
  String icu,
  String dill,
  String? baseDill,
  String? part,
  String? snapshotDir,
  SnapshotFiles? snapshotFiles,
  String? assetsDir,
});

/// Resolves every runfile the `flutter_test` rule hands the runner.
///
/// The rule always sets `FLUTTER_TEST_DILL`, `FLUTTER_TEST_TESTER` and
/// `FLUTTER_TEST_ICU` (files), and sets `FLUTTER_TEST_SNAPSHOT` (a directory
/// holding the framework's core snapshot: [sharedCoreSnapshot]'s two files, or
/// [splitCoreSnapshot]'s four when the isolate files are there) when running
/// from it, `FLUTTER_TEST_BASE_DILL` (a file) when it shares a base dill,
/// `FLUTTER_TEST_PART` (a file or symlink) when it links a shared part,
/// and `FLUTTER_TEST_ASSETS` (a directory) when the bundle ships one. Each
/// value is a runfiles key, resolved through [rlocation]; [exists] probes the
/// resolved path, so tests drive this without runfiles.
///
/// Throws [FormatException] naming the variable, the runfiles key and the
/// resolved path when one is missing: a delta kernel run on its own, or a
/// `flutter_tester` error far from the file that never arrived, would hide
/// which input went missing. Unset or empty `FLUTTER_TEST_BASE_DILL`,
/// `FLUTTER_TEST_PART`, `FLUTTER_TEST_SNAPSHOT` and `FLUTTER_TEST_ASSETS` mean
/// absent.
TestRunfiles resolveTestRunfiles(
  Map<String, String> env,
  String Function(String) rlocation,
  bool Function(String) exists,
) {
  String requiredFile(String variable) {
    final String? key = env[variable];
    if (key == null || key.isEmpty) {
      throw FormatException(
        '$variable must be set; the flutter_test rule always sets it',
      );
    }
    return _existingRunfile(variable, key, rlocation, exists);
  }

  final String? baseDillKey = env['FLUTTER_TEST_BASE_DILL'];
  final String? partKey = env['FLUTTER_TEST_PART'];
  final String? snapshotKey = env['FLUTTER_TEST_SNAPSHOT'];
  final String? assetsKey = env['FLUTTER_TEST_ASSETS'];
  final String? snapshotDir = (snapshotKey == null || snapshotKey.isEmpty)
      ? null
      : _existingRunfile(
          'FLUTTER_TEST_SNAPSHOT',
          snapshotKey,
          rlocation,
          exists,
        );
  return (
    tester: requiredFile('FLUTTER_TEST_TESTER'),
    icu: requiredFile('FLUTTER_TEST_ICU'),
    dill: requiredFile('FLUTTER_TEST_DILL'),
    baseDill: (baseDillKey == null || baseDillKey.isEmpty)
        ? null
        : _existingRunfile(
            'FLUTTER_TEST_BASE_DILL',
            baseDillKey,
            rlocation,
            exists,
          ),
    part: (partKey == null || partKey.isEmpty)
        ? null
        : _existingRunfile(
            'FLUTTER_TEST_PART',
            partKey,
            rlocation,
            exists,
          ),
    snapshotDir: snapshotDir,
    snapshotFiles: snapshotDir == null
        ? null
        : _existingSnapshotFiles(snapshotKey!, snapshotDir, exists),
    assetsDir: (assetsKey == null || assetsKey.isEmpty)
        ? null
        : _existingRunfile(
            'FLUTTER_TEST_ASSETS',
            assetsKey,
            rlocation,
            exists,
          ),
  );
}

/// The snapshot files in [dir]: [splitCoreSnapshot] when either isolate file
/// is there, else [sharedCoreSnapshot].
///
/// Throws [FormatException] naming `FLUTTER_TEST_SNAPSHOT`, [key] and the
/// missing file when the layout is incomplete.
SnapshotFiles _existingSnapshotFiles(
  String key,
  String dir,
  bool Function(String) exists,
) {
  final bool split =
      exists('$dir/$isolateSnapshotDataFile') ||
      exists('$dir/$isolateSnapshotInstrFile');
  final SnapshotFiles files = split ? splitCoreSnapshot : sharedCoreSnapshot;
  for (final String fileName in {
    files.vmData,
    files.vmInstr,
    files.isolateData,
    files.isolateInstr,
  }) {
    final filePath = '$dir/$fileName';
    if (!exists(filePath)) {
      throw FormatException(
        'FLUTTER_TEST_SNAPSHOT names "$key", which resolved to "$dir", '
        'but required snapshot file "$filePath" is missing',
      );
    }
  }
  return files;
}

/// Resolves [key] through [rlocation], throwing when nothing is there.
///
/// Throws [FormatException] naming [variable], [key] and the resolved path,
/// as [readLibraryTags] does: the runner must fail on the missing input
/// itself, not on whatever breaks downstream without it.
String _existingRunfile(
  String variable,
  String key,
  String Function(String) rlocation,
  bool Function(String) exists,
) {
  final String path = rlocation(key);
  if (!exists(path)) {
    throw FormatException(
      '$variable names "$key", which resolved to "$path", '
      'but that path is not in runfiles',
    );
  }
  return path;
}

/// The directory `flutter_tester` runs in: the test's project directory, as
/// `flutter test` runs it in the directory of the project's `pubspec.yaml`.
///
/// `FLUTTER_TEST_PROJECT_DIR` is that directory's path under [workspaceRoot]
/// (the runfiles directory of the main repository, the test's own working
/// directory), as `short_path` spells it: empty at the workspace root,
/// `../<repo>/...` in another repository. The result is absolute and
/// normalised. An unset key (a `flutter_prebuilt_test`), or a directory that
/// is not in runfiles, leaves [workspaceRoot].
String testerWorkingDirectory(
  Map<String, String> env,
  String workspaceRoot,
  bool Function(String) directoryExists,
) {
  final String? project = env['FLUTTER_TEST_PROJECT_DIR'];
  final Uri root = Directory(workspaceRoot).absolute.uri;
  if (project == null || project.isEmpty) return root.toFilePath();
  final String candidate = root.resolve('$project/').toFilePath();
  return directoryExists(candidate) ? candidate : root.toFilePath();
}

/// One case's outcome, for the JUnit report.
class TestCaseResult {
  TestCaseResult.passed(this.name, this.elapsed, this.output)
    : skipped = false,
      failureType = null,
      message = null,
      detail = null;

  TestCaseResult.skipped(this.name)
    : skipped = true,
      elapsed = Duration.zero,
      output = '',
      failureType = null,
      message = null,
      detail = null;

  TestCaseResult.failed(
    this.name,
    this.elapsed,
    this.output, {
    required String this.failureType,
    required String this.message,
    required String this.detail,
  }) : skipped = false;

  final String name;
  final Duration elapsed;
  final String output;
  final bool skipped;

  /// `TestFailure` for a failed expectation, anything else for an error;
  /// JUnit keeps the two apart, as `package:test`'s reporters do.
  final String? failureType;
  final String? message;
  final String? detail;
}

/// [cases] as JUnit XML, one `testsuite` named [suiteName] — the shape
/// `dart_test` writes, so one parser reads both.
String junitXml(List<TestCaseResult> cases, {required String suiteName}) {
  String seconds(Duration d) =>
      (d.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(3);
  bool isFailure(TestCaseResult c) => c.failureType == 'TestFailure';
  final Iterable<TestCaseResult> failures = cases.where(
    (c) => c.failureType != null && isFailure(c),
  );
  final Iterable<TestCaseResult> errors = cases.where(
    (c) => c.failureType != null && !isFailure(c),
  );
  final Iterable<TestCaseResult> skipped = cases.where((c) => c.skipped);
  final Duration total = cases.fold(Duration.zero, (sum, c) => sum + c.elapsed);

  final out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<testsuites>')
    ..writeln(
      '  <testsuite name="${_attr(suiteName)}" tests="${cases.length}" '
      'failures="${failures.length}" errors="${errors.length}" '
      'skipped="${skipped.length}" time="${seconds(total)}">',
    );
  for (final c in cases) {
    out.write(
      '    <testcase name="${_attr(c.name)}" '
      'classname="${_attr(suiteName)}" time="${seconds(c.elapsed)}">',
    );
    if (c.skipped) {
      out.write('<skipped/>');
    } else if (c.failureType != null) {
      final tag = isFailure(c) ? 'failure' : 'error';
      out.write(
        '<$tag message="${_attr(c.message!.split('\n').first)}">'
        '${_text(c.detail!)}</$tag>',
      );
    }
    if (c.output.isNotEmpty) {
      out.write('<system-out>${_text(c.output)}</system-out>');
    }
    out.writeln('</testcase>');
  }
  out
    ..writeln('  </testsuite>')
    ..writeln('</testsuites>');
  return out.toString();
}

/// Removes the leading `'<suitePath> '` group prefix a `flutter_test_group`
/// prepends to every test name inside a member file's group.
String stripGroupPrefix(String testName, String suitePath) {
  final prefix = '$suitePath ';
  return testName.startsWith(prefix)
      ? testName.substring(prefix.length)
      : testName;
}

/// One member of a `flutter_test_group` from `<name>.suites.json`.
typedef GroupSuiteEntry = ({
  String label,
  String path,
  String? libraryTagsKey,
});

/// Parses the `<name>.suites.json` manifest written by `flutter_test_group`.
List<GroupSuiteEntry> parseFlutterGroupSuites(String jsonText) {
  final Object? decoded;
  try {
    decoded = json.decode(jsonText);
  } on FormatException catch (e) {
    throw FormatException(
      'FLUTTER_TEST_SUITES is not valid JSON: ${e.message}',
    );
  }
  if (decoded is! Map || decoded['suites'] is! List) {
    throw const FormatException(
      'FLUTTER_TEST_SUITES does not hold {"suites": [...]}',
    );
  }
  final suites = <GroupSuiteEntry>[];
  for (final dynamic item in decoded['suites'] as List) {
    if (item is! Map || item['label'] is! String || item['path'] is! String) {
      throw const FormatException(
        'FLUTTER_TEST_SUITES contains a malformed suite entry',
      );
    }
    final dynamic tagsKey = item['libraryTags'];
    suites.add((
      label: item['label'] as String,
      path: item['path'] as String,
      libraryTagsKey: tagsKey is String && tagsKey.isNotEmpty ? tagsKey : null,
    ));
  }
  return suites;
}

/// Reads `FLUTTER_TEST_SUITES` from [env] when set, or returns null for a
/// single `flutter_test`.
List<GroupSuiteEntry>? readGroupSuites(
  Map<String, String> env,
  String Function(String) rlocation,
) {
  final String? key = env['FLUTTER_TEST_SUITES'];
  if (key == null || key.isEmpty) return null;
  final file = File(rlocation(key));
  if (!file.existsSync()) {
    throw FormatException(
      'FLUTTER_TEST_SUITES names "$key", which is not in runfiles',
    );
  }
  return parseFlutterGroupSuites(file.readAsStringSync());
}

/// Message for an unsupported mode (`--debug`, `--update-goldens`, `coverage`)
/// requested on a `flutter_test_group`, naming all members.
String groupUnsupportedMessage(String mode, List<GroupSuiteEntry> suites) {
  final String labels = suites.map((s) => s.label).join(', ');
  final String command = switch (mode) {
    'debug' => '--debug',
    'update-goldens' => '--update-goldens',
    'coverage' => 'bazel coverage',
    _ => mode,
  };
  return 'flutter_test_group does not support $command; '
      'run the member targets separately: $labels';
}

/// Message naming every member file of a group that stopped without a result.
String groupIncompleteMessage(List<GroupSuiteEntry> missing) =>
    'flutter_test_group: stopped before all files finished; no result for: '
    '${missing.map((s) => s.label).join(', ')}';

/// Message naming every member file of a group that registered no tests.
String groupEmptyFilesMessage(List<GroupSuiteEntry> empty) =>
    'flutter_test_group: file(s) reported no tests: '
    '${empty.map((s) => s.label).join(', ')}';

/// Merges each member file's extracted `@Tags` onto its top-level group's
/// `metadata.tags` so tag selectors inherit down as in `dart_test_group`.
Map<String, dynamic> applyGroupLibraryTags(
  Map<String, dynamic> root,
  Map<String, Set<String>> tagsByPath,
) {
  if (tagsByPath.isEmpty) return root;
  final entries = <Object?>[];
  final Object? rawEntries = root['entries'];
  final List<Object?> entryList = rawEntries is List
      ? rawEntries
      : const <Object?>[];
  for (final raw in entryList) {
    if (raw is! Map) continue;
    final Map<String, dynamic> entry = raw.cast<String, dynamic>();
    final Set<String>? fileTags = entry['type'] == 'group'
        ? tagsByPath[entry['name']]
        : null;
    if (fileTags == null || fileTags.isEmpty) {
      entries.add(entry);
      continue;
    }
    final Map<String, dynamic> metadata =
        (entry['metadata'] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{};
    final List<String> existing = [
      for (final dynamic t in metadata['tags'] as List? ?? const [])
        if (t is String) t,
    ];
    entries.add({
      ...entry,
      'metadata': {
        ...metadata,
        'tags': {...existing, ...fileTags}.toList(),
      },
    });
  }
  return {...root, 'entries': entries};
}

/// Returns members in [suites] whose top-level group is missing from [root] or
/// contains zero tests.
List<GroupSuiteEntry> groupEmptyFiles(
  Map<String, dynamic> root,
  List<GroupSuiteEntry> suites,
) {
  final groupsByPath = <String, Map<Object?, Object?>>{};
  final Object? rawEntries = root['entries'];
  final List<Object?> entries = rawEntries is List
      ? rawEntries
      : const <Object?>[];
  for (final raw in entries) {
    if (raw is! Map<Object?, Object?>) continue;
    final Object? name = raw['name'];
    if (raw['type'] == 'group' && name is String) {
      groupsByPath[name] = raw;
    }
  }
  return [
    for (final suite in suites)
      if (!groupsByPath.containsKey(suite.path) ||
          !TestSelection.suiteHasTests(
            groupsByPath[suite.path]!.cast<String, dynamic>(),
          ))
        suite,
  ];
}

/// Counts tests inside a single group subtree.
int countTestsInGroup(Map<Object?, Object?> group) {
  var total = 0;
  for (final Map<Object?, Object?> m
      in (group['entries'] as List? ?? const [])
          .cast<Map<Object?, Object?>>()) {
    total += m['type'] == 'group' ? countTestsInGroup(m) : 1;
  }
  return total;
}

/// Counts tests inside each member file's top-level group.
Map<String, int> countGroupTestsByPath(Map<String, dynamic> root) {
  final counts = <String, int>{};
  final Object? rawEntries = root['entries'];
  final List<Object?> entries = rawEntries is List
      ? rawEntries
      : const <Object?>[];
  for (final raw in entries) {
    if (raw is! Map<Object?, Object?>) continue;
    final Object? name = raw['name'];
    if (raw['type'] == 'group' && name is String) {
      counts[name] = countTestsInGroup(raw);
    }
  }
  return counts;
}

void _collectGroupCandidates(
  Map<Object?, Object?> group,
  String suitePath,
  Set<String> inherited,
  List<({Map<Object?, Object?> test, Set<String> tags, String matchName})> into,
) {
  final Set<String> own = {...inherited, ...TestSelection._tagsOf(group)};
  for (final Map<Object?, Object?> m
      in (group['entries'] as List? ?? const [])
          .cast<Map<Object?, Object?>>()) {
    if (m['type'] == 'group') {
      _collectGroupCandidates(m, suitePath, own, into);
    } else {
      final String fullName = m['name'] as String? ?? '';
      into.add((
        test: m,
        tags: {...own, ...TestSelection._tagsOf(m)},
        matchName: stripGroupPrefix(fullName, suitePath),
      ));
    }
  }
}

/// Applies [selection] to a `flutter_test_group` tree, matching
/// `--test_filter` with each member file's `<path> ` prefix stripped
/// (matching `dart_test_group` and single-file runs).
Map<String, dynamic>? selectGroupSuiteTests({
  required TestSelection selection,
  required Map<String, dynamic> root,
  required String runnerName,
  required void Function(String message) onError,
  required void Function() onEmptySelection,
  void Function(String line)? log,
}) {
  final found =
      <({Map<Object?, Object?> test, Set<String> tags, String matchName})>[];
  final Set<String> rootTags = TestSelection._tagsOf(root);
  final Object? rawEntries = root['entries'];
  final List<Object?> entries = rawEntries is List
      ? rawEntries
      : const <Object?>[];
  for (final raw in entries) {
    if (raw is! Map<Object?, Object?>) continue;
    final Object? name = raw['name'];
    if (raw['type'] == 'group' && name is String) {
      _collectGroupCandidates(raw, name, rootTags, found);
    }
  }
  final List<Map<Object?, Object?>> matching = [
    for (final candidate in found)
      if (selection._keptByTags(candidate.tags) &&
          (selection.filter?.hasMatch(candidate.matchName) ?? true))
        candidate.test,
  ];
  if (matching.isEmpty &&
      selection.includeFromAttribute &&
      !found.any((candidate) => selection._keptByInclude(candidate.tags))) {
    onError(
      'include_tags '
      '${selection.includeSelectors.map((s) => '"$s"').join(', ')} '
      'matches no test in this suite; check the tag spelling',
    );
    return null;
  }
  if (found.isEmpty) {
    return null;
  }
  final double share = matching.length / selection.totalShards;
  final int start = (share * selection.shardIndex).round();
  final int end = (share * (selection.shardIndex + 1)).round();
  final chosen = Set<Map<Object?, Object?>>.identity()
    ..addAll(matching.sublist(start, end));
  if (chosen.isEmpty) {
    if (selection.narrows) {
      onEmptySelection();
      final void Function(String) writeLine = log ?? stdout.writeln;
      writeLine(
        "$runnerName: no test case in this suite matches this run's "
        '--test_filter, tags or shard.',
      );
    }
    return null;
  }
  return TestSelection._prune(root, chosen);
}

/// Writes JUnit XML with one `<testsuite>` element per file in [suites],
/// stripping each file's `'<suiteName> '` group prefix from `<testcase name>`.
String junitGroupXml(
  List<({String suiteName, List<TestCaseResult> cases})> suites,
) {
  String seconds(Duration d) =>
      (d.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(3);
  bool isFailure(TestCaseResult c) => c.failureType == 'TestFailure';

  final out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<testsuites>');
  for (final suite in suites) {
    final List<TestCaseResult> cases = suite.cases;
    final Iterable<TestCaseResult> failures = cases.where(
      (c) => c.failureType != null && isFailure(c),
    );
    final Iterable<TestCaseResult> errors = cases.where(
      (c) => c.failureType != null && !isFailure(c),
    );
    final Iterable<TestCaseResult> skipped = cases.where((c) => c.skipped);
    final Duration total = cases.fold(
      Duration.zero,
      (sum, c) => sum + c.elapsed,
    );
    out.writeln(
      '  <testsuite name="${_attr(suite.suiteName)}" tests="${cases.length}" '
      'failures="${failures.length}" errors="${errors.length}" '
      'skipped="${skipped.length}" time="${seconds(total)}">',
    );
    for (final c in cases) {
      final String caseName = stripGroupPrefix(c.name, suite.suiteName);
      out.write(
        '    <testcase name="${_attr(caseName)}" '
        'classname="${_attr(suite.suiteName)}" time="${seconds(c.elapsed)}">',
      );
      if (c.skipped) {
        out.write('<skipped/>');
      } else if (c.failureType != null) {
        final tag = isFailure(c) ? 'failure' : 'error';
        out.write(
          '<$tag message="${_attr(c.message!.split('\n').first)}">'
          '${_text(c.detail!)}</$tag>',
        );
      }
      if (c.output.isNotEmpty) {
        out.write('<system-out>${_text(c.output)}</system-out>');
      }
      out.writeln('</testcase>');
    }
    out.writeln('  </testsuite>');
  }
  out.writeln('</testsuites>');
  return out.toString();
}

/// What XML 1.0 has no way to write, not even as a character reference.
final _notXml = RegExp('[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]');

String _text(String s) => s
    .replaceAll(_notXml, '\uFFFD')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _attr(String s) => _text(s).replaceAll('"', '&quot;');
