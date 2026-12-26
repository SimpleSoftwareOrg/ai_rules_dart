/// Bazel-side driver for `flutter_test` rule.
///
/// Spawns `flutter_tester` with the kernel `.dill` produced by the rule, hosts
/// a localhost WebSocket harness, and drives the per-test
/// `package:test_api/backend.dart` `RemoteListener` protocol. Reports per-test
/// pass/fail to stdout and exits non-zero on the first failure (or on
/// flutter_tester crash).
///
/// Wire protocol (mirrors `package:test`'s `flutter_platform.dart`):
///   - WebSocket transport carries JSON-encoded `[id, data]` lists, plus
///     `[id]` for channel-close. id 0 is the default channel.
///   - We send `{type: 'initial', metadata, platform, ...}` on id 0.
///   - Bootstrap responds `{type: 'success', root: <groupTree>}` on id 0;
///     each test in the tree carries a `channel` id (bootstrap-created).
///   - To run a test, we allocate our own outputId and send
///     `{command: 'run', channel: outputId}` on `testChannel + 1`. Bootstrap
///     replies with `state-change`/`error`/`message`/`complete` events on
///     `outputId + 1`, which we deliver back to our test handler.
///   - When the suite is exhausted we send `{type: 'close'}` on id 0.
///
/// Coverage: when `bazel coverage` sets `COVERAGE_OUTPUT_FILE`, the spawn
/// switches to `--vm-service-port=0`. The runner pulls the VM service URI from
/// flutter_tester's stdout, opens the VM service WebSocket and sends a single
/// warm-up `getVM` while the suite loads, and then — once the suite has run
/// and before it is told to close — re-lists isolates, collects source reports
/// over the VM service JSON-RPC, and writes LCOV.
///
/// Goldens: `--update-goldens` (upstream's spelling) sets
/// `FLUTTER_TEST_UPDATE_GOLDENS` in the tester's environment, which the
/// comparator in the bootstrap reads. It is accepted only under `bazel run`,
/// where `BUILD_WORKSPACE_DIRECTORY` names a source tree to write to.
///
/// Debugging: `--debug` starts `flutter_tester` with its VM service and
/// `--start-paused`, prints the service URI in the form IDEs read, and turns
/// off every time limit while the debugger is attached. It is accepted only
/// under `bazel run` for the same reason as `--update-goldens`.
///
/// Bazel's test protocol wins wherever it has one. The suite's default timeout
/// is Bazel's own (`TEST_TIMEOUT`), not `package:test`'s 30 seconds; a test's
/// own `timeout:` still applies — see [suiteTimeout].
/// `--test_filter`, sharding and the per-case XML report follow
/// `bazel_test_protocol.dart`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

import 'bazel_test_protocol.dart';
import 'dart_test_yaml.dart';
import 'flutter_test_coverage.dart' as coverage;
import 'manifest_workspace.dart';
import 'run_home.dart' as run_home;
import 'test_support.dart';

typedef _Shutdown = ({bool killedAfterTimeout, int testerExit});

/// Whether this run should regenerate goldens instead of comparing them.
///
/// Pure so it can be tested without a Bazel invocation to produce each case;
/// [workspaceDir] is `BUILD_WORKSPACE_DIRECTORY`, which `bazel run` sets and
/// `bazel test` does not. That variable is the discriminator rather than
/// anything about the arguments, because it is the actual constraint: update
/// mode writes to the source tree, and a test action has no source tree.
///
/// Throws [FormatException] for an unrecognised argument. Nothing passes argv
/// to a `flutter_test` today — not `bazel test`, not `bazel coverage` — so an
/// unrecognised one came from a person, and silently ignoring a mistyped
/// `--update-golden` would report a green run that regenerated nothing.
bool parseUpdateGoldens(List<String> args, String? workspaceDir) {
  var update = false;
  for (final arg in args) {
    if (arg == '--debug') continue;
    if (arg != '--update-goldens') {
      throw FormatException(
        'flutter_test runner: unrecognised argument "$arg". The supported '
        'arguments are --debug and --update-goldens.',
      );
    }
    update = true;
  }
  if (update && (workspaceDir == null || workspaceDir.isEmpty)) {
    throw FormatException(
      'flutter_test runner: --update-goldens rewrites goldens in the source '
      'tree, which a test action cannot do. Regenerate with '
      '`bazel run //<pkg>:<target> -- --update-goldens`.',
    );
  }
  return update;
}

/// Whether `--debug` was asked for, and it was allowed.
///
/// [workspaceDir] is `BUILD_WORKSPACE_DIRECTORY`, which `bazel run` sets and
/// `bazel test` does not. A debug run waits for a person at a breakpoint, so
/// it is refused under `bazel test`. Throws [FormatException] for an
/// unrecognised argument or a `--debug` under `bazel test`.
bool parseDebug(List<String> args, String? workspaceDir) {
  var debug = false;
  for (final arg in args) {
    if (arg == '--update-goldens') continue;
    if (arg != '--debug') {
      throw FormatException(
        'flutter_test runner: unrecognised argument "$arg". The supported '
        'arguments are --debug and --update-goldens.',
      );
    }
    debug = true;
  }
  if (debug && (workspaceDir == null || workspaceDir.isEmpty)) {
    throw const FormatException(
      'flutter_test runner: --debug waits for a person; use bazel run',
    );
  }
  return debug;
}

/// Copies diff images a custom golden comparator wrote beside its `basedir`
/// into [outputsDir] (`TEST_UNDECLARED_OUTPUTS_DIR`), where Bazel archives
/// them.
///
/// `BazelGoldenFileComparator` writes its `failures/` directory straight into
/// the undeclared outputs directory. A custom comparator derived from
/// `LocalFileComparator` writes under its `basedir` instead — the test's
/// directory in runfiles, which the sandbox deletes with the run. [testFile] is
/// the test file's absolute path in runfiles. Does nothing when [outputsDir] is
/// null or empty, or when no failures directory exists.
void copyCustomComparatorFailures(String testFile, String? outputsDir) {
  if (outputsDir == null || outputsDir.isEmpty) return;
  final source = Directory.fromUri(
    File(testFile).parent.uri.resolve('failures/'),
  );
  if (!source.existsSync()) return;
  final target = Directory.fromUri(
    Directory(outputsDir).uri.resolve('failures/'),
  );
  target.createSync(recursive: true);
  for (final FileSystemEntity entity in source.listSync()) {
    if (entity is! File) continue;
    final String name = entity.uri.pathSegments.last;
    entity.copySync(File.fromUri(target.uri.resolve(name)).path);
  }
}

/// The launcher arguments left once the seed flag is taken out, and the seed.
typedef SeedArgs = ({int? seed, List<String> rest});

const _seedFlag = '--test-randomize-ordering-seed';

/// Takes Bazel's `--test-randomize-ordering-seed=<value>` out of [args].
///
/// `<value>` is `random` or a non-negative decimal integer. `random` resolves
/// here, once, through [randomSeed], so the run has one integer to print and
/// to reproduce with. Throws [FormatException] naming the argument for an
/// empty, negative or non-numeric value, a bare flag with no `=`, or a flag
/// given twice; every other argument is left in `rest` for
/// [parseUpdateGoldens].
SeedArgs extractSeed(List<String> args, {int Function()? randomSeed}) {
  int? seed;
  final rest = <String>[];
  for (final arg in args) {
    if (arg != _seedFlag && !arg.startsWith('$_seedFlag=')) {
      rest.add(arg);
      continue;
    }
    final String? value = arg.length > _seedFlag.length
        ? arg.substring(_seedFlag.length + 1)
        : null;
    final int? parsed = value == 'random'
        ? (randomSeed ?? _newRandomSeed)()
        : (value == null || !RegExp(r'^[0-9]+$').hasMatch(value)
              ? null
              : int.tryParse(value));
    if (parsed == null || seed != null) {
      throw FormatException(
        'flutter_test runner: invalid argument "$arg". '
        '$_seedFlag takes `random` or a non-negative decimal integer, '
        'once.',
      );
    }
    seed = parsed;
  }
  return (seed: seed, rest: rest);
}

int _newRandomSeed() => Random.secure().nextInt(1 << 32);

/// The one line that records the seed a run used, so Bazel's test log carries
/// what is needed to repeat a failing order.
String seedAnnouncement(int seed) =>
    'flutter_test: running cases in randomized order; reproduce with '
    '$_seedFlag=$seed';

/// One line printed to stderr when a coverage file is empty because no loaded
/// library is in coverage scope.
const String emptyCoverageScopeMessage =
    'flutter_test: no library that coverage counts was loaded, so the '
    'coverage file is empty.';

/// One line printed to stderr when a coverage file is empty because the loaded
/// libraries in coverage scope have no function, only constants for example.
const String noFunctionsToCoverMessage =
    'flutter_test: the loaded libraries that coverage counts have no '
    'functions, so the coverage file is empty.';

/// Returns the stderr line to print after writing the coverage file for
/// [result], or null when nothing should be printed.
String? emptyCoverageNotice(coverage.CoverageResult result) {
  if (result.hadRecords) return null;
  if (!result.hadMatchingLibrary) return emptyCoverageScopeMessage;
  return result.hadFunctions ? null : noFunctionsToCoverMessage;
}

/// Tracks the attempts of one case whose metadata declares [retry] retries.
///
/// `package:test_api` repeats a failed case itself when the runner sends
/// `noRetry: false`; each attempt starts with a `running` state-change and its
/// errors arrive before the next one. The last attempt is the result, while
/// every attempt's printed output stays in the case's output buffer.
class RetryAttempts {
  RetryAttempts({
    required this.reportName,
    required this.retry,
    required this.log,
  });

  /// The case's full report name.
  final String reportName;

  /// How many retries the case's metadata allows.
  final int retry;

  /// Receives each attempt log line.
  final void Function(String line) log;

  int _attempts = 0;
  TestFailureSummary? _failure;

