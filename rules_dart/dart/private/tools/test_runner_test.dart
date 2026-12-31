import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'test_runner.dart'
    show
        LauncherArgs,
        browserTestConfig,
        browserTestEnvironment,
        browserTestPlatform,
        concatenateFiles,
        directVmCommand,
        groupExitMessage,
        junitXml,
        overruledExitMessage,
        parseLauncherArgs,
        precompiledWithPackageConfig,
        reportedFailures,
        resolveSuitePart,
        silentMembersMessage,
        suiteCommand,
        suiteHostFor,
        suiteVmCommand,
        unfinishedTests,
        vmFlagsFor,
        withEarlyExitErrors,
        withEarlyExitGroupErrors;
import 'test_runner_group.dart';
import 'test_runner_packages.dart';
import 'test_runner_workspace.dart' as staging;
import 'vm_options.dart'
    show debugPlainMainVmFlags, debugVmServiceFlags, vmServiceListeningLine;

/// Drives the `dart_test` launcher against `test_runner_fixture.dart`.
///
/// Arguments are the runfiles paths of the launcher, the fixture's kernel,
/// and the SDK `dart` binary. The launcher under test gets its VM through
/// `RULES_DART_DART` holding the binary's runfiles path (this test's own
/// environment no longer carries `RULES_DART_*`: the launcher strips them),
/// and is pointed at the fixture through `RULES_DART_DILL`.
///
/// The arguments after those are for the runner path (see [_seedTests]): the
/// fixture compiled as a `package:test` suite, the runner built from the same
/// `package:test`, and the fixture's source.
void main(List<String> args) {
  final String launcher = Runfiles.create().rlocation(args[0]);
  _seedTests(launcher, args);
  _plainSelectionTests(launcher, args);
  _coverageIsolationTests(launcher, args);
  _tagArgvTests();
  _browserTestTests();
  _debugTests();
  _packageConfigTests();
  _concurrentPackageConfigTests(launcher, args);
  _concatenateFilesTests();
  _unfinishedTestsTests();
  _groupTests();

  Future<Process> start(
    List<String> fixtureArgs, {
    Map<String, String> extraEnv = const {},
  }) => Process.start(
    launcher,
    fixtureArgs,
    // This test itself runs under the `package:test` runner; the fixture is a
    // plain `main`, run directly.
    environment: {
      'RULES_DART_DART': args[2],
      'RULES_DART_DILL': args[1],
      'RULES_DART_TEST_RUNNER': '',
      ...extraEnv,
    },
  );

  // Bazel kills a test that hangs, so anything it printed is in test.log only
  // if the launcher passed it on as it came.
  test('passes output on while the test is still running', () async {
    final Process process = await start(['stream']);
    final StreamIterator<String> out = _lines(process.stdout);
    final StreamIterator<String> err = _lines(process.stderr);
    // A paused pipe left open would keep this test's own VM alive.
    addTearDown(() => Future.wait([out.cancel(), err.cancel()]));

    expect(await out.moveNext() ? out.current : null, 'stdout-ready');
    expect(await err.moveNext() ? err.current : null, 'stderr-ready');

    // Once the fixture has exited, stdin is gone and so is the echo.
    process.stdin.writeln('ping');
    unawaited(process.stdin.close().catchError((_) {}));
    expect(
      await out.moveNext() ? out.current : null,
      'echo:ping',
      reason: 'the launcher withheld output until the test exited',
    );
    expect(await process.exitCode, 0);
  });

  test('exits with the test, not with a process the test leaked', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_test_',
    );
    final release = File('${tmp.path}/release');
    final Process process = await start(['leak', release.path]);
    process.stderr.listen(stderr.add);

    // The lingering copy holds the launcher's stdout; it closes when that
    // copy is gone, which must happen before the directory goes away.
    final Future<void> stdoutClosed = process.stdout.drain<void>();
    addTearDown(() async {
      release.writeAsStringSync('');
      await stdoutClosed;
      tmp.deleteSync(recursive: true);
    });

    final int exitCode = await process.exitCode.timeout(
      const Duration(seconds: 20),
      onTimeout: () => fail('the launcher outlived the test it ran'),
    );
    expect(exitCode, 0);
  });

  for (final (String variable, String name) in [
    ('RULES_DART_BASE_DILL', 'base dill'),
    ('RULES_DART_PART', 'part dill'),
  ]) {
    test(
      'fails with a clear error when $variable names a missing file',
      () async {
        final Directory tmp = await Directory.systemTemp.createTemp(
          'test_runner_base_dill_',
        );
        addTearDown(() => tmp.deleteSync(recursive: true));

        const ws = '_main';
        const testPath = 'pkg/my_test.dart';
        final wsDir = Directory('${tmp.path}/$ws/pkg')
          ..createSync(recursive: true);
        File('${wsDir.path}/my_test.dart')
            .writeAsStringSync('void main() {}\n');
        File('${wsDir.path}/my_test.dart.vm_test.vm.app.dill')
            .writeAsBytesSync(const [1, 2, 3, 4]);
        File('${wsDir.path}/runner.dill').writeAsBytesSync(const [5, 6, 7, 8]);

        final Process process = await Process.start(
          launcher,
          const [],
          environment: {
            'RUNFILES_DIR': tmp.path,
            'RUNFILES_MANIFEST_FILE': '',
            ' TEST_WORKSPACE': ws,
            'TEST_WORKSPACE': ws,
            'RULES_DART_DART': args[2],
            'RULES_DART_DILL': '$ws/pkg/my_test.dart.vm_test.vm.app.dill',
            'RULES_DART_TEST_RUNNER': '$ws/pkg/runner.dill',
            'RULES_DART_TEST_MAIN': '$ws/$testPath',
            'RULES_DART_TEST_PATH': testPath,
            variable: '$ws/pkg/missing.dill',
          },
        );
        final String err = await process.stderr.transform(utf8.decoder).join();
        await process.stdout.drain<void>();
        expect(await process.exitCode, 1);
        expect(err, contains('dart_test: $name not found'));
      },
    );
  }

  test(
    'a part that the runfiles manifest does not name fails clearly',
    () async {
      final Directory tmp = await Directory.systemTemp.createTemp(
        'test_runner_manifest_part_',
      );
      addTearDown(() => tmp.deleteSync(recursive: true));
      final manifest = File('${tmp.path}/MANIFEST')
        ..writeAsStringSync(
          '_main/t.dill ${args[1]}\n${args[2]} ${tmp.path}/dart\n',
        );
      final ProcessResult run = await Process.run(
        launcher,
        const [],
        environment: {
          'RUNFILES_DIR': '',
          'RUNFILES_MANIFEST_FILE': manifest.path,
          'TEST_WORKSPACE': '_main',
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': '_main/t.dill',
          'RULES_DART_TEST_RUNNER': '_main/t.dill',
          'RULES_DART_TEST_MAIN': '_main/t.dill',
          'RULES_DART_TEST_PATH': 'pkg/my_test.dart',
          'RULES_DART_PART': '_main/missing.part',
        },
      );
      expect(run.exitCode, 1, reason: '${run.stderr}');
      expect(
        '${run.stderr}',
        contains('dart_test: part dill not found (_main/missing.part)'),
      );
    },
  );

  test('a group fails with a clear error when a part is missing', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_group_part_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    File('${tmp.path}/_main/pkg/a.dill')
      ..createSync(recursive: true)
      ..writeAsBytesSync(const [1]);
    File('${tmp.path}/_main/pkg/suites.json').writeAsStringSync(
      jsonEncode({
        'concurrency': 1,
        'suites': [
          {
            'label': '//pkg:a',
            'path': 'pkg/a_test.dart',
            'main': '_main/pkg/a_test.dart',
            'dill': '_main/pkg/a.dill',
            'baseDill': '',
            'part': '_main/pkg/missing.part',
            'packageRoots': '',
          },
        ],
      }),
    );
    final ProcessResult run = await Process.run(
      launcher,
      const [],
      environment: {
        'RUNFILES_DIR': tmp.path,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_TMPDIR': tmp.path,
        'TEST_WORKSPACE': '_main',
        'RULES_DART_DART': args[2],
        'RULES_DART_TEST_SUITES': '_main/pkg/suites.json',
      },
    );
    expect(run.exitCode, 1);
    expect('${run.stderr}', contains('dart_test_group: part dill not found'));
  });

  test(
    'a suite whose dill is not laid out for its path fails clearly',
    () async {
      final Process process = await Process.start(
        launcher,
        const [],
        environment: {
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': args[1],
          'RULES_DART_TEST_RUNNER': args[1],
          'RULES_DART_TEST_MAIN': args[1],
          'RULES_DART_TEST_PATH': 'pkg/my_test.dart',
        },
      );
      final String err = await process.stderr.transform(utf8.decoder).join();
      await process.stdout.drain<void>();
      expect(await process.exitCode, 1);
      expect(err, contains('is not laid out for pkg/my_test.dart'));
    },
  );

  test(
    'a plain test sees no RULES_DART_* variable but keeps caller variables',
    () async {
      final Process process = await start(
        ['env-probe'],
        extraEnv: {
          'RULES_DART_PROBE_LEAK': 'leaked',
          'PROBE_CALLER_VAR': 'caller-ok',
        },
      );
      final String out = await process.stdout.transform(utf8.decoder).join();
      await process.stderr.drain<void>();
      expect(await process.exitCode, 0);
      final seen = <String, String>{};
      for (final String line in const LineSplitter().convert(out)) {
        final int at = line.indexOf('=');
        if (at > 0) seen[line.substring(0, at)] = line.substring(at + 1);
      }
      final List<String> leaked = seen.keys
          .where((key) => key.startsWith('RULES_DART_'))
          .toList();
      expect(leaked, isEmpty, reason: 'the launcher leaked $leaked');
      expect(seen['PROBE_CALLER_VAR'], 'caller-ok');
    },
  );

  test('a test without package:test materializes workspace from manifest when not in place', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_manifest_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));

    final String fixtureDill = Runfiles.create().rlocation(args[1]);
    final emptyCwd = Directory('${tmp.path}/empty_cwd')..createSync();
    final runfilesDir = Directory('${tmp.path}/skeleton.runfiles')
      ..createSync();
    final realData = File('${tmp.path}/real_data.txt')
      ..writeAsStringSync('manifest-data\n');
    File('${runfilesDir.path}/MANIFEST').writeAsStringSync(
      '_main/pkg/data.txt ${realData.path}\n'
      'dart_sdk/bin/dart ${Platform.resolvedExecutable}\n'
      '${args[1]} $fixtureDill\n',
    );

    final Process process = await Process.start(
      launcher,
      ['read-cwd', 'pkg/data.txt'],
      workingDirectory: emptyCwd.path,
      environment: {
        'RUNFILES_DIR': runfilesDir.path,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_WORKSPACE': '_main',
        'TEST_TMPDIR': tmp.path,
        'RULES_DART_DART': 'dart_sdk/bin/dart',
        'RULES_DART_DILL': args[1],
        'RULES_DART_TEST_RUNNER': '',
      },
    );
    final String out = await process.stdout.transform(utf8.decoder).join();
    final String err = await process.stderr.transform(utf8.decoder).join();
    expect(await process.exitCode, 0, reason: err);
    expect(out.trim(), 'manifest-data');
  });

  // `dart test` runs a test in its package's directory, so a file is read by
  // a path relative to the project: the launcher starts the VM in
  // `RULES_DART_TEST_PROJECT_DIR`, in the runfiles or in their staged copy.
  test('a test with a project directory runs in it', () async {
    final String source = args[5];
    final String rel = source.substring(source.indexOf('/') + 1);
    final Process process = await start(
      ['read-cwd', rel.substring(rel.lastIndexOf('/') + 1)],
      extraEnv: {
        'RULES_DART_TEST_PROJECT_DIR': rel.substring(0, rel.lastIndexOf('/')),
      },
    );
    final String out = await process.stdout.transform(utf8.decoder).join();
    final String err = await process.stderr.transform(utf8.decoder).join();
    expect(await process.exitCode, 0, reason: err);
    expect(
      out.trim(),
      File(Runfiles.create().rlocation(source)).readAsStringSync().trim(),
    );
  });

  test('a test with a project directory runs in it when staged', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_project_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));

    final String fixtureDill = Runfiles.create().rlocation(args[1]);
    final emptyCwd = Directory('${tmp.path}/empty_cwd')..createSync();
    final runfilesDir = Directory('${tmp.path}/skeleton.runfiles')
      ..createSync();
    final realData = File('${tmp.path}/real_fixture.txt')
      ..writeAsStringSync('project-data\n');
    File('${runfilesDir.path}/MANIFEST').writeAsStringSync(
      '_main/pkg/sub/test/fixture.txt ${realData.path}\n'
      'dart_sdk/bin/dart ${Platform.resolvedExecutable}\n'
      '${args[1]} $fixtureDill\n',
    );

    final Process process = await Process.start(
      launcher,
      ['read-cwd', 'test/fixture.txt'],
      workingDirectory: emptyCwd.path,
      environment: {
        'RUNFILES_DIR': runfilesDir.path,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_WORKSPACE': '_main',
        'TEST_TMPDIR': tmp.path,
        'RULES_DART_DART': 'dart_sdk/bin/dart',
        'RULES_DART_DILL': args[1],
        'RULES_DART_TEST_RUNNER': '',
        'RULES_DART_TEST_PROJECT_DIR': 'pkg/sub',
      },
    );
    final String out = await process.stdout.transform(utf8.decoder).join();
    final String err = await process.stderr.transform(utf8.decoder).join();
    expect(await process.exitCode, 0, reason: err);
    expect(out.trim(), 'project-data');
  });
}