  /// Attempts started so far.
  // ignore: unreachable_from_main — read by the runner unit tests.
  int get attempts => _attempts;

  /// The failure of the current (last started) attempt, or null.
  TestFailureSummary? get failure => _failure;

  /// Records a failure event for the current attempt, keeping the first of
  /// that attempt.
  void noteFailure(TestFailureSummary summary) => _failure ??= summary;

  /// Handles one `state-change` event from the test channel.
  void onStateChange(String status, String result) {
    if (status != 'running') return;
    _attempts++;
    if (_attempts == 1) return;
    _failure = null;
    log('flutter_test: $reportName: attempt $_attempts of ${retry + 1}');
  }
}

/// The `initial` message the runner sends on channel 0.
Map<String, Object?> buildInitialMessage({
  required String testPath,
  required Map<String, Object?> metadata,
  required Map<String, Object?> platform,
  required bool noRetry,
  bool ignoreTimeouts = false,
}) => {
  'type': 'initial',
  'metadata': metadata,
  'platform': platform,
  'platformVariables': const <String>[],
  'collectTraces': true,
  'noRetry': noRetry,
  'allowDuplicateTestNames': true,
  'foldTraceExcept': const <String>[],
  'foldTraceOnly': const <String>[],
  'path': testPath,
  'asciiGlyphs': !stdout.supportsAnsiEscapes,
  'ignoreTimeouts': ignoreTimeouts,
};

/// Returns [group] with the entries of every group, nested ones included,
/// put in an order derived from [seed].
///
/// The same seed on the same tree gives the same order. Cases are moved, never
/// copied or dropped, and a group keeps its own `setUpAll` and `tearDownAll`,
/// which [_Harness._runGroup] runs around its entries wherever they land.
Map<String, dynamic> shuffleSuite(Map<String, dynamic> group, int seed) =>
    _shuffleGroup(group, Random(seed));

Map<String, dynamic> _shuffleGroup(Map<String, dynamic> group, Random random) {
  final List<dynamic> entries = [...(group['entries'] as List? ?? const [])]
    ..shuffle(random);
  return {
    ...group,
    'entries': [
      for (final entry in entries)
        if ((entry as Map)['type'] == 'group')
          _shuffleGroup(entry.cast<String, dynamic>(), random)
        else
          entry,
    ],
  };
}

void main(List<String> args) async {
  final r = Runfiles.create();

  final bool updateGoldens;
  final bool debug;
  final int? seed;
  final String? workspaceDir =
      Platform.environment['BUILD_WORKSPACE_DIRECTORY'];
  try {
    final SeedArgs parsed = extractSeed(args);
    seed = parsed.seed;
    updateGoldens = parseUpdateGoldens(parsed.rest, workspaceDir);
    debug = parseDebug(parsed.rest, workspaceDir);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    exit(64);
  }
  if (seed != null) stdout.writeln(seedAnnouncement(seed));

  final TestRunfiles files;
  try {
    // Absolute, because the tester runs in the project's directory, not here.
    files = resolveTestRunfiles(
      Platform.environment,
      (key) => File(r.rlocation(key)).absolute.path,
      _runfileExists,
    );
  } on FormatException catch (e) {
    stderr.writeln('flutter_test runner: ${e.message}');
    exit(64);
  }
  final String path = Platform.environment['FLUTTER_TEST_PATH'] ?? 'test.dart';
  final String? rawCoverageOutput =
      Platform.environment['COVERAGE_OUTPUT_FILE'];
  final String? coverageOutput =
      (rawCoverageOutput == null || rawCoverageOutput.isEmpty)
      ? null
      : rawCoverageOutput;
  final List<GroupSuiteEntry>? groupSuites;
  try {
    groupSuites = readGroupSuites(Platform.environment, r.rlocation);
  } on FormatException catch (e) {
    stderr.writeln('flutter_test runner: ${e.message}');
    exit(64);
  }
  if (groupSuites != null) {
    if (debug) {
      stderr.writeln(groupUnsupportedMessage('debug', groupSuites));
      exit(64);
    }
    if (updateGoldens) {
      stderr.writeln(groupUnsupportedMessage('update-goldens', groupSuites));
      exit(64);
    }
    if (coverageOutput != null) {
      stderr.writeln(groupUnsupportedMessage('coverage', groupSuites));
      exit(64);
    }
  }
  final bool branchCoverage =
      coverageOutput != null &&
      Platform.environment['FLUTTER_TEST_BRANCH_COVERAGE'] == '1';
  final Map<String, String>? coverageUriMap;
  final Set<String>? coverageManifest;
  final List<String> coverageLibraries;
  final coverage.SourceFileResolver? resolveCoverageSource;
  coverage.IgnoreComments? coverageIgnores;
  if (coverageOutput != null) {
    final String? mapKey = Platform.environment['RULES_DART_COVERAGE_MAP'];
    final String? coverageWorkspace = _mainWorkspace(Platform.environment);
    if (mapKey != null && mapKey.isNotEmpty) {
      try {
        coverageUriMap = coverage.readUriMap(r.rlocation(mapKey));
        coverageManifest = _readCoverageManifest(
          Platform.environment,
          r.rlocation,
        );
        final String? ignoresKey =
            Platform.environment['RULES_DART_COVERAGE_IGNORES'];
        if (ignoresKey != null && ignoresKey.isNotEmpty) {
          coverageIgnores = coverage.readIgnoreComments(
            r.rlocation(ignoresKey),
            (String exec) => coverage.runfilePath(
              exec,
              coverageWorkspace,
              mapKey,
              r.rlocation(mapKey),
            ),
          );
        }
      } on FormatException catch (e) {
        stderr.writeln('flutter_test runner: ${e.message}');
        exit(64);
      }
      coverageLibraries = coverage.collectionScopeFromMap(
        coverageUriMap,
        coverageManifest,
      );
      resolveCoverageSource = (String exec) =>
          _locateExecSource(exec, coverageWorkspace, r.tryRlocation);
    } else {
      coverageUriMap = null;
      coverageManifest = null;
      coverageLibraries = _coverageLibraries(Platform.environment);
      final Map<String, String> coveragePackageRoots;
      try {
        coveragePackageRoots = _readCoveragePackageRoots(
          Platform.environment,
          r.rlocation,
        );
      } on FormatException catch (e) {
        stderr.writeln('flutter_test runner: ${e.message}');
        exit(64);
      }
      resolveCoverageSource = (String scriptUri) => coverage.resolveSourcePath(
        scriptUri,
        workspace: coverageWorkspace,
        packageRoots: coveragePackageRoots,
        tryLocate: r.tryRlocation,
      );
    }
  } else {
    coverageUriMap = null;
    coverageManifest = null;
    coverageLibraries = _coverageLibraries(Platform.environment);
    resolveCoverageSource = null;
  }

  final TestSelection selection;
  try {
    selection = TestSelection.fromEnvironment(
      Platform.environment,
      allShards: debug,
    );
  } on FormatException catch (e) {
    stderr.writeln('flutter_test runner: ${e.message}');
    exit(64);
  }
  // The suite's library-level `@Tags`, extracted at build time: sent in the
  // handshake below so the test isolate's root group carries them, as
  // `test_core` sends `parseMetadata`'s result.
  final Set<String> libraryTags;
  final groupLibraryTags = <String, Set<String>>{};
  try {
    libraryTags = readLibraryTags(Platform.environment, r.rlocation);
    if (groupSuites != null) {
      for (final GroupSuiteEntry suite in groupSuites) {
        final String? tagsKey = suite.libraryTagsKey;
        if (tagsKey == null) continue;
        final Set<String> tags = readLibraryTags({
          'FLUTTER_TEST_LIBRARY_TAGS': tagsKey,
        }, r.rlocation);
        if (tags.isNotEmpty) groupLibraryTags[suite.path] = tags;
      }
    }
  } on FormatException catch (e) {
    stderr.writeln('flutter_test runner: ${e.message}');
    exit(64);
  }
  // Touched before the run, as Bazel asks: it is how a runner says it supports
  // sharding at all, and Bazel 9 fails a sharded test whose runner never does.
  final String? shardStatus = Platform.environment['TEST_SHARD_STATUS_FILE'];
  if (shardStatus != null) File(shardStatus).writeAsStringSync('');

  final DartTestYaml? dartTestYaml;
  try {
    dartTestYaml = readDartTestYaml(Platform.environment, r.rlocation);
  } on FormatException catch (e) {
    stderr.writeln('flutter_test runner: ${e.message}');
    exit(64);
  }
  if (dartTestYaml != null) {
    dartTestYaml.warnings.forEach(stdout.writeln);
  }

  // This process runs in the main repository's runfiles directory, which
  // `FLUTTER_TEST_PATH` (a `short_path`) is relative to.
  final Directory? laidOut = layOutTestFiles(Platform.environment);
  final Directory root = (laidOut ?? Directory.current).absolute;
  final String testFile = root.uri.resolve(path).toFilePath();
  final String workingDirectory = testerWorkingDirectory(
    Platform.environment,
    root.path,
    (directory) => Directory(directory).existsSync(),
  );
  exitCode = await runOnce(
    FlutterTestRun(
      tester: files.tester,
      icu: files.icu,
      dill: files.dill,
      baseDill: files.baseDill,
      part: files.part,
      snapshotDir: files.snapshotDir,
      snapshotFiles: files.snapshotFiles ?? sharedCoreSnapshot,
      assetsDir: files.assetsDir,
      testPath: path,
      testFile: testFile,
      workingDirectory: workingDirectory,
      coverageOutput: coverageOutput,
      coverageLibraries: coverageLibraries,
      coverageUriMap: coverageUriMap,
      coverageManifest: coverageManifest,
      resolveCoverageSource: resolveCoverageSource,
      coverageIgnores: coverageIgnores,
      branchCoverage: branchCoverage,
      updateGoldens: updateGoldens,
      debug: debug,
      seed: seed,
      selection: selection,
      libraryTags: libraryTags,
      xmlOutput: Platform.environment['XML_OUTPUT_FILE'],
      impeller: Platform.environment['FLUTTER_TEST_IMPELLER'] == '1',
      dartTestYaml: dartTestYaml,
      groupSuites: groupSuites,
      groupLibraryTags: groupLibraryTags,
      runfilesRoot: groupSuites != null ? root.path : null,
    ),
  );
  if (laidOut != null) {
    cleanupQuietly(() => laidOut.deleteSync(recursive: true));
  }
}

/// A new directory with the test's files at the paths they have in a runfiles
/// tree, or null where this process already runs in one.
///
/// Leaves out what the runner itself names by absolute path (the kernels, the
/// snapshot, the asset bundle): they are large, and a test does not look for
/// them. Public because `flutter_test_runner_test` tests it directly.
Directory? layOutTestFiles(Map<String, String> env) {
  final String? manifest = findRunfilesManifest(env, Platform.executable);
  final String? workspace = _mainWorkspace(env);
  if (manifest == null || workspace == null) return null;
  final List<WorkspaceEntry> entries = workspaceEntries(
    File(manifest).readAsLinesSync(),
    workspace,
    except: {
      for (final key in const [
        'FLUTTER_TEST_ASSETS',
        'FLUTTER_TEST_BASE_DILL',
        'FLUTTER_TEST_DILL',
        'FLUTTER_TEST_ICU',
        'FLUTTER_TEST_PART',
        'FLUTTER_TEST_SNAPSHOT',
        'FLUTTER_TEST_TESTER',
      ])
        ?env[key],
    },
  );
  if (entriesInPlace(entries, Directory.current.path)) return null;
  final Directory into = _tmpDir(env).createTempSync('flutter_test_files.');
  layOutEntries(entries, into.path);
  return into;
}

/// The coverage scope in `FLUTTER_TEST_COVERAGE_LIBRARIES`: one library URI
/// prefix per line. An absent key, or blank lines, yield no entry, and an
/// empty list leaves the coverage request unscoped.
List<String> _coverageLibraries(Map<String, String> env) =>
    (env['FLUTTER_TEST_COVERAGE_LIBRARIES'] ?? '')
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();

Map<String, String> _readCoveragePackageRoots(
  Map<String, String> env,
  String Function(String) locate,
) {
  final String? key = env['FLUTTER_TEST_COVERAGE_ROOTS'];
  if (key == null || key.isEmpty) return const <String, String>{};
  final String path = locate(key);
  final Object? decoded;
  try {
    decoded = json.decode(File(path).readAsStringSync());
  } on FileSystemException catch (e) {
    throw FormatException(
      'cannot read FLUTTER_TEST_COVERAGE_ROOTS $path: ${e.message}',
    );
  } on FormatException catch (e) {
    throw FormatException(
      'FLUTTER_TEST_COVERAGE_ROOTS $path is not JSON: ${e.message}',
    );
  }
  if (decoded is! Map<String, dynamic>) {
    throw FormatException(
      'FLUTTER_TEST_COVERAGE_ROOTS $path is not a JSON object',
    );
  }
  return <String, String>{
    for (final MapEntry<String, dynamic> entry in decoded.entries)
      if (entry.value is String) entry.key: entry.value as String,
  };
}

/// Where scratch files of a run go: below `TEST_TMPDIR` where Bazel sets it.
Directory _tmpDir(Map<String, String> env) =>
    Directory(env['TEST_TMPDIR'] ?? Directory.systemTemp.path).absolute;