/// Reads [stream] line by line.
StreamIterator<String> _lines(Stream<List<int>> stream) => StreamIterator(
  stream.transform(utf8.decoder).transform(const LineSplitter()),
);

/// Bazel's ordering-seed option, as `bazel test --test_arg=...` hands it to
/// the launcher.
const _seedFlag = '--test-randomize-ordering-seed=';

/// The line `package:test`'s runner prints for the seed it shuffled with
/// (with a carriage return before the newline where the host writes one).
final RegExp _shufflingLine = RegExp(
  r'^Shuffling test order with --test-randomize-ordering-seed=(\d+)\r?$',
  multiLine: true,
);

/// One of the suite fixture's ordering cases in the launcher's JUnit report.
final RegExp _orderingCase = RegExp(r'<testcase name="(case \d+)"');

/// A launcher run that has finished: its exit code and everything it wrote.
typedef _Run = ({int exitCode, String stdout, String stderr});

/// A run of the suite fixture under the runner: the launcher run, and the
/// JUnit report the launcher wrote for it.
typedef _SuiteRun = ({_Run run, String report});

/// Runs the launcher with [launchArgs] to the end, over this test's
/// environment with [environment] on top.
Future<_Run> _launch(
  String launcher,
  List<String> launchArgs,
  Map<String, String> environment,
) async {
  final Process process = await Process.start(
    launcher,
    launchArgs,
    environment: environment,
  );
  final Future<String> out = process.stdout.transform(utf8.decoder).join();
  final Future<String> err = process.stderr.transform(utf8.decoder).join();
  return (
    exitCode: await process.exitCode,
    stdout: await out,
    stderr: await err,
  );
}

/// Every seed the runner said it shuffled with, in the order it said so.
List<String> _reportedSeeds(String output) => [
  for (final RegExpMatch match in _shufflingLine.allMatches(output))
    match.group(1)!,
];

/// The suite fixture's ordering cases, in the order the JUnit [report] lists
/// them, which is the order they finished in.
List<String> _ranOrder(String report) => [
  for (final RegExpMatch match in _orderingCase.allMatches(report))
    match.group(1)!,
];

/// The values after [prefix] on the lines of [output] that start with it.
List<String> _tagged(String output, String prefix) => [
  for (final String line in const LineSplitter().convert(output))
    if (line.startsWith(prefix)) line.substring(prefix.length),
];

/// The tests for Bazel's `--test-randomize-ordering-seed`, on both of the
/// launcher's paths.
void _seedTests(String launcher, List<String> args) {
  _runnerSeedTests(launcher, args);
  _plainSeedTest(launcher, args);
}

/// The seed tests on the launcher's runner path.
///
/// They run the fixture's `suite` mode, compiled as a `package:test` suite,
/// under the runner built from the same `package:test` (`args[3]` and
/// `args[4]`), the way `dart_test` runs a test that depends on
/// `package:test`; `args[5]` is the fixture's source, which the runner reads.
void _runnerSeedTests(String launcher, List<String> args) {
  // The runner loads the suite from `<dir>/<test path>.vm_test.vm.app.dill`,
  // where `dart_test_kernel` declared it.
  const precompiled = '.precompiled/';
  const suffix = '.vm_test.vm.app.dill';
  final String suiteDill = args[3];
  final String testPath = suiteDill.substring(
    suiteDill.indexOf(precompiled) + precompiled.length,
    suiteDill.length - suffix.length,
  );

  Future<_SuiteRun> runSuite(
    List<String> launchArgs, {
    Map<String, String> extraEnv = const {},
  }) async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_seed_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    // The suite's JUnit report goes here, not over this test's own.
    final report = File('${tmp.path}/test.xml');
    final _Run run = await _launch(launcher, launchArgs, {
      'RULES_DART_DART': args[2],
      'RULES_DART_DILL': suiteDill,
      'RULES_DART_TEST_RUNNER': args[4],
      'RULES_DART_TEST_MAIN': args[5],
      'RULES_DART_TEST_PATH': testPath,
      'XML_OUTPUT_FILE': report.path,
      ...extraEnv,
    });
    return (
      run: run,
      report: report.existsSync() ? report.readAsStringSync() : '',
    );
  }

  /// Checks that [suite] passed, after its seed was checked.
  void expectPassed(_SuiteRun suite) => expect(
    suite.run.exitCode,
    0,
    reason: '${suite.run.stdout}\n${suite.run.stderr}',
  );

  test(
    'a package:test suite gets an integer seed once, and its main never',
    () async {
      final _SuiteRun suite = await runSuite([
        'suite',
        'first',
        '${_seedFlag}9',
        'second',
        '${_seedFlag}20261103',
      ]);
      // The later seed wins, as a later flag does on a command line.
      expect(_reportedSeeds(suite.run.stdout), [
        '20261103',
      ], reason: suite.run.stdout);
      expectPassed(suite);
      final List<String> suiteArgs = _tagged(suite.run.stdout, 'suite-args:');
      expect(suiteArgs, hasLength(1), reason: suite.run.stdout);
      expect(jsonDecode(suiteArgs.single), ['suite', 'first', 'second']);
    },
  );

  test('a random order replays from the seed the runner printed', () async {
    final _SuiteRun first = await runSuite(['suite', '${_seedFlag}random']);
    final List<String> seeds = _reportedSeeds(first.run.stdout);
    expect(seeds, hasLength(1), reason: first.run.stdout);
    expectPassed(first);
    final List<String> order = _ranOrder(first.report);
    // Every one of the fixture's eight ordering cases, each run once.
    expect(order, unorderedEquals([for (var i = 0; i < 8; i++) 'case $i']));

    final _SuiteRun again = await runSuite([
      'suite',
      '$_seedFlag${seeds.single}',
    ]);
    expect(_reportedSeeds(again.run.stdout), seeds, reason: again.run.stdout);
    expectPassed(again);
    expect(_ranOrder(again.report), order);
  });

  // What the report holds when the process ends is not fixed: its last events
  // may be lost, the running test's start among them. The names are covered on
  // fixed report lines below.
  test('a suite that calls exit(0) fails and says so', () async {
    final _SuiteRun suite = await runSuite(['suite', '--exit=0']);
    expect(suite.run.exitCode, 1, reason: suite.run.stdout);
    expect(
      suite.run.stderr,
      contains(
        'dart_test: $testPath did not run to the end: the test process exited '
        'before package:test finished, as a call to exit() makes it do.\n',
      ),
    );
    expect(suite.report, isNot(contains('errors="0"')));
  });

  test('a failed case fails the run whatever exit code is left', () async {
    final _SuiteRun suite = await runSuite(['suite', '--fail-then-zero']);
    expect(suite.run.exitCode, 1, reason: suite.run.stdout);
    expect(suite.run.stderr, contains('report records a failure'));
    expect(suite.report, contains('failures="1"'));
  });

  test('the message of an overruled exit code names the failed cases', () {
    expect(
      overruledExitMessage('dart_test: a_test.dart', ['one', 'two']),
      allOf(
        startsWith(
          "dart_test: a_test.dart failed: package:test's report records a failure, ",
        ),
        endsWith('\n  one\n  two'),
      ),
    );
  });

  test('a skipped case still passes', () async {
    final _SuiteRun suite = await runSuite(['suite', '--skipped']);
    expectPassed(suite);
    expect(suite.report, contains('skipped="1"'));
  });

  test('a case that passes on its retry still passes', () async {
    final _SuiteRun suite = await runSuite(['suite', '--flaky']);
    expectPassed(suite);
    expect(suite.report, contains('failures="0" errors="0"'));
  });

  test('a suite without any case keeps the exit code 79', () async {
    final _SuiteRun suite = await runSuite(['suite', '--empty']);
    expect(suite.run.exitCode, 79, reason: suite.run.stdout);
  });

  /// Runs [launchArgs] with a `TEST_TMPDIR` of its own, which it may empty.
  Future<_SuiteRun> runSuiteInTmp(List<String> launchArgs) async {
    final Directory tmp = await Directory.systemTemp.createTemp('wiped_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    return await runSuite(launchArgs, extraEnv: {'TEST_TMPDIR': tmp.path});
  }

  test('a suite that empties TEST_TMPDIR and passes still passes', () async {
    final _SuiteRun suite = await runSuiteInTmp(['suite', '--wipe-tmp']);
    expectPassed(suite);
    expect(suite.report, contains('failures="0" errors="0"'));
  });

  test('an exit(0) after TEST_TMPDIR was emptied is not a pass', () async {
    final _SuiteRun suite = await runSuiteInTmp([
      'suite',
      '--wipe-tmp',
      '--exit=0',
    ]);
    expect(suite.run.exitCode, 1, reason: suite.run.stdout);
    expect(suite.run.stderr, contains('did not run to the end'));
    expect(suite.report, isNot(contains('errors="0"')));
  });

  test('no case and exit code 0 is the 79 of package:test', () async {
    final _SuiteRun suite = await runSuite(['suite', '--empty', '--zero']);
    expect(suite.run.exitCode, 79, reason: suite.run.stdout);
    expect(suite.run.stderr, contains('ran no test'));
    expect(suite.report, contains('errors="1"'));
  });

  test('a run terminated before its cases is not a pass', () async {
    final _SuiteRun suite = await runSuite(['suite', '--zero', '--terminate']);
    expect(suite.run.exitCode, isNot(0), reason: suite.run.stdout);
  });

  for (final MapEntry(key: name, value: selection) in {
    'a filter': {'TESTBRIDGE_TEST_ONLY': 'case'},
    'a shard': {'TEST_TOTAL_SHARDS': '2', 'TEST_SHARD_INDEX': '0'},
  }.entries) {
    test('$name does not excuse exit code 0 without a case', () async {
      final _SuiteRun suite = await runSuite([
        'suite',
        '--empty',
        '--zero',
      ], extraEnv: selection);
      expect(suite.run.exitCode, 79, reason: suite.run.stdout);
      expect(suite.run.stderr, contains('ran no test'));
    });

    test('$name does not excuse a run terminated before its cases', () async {
      final _SuiteRun suite = await runSuite([
        'suite',
        '--zero',
        '--terminate',
      ], extraEnv: selection);
      expect(suite.run.exitCode, isNot(0), reason: suite.run.stdout);
    });

    test('$name that leaves a suite without a case passes', () async {
      final _SuiteRun suite = await runSuite([
        'suite',
        '--empty',
      ], extraEnv: selection);
      expectPassed(suite);
    });
  }

  test('a suite that calls exit(3) keeps its exit code', () async {
    final _SuiteRun suite = await runSuite(['suite', '--exit=3']);
    expect(suite.run.exitCode, 3, reason: suite.run.stdout);
    expect(suite.run.stderr, contains('did not run to the end'));
  });

  test('a filter that matches nothing still passes', () async {
    final _SuiteRun suite = await runSuite(
      ['suite'],
      extraEnv: {'TESTBRIDGE_TEST_ONLY': 'no case has this name'},
    );
    expectPassed(suite);
    expect(suite.run.stderr, isNot(contains('did not run to the end')));
  });

  test('a shard without cases still passes', () async {
    final _SuiteRun suite = await runSuite(
      ['suite'],
      extraEnv: {'TEST_TOTAL_SHARDS': '100', 'TEST_SHARD_INDEX': '99'},
    );
    expectPassed(suite);
    expect(suite.run.stderr, isNot(contains('did not run to the end')));
  });

  test('no environment reaches the code that only the training runs', () async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_events_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    final events = File('${tmp.path}/events.json');
    final Map<String, String> env = {
      'RULES_DART_RUNNER_TRAINING': events.path,
      'rules_dart_runner_training': events.path,
    };
    expectPassed(await runSuite(['suite'], extraEnv: env));
    expect(events.existsSync(), isFalse);

    // The runner itself does read the variable, except on Windows, which trains
    // no snapshot, and keeps its exit code.
    final r = Runfiles.create();
    Future<int> run(String argument) async {
      final ProcessResult result = await Process.run(r.rlocation(args[2]), [
        r.rlocation(args[4]),
        argument,
      ], environment: env);
      return result.exitCode;
    }

    expect(await run('--help'), 0);
    expect(events.existsSync(), !Platform.isWindows);
    expect(await run('no_such_test.dart'), isNot(0));
  });

  test('a --debug run that finishes still passes', () async {
    final Process process = await Process.start(
      launcher,
      ['suite', '--debug'],
      environment: {
        'BUILD_WORKSPACE_DIRECTORY': Directory.systemTemp.path,
        'RULES_DART_DART': args[2],
        'RULES_DART_DILL': suiteDill,
        'RULES_DART_TEST_RUNNER': args[4],
        'RULES_DART_TEST_MAIN': args[5],
        'RULES_DART_TEST_PATH': testPath,
        'XML_OUTPUT_FILE': '${Directory.systemTemp.path}/debug-$pid.xml',
      },
    );
    // The runner waits for Enter before the first case.
    process.stdin.writeln();
    unawaited(process.stdin.close().catchError((_) {}));
    final Future<String> out = process.stdout.transform(utf8.decoder).join();
    final String err = await process.stderr.transform(utf8.decoder).join();
    expect(await process.exitCode, 0, reason: '${await out}\n$err');
    expect(err, isNot(contains('did not run to the end')));
  });
}