String? _mainWorkspace(Map<String, String> env) {
  final String? fromEnv = env['TEST_WORKSPACE'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final String? mapKey = env['RULES_DART_COVERAGE_MAP'];
  if (mapKey != null && mapKey.isNotEmpty) {
    final int slash = mapKey.indexOf('/');
    if (slash > 0) return mapKey.substring(0, slash);
  }
  final String? dillKey = env['FLUTTER_TEST_DILL'];
  if (dillKey == null || dillKey.isEmpty) return null;
  final int slash = dillKey.indexOf('/');
  return slash > 0 ? dillKey.substring(0, slash) : null;
}

Set<String>? _readCoverageManifest(
  Map<String, String> env,
  String Function(String) locate,
) {
  final String? manifestPath = env['COVERAGE_MANIFEST'];
  if (manifestPath == null || manifestPath.isEmpty) return null;
  final lines = <String>[..._readLines(manifestPath, 'COVERAGE_MANIFEST')];
  final String? generatedKey = env['RULES_DART_COVERAGE_GENERATED'];
  if (generatedKey != null && generatedKey.isNotEmpty) {
    lines.addAll(
      _readLines(locate(generatedKey), 'RULES_DART_COVERAGE_GENERATED'),
    );
  }
  return coverage.parseManifest(lines);
}

List<String> _readLines(String path, String label) {
  try {
    return File(path).readAsLinesSync();
  } on FileSystemException catch (e) {
    throw FormatException('cannot read $label $path: ${e.message}');
  }
}

String? _locateExecSource(
  String exec,
  String? workspace,
  String? Function(String) tryLocate,
) {
  final String? key = coverage.execPathToRunfilesKey(exec, workspace);
  if (key == null) return null;
  final String? located = tryLocate(key);
  if (located != null && File(located).existsSync()) {
    return File(located).absolute.path;
  }
  return null;
}

/// Everything `main` gathers for one `flutter_test` run.
///
/// Built once from the environment in [main] and passed down to [runOnce]
/// and [_Harness.run], so the values that travel together stay in one object
/// instead of a long parameter list.
class FlutterTestRun {
  const FlutterTestRun({
    required this.tester,
    required this.icu,
    required this.dill,
    required this.seed,
    required this.coverageLibraries,
    required this.testFile,
    required this.workingDirectory,
    this.baseDill,
    this.part,
    required this.assetsDir,
    required this.testPath,
    required this.coverageOutput,
    required this.updateGoldens,
    required this.selection,
    required this.libraryTags,
    required this.xmlOutput,
    required this.impeller,
    this.debug = false,
    this.snapshotDir,
    this.snapshotFiles = sharedCoreSnapshot,
    this.coverageUriMap,
    this.coverageManifest,
    this.resolveCoverageSource,
    this.coverageIgnores,
    this.branchCoverage = false,
    this.dartTestYaml,
    this.groupSuites,
    this.groupLibraryTags = const {},
    this.runfilesRoot,
  });

  /// `flutter_tester` binary this run executes.
  final String tester;

  /// ICU data file the tester loads.
  final String icu;

  /// Kernel dill of the test bundle.
  final String dill;

  /// Optional base dill appended after [dill] into one combined bundle when
  /// [snapshotDir] is null.
  final String? baseDill;

  /// Optional shared library part appended after [dill] (and before [baseDill])
  /// when non-empty, even when [snapshotDir] is set.
  final String? part;

  /// Optional directory containing the framework's core snapshot.
  final String? snapshotDir;

  /// The files in [snapshotDir] `flutter_tester` takes for its snapshot flags.
  final SnapshotFiles snapshotFiles;

  /// Flutter assets directory handed to the tester, null when the bundle
  /// ships none.
  final String? assetsDir;

  /// Test file this run executes, as `FLUTTER_TEST_PATH` names it: its
  /// `short_path`, which reports display and goldens update under.
  final String testPath;

  /// The same file's absolute path in runfiles, which goldens are read
  /// relative to (`flutter test` hands its comparator the absolute URI).
  final String testFile;

  /// Where `flutter_tester` runs: the project's directory, from
  /// [testerWorkingDirectory].
  final String workingDirectory;

  /// LCOV output file; null disables coverage (and the VM service).
  final String? coverageOutput;

  /// Library URI prefixes coverage is scoped to; empty collects everything.
  final List<String> coverageLibraries;

  /// Resolves VM script URIs or exec paths to source paths for
  /// `// coverage:ignore-*` lookup.
  final coverage.SourceFileResolver? resolveCoverageSource;

  /// The `// coverage:ignore-*` lines the build found, or null in legacy mode.
  final coverage.IgnoreComments? coverageIgnores;

  /// URI-to-exec-path map from `RULES_DART_COVERAGE_MAP`, or null in legacy
  /// mode (prebuilt tests and non-`bazel coverage` probes).
  final Map<String, String>? coverageUriMap;

  /// Normalized instrumented exec paths from `COVERAGE_MANIFEST` plus
  /// `RULES_DART_COVERAGE_GENERATED`, or null.
  final Set<String>? coverageManifest;

  /// Whether to collect branch coverage too, from the `//flutter:branch_coverage`
  /// build setting.
  final bool branchCoverage;

  /// Whether to update golden files instead of comparing against them.
  final bool updateGoldens;

  /// Whether to start the VM service paused and wait for a debugger.
  final bool debug;

  /// Seed for the case order; null keeps declaration order.
  final int? seed;

  /// Name filter selecting which cases run.
  final TestSelection selection;

  /// The suite's library-level `@Tags`, sent in the handshake so the test
  /// isolate's root group carries them.
  final Set<String> libraryTags;

  /// JUnit XML output file, null when Bazel asked for none.
  final String? xmlOutput;

  /// Whether to run with the Impeller backend.
  final bool impeller;

  /// The project's `dart_test.yaml` settings, or null without one.
  final DartTestYaml? dartTestYaml;

  /// Members of a `flutter_test_group`, or null for a single `flutter_test`.
  final List<GroupSuiteEntry>? groupSuites;

  /// Extracted `@Tags` per member file path for a `flutter_test_group`.
  final Map<String, Set<String>> groupLibraryTags;

  /// Absolute runfiles root passed to `flutter_tester` so a group entry can
  /// root `BazelGoldenFileComparator` at each member file.
  final String? runfilesRoot;
}

/// Whether [path] names something on disk, as a file or a directory.
///
/// The rule hands the runner files (`FLUTTER_TEST_DILL` and friends) and one
/// directory (`FLUTTER_TEST_ASSETS`), so the probe [resolveTestRunfiles] runs
/// here accepts both; a missing path fails there, naming its variable.
bool _runfileExists(String path) =>
    File(path).existsSync() || Directory(path).existsSync();

/// Read buffer size for streaming kernel files into a combined `.dill`.
const int _dillCopyChunkBytes = 64 * 1024;

/// Concatenates [inputs] in order into [outFile].
///
/// Streams each kernel through a fixed-size buffer without `fsync` (no
/// `flush: true`), since [outFile] is a per-run temporary file removed once
/// `flutter_tester` exits. Cleans up any partial [outFile] if reading or
/// writing fails. Public because `flutter_test_runner_test` tests it directly.
void combineDillFiles(
  List<String> inputs,
  File outFile,
) {
  final buffer = Uint8List(_dillCopyChunkBytes);
  final RandomAccessFile out = outFile.openSync(mode: FileMode.write);
  var outClosed = false;
  var complete = false;
  try {
    for (final path in inputs) {
      final RandomAccessFile input = File(path).openSync();
      try {
        while (true) {
          final int read = input.readIntoSync(buffer);
          if (read <= 0) break;
          out.writeFromSync(buffer, 0, read);
        }
      } finally {
        input.closeSync();
      }
    }
    outClosed = true;
    out.closeSync();
    complete = true;
  } finally {
    if (!outClosed) cleanupQuietly(out.closeSync);
    if (!complete && outFile.existsSync()) {
      cleanupQuietly(outFile.deleteSync);
    }
  }
}

/// Returns the `flutter_tester` command-line argv for one test run.
///
/// When [snapshotDir] is non-null, passes `--snapshot-asset-path` and the four
/// snapshot flags, naming [snapshotFiles], so `flutter_tester` starts from the
/// framework's core snapshot and loads the test's own kernel alone. Public because
/// `flutter_test_runner_test` tests it directly.
List<String> buildTesterCommand({
  required String tester,
  required String icu,
  required String? assetsDir,
  required String dill,
  required bool enableVmService,
  required bool impeller,
  bool debug = false,
  String? snapshotDir,
  SnapshotFiles snapshotFiles = sharedCoreSnapshot,
}) {
  return <String>[
    tester,
    if (snapshotDir != null) ...[
      '--snapshot-asset-path=$snapshotDir',
      '--vm-snapshot-data=${snapshotFiles.vmData}',
      '--vm-snapshot-instr=${snapshotFiles.vmInstr}',
      '--isolate-snapshot-data=${snapshotFiles.isolateData}',
      '--isolate-snapshot-instr=${snapshotFiles.isolateInstr}',
    ],
    if (enableVmService || debug)
      debugVmServicePortFlag
    else
      '--disable-vm-service',
    if (debug) debugStartPausedFlag,
    '--icu-data-file-path=$icu',
    '--enable-checked-mode',
    '--verify-entry-points',
    // `flutter test --enable-impeller`'s choice: Impeller, or software
    // Skia rendered deterministically.
    if (impeller)
      '--enable-impeller'
    else ...[
      '--enable-software-rendering',
      '--skia-deterministic-rendering',
    ],
    // CPU samples are read over the VM service only. Without it nobody can
    // ask for them, and the sampling thread would interrupt the test.
    if (enableVmService || debug) '--enable-dart-profiling',
    '--non-interactive',
    '--use-test-fonts',
    '--disable-asset-fonts',
    if (assetsDir != null) '--flutter-assets-dir=$assetsDir',
    dill,
  ];
}

/// Returns the `.dill` files to concatenate for [run], always keeping
/// `run.dill` first so the VM executes the test's own `main()`.
///
/// With a framework snapshot, `flutter_tester` skips `baseDill` but still
/// needs a non-empty shared `part` concatenated after the entry kernel.
/// Public because `flutter_test_runner_test` tests it directly.
List<String> resolveDillInputs(FlutterTestRun run) {
  final String? baseDill = run.snapshotDir == null ? run.baseDill : null;
  final String? part =
      (run.part != null &&
          run.part!.isNotEmpty &&
          File(run.part!).lengthSync() > 0)
      ? run.part
      : null;
  return <String>[
    run.dill,
    ?part,
    if (baseDill != null && baseDill.isNotEmpty) baseDill,
  ];
}

/// Runs [run] once, and removes a joined temporary `.dill` when it ends, fails
/// or, under `--debug`, gets `SIGINT` (exit code 130) or, but on Windows,
/// `SIGTERM` (143).
///
/// Public because `flutter_test_runner_test` tests it directly.
Future<int> runOnce(
  FlutterTestRun run, {
  Map<String, String>? environment,
  Future<void> Function()? bindHarness,
  Future<int> Function(String effectiveDill)? runHarness,
  Stream<ProcessSignal> Function(ProcessSignal signal)? watchSignal,
  void Function(int code)? exitProcess,
  void Function()? killTester,
  bool? isWindows,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final List<String> parts = resolveDillInputs(run);
  File? combinedDill;
  String effectiveDill = run.dill;
  // `part` and `baseDill` already passed the existence check in `main`: keep
  // `run.dill` first so the VM executes the test's own `main()`.
  if (parts.length > 1) {
    final Directory tmpDir = _tmpDir(env);
    combinedDill = File(
      '${tmpDir.path}/flutter_test_${pid}_${DateTime.now().microsecondsSinceEpoch}.dill',
    );
    combineDillFiles(parts, combinedDill);
    effectiveDill = combinedDill.path;
  }
  _Harness? harness;
  StreamSubscription<ProcessSignal>? interrupt;
  StreamSubscription<ProcessSignal>? terminate;
  void deleteCombinedDill() {
    if (combinedDill != null && combinedDill.existsSync()) {
      cleanupQuietly(combinedDill.deleteSync);
    }
  }

  void exitOnSignal(int code) {
    (killTester ?? () => harness?.killTester())();
    deleteCombinedDill();
    (exitProcess ?? exit)(code);
  }

  final Stream<ProcessSignal> Function(ProcessSignal) watch =
      watchSignal ?? (ProcessSignal signal) => signal.watch();
  final bool windows = isWindows ?? Platform.isWindows;
  try {
    if (bindHarness != null) {
      await bindHarness();
    } else {
      harness = await _Harness.bind();
    }
    // Without --debug, Bazel ends the test and clears its temporary folder.
    if (run.debug) {
      interrupt = watch(ProcessSignal.sigint).listen((_) => exitOnSignal(130));
      if (!windows) {
        terminate = watch(
          ProcessSignal.sigterm,
        ).listen((_) => exitOnSignal(143));
      }
    }
    final int exitCode = runHarness != null
        ? await runHarness(effectiveDill)
        : await harness!.run(run, effectiveDill);
    if (exitCode != 0) {
      copyCustomComparatorFailures(
        run.testFile,
        env['TEST_UNDECLARED_OUTPUTS_DIR'],
      );
    }
    return exitCode;
  } finally {
    await interrupt?.cancel();
    await terminate?.cancel();
    await harness?.dispose();
    deleteCombinedDill();
  }
}

/// Harness state: server, tester process, WebSocket, channel demux.
class _Harness {
  _Harness._(this._server);

  final HttpServer _server;
  Process? _process;

  /// Private HOME the tester process runs under (RT37-flutter:02 private
  /// policy), removed in [dispose] once the tester has exited.
  Directory? _testerHome;
  WebSocket? _ws;
  coverage.CoverageConnection? _coverageConnection;
  bool _socketClosed = false;
  bool _debug = false;

  /// Started when [run] begins; the coverage bound is measured against it.
  final Stopwatch _clock = Stopwatch();

  /// Kills the tester process if it is running.
  void killTester() => _process?.kill(ProcessSignal.sigkill);

  /// Per-channel inbound dispatchers, keyed by inputId.
  final Map<int, void Function(Object?)> _inbound = {};

  /// Pending test completers indexed by their reply-channel inputId. When the
  /// socket closes mid-suite, we surface that as a failure on every
  /// outstanding test so we can't hang waiting on a `complete` event that
  /// will never arrive.
  final Map<int, Completer<void>> _pendingTests = {};
  final LateErrors _lateErrors = LateErrors();

  /// MultiChannel-compatible counter for our locally-allocated channels.
  /// `package:stream_channel`'s MultiChannel allocates outputId = nextId,
  /// inputId = nextId+1, then increments by 2.
  int _nextId = 1;

  /// Allocates a virtual channel pair for our side. Returns (outputId, inputId).
  ({int outputId, int inputId}) _allocChannel() {
    final int out = _nextId;
    final int inp = _nextId + 1;
    _nextId += 2;
    return (outputId: out, inputId: inp);
  }

  void _send(int outputId, Object? data) {
    if (_socketClosed) return;
    _ws!.add(json.encode([outputId, data]));
  }

  /// Binds the socket the test bootstrap dials back on.
  ///
  /// The IPv4 loopback specifically, and the bootstrap dials
  /// `ws://127.0.0.1:$port` for it — one family at both ends, deliberately.
  /// Only a port number crosses to the tester process
  /// (`FLUTTER_TEST_HARNESS_PORT`), so nothing here publishes a *name* for a
  /// client to choose a family from. That is what makes this unlike the
  /// control channel and the web dev server, which bind both loopbacks
  /// because their URLs say `localhost`: a client resolving that name picks a
  /// family itself, so half of such a URL would reach whatever else holds the
  /// port on the family the server left free. A specific-address bind is also
  /// refused outright by the kernel when the port is already held, so nothing
  /// can be reached here in place of this server.
  ///
  /// The one host this cannot run on is one with no assignable 127.0.0.1 — an
  /// IPv6-only loopback. Never tested, and accepted as untested rather than
  /// coded around, because a Flutter test cannot work there for reasons above
  /// this file. The engine binds its VM service to 127.0.0.1 unless launched
  /// with `--ipv6` (`engine/src/flutter/shell/common/switches.cc`, read at all
  /// five engine revisions `versions.bzl` pins), nothing in this repo passes
  /// that flag, the only VM-service host it does name is the IPv4 wildcard
  /// `0.0.0.0` for a wireless iOS device, and the `adb`/`iproxy` forwards a
  /// device run is dialed through listen on 127.0.0.1. Widening this bind
  /// alone would buy nothing.
  ///
  /// So do not change it without a failure reproduced on such a host — and
  /// never without the dial in `flutter/private/flutter_test.bzl`, which has
  /// to name the same family.
  static Future<_Harness> bind() async {
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    return _Harness._(server);
  }

  /// Closes all three of the harness's resources, independently.
  ///
  /// Separate `try`s because none of the three depends on the one before it,
  /// and this runs on the failure paths too — a socket that will not close
  /// must not leave the tester process alive or the port bound. They stay
  /// broad and quiet because what they throw is "already closed", which is
  /// the state the call was asking for.
  ///
  /// [Process.kill] is not one of them and is no longer wrapped. It answers
  /// with a bool and does not throw for a dead process — dart-sdk
  /// `lib/io/process.dart`: "Returns `true` if the signal is successfully
  /// delivered... Otherwise the signal could not be sent, usually meaning that
  /// the process is already dead." The `try` around it was guarding a failure
  /// that cannot happen, while the value that does report it went unread.
  Future<void> dispose() async {
    final coverage.CoverageConnection? coverageConnection = _coverageConnection;
    _coverageConnection = null;
    if (coverageConnection != null) {
      await teardownQuietly(coverageConnection.close);
    }
    final WebSocket? ws = _ws;
    if (ws != null) await teardownQuietly(ws.close);
    _process?.kill(ProcessSignal.sigkill);
    await teardownQuietly(() => _server.close(force: true));
    final Directory? testerHome = _testerHome;
    _testerHome = null;
    if (testerHome != null && testerHome.existsSync()) {
      cleanupQuietly(() => testerHome.deleteSync(recursive: true));
    }
  }

  /// Runs [run] against the combined kernel [effectiveDill] [runOnce]
  /// prepared (the base `.dill` pre-appended when the rule shares one).
  Future<int> run(FlutterTestRun run, String effectiveDill) async {
    _clock.start();
    _debug = run.debug;
    final bool debug = run.debug;
    final bool hasEmptyScope =
        run.coverageUriMap != null &&
        coverage.hasEmptyCoverageScope(
          run.coverageUriMap!,
          run.coverageManifest,
        );
    final bool enableVmService =
        debug || (run.coverageOutput != null && !hasEmptyScope);
    _process = await _spawnTester(
      buildTesterCommand(
        tester: run.tester,
        icu: run.icu,
        assetsDir: run.assetsDir,
        dill: effectiveDill,
        snapshotDir: run.snapshotDir,
        snapshotFiles: run.snapshotFiles,
        enableVmService: enableVmService,
        impeller: run.impeller,
        debug: debug,
      ),
      run.updateGoldens,
      assetsDir: run.assetsDir,
      testFile: run.testFile,
      workingDirectory: run.workingDirectory,
      runfilesRoot: run.runfilesRoot,
    );

    // Capture flutter_tester output so engine errors are visible. In coverage
    // or debug mode we also need to scan stdout for the VM service URI.
    final vmServiceUriCompleter = Completer<Uri>();
    _watchTesterOutput(
      _process!,
      enableVmService,
      vmServiceUriCompleter,
      debug: debug,
    );

    final ({bool failed, Uri? uri}) coverageService =
        await _readCoverageServiceUri(
          enableVmService,
          vmServiceUriCompleter,
          debug: debug,
        );
    if (coverageService.failed) return 1;
    final Uri? coverageVmServiceUri = coverageService.uri;
    if (run.coverageOutput != null && coverageVmServiceUri != null) {
      _coverageConnection = coverage.CoverageConnection.open(
        coverageVmServiceUri,
      );
    }

    // Wait for the bootstrap to dial back.
    final int? dialBackExit = await _settleDialBack();
    if (dialBackExit != null) return dialBackExit;

    // Default channel handler — receives the suite tree plus print/error
    // events. We resolve `suiteReady` once the bootstrap finishes registering
    // tests (or surfaces a load failure).
    final suiteReady = Completer<Map<String, dynamic>?>();
    final results = _Results();
    _inbound[0] = (data) => _onDefaultChannel(
      data,
      run.testPath,
      results,
      _lateErrors,
      suiteReady,
    );

    _watchSocketClose(suiteReady);

    // Send the initial suite handshake.
    final Map<String, Object?> suiteMetadata = defaultSuiteMetadata(
      debug ? 'none' : suiteTimeout(Platform.environment['TEST_TIMEOUT']),
      run.libraryTags,
    );
    final DartTestYaml? dartTestYaml = run.dartTestYaml;
    final Map<String, Object?> effectiveMetadata =
        dartTestYaml != null && dartTestYaml.mode == DartTestYamlMode.apply
        ? applyDartTestYaml(suiteMetadata, dartTestYaml)
        : suiteMetadata;
    if (debug) effectiveMetadata['timeout'] = 'none';
    _send(
      0,
      _initialMessage(
        run.testPath,
        effectiveMetadata,
        noRetry: run.updateGoldens,
        ignoreTimeouts: debug,
      ),
    );

    // Bounded inside Bazel's own budget, like each test below, so a suite that
    // never finishes loading is reported here rather than killed silently.
    // A debug run waits for a person, so it has no ceiling.
    final Map<String, dynamic>? root = debug
        ? await suiteReady.future
        : await suiteReady.future.timeout(
            testCeiling(Platform.environment['TEST_TIMEOUT']),
            onTimeout: () => null,
          );

    final List<GroupSuiteEntry>? groupSuites = run.groupSuites;
    final Map<String, dynamic>? effectiveRoot =
        (root != null && groupSuites != null)
        ? applyGroupLibraryTags(root, run.groupLibraryTags)
        : root;

    if (effectiveRoot != null && dartTestYaml != null) {
      if (dartTestYaml.mode == DartTestYamlMode.report) {
        dartTestYamlReportLines(
          dartTestYaml,
          effectiveRoot,
        ).forEach(stdout.writeln);
      } else if (dartTestYaml.mode == DartTestYamlMode.apply) {
        dartTestYamlSkippedLines(
          dartTestYaml,
          effectiveRoot,
        ).forEach(stdout.writeln);
      }
    }

    if (groupSuites != null) {
      await _driveGroupTests(
        effectiveRoot,
        groupSuites,
        run.selection,
        run.seed,
        results,
      );
      await _writeGroupXmlReport(run.xmlOutput, results, groupSuites);
    } else {
      await _driveSelectedTests(
        effectiveRoot,
        run.selection,
        run.seed,
        results,
      );
      await _writeXmlReport(run.xmlOutput, results, run.testPath);
    }

    // Collect coverage before tearing the tester down — the isolate must still
    // be alive when we fetch source reports.
    final String? coverageError = await _collectCoverage(
      elapsed: _clock.elapsed,
      enableVmService: enableVmService,
      coverageVmServiceUri: coverageVmServiceUri,
      coverageOutput: run.coverageOutput,
      coverageLibraries: run.coverageLibraries,
      coverageUriMap: run.coverageUriMap,
      coverageManifest: run.coverageManifest,
      resolveCoverageSource: run.resolveCoverageSource,
      coverageIgnores: run.coverageIgnores,
      coverageConnection: _coverageConnection,
      debug: debug,
      branchCoverage: run.branchCoverage,
    );
    if (coverageError != null) {
      stderr.writeln('flutter_test (coverage): $coverageError');
    }

    // Politely shut down: tell RemoteListener to close, then close the
    // WebSocket. The bootstrap's `socket.map(...).pipe(sink)` and
    // `socket.addStream(...)` both terminate on socket close, draining the
    // isolate so flutter_tester exits on its own. Without the explicit
    // close, the bootstrap's main isolate keeps the engine alive and
    // we'd block on the tester-exit timeout for every test run.
    _send(0, {'type': 'close'});
    final _Shutdown shutdown = await _shutdownTester();
    _lateErrors.endOfFile();

    stdout.writeln(results.summary());

    if (results.hasFailure) return 1;
    // A requested coverage run that produced no data is a failure — Bazel
    // would otherwise record a green test with an empty/absent LCOV file.
    if (coverageError != null) return 1;
    if (!shutdown.killedAfterTimeout && shutdown.testerExit != 0) {
      stderr.writeln(
        'flutter_test: flutter_tester exited with ${shutdown.testerExit}',
      );
      return shutdown.testerExit;
    }
    return 0;
  }

  /// Coverage does not start the tester paused, and `flutter test --coverage`
  /// does not either. Nothing needs holding: the VM records coverage from
  /// the first line `main()` runs, and collection happens before the suite
  /// is told to close, while the isolate is still alive. Starting paused and
  /// resuming over the VM service hung one run in ten, measured on
  /// `:hello_coverage_test`: the resumed isolate sat idle inside the
  /// bootstrap, never dialling the harness, until an unrelated VM service
  /// request woke it. Unpaused, 80 runs in a row passed with identical
  /// covered lines.
  ///
  /// Starts `flutter_tester` against this harness's port.
  ///
  /// `flutter test` bakes `autoUpdateGoldenFiles = true` into a bootstrap
  /// it regenerates for every run. Here the bootstrap is a build artifact
  /// shared by every run of the target, so update mode has to reach the
  /// tester at runtime instead. The parent environment comes along by
  /// default, which is how the comparator also sees
  /// BUILD_WORKSPACE_DIRECTORY and TEST_UNDECLARED_OUTPUTS_DIR.
  ///
  /// Private HOME policy (RT37-flutter:02): only the home-locating keys are
  /// overridden, at a fresh dir [dispose] removes; everything else is
  /// inherited unchanged.
  ///
  /// `UNIT_TEST_ASSETS` and `APP_NAME` are what `flutter test` sets for the
  /// tester: with them `package:flutter_test` answers asset loads from
  /// [assetsDir] synchronously, as under stock, so an asset a widget loads
  /// (an SVG, say) is there by the next frame.
  ///
  /// The tester runs in [workingDirectory], the project's directory, as under
  /// `flutter test`: a test reads `File('test/fixtures/x.json')` from there.
  /// Every path the runner hands it is absolute, and `FLUTTER_TEST_FILE`
  /// carries the test file's, which the golden comparator roots goldens at.
  Future<Process> _spawnTester(
    List<String> command,
    bool updateGoldens, {
    required String testFile,
    required String workingDirectory,
    String? assetsDir,
    String? runfilesRoot,
  }) {
    final Directory testerHome = run_home.createPrivateHome(
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    );
    _testerHome = testerHome;
    return Process.start(
      command.first,
      command.sublist(1),
      workingDirectory: workingDirectory,
      environment: {
        'FLUTTER_TEST_FILE': testFile,
        'FLUTTER_TEST': 'true',
        'FLUTTER_TEST_HARNESS_PORT': '${_server.port}',
        if (updateGoldens) 'FLUTTER_TEST_UPDATE_GOLDENS': '1',
        if (assetsDir != null)
          'UNIT_TEST_ASSETS': File(assetsDir).absolute.path,
        'FLUTTER_TEST_RUNFILES_ROOT': ?runfilesRoot,
        'APP_NAME': Platform.environment['FLUTTER_TEST_APP_NAME'] ?? '',
        ...run_home.privateHomeEnv(testerHome.absolute.path),
      },
    );
  }

  /// Forwards `flutter_tester`'s stdout/stderr to ours, watching stdout for
  /// the VM service URI in coverage or debug mode.
  void _watchTesterOutput(
    Process process,
    bool enableVmService,
    Completer<Uri> vmServiceUriCompleter, {
    required bool debug,
  }) {
    final vmServicePattern = RegExp(
      r'(?:Observatory|The Dart VM service is) (?:listening on|listening on) (http\S+)',
    );
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            var announced = false;
            if (enableVmService && !vmServiceUriCompleter.isCompleted) {
              final RegExpMatch? m = vmServicePattern.firstMatch(line);
              if (m != null) {
                final Uri uri = Uri.parse(m.group(1)!);
                vmServiceUriCompleter.complete(uri);
                if (debug) {
                  stdout.writeln(vmServiceListeningLine(uri));
                  announced = true;
                }
              }
            }
            if (!announced) stderr.writeln('[flutter_tester] $line');
          },
          onDone: () {
            if (enableVmService && !vmServiceUriCompleter.isCompleted) {
              vmServiceUriCompleter.completeError(
                StateError(
                  'flutter_tester exited before the VM service started',
                ),
              );
            }
          },
        );
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          stderr.writeln('[flutter_tester] $line');
        });
  }

  /// Waits for the VM service URI in coverage or debug mode.
  ///
  /// A coverage run that cannot reach the VM service cannot produce what it
  /// exists for, so [failed] is set rather than running the whole suite first
  /// and failing at collection.
  Future<({Uri? uri, bool failed})> _readCoverageServiceUri(
    bool enableVmService,
    Completer<Uri> vmServiceUriCompleter, {
    required bool debug,
  }) async {
    if (!enableVmService) return (uri: null, failed: false);
    try {
      final Uri uri = debug
          ? await vmServiceUriCompleter.future
          : await vmServiceUriCompleter.future.timeout(
              const Duration(seconds: 30),
            );
      return (uri: uri, failed: false);
    } catch (e) {
      stderr.writeln(
        '${debug ? 'flutter_test' : 'flutter_test (coverage)'}: '
        'failed to bring up the VM service: $e',
      );
      return (uri: null, failed: true);
    }
  }

  /// Waits for the bootstrap's dial-back and adopts the socket.
  ///
  /// Returns the run's exit code when the suite will not run because the
  /// tester exited or stayed silent, or null once the socket is adopted.
  Future<int?> _settleDialBack() async {
    switch (await _awaitDialBack()) {
      case _TesterExited(:final int exitCode):
        stderr.writeln(
          'flutter_test: flutter_tester exited with code $exitCode before '
          'connecting to the harness.',
        );
        return exitCode == 0 ? 1 : exitCode;
      case _DialBackTimedOut():
        stderr.writeln(
          'flutter_test: flutter_tester did not connect to the harness within '
          '${_dialBackBound.inMinutes} minutes and is still running; killing '
          'it.',
        );
        return 1;
      case _BootstrapConnected(:final HttpRequest request):
        _ws = await WebSocketTransformer.upgrade(request);
        return null;
    }
  }

  /// Watches the bootstrap socket: when it closes mid-suite, every
  /// outstanding test surfaces that as a failure so nothing hangs waiting on
  /// a `complete` event that will never arrive.
  void _watchSocketClose(Completer<Map<String, dynamic>?> suiteReady) {
    _ws!.listen(
      _onSocketMessage,
      onDone: () {
        _socketClosed = true;
        if (!suiteReady.isCompleted) suiteReady.complete(null);
        for (final Completer<void> c in _pendingTests.values) {
          if (!c.isCompleted) c.complete();
        }
        _pendingTests.clear();
      },
    );
  }

  /// Handles one message on the default channel: the suite tree plus
  /// print/error events. Resolves [suiteReady] once the bootstrap finishes
  /// registering tests (or surfaces a load failure).
  static void _onDefaultChannel(
    Object? data,
    String testPath,
    _Results results,
    LateErrors lateErrors,
    Completer<Map<String, dynamic>?> suiteReady,
  ) {
    final Map<String, dynamic> msg = (data as Map).cast<String, dynamic>();
    switch (msg['type']) {
      case 'success':
        if (!suiteReady.isCompleted) {
          suiteReady.complete((msg['root'] as Map).cast<String, dynamic>());
        }
      case 'loadException':
        stderr.writeln('flutter_test: load failure — ${msg['message']}');
        if (!suiteReady.isCompleted) suiteReady.complete(null);
      case 'error':
        final Map<String, dynamic> err = (msg['error'] as Map)
            .cast<String, dynamic>();
        // An error of no test fails the file.
        void count() {
          results.recordFailure(
            testPath,
            TestFailureSummary(
              message: 'top-level error — ${err['message']}',
              type: err['type'] as String? ?? 'TestFailure',
              stackChain: err['stackChain'] as String? ?? '',
            ),
            Duration.zero,
            '',
          );
        }

        if (suiteReady.isCompleted) {
          lateErrors.hold('$testPath: ${err['message']}', count);
        } else {
          count();
        }
        if (!suiteReady.isCompleted) suiteReady.complete(null);
      case 'print':
        stdout.writeln(msg['line']);
    }
  }

  /// Runs the suite the bootstrap registered, honouring [selection].
  Future<void> _driveSelectedTests(
    Map<String, dynamic>? root,
    TestSelection selection,
    int? seed,
    _Results results,
  ) async {
    if (root == null) {
      results.recordError('suite did not load');
      return;
    }
    final Map<String, dynamic>? selected = selectSuiteTests(
      selection: selection,
      root: root,
      runnerName: 'flutter_test',
      onError: results.recordError,
      onEmptySelection: results.markEmptySelection,
    );
    if (selected != null) {
      await _runGroup(
        seed == null ? selected : shuffleSuite(selected, seed),
        results,
      );
    }
  }

  /// Runs the suites registered by a `flutter_test_group`, tracking results per
  /// member file and reporting every file with no tests or no result.
  Future<void> _driveGroupTests(
    Map<String, dynamic>? root,
    List<GroupSuiteEntry> suites,
    TestSelection selection,
    int? seed,
    _Results results,
  ) async {
    results.initGroupSuites(suites);
    if (root == null) {
      results.recordError(groupIncompleteMessage(suites));
      for (final suite in suites) {
        results.recordSuiteError(
          suite.path,
          'suite did not load',
          'flutter_test_group: ${suite.label} (${suite.path}) did not produce a result',
        );
      }
      return;
    }

    final List<GroupSuiteEntry> emptyFiles = groupEmptyFiles(root, suites);
    final Set<String> emptyPaths = {for (final s in emptyFiles) s.path};
    if (emptyFiles.isNotEmpty) {
      results.recordError(groupEmptyFilesMessage(emptyFiles));
      for (final suite in emptyFiles) {
        results.recordSuiteError(
          suite.path,
          'file reported no tests',
          'flutter_test_group: ${suite.label} (${suite.path}) contains zero tests',
        );
      }
    }

    final Map<String, dynamic>? selected = selectGroupSuiteTests(
      selection: selection,
      root: root,
      runnerName: 'flutter_test_group',
      onError: results.recordError,
      onEmptySelection: results.markEmptySelection,
    );
    if (selected != null) {
      final Map<String, int> expectedByPath = countGroupTestsByPath(selected);
      final Map<String, dynamic> toRun = seed == null
          ? selected
          : shuffleSuite(selected, seed);
      await _runGroup(toRun, results, isTopLevelGroup: true);
      final List<GroupSuiteEntry> incomplete = [
        for (final GroupSuiteEntry suite in suites)
          if (!emptyPaths.contains(suite.path) &&
              (results.disconnectedSuites.contains(suite.path) ||
                  (results.finishedBySuite[suite.path] ?? 0) <
                      (expectedByPath[suite.path] ?? 0)))
            suite,
      ];
      if (incomplete.isNotEmpty) {
        results.recordError(groupIncompleteMessage(incomplete));
      }
    }
  }

  /// Writes the per-file JUnit XML report for a `flutter_test_group`.
  static Future<void> _writeGroupXmlReport(
    String? xmlOutput,
    _Results results,
    List<GroupSuiteEntry> suites,
  ) async {
    if (xmlOutput != null) {
      final List<({String suiteName, List<TestCaseResult> cases})> report = [
        for (final GroupSuiteEntry suite in suites)
          (
            suiteName: suite.path,
            cases: results.casesBySuite[suite.path] ?? const <TestCaseResult>[],
          ),
      ];
      await File(xmlOutput).writeAsString(junitGroupXml(report));
    }
  }

  /// Writes the per-case JUnit XML report Bazel merges, when asked.
  static Future<void> _writeXmlReport(
    String? xmlOutput,
    _Results results,
    String testPath,
  ) async {
    if (xmlOutput != null) {
      await File(xmlOutput)
          .writeAsString(junitXml(results.cases, suiteName: testPath));
    }
  }

  /// Collects the LCOV report over the VM service in coverage mode.
  ///
  /// Returns the failure to report, or null when there is nothing to report.
  /// Bounded: a VM service that stops answering mid-collection would
  /// otherwise park here until Bazel's outer test timeout, killed with no
  /// reason given. The bound is what is left of the test's `TEST_TIMEOUT`
  /// budget after [elapsed] ([coverageBound]), so a loaded machine that
  /// slows the collection is not failed while the test still had budget.
  /// Under [debug] the run waits for a person, so there is no bound.
  static Future<String?> _collectCoverage({
    required Duration elapsed,
    required bool enableVmService,
    required Uri? coverageVmServiceUri,
    required String? coverageOutput,
    required List<String> coverageLibraries,
    required bool debug,
    Map<String, String>? coverageUriMap,
    Set<String>? coverageManifest,
    coverage.SourceFileResolver? resolveCoverageSource,
    coverage.IgnoreComments? coverageIgnores,
    coverage.CoverageConnection? coverageConnection,
    bool branchCoverage = false,
  }) async {
    final coverageFile = coverageOutput;
    if (coverageFile != null &&
        coverageUriMap != null &&
        coverage.hasEmptyCoverageScope(coverageUriMap, coverageManifest)) {
      try {
        await File(coverageFile).writeAsString('');
      } on IOException catch (e) {
        return _coverageFailure(e);
      }
      stderr.writeln(emptyCoverageScopeMessage);
      return null;
    }
    if (!enableVmService ||
        coverageVmServiceUri == null ||
        coverageFile == null) {
      return null;
    }
    try {
      final Future<coverage.CoverageResult> collection = coverage
          .collectCoverageResult(
            coverageVmServiceUri,
            coverageLibraries,
            connection: coverageConnection,
            resolveSource: resolveCoverageSource,
            ignores: coverageIgnores,
            uriMap: coverageUriMap,
            manifest: coverageManifest,
            branchCoverage: branchCoverage,
          );
      final coverage.CoverageResult result = await (debug
          ? collection
          : collection.timeout(
              coverageBound(Platform.environment['TEST_TIMEOUT'], elapsed),
            ));
      // An empty report passes when all matched lines were ignored, or when no
      // loaded library is in scope or none in scope has a function (with one
      // stderr line); otherwise it fails.
      if (!result.hadRecords && result.hadFunctions) {
        return 'collected no coverage records';
      }
      await File(coverageFile).writeAsString(result.lcov);
      final String? notice = emptyCoverageNotice(result);
      if (notice != null) stderr.writeln(notice);
      return null;
    } on FormatException catch (e) {
      // Unbalanced `// coverage:ignore-start` / `// coverage:ignore-end`.
      return _coverageFailure(e.message);
    } on IOException catch (e) {
      // A source read or the LCOV write failed; reported as a coverage
      // failure, never mistaken for a healthy run.
      return _coverageFailure(e);
    } on StateError catch (e) {
      // The VM service refused an RPC; reported as a coverage failure.
      return _coverageFailure(e);
    } on TimeoutException catch (e) {
      // The VM service stopped answering mid-collection; reported as a
      // coverage failure rather than parking until Bazel's outer timeout.
      return _coverageFailure(e);
    } on TypeError catch (e) {
      // A malformed report is a broken run, not empty coverage; reported.
      return _coverageFailure(e);
    } finally {
      await coverageConnection?.close();
    }
  }

  /// Formats a coverage collection failure for the run's stderr report.
  static String _coverageFailure(Object e) => 'failed to collect coverage: $e';

  /// Closes the suite down and waits for `flutter_tester` to exit.
  ///
  /// `-1` can't double as a "we killed it" sentinel here: on POSIX a
  /// signal-killed process reports `-signum`, and SIGHUP is signal 1, so
  /// `-1` is a real exit value. Track the timeout kill explicitly instead.
  Future<_Shutdown> _shutdownTester() async {
    final WebSocket? ws = _ws;
    if (ws != null) await teardownQuietly(ws.close);
    var killedAfterTimeout = false;
    final int testerExit = await _process!.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        killedAfterTimeout = true;
        _process!.kill(ProcessSignal.sigkill);
        return 0;
      },
    );
    if (killedAfterTimeout) {
      stderr.writeln(
        'flutter_test: flutter_tester did not exit within 30s after the '
        'suite finished; killed it.',
      );
    }
    return (killedAfterTimeout: killedAfterTimeout, testerExit: testerExit);
  }

  /// How long flutter_tester gets to open its socket back to us.
  static const _dialBackBound = Duration(minutes: 2);

  /// Waits for the bootstrap's dial-back, reporting which of the three
  /// possible outcomes happened.
  ///
  /// The distinction is load-bearing rather than tidiness. A single nullable
  /// `HttpRequest?` collapses "flutter_tester died" and "flutter_tester is
  /// alive and silent" into one `null`, and only the first of those has an
  /// exit code worth awaiting — awaiting it on the second blocks forever, and
  /// a paused coverage run then reaches Bazel's outer test timeout with no
  /// diagnostic of its own.
  Future<_DialBack> _awaitDialBack() async {
    final Future<_DialBack?> wait = Future.any([
      _server.first.then<_DialBack?>(_BootstrapConnected.new),
      _process!.exitCode.then<_DialBack?>(_TesterExited.new),
    ]);
    final _DialBack? outcome = _debug
        ? await wait
        : await wait.timeout(_dialBackBound, onTimeout: () => null);
    return outcome ?? const _DialBackTimedOut();
  }

  void _onSocketMessage(dynamic raw) {
    final list = json.decode(raw as String) as List;
    final int id = (list[0] as num).toInt();
    if (list.length == 1) {
      // Channel closed by remote — drop the handler so we stop dispatching.
      _inbound.remove(id);
      return;
    }
    final void Function(Object?)? handler = _inbound[id];
    if (handler != null) handler(list[1]);
  }

  Future<void> _runGroup(
    Map<String, dynamic> group,
    _Results results, {
    bool isTopLevelGroup = false,
    String? suitePath,
  }) async {
    // As `package:test`: after a failed `setUpAll` the group's tests and groups
    // do not run, its `tearDownAll` still does. A skipped group runs neither.
    final skipped = (group['metadata'] as Map?)?['skip'] == true;
    final Map<dynamic, dynamic>? setUpAll = skipped
        ? null
        : group['setUpAll'] as Map?;
    final bool ready =
        setUpAll == null ||
        await _runTest(
          setUpAll.cast<String, dynamic>(),
          results,
          fixture: true,
          suitePath: suitePath,
        );
    if (!ready && suitePath != null && !_socketClosed) {
      final int unrun = countTestsInGroup(group);
      for (var i = 0; i < unrun; i++) {
        results.markSuiteTestFinished(suitePath);
      }
    }

    final List<dynamic> entries = ready
        ? group['entries'] as List? ?? const []
        : const [];
    for (final entry in entries) {
      final Map<String, dynamic> m = (entry as Map).cast<String, dynamic>();
      if (m['type'] == 'group') {
        final childSuite = isTopLevelGroup ? m['name'] as String? : suitePath;
        if (isTopLevelGroup && childSuite != null) {
          results.currentSuite = childSuite;
        }
        await _runGroup(m, results, suitePath: childSuite);
      } else {
        await _runTest(m, results, suitePath: suitePath);
      }
    }

    final Map<dynamic, dynamic>? tearDownAll = skipped
        ? null
        : group['tearDownAll'] as Map?;
    if (tearDownAll != null) {
      await _runTest(
        tearDownAll.cast<String, dynamic>(),
        results,
        fixture: true,
        suitePath: suitePath,
      );
    }
  }

  /// Runs one test, or one `setUpAll`/`tearDownAll` when [fixture] is set: a
  /// fixture is reported only when it fails, as `package:test` hides it.
  ///
  /// `test['name']` is already the full name, enclosing groups included —
  /// `package:test` names a test that way when it is declared.
  ///
  /// Returns false when it failed with `flutter_tester` still there: what
  /// follows a lost tester is filed as not run, whatever failed before.
  Future<bool> _runTest(
    Map<String, dynamic> test,
    _Results results, {
    bool fixture = false,
    String? suitePath,
  }) async {
    final int testChannelId = (test['channel'] as num).toInt();
    final String reportName = test['name'] as String? ?? '';
    if (suitePath != null) results.currentSuite = suitePath;

    if (_socketClosed && suitePath != null) {
      results.markSuiteDisconnected(suitePath);
      if (fixture) {
        return true;
      }
    }
    if (fileUnstartedTest(
      test: test,
      reportName: reportName,
      fixture: fixture,
      socketClosed: _socketClosed,
      disconnectMessage: 'flutter_tester disconnected before this test ran',
      results: results,
    )) {
      if (suitePath != null && !_socketClosed && !fixture) {
        results.markSuiteTestFinished(suitePath);
      }
      return true;
    }

    final int retry =
        ((test['metadata'] as Map?)?['retry'] as num?)?.toInt() ?? 0;
    final attempts = RetryAttempts(
      reportName: reportName,
      retry: retry,
      log: stdout.writeln,
    );
    var completed = false;
    Object? filed;
    final RunningTest tracked = trackTestRun(
      channel: _allocChannel(),
      pending: _pendingTests,
      inbound: _inbound,
      noteFailure: (error) => completed
          ? _lateErrors.hold(
              '$reportName: $error',
              () => filed = _fileSuiteLateError(
                results,
                reportName,
                filed,
                error,
                suitePath,
              ),
            )
          : attempts.noteFailure(error),
      onComplete: () {
        completed = true;
        _lateErrors.entryCompleted();
      },
      onStateChange: attempts.onStateChange,
    );

    // Send "run" to the test channel. testChannelId is bootstrap's outputId
    // for the test's virtual channel; per MultiChannel framing we send back
    // on testChannelId+1.
    _send(testChannelId + 1, {'command': 'run', 'channel': tracked.outputId});

    // `test_api` enforces the timeout from the metadata we sent — Bazel's own,
    // or the test's — but that's a Timer: a test that spins synchronously
    // without yielding never lets it fire. This ceiling stays just inside
    // Bazel's limit, so a wedged test is named as a failure here instead of the
    // whole target being killed with no word on which test hung. Kill the tester and treat
    // the socket as gone so the remaining tests bail out fast. Under `--debug`
    // a person is attached, so there is no ceiling.
    if (_debug) {
      await tracked.completer.future;
    } else {
      final Duration ceiling = testCeiling(
        Platform.environment['TEST_TIMEOUT'],
      );
      await _awaitTestCompletion(
        completer: tracked.completer,
        ceiling: ceiling,
        reportName: reportName,
      );
    }
    // The inbound handler stays: an error can still arrive for this test.
    _pendingTests.remove(tracked.inputId);

    final TestFailureSummary? failure = resolveTestFailure(
      failure: attempts.failure,
      socketClosed: _socketClosed,
      disconnectMessage:
          'flutter_tester disconnected mid-test (or test timed out)',
    );
    if (suitePath != null) {
      if (_socketClosed) {
        results.markSuiteDisconnected(suitePath);
        if (fixture) {
          return true;
        }
      } else if (!fixture) {
        results.markSuiteTestFinished(suitePath);
      }
    }

    tracked.started.stop();
    _recordTestResult(
      results: results,
      reportName: reportName,
      failure: failure,
      elapsed: tracked.started.elapsed,
      output: tracked.output.toString(),
      fixture: fixture,
    );
    if (failure != null || !fixture) filed = results.lastCase;
    return failure == null || _socketClosed;
  }

  /// Waits out one test's ceiling, killing the tester when a wedged test
  /// never yields so the remaining tests bail out fast.
  Future<void> _awaitTestCompletion({
    required Completer<void> completer,
    required Duration ceiling,
    required String reportName,
  }) async {
    await completer.future.timeout(
      ceiling,
      onTimeout: () {
        stderr.writeln(
          'flutter_test: test "$reportName" did not finish within '
          '${ceiling.inSeconds}s; killing flutter_tester.',
        );
        _socketClosed = true;
        _process?.kill(ProcessSignal.sigkill);
      },
    );
  }

  /// Files one finished test away: a failure, or a pass unless it is a
  /// `setUpAll`/`tearDownAll` fixture, which `package:test` hides.
  static void _recordTestResult({
    required _Results results,
    required String reportName,
    required TestFailureSummary? failure,
    required Duration elapsed,
    required String output,
    required bool fixture,
  }) {
    if (failure != null) {
      results.recordFailure(reportName, failure, elapsed, output);
    } else if (!fixture) {
      results.recordSuccess(reportName, elapsed, output);
    }
  }

  Map<String, dynamic> _initialMessage(
    String testPath,
    Map<String, Object?> metadata, {
    required bool noRetry,
    bool ignoreTimeouts = false,
  }) => buildInitialMessage(
    testPath: testPath,
    metadata: metadata,
    platform: _suitePlatform(),
    noRetry: noRetry,
    ignoreTimeouts: ignoreTimeouts,
  );

  /// Built-in `Runtime.vm` and `Compiler.kernel` serialize as plain identifiers.
  static Map<String, Object?> _suitePlatform() => {
    'runtime': 'vm',
    'compiler': 'kernel',
    'os': _osIdentifier(),
    'inGoogle': false,
  };

  static String _osIdentifier() {
    if (Platform.isMacOS) return 'mac-os';
    if (Platform.isLinux) return 'linux';
    if (Platform.isWindows) return 'windows';
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    return 'none';
  }
}