/// The tests for reading where `package:test`'s report ends.
void _unfinishedTestsTests() {
  String start(int id, String name) =>
      '{"type":"testStart","test":{"id":$id,"name":"$name"},"time":5}';
  String done(int id) =>
      '{"type":"testDone","testID":$id,"result":"success","time":6}';

  test('a report with a done event has no unfinished test', () {
    expect(
      unfinishedTests([start(1, 'a'), '{"type":"done","success":true}']),
      isNull,
    );
  });

  test('a report without one lists the tests started and not done', () {
    expect(
      unfinishedTests([start(1, 'a'), done(1), start(2, 'b'), '{"type":"te']),
      [(id: 2, name: 'b', time: 5)],
    );
  });

  String xmlOf(List<String> report) => junitXml(
    withEarlyExitErrors(
      report,
      unfinishedTests(report)!,
      testPath: 'pkg/a_test.dart',
    ),
    suiteName: 'pkg/a_test.dart',
  );

  test('the XML records an unfinished test as an error', () {
    final String xml = xmlOf([start(1, 'a'), done(1), start(2, 'b')]);
    expect(xml, contains('tests="2" failures="0" errors="1"'));
    expect(xml, contains('<testcase name="b"'));
  });

  test('a report that lost its last events still shows an error', () {
    final String passed = xmlOf([start(1, 'a'), done(1), '{"type":"testSt']);
    expect(passed, contains('tests="2" failures="0" errors="1"'));
    expect(passed, contains('<testcase name="pkg/a_test.dart"'));
    expect(xmlOf([]), contains('tests="1" failures="0" errors="1"'));
  });

  test('a report that already shows a failure gets no error added', () {
    final String xml = xmlOf([
      start(1, 'a'),
      '{"type":"testDone","testID":1,"result":"failure","time":6}',
    ]);
    expect(xml, contains('tests="1" failures="1" errors="0"'));
  });

  String end({required bool success}) => '{"type":"done","success":$success}';
  String error(int id) =>
      '{"type":"error","testID":$id,"error":"late","stackTrace":""}';

  test('a passing report records no failure', () {
    // The error of an attempt that a retry then passed comes before testDone.
    expect(
      reportedFailures([start(1, 'a'), error(1), done(1), end(success: true)]),
      isNull,
    );
  });

  test('a report records a failed case and one that failed late', () {
    expect(
      reportedFailures([
        start(1, 'a'),
        '{"type":"testDone","testID":1,"result":"failure","time":6}',
        start(2, 'b'),
        done(2),
        error(2),
        end(success: false),
      ]),
      ['a', 'b'],
    );
    expect(reportedFailures([end(success: false)]), isEmpty);
    expect(reportedFailures(['{"type":"done","success":null}']), isEmpty);
    expect(
      junitXml([
        start(2, 'b'),
        done(2),
        error(2),
      ], suiteName: 'pkg/a_test.dart'),
      contains('tests="1" failures="0" errors="1"'),
    );
  });

  test('a skipped case that failed late shows its error', () {
    const skipped =
        '{"type":"testDone","testID":1,"result":"success","skipped":true,'
        '"time":6}';
    final String xml = junitXml([
      start(1, 'a'),
      skipped,
      error(1),
    ], suiteName: 'pkg/a_test.dart');
    expect(xml, contains('errors="1" skipped="0"'));
    expect(xml, contains('<error message="late">'));
  });

  test('characters XML cannot hold are replaced in the report', () {
    final String xml = junitXml([
      start(1, r'a\u0001b\u001b'),
      done(1),
    ], suiteName: 'pkg/a_test.dart');
    expect(xml, contains('name="a\uFFFDb\uFFFD"'));
  });

  test('an empty report is a run that did not finish', () {
    expect(unfinishedTests([]), isEmpty);
  });
}

/// The seed test on the launcher's direct path: the plain-`main` fixture
/// (`args[1]`) exits non-zero if a seed option reaches it.
void _plainSeedTest(String launcher, List<String> args) {
  test('a test without package:test never sees a seed option', () async {
    final _Run run = await _launch(
      launcher,
      [
        'args-probe',
        'first',
        '${_seedFlag}7',
        'second',
        '${_seedFlag}random',
        '${_seedFlag}not-a-seed',
        'third',
      ],
      {
        'RULES_DART_DART': args[2],
        'RULES_DART_DILL': args[1],
        'RULES_DART_TEST_RUNNER': '',
      },
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(_tagged(run.stdout, 'arg:'), ['first', 'second', 'third']);
  });
}

/// Tests that a plain-`main()` test without `package:test` refuses case
/// selection options (`--test_filter`, `include_tags`, `exclude_tags`).
void _plainSelectionTests(String launcher, List<String> args) {
  Map<String, String> plainEnv(String key, String value) => {
    'RULES_DART_DART': args[2],
    'RULES_DART_DILL': args[1],
    'RULES_DART_TEST_RUNNER': '',
    key: value,
  };

  // A plain `main` has no cases to select, so a filter must fail loudly
  // rather than run everything and report a filtered pass.
  test('a test without package:test refuses --test_filter', () async {
    final _Run run = await _launch(launcher, [
      'stream',
    ], plainEnv('TESTBRIDGE_TEST_ONLY', 'anything'));
    expect(run.exitCode, 1);
    expect(
      run.stderr,
      contains('--test_filter needs a test written with package:test'),
    );
  });

  test('a test without package:test refuses include_tags', () async {
    final _Run run = await _launch(launcher, [
      'stream',
    ], plainEnv('RULES_DART_INCLUDE_TAGS', 'smoke'));
    expect(run.exitCode, 1);
    expect(run.stdout, isEmpty);
    expect(
      run.stderr,
      startsWith(
        'dart_test: include_tags needs a test written with package:test',
      ),
    );
  });

  test('a test without package:test refuses exclude_tags', () async {
    final _Run run = await _launch(launcher, [
      'stream',
    ], plainEnv('RULES_DART_EXCLUDE_TAGS', 'broken'));
    expect(run.exitCode, 1);
    expect(run.stdout, isEmpty);
    expect(
      run.stderr,
      startsWith(
        'dart_test: exclude_tags needs a test written with package:test',
      ),
    );
  });
}

/// Temporary runfiles and coverage paths for [_coverageIsolationTests].
typedef _CoverageEnv = ({
  Directory tmp,
  Directory home,
  File lcov,
  File mapFile,
  File manifestFile,
  String runfilesDir,
});

/// Copies only the runtime VM executables (`dart`, `dartvm`, and Windows DLLs)
/// from [sourceDartPath]'s SDK `bin/` directory into [into] with no
/// `bin/snapshots/` directory, matching a remote-execution/hermetic sandbox
/// that stages only `runtime_files` without the VM service or DDS snapshots.
String _copyMinimalDartBin(String sourceDartPath, Directory into) {
  final Directory realBin = File(
    File(sourceDartPath).resolveSymbolicLinksSync(),
  ).parent;
  final targetBin = Directory('${into.path}/bin')..createSync(recursive: true);
  final names = <String>[
    if (Platform.isWindows) 'dart.exe' else 'dart',
    if (Platform.isWindows) 'dartvm.exe' else 'dartvm',
  ];
  for (final name in names) {
    final src = File('${realBin.path}/$name');
    if (!src.existsSync()) continue;
    final dst = File('${targetBin.path}/$name');
    src.copySync(dst.path);
    if (!Platform.isWindows) {
      final ProcessResult chmod = Process.runSync('chmod', ['+x', dst.path]);
      if (chmod.exitCode != 0) {
        throw StateError('chmod failed for ${dst.path}: ${chmod.stderr}');
      }
    }
  }
  if (Platform.isWindows) {
    for (final FileSystemEntity entity in realBin.listSync()) {
      if (entity is File && entity.path.toLowerCase().endsWith('.dll')) {
        entity.copySync('${targetBin.path}/${entity.uri.pathSegments.last}');
      }
    }
  }
  final dartName = Platform.isWindows ? 'dart.exe' : 'dart';
  return '${targetBin.path}/$dartName';
}

/// Deletes [dir] and everything in it.
///
/// On Windows, a VM that has just exited can still hold the `dart.exe` or
/// `dartvm.exe` that [_copyMinimalDartBin] copied into [dir] for a moment
/// (errno 32, "being used by another process"). So the delete is retried for up
/// to 10 s there; a process that holds a file longer still fails the test.
Future<void> _deleteTree(Directory dir) async {
  for (var attempt = 1; ; attempt++) {
    try {
      dir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      if (!Platform.isWindows || attempt >= 50) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}

/// Real-VM coverage tests driving the launcher with `COVERAGE_OUTPUT_FILE`
/// set on both the `package:test` runner path and the direct `main()` path.
void _coverageIsolationTests(String launcher, List<String> args) {
  const fixtureExec = 'dart/private/tools/test_runner_fixture.dart';
  const runnerExec =
      'external/+pub+ext_pub_deps__test_core/lib/src/executable.dart';
  const argsExec = 'external/+pub+ext_pub_deps__args/lib/args.dart';

  Future<_CoverageEnv> prepareCoverageEnv({
    required bool includeRunnerLibs,
    bool isolateDartSdk = false,
  }) async {
    final Directory tmp = await Directory.systemTemp.createTemp(
      'test_runner_cov_',
    );
    addTearDown(() => _deleteTree(tmp));

    final r = Runfiles.create();
    final runfilesDir = Directory('${tmp.path}/runfiles')..createSync();
    final homeDir = Directory('${tmp.path}/home')..createSync();
    final String dartRealPath = isolateDartSdk
        ? _copyMinimalDartBin(
            r.rlocation(args[2]),
            Directory('${tmp.path}/isolated_sdk'),
          )
        : r.rlocation(args[2]);
    final uriMap = <String, String>{
      'org-dartlang-root:///$fixtureExec': fixtureExec,
      if (includeRunnerLibs) ...{
        'package:test_core/src/executable.dart': runnerExec,
        'package:args/args.dart': argsExec,
      },
    };
    final mapFile = File('${tmp.path}/coverage_map.json')
      ..writeAsStringSync(jsonEncode(uriMap));
    final manifestFile = File('${tmp.path}/manifest')
      ..writeAsStringSync(
        '${<String>[
          fixtureExec,
          if (includeRunnerLibs) ...[runnerExec, argsExec],
        ].join('\n')}\n',
      );
    File('${runfilesDir.path}/MANIFEST').writeAsStringSync(
      <String>[
        for (final key in <String>[args[1], args[3], args[4], args[5]])
          '$key ${r.rlocation(key)}',
        '${args[2]} $dartRealPath',
        '_main/coverage_map.json ${mapFile.path}',
      ].join('\n'),
    );
    return (
      tmp: tmp,
      home: homeDir,
      lcov: File('${tmp.path}/out.lcov'),
      mapFile: mapFile,
      manifestFile: manifestFile,
      runfilesDir: runfilesDir.path,
    );
  }

  test(
    'package:test suite collects suite and Isolate.run without runner hits',
    () async {
      final _CoverageEnv envFiles = await prepareCoverageEnv(
        includeRunnerLibs: true,
      );
      final report = File('${envFiles.tmp.path}/test.xml');
      final _Run run = await _launch(
        launcher,
        ['suite'],
        {
          'RUNFILES_DIR': envFiles.runfilesDir,
          'RUNFILES_MANIFEST_FILE': '',
          'TEST_TMPDIR': envFiles.tmp.path,
          'TEST_WORKSPACE': '_main',
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': args[3],
          'RULES_DART_TEST_RUNNER': args[4],
          'RULES_DART_TEST_MAIN': args[5],
          'RULES_DART_TEST_PATH': 'dart/private/tools/test_runner_fixture.dart',
          'RULES_DART_COVERAGE_MAP': '_main/coverage_map.json',
          'RULES_DART_COVERAGE_GENERATED': '',
          'COVERAGE_OUTPUT_FILE': envFiles.lcov.path,
          'COVERAGE_MANIFEST': envFiles.manifestFile.path,
          'XML_OUTPUT_FILE': report.path,
        },
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final String lcov = envFiles.lcov.readAsStringSync();
      expect(lcov, contains('SF:$fixtureExec\n'));
      expect(
        lcov,
        matches(RegExp(r'^FNDA:[1-9]\d*,_isolatedValue$', multiLine: true)),
      );
      expect(lcov, isNot(contains(runnerExec)));
      expect(lcov, isNot(contains(argsExec)));
    },
  );

  test(
    'standalone dart_test without package:test still collects main isolate',
    () async {
      final _CoverageEnv envFiles = await prepareCoverageEnv(
        includeRunnerLibs: false,
      );
      final _Run run = await _launch(
        launcher,
        ['isolate-run'],
        {
          'RUNFILES_DIR': envFiles.runfilesDir,
          'RUNFILES_MANIFEST_FILE': '',
          'TEST_TMPDIR': envFiles.tmp.path,
          'TEST_WORKSPACE': '_main',
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': args[1],
          'RULES_DART_TEST_RUNNER': '',
          'RULES_DART_COVERAGE_MAP': '_main/coverage_map.json',
          'RULES_DART_COVERAGE_GENERATED': '',
          'COVERAGE_OUTPUT_FILE': envFiles.lcov.path,
          'COVERAGE_MANIFEST': envFiles.manifestFile.path,
        },
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final String lcov = envFiles.lcov.readAsStringSync();
      expect(lcov, contains('SF:$fixtureExec\n'));
      expect(
        lcov,
        matches(RegExp(r'^FNDA:[1-9]\d*,_isolatedValue$', multiLine: true)),
      );
    },
  );

  test('collects package:test suite coverage without bin/snapshots and writes nothing to HOME', () async {
    final _CoverageEnv envFiles = await prepareCoverageEnv(
      includeRunnerLibs: true,
      isolateDartSdk: true,
    );
    final report = File('${envFiles.tmp.path}/test.xml');
    final _Run run = await _launch(
      launcher,
      ['suite'],
      {
        'HOME': envFiles.home.path,
        if (Platform.isWindows) ...{
          'USERPROFILE': envFiles.home.path,
          'LOCALAPPDATA': envFiles.home.path,
        },
        'RUNFILES_DIR': envFiles.runfilesDir,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_TMPDIR': envFiles.tmp.path,
        'TEST_WORKSPACE': '_main',
        'RULES_DART_DART': args[2],
        'RULES_DART_DILL': args[3],
        'RULES_DART_TEST_RUNNER': args[4],
        'RULES_DART_TEST_MAIN': args[5],
        'RULES_DART_TEST_PATH': 'dart/private/tools/test_runner_fixture.dart',
        'RULES_DART_COVERAGE_MAP': '_main/coverage_map.json',
        'RULES_DART_COVERAGE_GENERATED': '',
        'COVERAGE_OUTPUT_FILE': envFiles.lcov.path,
        'COVERAGE_MANIFEST': envFiles.manifestFile.path,
        'XML_OUTPUT_FILE': report.path,
      },
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final String lcov = envFiles.lcov.readAsStringSync();
    expect(lcov, contains('SF:$fixtureExec\n'));
    expect(
      lcov,
      matches(RegExp(r'^FNDA:[1-9]\d*,_isolatedValue$', multiLine: true)),
    );
    expect(lcov, isNot(contains(runnerExec)));
    expect(lcov, isNot(contains(argsExec)));
    expect(envFiles.home.listSync(), isEmpty);
  });

  test('collects standalone dart_test coverage without bin/snapshots and writes nothing to HOME', () async {
    final _CoverageEnv envFiles = await prepareCoverageEnv(
      includeRunnerLibs: false,
      isolateDartSdk: true,
    );
    final _Run run = await _launch(
      launcher,
      ['isolate-run'],
      {
        'HOME': envFiles.home.path,
        if (Platform.isWindows) ...{
          'USERPROFILE': envFiles.home.path,
          'LOCALAPPDATA': envFiles.home.path,
        },
        'RUNFILES_DIR': envFiles.runfilesDir,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_TMPDIR': envFiles.tmp.path,
        'TEST_WORKSPACE': '_main',
        'RULES_DART_DART': args[2],
        'RULES_DART_DILL': args[1],
        'RULES_DART_TEST_RUNNER': '',
        'RULES_DART_COVERAGE_MAP': '_main/coverage_map.json',
        'RULES_DART_COVERAGE_GENERATED': '',
        'COVERAGE_OUTPUT_FILE': envFiles.lcov.path,
        'COVERAGE_MANIFEST': envFiles.manifestFile.path,
      },
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final String lcov = envFiles.lcov.readAsStringSync();
    expect(lcov, contains('SF:$fixtureExec\n'));
    expect(
      lcov,
      matches(RegExp(r'^FNDA:[1-9]\d*,_isolatedValue$', multiLine: true)),
    );
    expect(envFiles.home.listSync(), isEmpty);
  });

  test(
    'non-coverage run passes neither --no-dds nor VM service flags',
    () async {
      final _Run run = await _launch(
        launcher,
        const ['vm-flags-probe'],
        {
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': args[1],
          'RULES_DART_TEST_RUNNER': '',
        },
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final List<String> lines = _tagged(run.stdout, 'vm-flags:');
      expect(lines, hasLength(1), reason: run.stdout);
      final Object? vmArgs = jsonDecode(lines.single);
      expect(vmArgs, isNot(contains('--no-dds')));
      expect(vmArgs, isNot(contains('--disable-experimental-vm-service')));
      expect(vmArgs, everyElement(isNot(startsWith('--enable-vm-service'))));
    },
  );

  test(
    'RULES_DART_DART_CLI makes the VM report that CLI as its executable',
    () async {
      final _Run run = await _launch(
        launcher,
        const ['resolved-executable-probe'],
        {
          'RULES_DART_DART': args[2],
          'RULES_DART_DILL': args[1],
          'RULES_DART_TEST_RUNNER': '',
          'RULES_DART_DART_CLI': args[2],
        },
      );
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
      final String cli = File(Runfiles.create().rlocation(args[2]))
          .absolute
          .path;
      // The VM reports the SDK file the CLI in runfiles links to.
      final String expected = Platform.isWindows
          ? cli
          : File(cli).resolveSymbolicLinksSync();
      expect(run.stdout.trim(), 'resolved:$expected');
    },
  );

  test('DART_VM_OPTIONS asking for a service adds legacy service flags to the quiet VM', () {
    expect(
      vmFlagsFor(null, {
        'RULES_DART_LEGACY_VM_SERVICE': '1',
        'DART_VM_OPTIONS': '--enable-vm-service=0',
      }),
      containsAll(['--disable-experimental-vm-service', '--no-dds']),
    );
  });

  test(
    'DART_VM_OPTIONS without a service option adds no legacy service flags',
    () {
      expect(
        vmFlagsFor(null, {
          'RULES_DART_LEGACY_VM_SERVICE': '1',
          'DART_VM_OPTIONS': '--enable-asserts',
        }),
        isEmpty,
      );
    },
  );

  test('coverage run passes --no-dds to the test VM', () async {
    final _CoverageEnv envFiles = await prepareCoverageEnv(
      includeRunnerLibs: false,
    );
    final _Run run = await _launch(
      launcher,
      const ['vm-flags-probe'],
      {
        'RUNFILES_DIR': envFiles.runfilesDir,
        'RUNFILES_MANIFEST_FILE': '',
        'TEST_TMPDIR': envFiles.tmp.path,
        'TEST_WORKSPACE': '_main',
        'RULES_DART_DART': args[2],
        'RULES_DART_DILL': args[1],
        'RULES_DART_TEST_RUNNER': '',
        'RULES_DART_COVERAGE_MAP': '_main/coverage_map.json',
        'RULES_DART_COVERAGE_GENERATED': '',
        'COVERAGE_OUTPUT_FILE': envFiles.lcov.path,
        'COVERAGE_MANIFEST': envFiles.manifestFile.path,
      },
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    final List<String> lines = _tagged(run.stdout, 'vm-flags:');
    expect(lines, hasLength(1), reason: run.stdout);
    expect(jsonDecode(lines.single), contains('--no-dds'));
    expect(run.stdout, isNot(contains('Dart Development Service')));
  });
}

/// Runs `suiteCommand` with the given [env] and standard test parameters.
List<String> _runSuiteCommand({Map<String, String> env = const {}}) =>
    suiteCommand(
      runner: 'runner.dill',
      precompiled: '/tmp/precompiled',
      testPath: 'test/my_test.dart',
      report: '/tmp/report.json',
      env: env,
      seed: null,
    );

/// Expected `suiteCommand` argv, with optional [tagArgs] inserted before the test path.
List<String> _expectedSuiteArgs({List<String> tagArgs = const []}) => [
  '--enable-asserts',
  'runner.dill',
  '--precompiled=/tmp/precompiled',
  '--reporter=expanded',
  '--timeout=none',
  '--file-reporter=json:/tmp/report.json',
  ...tagArgs,
  'test/my_test.dart',
];

/// Tests for single-word tag entries in `suiteCommand`.
void _tagSingleWordArgvTests() {
  test('passes single-word tag options and omits them when empty', () {
    expect(_runSuiteCommand(), _expectedSuiteArgs());
    expect(
      _runSuiteCommand(env: {'RULES_DART_INCLUDE_TAGS': ''}),
      _expectedSuiteArgs(),
    );
    expect(
      _runSuiteCommand(env: {'RULES_DART_EXCLUDE_TAGS': ''}),
      _expectedSuiteArgs(),
    );
    expect(
      _runSuiteCommand(
        env: {'RULES_DART_INCLUDE_TAGS': '', 'RULES_DART_EXCLUDE_TAGS': ''},
      ),
      _expectedSuiteArgs(),
    );
    expect(
      _runSuiteCommand(env: {'RULES_DART_INCLUDE_TAGS': '(smoke)'}),
      _expectedSuiteArgs(tagArgs: ['--tags', '(smoke)']),
    );
    expect(
      _runSuiteCommand(env: {'RULES_DART_INCLUDE_TAGS': '(smoke) && (unit)'}),
      _expectedSuiteArgs(tagArgs: ['--tags', '(smoke) && (unit)']),
    );
    expect(
      _runSuiteCommand(env: {'RULES_DART_EXCLUDE_TAGS': '(broken)'}),
      _expectedSuiteArgs(tagArgs: ['--exclude-tags', '(broken)']),
    );
    expect(
      _runSuiteCommand(env: {'RULES_DART_EXCLUDE_TAGS': '(broken) || (flaky)'}),
      _expectedSuiteArgs(tagArgs: ['--exclude-tags', '(broken) || (flaky)']),
    );
    expect(
      _runSuiteCommand(
        env: {
          'RULES_DART_INCLUDE_TAGS': '(smoke) && (unit)',
          'RULES_DART_EXCLUDE_TAGS': '(broken) || (flaky)',
        },
      ),
      _expectedSuiteArgs(
        tagArgs: [
          '--tags',
          '(smoke) && (unit)',
          '--exclude-tags',
          '(broken) || (flaky)',
        ],
      ),
    );
  });
}

/// Tests for compound tag selectors and selectors with ternary operators in `suiteCommand`.
void _tagCompoundArgvTests() {
  test(
    'passes compound tag selectors with precedence-preserving parentheses',
    () {
      expect(
        _runSuiteCommand(
          env: {'RULES_DART_INCLUDE_TAGS': '(smoke || fast) && (linux)'},
        ),
        _expectedSuiteArgs(tagArgs: ['--tags', '(smoke || fast) && (linux)']),
      );
      expect(
        _runSuiteCommand(
          env: {'RULES_DART_EXCLUDE_TAGS': '(ios ? slow : broken) || (flaky)'},
        ),
        _expectedSuiteArgs(
          tagArgs: ['--exclude-tags', '(ios ? slow : broken) || (flaky)'],
        ),
      );
      expect(
        _runSuiteCommand(
          env: {
            'RULES_DART_INCLUDE_TAGS': '(smoke || fast) && (linux)',
            'RULES_DART_EXCLUDE_TAGS': '(ios ? slow : broken) || (flaky)',
          },
        ),
        _expectedSuiteArgs(
          tagArgs: [
            '--tags',
            '(smoke || fast) && (linux)',
            '--exclude-tags',
            '(ios ? slow : broken) || (flaky)',
          ],
        ),
      );
    },
  );

  test('passes single selector holding ternary operator', () {
    expect(
      _runSuiteCommand(
        env: {'RULES_DART_INCLUDE_TAGS': '(ios ? slow : broken)'},
      ),
      _expectedSuiteArgs(tagArgs: ['--tags', '(ios ? slow : broken)']),
    );
    expect(
      _runSuiteCommand(
        env: {'RULES_DART_EXCLUDE_TAGS': '(ios ? slow : broken)'},
      ),
      _expectedSuiteArgs(tagArgs: ['--exclude-tags', '(ios ? slow : broken)']),
    );
  });
}

/// Tests for the argv that `suiteCommand` builds for tag options.
void _tagArgvTests() {
  group('suiteCommand tag arguments', () {
    _tagSingleWordArgvTests();
    _tagCompoundArgvTests();
  });
}

/// Tests for the browser-test runner configuration and command line.
void _browserTestTests() {
  group('browser tests', () {
    test('configures Chrome with --no-sandbox', () {
      expect(browserTestConfig, '''
override_platforms:
  chrome:
    settings:
      arguments: --no-sandbox
''');
    });

    test(
      'passes the platform to package:test with the precompiled directory',
      () {
        final List<String> command = suiteCommand(
          runner: 'runner.dill',
          precompiled: '/tmp/precompiled',
          testPath: 'test/my_test.dart',
          report: '/tmp/report.json',
          env: const {},
          seed: null,
          platform: browserTestPlatform,
        );
        expect(
          command,
          containsAllInOrder([
            'runner.dill',
            '-p',
            'chrome',
            '--precompiled=/tmp/precompiled',
          ]),
        );
        final List<String> vm = suiteVmCommand(
          dart: 'dart',
          runner: 'runner.dill',
          precompiled: '/tmp/precompiled',
          testPath: 'test/my_test.dart',
          report: '/tmp/report.json',
          env: const {},
          seed: null,
          platform: browserTestPlatform,
          packageConfig: '/tmp/package_config.json',
        );
        expect(
          vm,
          containsAllInOrder([
            '--packages=/tmp/package_config.json',
            '--enable-asserts',
            'runner.dill',
            '-p',
            'chrome',
            '--precompiled=/tmp/precompiled',
          ]),
        );
      },
    );

    test('points Chrome at the pinned binary, libraries and profile dir', () {
      final Map<String, String> env = browserTestEnvironment(
        chrome: '/runfiles/dart_chrome_headless_shell/browser/chrome-headless-shell',
        fontconfig: '/runfiles/dart_chrome_headless_shell/fonts/fonts.conf',
        tmpDir: '/tmp/test-tmp',
        env: const {'LD_LIBRARY_PATH': '/host/lib'},
      );
      expect(
        env['CHROME_EXECUTABLE'],
        '/runfiles/dart_chrome_headless_shell/browser/chrome-headless-shell',
      );
      expect(env['TMPDIR'], '/tmp/test-tmp');
      expect(
        env['FONTCONFIG_FILE'],
        '/runfiles/dart_chrome_headless_shell/fonts/fonts.conf',
      );
      expect(
        env['FONTCONFIG_PATH'],
        '/runfiles/dart_chrome_headless_shell/fonts',
      );
      if (Platform.isLinux) {
        expect(
          env['LD_LIBRARY_PATH'],
          '/runfiles/dart_chrome_headless_shell/browser:'
          '/runfiles/dart_chrome_headless_shell/sysroot/usr/lib/x86_64-linux-gnu:'
          '/runfiles/dart_chrome_headless_shell/sysroot/lib/x86_64-linux-gnu:'
          '/host/lib',
        );
      }
    });
  });
}

/// Tests for `--debug`: argument parsing, child command lines and the line
/// that announces the VM service.
void _debugTests() {
  group('parseLauncherArgs', () {
    test('leaves arguments alone and turns debug off without --debug', () {
      final LauncherArgs parsed = parseLauncherArgs([
        'a',
        '--other',
      ], workspaceDir: null);
      expect(parsed.debug, isFalse);
      expect(parsed.seed, isNull);
      expect(parsed.rest, ['a', '--other']);
    });

    test('takes --debug and the seed out under bazel run', () {
      final LauncherArgs parsed = parseLauncherArgs([
        'first',
        '--debug',
        '--test-randomize-ordering-seed=7',
        'last',
      ], workspaceDir: '/workspace');
      expect(parsed.debug, isTrue);
      expect(parsed.seed, '7');
      expect(parsed.rest, ['first', 'last']);
    });

    test('refuses --debug under bazel test with the message', () {
      for (final String? workspace in [null, '']) {
        expect(
          () => parseLauncherArgs(['--debug'], workspaceDir: workspace),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              '--debug waits for a person; use bazel run',
            ),
          ),
        );
      }
    });
  });

  group('--debug command lines', () {
    test('a plain main starts the service and pauses on start only with '
        '--debug', () {
      List<String> command({bool debug = false}) => directVmCommand(
        dart: 'dart',
        packageConfig: '/tmp/package_config.json',
        dill: '/tmp/test.dill',
        args: ['arg'],
        debug: debug,
      );
      expect(command(), [
        'dart',
        '--packages=/tmp/package_config.json',
        '--enable-asserts',
        '/tmp/test.dill',
        'arg',
      ]);
      expect(command(debug: true), [
        'dart',
        '--ignore-unrecognized-flags',
        '--enable-vm-service=0',
        '--disable-experimental-vm-service',
        '--no-dds',
        '--pause-isolates-on-start',
        '--packages=/tmp/package_config.json',
        '--enable-asserts',
        '/tmp/test.dill',
        'arg',
      ]);
    });

    test('a suite starts the service and pauses after load, with no time '
        'limit, only with --debug', () {
      const env = {'TEST_TIMEOUT': '60'};
      List<String> command({bool debug = false}) => suiteVmCommand(
        dart: 'dart',
        runner: 'runner.dill',
        precompiled: '/tmp/precompiled',
        testPath: 'test/my_test.dart',
        report: '/tmp/report.json',
        env: env,
        seed: null,
        debug: debug,
      );
      final List<String> normal = command();
      expect(
        normal,
        containsAllInOrder(['dart', '--enable-asserts', 'runner.dill']),
      );
      expect(normal, contains('--timeout=60s'));
      expect(normal, isNot(contains('--enable-vm-service=0')));
      expect(normal, isNot(contains('--pause-after-load')));

      final List<String> debug = command(debug: true);
      expect(
        debug,
        containsAllInOrder([
          'dart',
          '--ignore-unrecognized-flags',
          '--enable-vm-service=0',
          '--disable-experimental-vm-service',
          '--no-dds',
          '--enable-asserts',
          'runner.dill',
        ]),
      );
      expect(debug, contains('--timeout=none'));
      expect(debug, contains('--pause-after-load'));
    });

    test('a sharded target runs every case under --debug', () {
      const env = {
        'TEST_TIMEOUT': '60',
        'TEST_TOTAL_SHARDS': '4',
        'TEST_SHARD_INDEX': '2',
      };
      List<String> command({required bool debug}) => suiteVmCommand(
        dart: 'dart',
        runner: 'runner.dill',
        precompiled: '/tmp/precompiled',
        testPath: 'test/my_test.dart',
        report: '/tmp/report.json',
        env: env,
        seed: null,
        debug: debug,
      );
      expect(command(debug: false), contains('--total-shards'));
      expect(command(debug: true), isNot(contains('--total-shards')));
      expect(command(debug: true), isNot(contains('--shard-index')));
    });

    test('the printed VM service line is the one IDEs read', () {
      expect(
        vmServiceListeningLine(Uri.parse('http://127.0.0.1:52345/AbC=/')),
        'The Dart VM service is listening on http://127.0.0.1:52345/AbC=/',
      );
      expect(debugPlainMainVmFlags, [
        '--ignore-unrecognized-flags',
        '--enable-vm-service=0',
        '--disable-experimental-vm-service',
        '--no-dds',
        '--pause-isolates-on-start',
      ]);
      expect(debugVmServiceFlags, [
        '--ignore-unrecognized-flags',
        '--enable-vm-service=0',
        '--disable-experimental-vm-service',
        '--no-dds',
      ]);
    });
  });
}

/// The `file:` URI of the directory [below] [tree], as the writer spells it.
String _dirUri(Directory tree, String below) =>
    Uri.directory('${tree.path}/$below').toString();

/// The runtime package config: which packages are mapped and what is written.
void _packageConfigTests() {
  group('runtime package config', () {
    late Directory tree;
    setUp(() => tree = Directory.systemTemp.createTempSync('pkg_cfg_'));
    tearDown(() => tree.deleteSync(recursive: true));

    File stage(String runfilesPath) => File('${tree.path}/$runfilesPath')
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
    Map<String, String> dirs(
      List<PackageRoot> roots, {
      List<String>? manifest,
    }) => stagedLibDirs(
      roots,
      workspace: '_main',
      runfiles: (directory: tree.path, manifest: manifest ?? const []),
    );

    test('reads name and root from each line and skips malformed ones', () {
      expect(parsePackageRoots(['a\tpkg/a', 'no tab', '\tnoname', 'b\t']), [
        (name: 'a', root: 'pkg/a'),
        (name: 'b', root: ''),
      ]);
    });

    test('maps a package to the runfiles lib directory of its root', () {
      expect(
        libRunfilesPath((name: 'a', root: 'pkg/a'), '_main'),
        '_main/pkg/a/lib',
      );
      expect(
        libRunfilesPath((name: 'a', root: '../dep+/x'), '_main'),
        'dep+/x/lib',
      );
      expect(libRunfilesPath((name: 'a', root: ''), '_main'), '_main/lib');
    });

    test('lists only packages with files staged under lib/', () {
      stage('_main/pkg/a/lib/data/x.txt');
      Directory('${tree.path}/_main/pkg/b').createSync(recursive: true);
      stage('dep+/x/lib/y.txt');
      final Map<String, String> found = dirs([
        (name: 'a', root: 'pkg/a'),
        (name: 'b', root: 'pkg/b'),
        (name: 'c', root: '../dep+/x'),
        (name: 'd', root: 'pkg/missing'),
      ]);
      expect(found, {
        'a': '${tree.path}/_main/pkg/a/lib',
        'c': '${tree.path}/dep+/x/lib',
      });
    });

    test('keeps the first listing of a package name', () {
      stage('_main/one/lib/x.txt');
      stage('_main/two/lib/x.txt');
      expect(dirs([(name: 'a', root: 'one'), (name: 'a', root: 'two')]), {
        'a': '${tree.path}/_main/one/lib',
      });
    });

    test('finds a staged lib directory from the manifest alone', () {
      final real = File('${tree.path}/real/lib/data/x.txt')
        ..createSync(recursive: true);
      final Map<String, String> found = stagedLibDirs(
        [(name: 'a', root: 'pkg/a'), (name: 'b', root: 'pkg/b')],
        workspace: '_main',
        runfiles: (
          directory: null,
          manifest: ['_main/pkg/a/lib/data/x.txt ${real.path}'],
        ),
      );
      expect(found, {'a': '${tree.path}/real/lib'});
    });

    test('resolves many packages from manifest preserving first-entry-wins and escapes', () {
      final roots = <PackageRoot>[
        for (var i = 0; i < 200; i++) (name: 'pkg_$i', root: 'pkgs/p$i'),
        (name: 'library_pkg', root: 'library'),
        (name: 'nested', root: 'outer/lib/inner'),
        (name: 'spaced', root: 'two words'),
        (name: 'win_style', root: 'win/pkg'),
        (name: 'dup', root: 'dup/missing'),
        (name: 'dup', root: 'dup/present'),
        (name: 'dup', root: 'dup/later'),
      ];
      final dirTarget = Directory('${tree.path}/dir_pkg/lib')
        ..createSync(recursive: true);
      final manifest = <String>[
        'unrelated/non_lib_file.txt ${tree.path}/ignored.txt',
        '_main/pkgs/p0/lib/ ${tree.path}/trailing_slash_ignored',
        '_main/pkgs/p0/lib/first.dart ${tree.path}/first/p0/lib/first.dart',
        '_main/pkgs/p0/lib/second.dart ${tree.path}/second/p0/lib/second.dart',
        '_main/pkgs/p1/lib ${tree.path}/nonexistent_dir_p1/lib',
        '_main/pkgs/p1/lib/file.dart ${tree.path}/fallback/p1/lib/file.dart',
        '_main/pkgs/p2/lib ${dirTarget.path}',
        '_main/pkgs/p2/lib/other.dart ${tree.path}/other/p2/lib/other.dart',
        for (var i = 3; i < 200; i++)
          '_main/pkgs/p$i/lib/m.dart ${tree.path}/real/p$i/lib/m.dart',
        '_main/library/lib/a.dart ${tree.path}/real/library/lib/a.dart',
        '_main/outer/lib/inner/lib/b.dart ${tree.path}/real/outer/lib/inner/lib/b.dart',
        '${r' _main/two\swords/lib/c\sd.dart '}${tree.path}/real/two words/lib/c d.dart',
        r'_main/win/pkg/lib/w.dart C:\real\win\pkg\lib\w.dart',
        '_main/dup/present/lib/d.dart ${tree.path}/dup_present/lib/d.dart',
        '_main/dup/later/lib/d.dart ${tree.path}/dup_later/lib/d.dart',
      ];

      final Map<String, String> found = stagedLibDirs(
        roots,
        workspace: '_main',
        runfiles: (directory: null, manifest: manifest),
      );

      expect(found, hasLength(205));
      expect(found['pkg_0'], '${tree.path}/first/p0/lib');
      expect(found['pkg_1'], '${tree.path}/fallback/p1/lib');
      expect(found['pkg_2'], dirTarget.path);
      expect(found['pkg_199'], '${tree.path}/real/p199/lib');
      expect(found['library_pkg'], '${tree.path}/real/library/lib');
      expect(found['nested'], '${tree.path}/real/outer/lib/inner/lib');
      expect(found['spaced'], '${tree.path}/real/two words/lib');
      expect(found['win_style'], r'C:\real\win\pkg\lib');
      expect(found['dup'], '${tree.path}/dup_present/lib');
    });

    test('falls back to manifest for packages missing from runfiles tree', () {
      stage('_main/in_tree/lib/a.dart');
      stage('_main/both/lib/c.dart');
      stage('_main/later_in_tree/lib/x.dart');
      final Map<String, String> found = dirs(
        [
          (name: 'in_tree', root: 'in_tree'),
          (name: 'only_manifest', root: 'only_manifest'),
          (name: 'both', root: 'both'),
          (name: 'order_test', root: 'earlier_in_manifest'),
          (name: 'order_test', root: 'later_in_tree'),
          (name: 'absent', root: 'absent'),
        ],
        manifest: [
          '_main/only_manifest/lib/b.dart ${tree.path}/m/only_manifest/lib/b.dart',
          '_main/both/lib/c.dart ${tree.path}/m/both/lib/c.dart',
          '_main/earlier_in_manifest/lib/e.dart ${tree.path}/m/earlier/lib/e.dart',
        ],
      );

      expect(found, {
        'in_tree': '${tree.path}/_main/in_tree/lib',
        'only_manifest': '${tree.path}/m/only_manifest/lib',
        'both': '${tree.path}/_main/both/lib',
        'order_test': '${tree.path}/m/earlier/lib',
      });
    });

    test('ignores manifest entries whose real path lacks or mismatches the lib/ suffix', () {
      final valid = File('${tree.path}/valid/pkg/lib/sub/a.dart')
        ..createSync(recursive: true);
      final Map<String, String> found = stagedLibDirs(
        [
          (name: 'short', root: 'short'),
          (name: 'exact', root: 'exact'),
          (name: 'mismatch', root: 'mismatch'),
        ],
        workspace: '_main',
        runfiles: (
          directory: null,
          manifest: [
            '_main/short/lib/sub/a.dart /x',
            '_main/exact/lib/a.dart /a.dart',
            '_main/mismatch/lib/sub/a.dart ${tree.path}/other/renamed.dart',
            '_main/mismatch/lib/sub/a.dart ${valid.path}',
          ],
        ),
      );
      expect(found, {'mismatch': '${tree.path}/valid/pkg/lib'});
    });

    test('writes file URIs in name order and nothing for no package', () {
      final config = jsonDecode(
        packageConfigJson({
          'z': '${tree.path}/p/z/lib',
          'a': '${tree.path}/p/a/lib',
        }),
      ) as Map<String, dynamic>;
      expect(config['configVersion'], 2);
      expect(config['packages'], [
        {'name': 'a', 'rootUri': _dirUri(tree, 'p/a'), 'packageUri': 'lib/'},
        {'name': 'z', 'rootUri': _dirUri(tree, 'p/z'), 'packageUri': 'lib/'},
      ]);
      final empty =
          jsonDecode(packageConfigJson(const {})) as Map<String, dynamic>;
      expect(empty['packages'], isEmpty);
    });

    test('writes the file whole, in a directory made for it', () {
      final target = File('${tree.path}/pre/.dart_tool/package_config.json');
      writePackageConfig(target, '{"a":1}');
      writePackageConfig(target, '{"a":2}');
      expect(target.readAsStringSync(), '{"a":2}');
      // Compare as URIs: the listing spells separators the platform's way.
      expect(target.parent.listSync().map((e) => e.uri), [target.uri]);
    });

    test(
      'links the suite host and the kernel, from runfiles it cannot write to',
      skip: Platform.isWindows ? 'the rule builds no host on Windows' : false,
      () {
        const testPath = 'pkg/my_test.dart';
        const suite = '$testPath.vm_test.vm.app.dill';
        final dill = File('${tree.path}/host_pre/$suite')
          ..createSync(recursive: true)
          ..writeAsStringSync('delta');
        final base = File('${tree.path}/base.dill')..writeAsStringSync('base');
        final host = File('${tree.path}/host.jit')..writeAsStringSync('host');
        // No file can be made below a file, for root either.
        File('${tree.path}/host_pre/.dart_tool').writeAsStringSync('');
        final scratch = Directory('${tree.path}/host_scratch')..createSync();

        final ({String precompiled, File? combined}) result =
            precompiledWithPackageConfig(
              dill: dill.path,
              baseDill: base.path,
              suiteHost: host.path,
              testPath: testPath,
              tmp: scratch,
              json: '{}',
            );

        expect(result.combined, isNull);
        expect(result.precompiled, '${scratch.path}/precompiled');
        expect(Link('${result.precompiled}/$suite').targetSync(), host.path);
        expect(
          Link('${result.precompiled}/$suite.suite').targetSync(),
          dill.path,
        );
        expect(
          File('${result.precompiled}/.dart_tool/package_config.json')
              .readAsStringSync(),
          '{}',
        );
      },
    );

    test('links shared part beside suite host kernel when present', () {
      const testPath = 'pkg/my_test.dart';
      const suite = '$testPath.vm_test.vm.app.dill';
      final dill = File('${tree.path}/part_host/$suite')
        ..createSync(recursive: true)
        ..writeAsStringSync('own');
      final part = File('${tree.path}/shared.part.dill')
        ..writeAsStringSync('part');
      final base = File('${tree.path}/part_base.dill')
        ..writeAsStringSync('base');
      final host = File('${tree.path}/part_host.jit')
        ..writeAsStringSync('host');
      final scratch = Directory('${tree.path}/part_host_scratch')..createSync();

      final ({String precompiled, File? combined}) result =
          precompiledWithPackageConfig(
            dill: dill.path,
            part: part.path,
            baseDill: base.path,
            suiteHost: host.path,
            testPath: testPath,
            tmp: scratch,
            json: '{}',
          );

      expect(result.combined, isNull);
      expect(
        Link('${result.precompiled}/$suite.suite').targetSync(),
        dill.path,
      );
      expect(
        Link('${result.precompiled}/$suite.suite.part').targetSync(),
        part.path,
      );
    }, skip: Platform.isWindows ? 'no part is linked there' : null);

    test('joins own program, part, and base without a suite host', () {
      const testPath = 'pkg/my_test.dart';
      const suite = '$testPath.vm_test.vm.app.dill';
      final dill = File('${tree.path}/part_join/$suite')
        ..createSync(recursive: true)
        ..writeAsStringSync('OWN');
      final part = File('${tree.path}/join.part.dill')
        ..writeAsStringSync('PART');
      final base = File('${tree.path}/join_base.dill')
        ..writeAsStringSync('BASE');
      final scratch = Directory('${tree.path}/part_join_scratch')..createSync();

      final ({String precompiled, File? combined}) result =
          precompiledWithPackageConfig(
            dill: dill.path,
            part: part.path,
            baseDill: base.path,
            testPath: testPath,
            tmp: scratch,
            json: '{}',
          );

      expect(result.combined, isNotNull);
      expect(result.combined!.readAsStringSync(), 'OWNPARTBASE');
    });

    test('takes the suite host unless it runs for a debugger or coverage', () {
      String? hostFor(Map<String, String> env, {bool debug = false}) =>
          suiteHostFor(env, debug: debug, locate: (key) => '/runfiles/$key');
      const env = {'RULES_DART_SUITE_HOST': 'host.jit'};
      expect(hostFor(env), '/runfiles/host.jit');
      expect(hostFor(env, debug: true), isNull);
      expect(hostFor({...env, 'COVERAGE_OUTPUT_FILE': '/lcov'}), isNull);
      expect(hostFor(const {}), isNull);
      expect(hostFor(const {'RULES_DART_SUITE_HOST': ''}), isNull);
    });

    test('falls back to copying precompiled kernel when package_config dir cannot be written', () {
      const testPath = 'pkg/my_test.dart';
      final precompiledDir = Directory('${tree.path}/readonly_pre');
      final dillFile = File(
        '${precompiledDir.path}/$testPath.vm_test.vm.app.dill',
      )..parent.createSync(recursive: true);
      dillFile.writeAsBytesSync(const [1, 2, 3, 4]);
      // Placing a regular file at `.dart_tool` guarantees a cross-platform
      // FileSystemException (even on Windows or when running as root).
      File('${precompiledDir.path}/.dart_tool').writeAsStringSync('not-a-dir');
      final scratch = Directory('${tree.path}/scratch')..createSync();

      final ({String precompiled, File? combined}) result =
          precompiledWithPackageConfig(
            dill: dillFile.path,
            testPath: testPath,
            tmp: scratch,
            json: '{"configVersion":2,"packages":[]}',
          );

      expect(result.combined, isNotNull);
      expect(result.combined!.existsSync(), isTrue);
      expect(result.combined!.readAsBytesSync(), [1, 2, 3, 4]);
      // Compare as URIs: `precompiledWithPackageConfig` joins with platform separators.
      expect(
        Directory(result.precompiled).uri,
        Directory('${scratch.path}/precompiled').uri,
      );
      expect(
        File('${result.precompiled}/.dart_tool/package_config.json')
            .readAsStringSync(),
        '{"configVersion":2,"packages":[]}',
      );
    });

    test(
      'resolveSuitePart handles used, empty, and missing .part_ref manifests',
      () {
        final ws = Directory('${tree.path}/part_ref_ws/_main')
          ..createSync(recursive: true);
        final partDill = File('${ws.path}/big/big.part.dill')
          ..createSync(recursive: true)
          ..writeAsStringSync('PART');
        File('${ws.path}/used.part_ref')
            .writeAsStringSync('_main/big/big.part.dill\n');
        File('${ws.path}/empty.part_ref').writeAsStringSync('');
        File('${ws.path}/broken.part_ref')
            .writeAsStringSync('_main/big/missing.part.dill\n');

        final r = Runfiles.fromState(
          manifest: {
            '_main/big/big.part.dill': partDill.path,
            '_main/used.part_ref': '${ws.path}/used.part_ref',
            '_main/empty.part_ref': '${ws.path}/empty.part_ref',
            '_main/broken.part_ref': '${ws.path}/broken.part_ref',
          },
        );

        final err = StringBuffer();
        final ({String? part, bool ok, String? partKey}) used =
            resolveSuitePart(
              runfiles: r,
              partRefKey: '_main/used.part_ref',
              partKey: '_main/big/big.part.dill',
              caller: 'dart_test',
              errSink: err,
            );
        expect(used.ok, isTrue, reason: '$err');
        expect(used.part, partDill.absolute.path);
        expect(used.partKey, '_main/big/big.part.dill');

        final ({String? part, bool ok, String? partKey}) unused =
            resolveSuitePart(
              runfiles: r,
              partRefKey: '_main/empty.part_ref',
              partKey: '_main/big/big.part.dill',
              caller: 'dart_test',
              errSink: err,
            );
        expect(unused.ok, isTrue, reason: '$err');
        expect(unused.part, isNull);
        expect(unused.partKey, '_main/big/big.part.dill');

        err.clear();
        final ({String? part, bool ok, String? partKey}) missingRef =
            resolveSuitePart(
              runfiles: r,
              partRefKey: '_main/no_such.part_ref',
              partKey: '_main/big/big.part.dill',
              caller: 'dart_test',
              errSink: err,
            );
        expect(missingRef.ok, isFalse);
        expect(
          '$err',
          contains('dart_test: part ref not found (_main/no_such.part_ref)'),
        );

        err.clear();
        final ({String? part, bool ok, String? partKey}) missingDill =
            resolveSuitePart(
              runfiles: r,
              partRefKey: '_main/broken.part_ref',
              partKey: '_main/big/big.part.dill',
              caller: 'dart_test',
              errSink: err,
            );
        expect(missingDill.ok, isFalse);
        expect(
          '$err',
          contains(
            'dart_test: part dill not found (_main/big/missing.part.dill)',
          ),
        );
      },
    );

    test(
      'materializeWorkspace omits excluded part files while copying data',
      () {
        final src = Directory('${tree.path}/mat_src')..createSync();
        final dataFile = File('${src.path}/data.txt')..writeAsStringSync('ok');
        final partFile = File('${src.path}/big.part.dill')
          ..writeAsStringSync('BIG');
        final refFile = File('${src.path}/t.part_ref')
          ..writeAsStringSync('_main/big/big.part.dill\n');
        final into = Directory('${tree.path}/mat_into')..createSync();

        staging.materializeWorkspace(
          manifest: [
            '_main/data.txt ${dataFile.path}',
            '_main/big/big.part.dill ${partFile.path}',
            '_main/t.part_ref ${refFile.path}',
          ],
          workspace: '_main',
          into: into.path,
          except: {'_main/big/big.part.dill', '_main/t.part_ref'},
        );

        expect(File('${into.path}/data.txt').readAsStringSync(), 'ok');
        expect(File('${into.path}/big/big.part.dill').existsSync(), isFalse);
        expect(File('${into.path}/t.part_ref').existsSync(), isFalse);
      },
    );
  });
}

/// Concurrent launcher runs sharing a writable precompiled directory atomically
/// write `package_config.json` without partial files or torn JSON.
void _concurrentPackageConfigTests(String launcher, List<String> args) {
  test('concurrent shards write valid package_config.json via atomic rename', () async {
    final Directory tmp = Directory.systemTemp.createTempSync(
      'pkg_cfg_concurrent_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));

    final runfiles = Runfiles.create();
    final String suiteDill = args[3];
    const precompiledMarker = '.precompiled/';
    const suffix = '.vm_test.vm.app.dill';
    final String testPath = suiteDill.substring(
      suiteDill.indexOf(precompiledMarker) + precompiledMarker.length,
      suiteDill.length - suffix.length,
    );

    final runfilesDir = Directory('${tmp.path}/runfiles')..createSync();
    final precompiledDir = Directory('${runfilesDir.path}/_main/precompiled');
    final copiedDill = File(
      '${precompiledDir.path}/$testPath.vm_test.vm.app.dill',
    )..parent.createSync(recursive: true);
    File(runfiles.rlocation(suiteDill)).copySync(copiedDill.path);

    final rootsFile = File('${runfilesDir.path}/_main/roots.package_roots')
      ..writeAsStringSync('smoke_pkg\tsmoke_pkg\n');
    final stagedLib = Directory('${runfilesDir.path}/_main/smoke_pkg/lib')
      ..createSync(recursive: true);
    File('${stagedLib.path}/marker.txt').writeAsStringSync('ok');

    final manifestFile = File('${runfilesDir.path}/MANIFEST')
      ..writeAsStringSync(
        'dart_sdk/bin/dart ${File(runfiles.rlocation(args[2])).absolute.path}\n'
        '_main/precompiled/$testPath.vm_test.vm.app.dill ${copiedDill.path}\n'
        '_main/runner.dill ${File(runfiles.rlocation(args[4])).absolute.path}\n'
        '_main/$testPath ${File(runfiles.rlocation(args[5])).absolute.path}\n'
        '_main/roots.package_roots ${rootsFile.path}\n'
        '_main/smoke_pkg/lib/marker.txt ${stagedLib.path}/marker.txt\n',
      );

    const workers = 6;
    final List<Future<_Run>> runs = [
      for (var i = 0; i < workers; i++)
        _launch(
          launcher,
          ['suite'],
          {
            'RUNFILES_DIR': runfilesDir.path,
            'RUNFILES_MANIFEST_FILE': manifestFile.path,
            'TEST_WORKSPACE': '_main',
            'TEST_TMPDIR': tmp.path,
            'TESTBRIDGE_TEST_ONLY': 'sees the launcher arguments',
            'RULES_DART_DART': 'dart_sdk/bin/dart',
            'RULES_DART_DILL':
                '_main/precompiled/$testPath.vm_test.vm.app.dill',
            'RULES_DART_TEST_RUNNER': '_main/runner.dill',
            'RULES_DART_TEST_MAIN': '_main/$testPath',
            'RULES_DART_TEST_PATH': testPath,
            'RULES_DART_PACKAGE_ROOTS': '_main/roots.package_roots',
          },
        ),
    ];
    final List<_Run> results = await Future.wait(runs);
    for (final run in results) {
      expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    }

    final dotDartTool = Directory('${precompiledDir.path}/.dart_tool');
    final pkgConfig = File('${dotDartTool.path}/package_config.json');
    expect(pkgConfig.existsSync(), isTrue);
    final decoded =
        jsonDecode(pkgConfig.readAsStringSync()) as Map<String, dynamic>;
    expect(decoded['configVersion'], 2);
    expect(
      (decoded['packages'] as List<dynamic>).cast<Map<String, dynamic>>().map(
        (p) => p['name'],
      ),
      ['smoke_pkg'],
    );
    expect(dotDartTool.listSync().map((e) => e.uri), [pkgConfig.uri]);
  });

  test('launcher falls back to copying kernel when precompiled dir is unwritable', () async {
    final Directory tmp = Directory.systemTemp.createTempSync(
      'pkg_cfg_fallback_',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));

    final runfiles = Runfiles.create();
    final String suiteDill = args[3];
    const precompiledMarker = '.precompiled/';
    const suffix = '.vm_test.vm.app.dill';
    final String testPath = suiteDill.substring(
      suiteDill.indexOf(precompiledMarker) + precompiledMarker.length,
      suiteDill.length - suffix.length,
    );

    final runfilesDir = Directory('${tmp.path}/runfiles')..createSync();
    final precompiledDir = Directory('${runfilesDir.path}/_main/precompiled');
    final copiedDill = File(
      '${precompiledDir.path}/$testPath.vm_test.vm.app.dill',
    )..parent.createSync(recursive: true);
    File(runfiles.rlocation(suiteDill)).copySync(copiedDill.path);
    // Block `.dart_tool` directory creation so `writePackageConfig` throws
    // `FileSystemException` and triggers the `copy: true` fallback.
    File('${precompiledDir.path}/.dart_tool').writeAsStringSync('blocked');

    final rootsFile = File('${runfilesDir.path}/_main/roots.package_roots')
      ..writeAsStringSync('smoke_pkg\tsmoke_pkg\n');
    final stagedLib = Directory('${runfilesDir.path}/_main/smoke_pkg/lib')
      ..createSync(recursive: true);
    File('${stagedLib.path}/marker.txt').writeAsStringSync('ok');

    final manifestFile = File('${runfilesDir.path}/MANIFEST')
      ..writeAsStringSync(
        'dart_sdk/bin/dart ${File(runfiles.rlocation(args[2])).absolute.path}\n'
        '_main/precompiled/$testPath.vm_test.vm.app.dill ${copiedDill.path}\n'
        '_main/runner.dill ${File(runfiles.rlocation(args[4])).absolute.path}\n'
        '_main/$testPath ${File(runfiles.rlocation(args[5])).absolute.path}\n'
        '_main/roots.package_roots ${rootsFile.path}\n'
        '_main/smoke_pkg/lib/marker.txt ${stagedLib.path}/marker.txt\n',
      );

    final _Run run = await _launch(
      launcher,
      ['suite'],
      {
        'RUNFILES_DIR': runfilesDir.path,
        'RUNFILES_MANIFEST_FILE': manifestFile.path,
        'TEST_WORKSPACE': '_main',
        'TEST_TMPDIR': tmp.path,
        'TESTBRIDGE_TEST_ONLY': 'sees the launcher arguments',
        'RULES_DART_DART': 'dart_sdk/bin/dart',
        'RULES_DART_DILL': '_main/precompiled/$testPath.vm_test.vm.app.dill',
        'RULES_DART_TEST_RUNNER': '_main/runner.dill',
        'RULES_DART_TEST_MAIN': '_main/$testPath',
        'RULES_DART_TEST_PATH': testPath,
        'RULES_DART_PACKAGE_ROOTS': '_main/roots.package_roots',
      },
    );
    expect(run.exitCode, 0, reason: '${run.stdout}\n${run.stderr}');
    expect(
      run.stderr,
      contains('dart_test: cannot write the package config in'),
    );
    expect(run.stderr, contains('running the suite from a copy of its kernel'));
  });
}

/// Streaming kernel concatenation preserves exact bytes across chunk boundaries
/// and cleans up partial files on failure.
void _concatenateFilesTests() {
  group('concatenateFiles', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('concat_test_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Uint8List pattern(int length, int seed) => Uint8List.fromList([
      for (var i = 0; i < length; i++) (i * 31 + seed) & 0xff,
    ]);

    test('concatenates multi-chunk sources byte-for-byte', () {
      final Uint8List aBytes = pattern(150000, 7);
      final Uint8List bBytes = pattern(90000, 19);
      final a = File('${tmp.path}/a.dill')..writeAsBytesSync(aBytes);
      final b = File('${tmp.path}/b.dill')..writeAsBytesSync(bBytes);
      final target = File('${tmp.path}/nested/combined.dill');

      concatenateFiles(target, [a, b]);

      expect(target.existsSync(), isTrue);
      expect(target.readAsBytesSync(), [...aBytes, ...bBytes]);
      expect(target.parent.listSync().map((e) => e.uri), [target.uri]);
    });

    test('handles single-file copy and empty source', () {
      final empty = File('${tmp.path}/empty.dill')..writeAsBytesSync(const []);
      final Uint8List payload = pattern(70000, 3);
      final nonEmpty = File('${tmp.path}/payload.dill')
        ..writeAsBytesSync(payload);
      final target = File('${tmp.path}/single.dill');

      concatenateFiles(target, [empty, nonEmpty]);
      expect(target.readAsBytesSync(), payload);
    });

    test('cleans up partial file when reading a source fails', () {
      final a = File('${tmp.path}/a.dill')..writeAsBytesSync(const [1, 2, 3]);
      final missing = File('${tmp.path}/missing.dill');
      final target = File('${tmp.path}/out/combined.dill');

      expect(
        () => concatenateFiles(target, [a, missing]),
        throwsA(isA<FileSystemException>()),
      );
      expect(target.existsSync(), isFalse);
      expect(target.parent.listSync(), isEmpty);
    });
  });
}

/// The tests for what only a `dart_test_group` does.
void _groupTests() {
  Map<String, Object?> suite(int id, String path) => {
    'type': 'suite',
    'suite': {'id': id, 'path': path},
  };
  Map<String, Object?> group(int suiteId, int testCount) => {
    'type': 'group',
    'group': {'suiteID': suiteId, 'parentID': null, 'testCount': testCount},
  };
  Map<String, Object?> start(int id, int suiteId, String name) => {
    'type': 'testStart',
    'test': {
      'id': id,
      'suiteID': suiteId,
      'name': name,
      'groupIDs': name.startsWith('loading ') ? <int>[] : [0],
    },
    'time': 0,
  };
  Map<String, Object?> done(
    int id, {
    String result = 'success',
    bool hidden = false,
  }) => {
    'type': 'testDone',
    'testID': id,
    'result': result,
    'hidden': hidden,
    'time': 4,
  };
  List<String> report(List<Map<String, Object?>> events) => [
    for (final event in events) jsonEncode(event),
  ];

  test('the group command line takes every path and the concurrency', () {
    final List<String> command = suiteCommand(
      runner: 'runner',
      precompiled: 'pre',
      testPath: 'test/a_test.dart',
      morePaths: ['test/b_test.dart'],
      concurrency: 4,
      report: 'r.json',
      env: {},
      seed: null,
    );
    expect(command.sublist(command.length - 3), [
      '--concurrency=4',
      'test/a_test.dart',
      'test/b_test.dart',
    ]);
  });

  test('a report with one suite gives the same XML by either name', () {
    final List<String> one = report([
      suite(0, 'test/a_test.dart'),
      start(1, 0, 'a'),
      done(1),
    ]);
    expect(
      junitXml(one, suiteName: null),
      junitXml(one, suiteName: 'test/a_test.dart'),
    );
  });

  test('a report with three suites gives one testsuite per file', () {
    final String xml = junitXml(
      report([
        suite(0, 'test/a_test.dart'),
        suite(1, 'test/b_test.dart'),
        suite(2, 'test/c_test.dart'),
        start(1, 0, 'a'),
        start(2, 2, 'c'),
        start(3, 1, 'b'),
        done(1),
        done(2, result: 'failure'),
        done(3),
      ]),
      suiteName: null,
    );
    expect(
      RegExp('<testsuite name="([^"]*)"').allMatches(xml).map((m) => m[1]),
      ['test/a_test.dart', 'test/b_test.dart', 'test/c_test.dart'],
    );
    expect(
      xml,
      contains(
        '<testsuite name="test/c_test.dart" tests="1" failures="1" errors="0"',
      ),
    );
  });

  test('a file is complete when its tests finished or it did not load', () {
    final events = <Map<String, Object?>>[
      suite(0, 'test/whole_test.dart'),
      suite(1, 'test/part_test.dart'),
      suite(2, 'test/broken_test.dart'),
      start(1, 0, 'loading test/whole_test.dart'),
      group(0, 1),
      start(2, 0, 'w'),
      done(2),
      group(1, 2),
      start(3, 1, 'p'),
      done(3),
      start(4, 2, 'loading test/broken_test.dart'),
      done(4, result: 'error'),
    ];
    expect(
      filesWithoutResult(events.cast<Map<String, dynamic>>(), [
        'test/whole_test.dart',
        'test/part_test.dart',
        'test/broken_test.dart',
        'test/unseen_test.dart',
      ]),
      ['test/part_test.dart', 'test/unseen_test.dart'],
    );
  });

  test('the XML of a group that ended early shows an error', () {
    final List<String> whole = report([
      suite(0, 'test/a_test.dart'),
      start(1, 0, 'a'),
      done(1),
    ]);
    String xmlOf(List<String> missing) => junitXml(
      withEarlyExitGroupErrors(whole, [], missing, ['test/a_test.dart']),
      suiteName: null,
    );
    expect(xmlOf([]), contains('tests="2" failures="0" errors="1"'));
    expect(
      xmlOf(['test/b_test.dart']),
      contains(
        '<testsuite name="test/b_test.dart" tests="1" failures="0" errors="1"',
      ),
    );
  });

  test('a group names the files that reported no test', () {
    final List<String> events = report([
      suite(0, 'test/a_test.dart'),
      start(1, 0, 'loading test/a_test.dart'),
      done(1, hidden: true),
      start(2, 0, 'a'),
      done(2),
      suite(1, 'test/empty_test.dart'),
      start(3, 1, 'loading test/empty_test.dart'),
      done(3, hidden: true),
    ]);
    expect(
      filesWithoutTest(
        events.map((line) => jsonDecode(line) as Map<String, dynamic>),
        ['test/a_test.dart', 'test/empty_test.dart', 'test/browser_test.dart'],
        selecting: false,
      ),
      ['test/empty_test.dart', 'test/browser_test.dart'],
    );
    expect(
      silentMembersMessage(['//:empty_test']),
      endsWith('  //:empty_test'),
    );
  });

  test('a filter excuses only what the runner looked at', () {
    final List<String> events = report([
      // Loaded, and nothing in it to run.
      suite(0, 'test/filtered_test.dart'),
      start(1, 0, 'loading test/filtered_test.dart'),
      done(1, hidden: true),
      group(0, 0),
      // Loaded with a test to run, which never ran.
      suite(1, 'test/unrun_test.dart'),
      start(2, 1, 'loading test/unrun_test.dart'),
      done(2, hidden: true),
      group(1, 1),
      // Still loading when the run ended.
      suite(2, 'test/loading_test.dart'),
      start(3, 2, 'loading test/loading_test.dart'),
    ]);
    const files = [
      'test/filtered_test.dart',
      'test/unrun_test.dart',
      'test/loading_test.dart',
      'test/never_reached_test.dart',
    ];
    expect(
      filesWithoutTest(
        events.map((line) => jsonDecode(line) as Map<String, dynamic>),
        files,
        selecting: true,
      ),
      files.sublist(1),
    );
  });

  test('a group that ends early names its members', () {
    expect(
      groupExitMessage(['//:b_test'], [(id: 1, name: 'x', time: 0)]),
      contains(
        'No complete result for:\n  //:b_test\n'
        'Running when it ended:\n  x',
      ),
    );
  });
}