/// The outcome of waiting for flutter_tester's bootstrap to connect back.
sealed class _DialBack {
  const _DialBack();
}

/// The bootstrap connected; [request] is the HTTP request to upgrade.
final class _BootstrapConnected extends _DialBack {
  const _BootstrapConnected(this.request);

  final HttpRequest request;
}

/// flutter_tester exited before connecting, with [exitCode].
final class _TesterExited extends _DialBack {
  const _TesterExited(this.exitCode);

  final int exitCode;
}

/// Nothing happened within the bound: flutter_tester is alive and has not
/// connected. There is no exit code to wait for.
final class _DialBackTimedOut extends _DialBack {
  const _DialBackTimedOut();
}

/// Whether a `flutter_test` run must be reported as a failure, given its counts.
///
/// A suite that neither ran nor skipped any test case (zero discovered tests)
/// is a failure, not a pass, unless [emptySelection] records that a narrowing
/// selection (`--test_filter`, `--test_env` tags, or an empty shard) matched
/// no test cases from a non-empty suite.
bool testRunFailed({
  required int passed,
  required int failed,
  required int skipped,
  required bool suiteError,
  bool emptySelection = false,
}) =>
    failed > 0 ||
    suiteError ||
    (!emptySelection && passed + failed + skipped == 0);

class _Results implements TestResultSink {
  int passed = 0;
  int failed = 0;
  int skipped = 0;
  bool _suiteError = false;
  bool _emptySelection = false;

  /// Every case in the order it ran, for the JUnit report.
  final List<TestCaseResult> cases = [];

  /// Per-file tracking for `flutter_test_group`.
  String? currentSuite;
  final Map<String, List<TestCaseResult>> casesBySuite = {};
  final Map<String, int> finishedBySuite = {};
  final Set<String> disconnectedSuites = {};

  void initGroupSuites(List<GroupSuiteEntry> suites) {
    for (final suite in suites) {
      casesBySuite.putIfAbsent(suite.path, () => <TestCaseResult>[]);
    }
  }

  void markSuiteTestFinished(String suitePath) {
    finishedBySuite[suitePath] = (finishedBySuite[suitePath] ?? 0) + 1;
  }

  void markSuiteDisconnected(String suitePath) {
    disconnectedSuites.add(suitePath);
  }

  void recordSuiteError(String suitePath, String message, String detail) {
    _suiteError = true;
    final entry = TestCaseResult.failed(
      suitePath,
      Duration.zero,
      '',
      failureType: 'Error',
      message: message,
      detail: detail,
    );
    cases.add(entry);
    casesBySuite.putIfAbsent(suitePath, () => <TestCaseResult>[]).add(entry);
  }

  void _addCase(TestCaseResult entry) {
    cases.add(entry);
    final String? suite = currentSuite;
    if (suite != null && casesBySuite.containsKey(suite)) {
      casesBySuite[suite]!.add(entry);
    }
  }

  @override
  Object? get lastCase => cases.isEmpty ? null : cases.last;

  @override
  ({Duration elapsed, String output})? takePassed(Object? filed) {
    if (filed is! TestCaseResult) return (elapsed: Duration.zero, output: '');
    if (filed.failureType != null) return null;
    cases.remove(filed);
    for (final List<TestCaseResult> list in casesBySuite.values) {
      list.remove(filed);
    }
    passed--;
    return (elapsed: filed.elapsed, output: filed.output);
  }

  void markEmptySelection() {
    _emptySelection = true;
  }

  void recordSuccess(String name, Duration elapsed, String output) {
    passed++;
    _addCase(TestCaseResult.passed(name, elapsed, output));
    stdout.writeln('  PASS  $name');
  }

  void recordFailure(
    String name,
    TestFailureSummary summary,
    Duration elapsed,
    String output,
  ) {
    failed++;
    _addCase(
      TestCaseResult.failed(
        name,
        elapsed,
        output,
        failureType: summary.type,
        message: summary.message,
        detail: summary.toString(),
      ),
    );
    stdout.writeln('  FAIL  $name');
    stdout.writeln(_indent(summary.toString(), '        '));
  }

  void recordSkipped(String name, String? reason) {
    skipped++;
    _addCase(TestCaseResult.skipped(name));
    stdout.writeln(
      reason == null ? '  SKIP  $name' : '  SKIP  $name (${reason.trim()})',
    );
  }

  void recordError(String message) {
    _suiteError = true;
    stderr.writeln('flutter_test: $message');
  }

  bool get hasFailure => testRunFailed(
    passed: passed,
    failed: failed,
    skipped: skipped,
    suiteError: _suiteError,
    emptySelection: _emptySelection,
  );

  String summary() => summarizeTestResults(
    passed: passed,
    failed: failed,
    skipped: skipped,
    suiteError: _suiteError,
  );
}

String _indent(String body, String prefix) =>
    body.split('\n').map((l) => l.isEmpty ? l : '$prefix$l').join('\n');

/// Files a late error under [suitePath] (the file whose test caused it) rather
/// than whichever file `results.currentSuite` has since moved on to.
Object? _fileSuiteLateError(
  _Results results,
  String name,
  Object? filed,
  TestFailureSummary error,
  String? suitePath,
) {
  final String? prevSuite = results.currentSuite;
  if (suitePath != null) results.currentSuite = suitePath;
  try {
    return fileLateError(results, name, filed, error);
  } finally {
    results.currentSuite = prevSuite;
  }
}
