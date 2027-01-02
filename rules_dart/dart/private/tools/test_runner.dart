import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

import 'private_home.dart';
import 'test_runner_coverage.dart';
import 'test_runner_coverage_vm.dart';
import 'test_runner_group.dart';
import 'test_runner_packages.dart';
import 'test_runner_web_modules.dart';
import 'test_runner_workspace.dart' as staging;
import 'vm_options.dart';
import 'web_module_page.dart';

/// Runs a `dart_test`'s pre-compiled kernel with asserts enabled.
///
/// The suite runs as a file-form `dart` execution, which never touches HOME,
/// so the program keeps the caller's environment minus this ruleset's own
/// control variables: it starts with the complete filtered environment and
/// the parent excluded, so no `RULES_DART_*` variable reaches it while PATH,
/// HOME, the pub cache, credentials, TEST_* and the runfiles variables do;
/// the launcher itself writes nothing under HOME either.
///
/// `dart_test` compiles the test at build time, so this launcher only resolves
/// files from runfiles and starts the VM — there is no source co-location to do
/// at runtime. It does write a runtime package config (see
/// `test_runner_packages.dart`), so `Isolate.resolvePackageUri` finds the files
/// staged in a package's `lib/`: the VM gets it as `--packages`, and under
/// `package:test` it is the `.dart_tool/package_config.json` of the precompiled
/// directory, which is where the runner takes the suite isolate's config from.
///
/// A test that depends on `package:test` runs under that package's own runner,
/// which this launcher adapts to Bazel's test protocol: `--test_filter` becomes
/// `--name`, sharding becomes `--total-shards`/`--shard-index`, the runner's
/// JSON report becomes the JUnit XML Bazel reads, and `package:test`'s own
/// 30-second default per case is replaced by Bazel's `TEST_TIMEOUT`, so that
/// Bazel's `size`/`timeout` is the limit. A report that ends before the run
/// does (a test called `exit()`) fails the target. Any other test runs directly, and
/// refuses a filter or sharding it cannot honour rather than quietly running
/// everything.
///
/// A `--test-randomize-ordering-seed=<value>` argument (passed with
/// `bazel test --test_arg=...`, the value `random` or a decimal integer) is
/// handed to `package:test`'s runner, once, rather than to the test's `main`:
/// the runner shuffles the cases with it and prints the seed it used into the
/// test log, so a failure in one shuffled order can be run again in the same
/// order. A plain `main` has no cases to shuffle, so every such argument is
/// taken out before it starts.
///
/// `--debug` (only under `bazel run`, where `BUILD_WORKSPACE_DIRECTORY` is
/// set) starts the VM service and pauses so a debugger can attach before the
/// test runs. The plain-`main` path waits with `--pause-isolates-on-start`;
/// the `package:test` path waits with `--pause-after-load` and turns off all
/// time limits.
///
/// Under `bazel coverage` (`COVERAGE_OUTPUT_FILE` set) the VM is started so
/// that its isolates can be collected, and the LCOV is written when it exits;
/// a collection that fails or is partial fails the run (see
/// `test_runner_coverage.dart`).
///
/// A test with `RULES_DART_TEST_PROJECT_DIR` (the directory of its
/// `pubspec`, relative to the workspace) runs in that directory of its
/// runfiles, as `dart test` runs a test in its package's directory; every
/// path the launcher hands the VM is absolute. Without it the test runs in
/// the runfiles root of the main repository.
///
/// The VM writes straight to this process's stdio rather than through it, so a
/// test that hangs until Bazel kills it still leaves what it printed in
/// test.log, and the launcher exits with the VM even if the test leaked a
/// process that holds those streams open.
Future<void> main(List<String> args) async {
  final Map<String, String> env = Platform.environment;
  final String? suites = env['RULES_DART_TEST_SUITES'];
  if (suites != null && suites.isNotEmpty) {
    exit(await _runGroup(args, suites));
  }
  final String? platform = env['RULES_DART_TEST_PLATFORM'];
  final bool browser = platform != null && platform.isNotEmpty;
  final String? dartKey = env['RULES_DART_DART'];
  final String? dillKey = env['RULES_DART_DILL'];
  final String? precompiledKey = env['RULES_DART_TEST_PRECOMPILED'];
  final String? webModulesKey = env['RULES_DART_TEST_WEB_MODULES'];
  final String? programKey = browser
      ? (webModulesKey ?? precompiledKey)
      : dillKey;

  if (dartKey == null || programKey == null) {
    stderr.writeln('Missing required environment variables.');
    stderr.writeln('  RULES_DART_DART=$dartKey');
    if (browser) {
      stderr.writeln('  RULES_DART_TEST_PRECOMPILED=$precompiledKey');
    } else {
      stderr.writeln('  RULES_DART_DILL=$dillKey');
    }
    exit(1);
  }

  final r = Runfiles.create();
  final String dart = File(r.rlocation(dartKey)).absolute.path;
  final String? testPath = env['RULES_DART_TEST_PATH'];
  final String dill;
  if (browser) {
    if (testPath == null || testPath.isEmpty) {
      stderr.writeln(
        'Missing required environment variable RULES_DART_TEST_PATH.',
      );
      exit(1);
    }
    final String program = File(r.rlocation(programKey)).absolute.path;
    dill = webModulesKey != null
        ? program
        : _testArtifactPath(program, testPath, '.browser_test.dart.js');
  } else {
    dill = File(r.rlocation(programKey)).absolute.path;
  }
  final String? dartCliKey = env['RULES_DART_DART_CLI'];
  final String? dartCli = dartCliKey == null || dartCliKey.isEmpty
      ? null
      : File(r.rlocation(dartCliKey)).absolute.path;
  final String? dartSdkCliKey = env['RULES_DART_DART_SDK_CLI'];
  final String? dartSdkCli = dartSdkCliKey == null || dartSdkCliKey.isEmpty
      ? null
      : File(r.rlocation(dartSdkCliKey)).absolute.path;
  final String? manifest = _findManifestFile(env);
  final List<String>? manifestLines = manifest == null
      ? null
      : File(manifest).readAsLinesSync();
  final String? workspace = _workspaceName(env, programKey);
  final CoverageConfig? coverage = _coverageConfig(env, r);
  final LauncherArgs launcherArgs;
  try {
    launcherArgs = parseLauncherArgs(
      args,
      workspaceDir: env['BUILD_WORKSPACE_DIRECTORY'],
    );
  } on FormatException catch (e) {
    stderr.writeln('dart_test: ${e.message}');
    exit(64);
  }

  // Empty counts as unset, so a test that starts another `dart_test` binary
  // can keep its own runner settings from leaking into the child.
  final String? runnerKey = env['RULES_DART_TEST_RUNNER'];
  if (runnerKey == null || runnerKey.isEmpty) {
    if (browser) {
      stderr.writeln(
        'dart_test: a browser test requires RULES_DART_TEST_RUNNER.',
      );
      exit(1);
    }
    exit(
      await _runDirectly(
        dart,
        dill,
        _withoutSeedFlags(launcherArgs.rest),
        manifest: manifest,
        manifestLines: manifestLines,
        workspace: workspace,
        coverage: coverage,
        debug: launcherArgs.debug,
        dartCli: dartCli,
        dartSdkCli: dartSdkCli,
      ),
    );
  }
  final String? partKey = env['RULES_DART_PART'];
  String? part;
  if (partKey != null && partKey.isNotEmpty) {
    final String? located = r.tryRlocation(partKey);
    if (located == null) {
      stderr.writeln('dart_test: part dill not found ($partKey)');
      exit(1);
    }
    part = File(located).absolute.path;
  }
  final String? baseDillKey = env['RULES_DART_BASE_DILL'];
  String? baseDill;
  if (baseDillKey != null && baseDillKey.isNotEmpty) {
    try {
      baseDill = File(r.rlocation(baseDillKey)).absolute.path;
    } on StateError catch (e) {
      stderr.writeln('dart_test: base dill not found ($baseDillKey): $e');
      exit(1);
    }
  }
  final String? suiteHost = suiteHostFor(
    env,
    debug: launcherArgs.debug,
    locate: (key) => File(r.rlocation(key)).absolute.path,
  );
  final ({String dart, String runner}) suiteVm = (
    dart: dart,
    runner: File(r.rlocation(runnerKey)).absolute.path,
  );
  final _SuiteSource suiteSource = (
    dill: dill,
    webModules: webModulesKey != null,
    part: part,
    baseDill: baseDill,
    suiteHost: suiteHost,
    testSource: File(r.rlocation(env['RULES_DART_TEST_MAIN']!)).absolute.path,
    testPath: env['RULES_DART_TEST_PATH']!,
  );
  exit(
    await _runUnderRunner(
      vm: suiteVm,
      source: suiteSource,
      workspace: (
        manifest: manifest,
        manifestLines: manifestLines,
        workspace: workspace,
      ),
      args: launcherArgs.rest,
      seed: launcherArgs.seed,
      debug: launcherArgs.debug,
      coverage: coverage,
      platform: platform,
      dartCli: dartCli,
      dartSdkCli: dartSdkCli,
    ),
  );
}

/// The suite host's snapshot this run starts the test from, or null for the
/// test's own kernels.
///
/// The rule names one where the test can use it. A run for a debugger
/// ([debug]) or for coverage takes the test's own kernels all the same: both
/// read a VM in which the test is the whole program.
String? suiteHostFor(
  Map<String, String> env, {
  required bool debug,
  required String Function(String key) locate,
}) {
  final String key = env['RULES_DART_SUITE_HOST'] ?? '';
  final bool coverage = (env['COVERAGE_OUTPUT_FILE'] ?? '').isNotEmpty;
  return key.isEmpty || debug || coverage ? null : locate(key);
}

/// Joins a forward-slashed test [path] onto [root], ending with [suffix].
String _testArtifactPath(String root, String path, String suffix) {
  return [root, ...path.split('/')].join(Platform.pathSeparator) + suffix;
}

/// The VM flags for one run: coverage's collector flags, or the legacy service
/// flags when the quiet VM is in use and `DART_VM_OPTIONS` asks for a service.
List<String> vmFlagsFor(CoverageConfig? coverage, Map<String, String> env) =>
    coverage?.vmFlags ??
    legacyVmServiceFlags(
      needed: env['RULES_DART_LEGACY_VM_SERVICE'] == '1',
      options: splitVmOptions(env['DART_VM_OPTIONS']),
    );

/// The coverage settings for this run, or null when Bazel asked for none.
///
/// Exits when coverage was asked for and cannot be set up.
CoverageConfig? _coverageConfig(Map<String, String> env, Runfiles r) {
  try {
    return CoverageConfig.fromEnvironment(
      env,
      locate: (key) => File(r.rlocation(key)).absolute.path,
      tryLocate: r.tryRlocation,
    );
  } on CoverageFailure catch (e) {
    stderr.writeln('dart_test: coverage failed: $e');
    exit(1);
  }
}

/// The runner's default per-case timeout: Bazel's own for this test, which
/// Bazel always sets; `none` only when run outside Bazel.
String _suiteTimeout(Map<String, String> env) {
  final int? seconds = int.tryParse(env['TEST_TIMEOUT'] ?? '');
  return seconds == null ? 'none' : '${seconds}s';
}

/// The runtime `package:test` uses for a browser test.
const String browserTestPlatform = 'chrome';

/// The exit code `package:test`'s runner uses when no test ran.
const _noTestsRan = 79;

/// Deletes a scratch file the launcher no longer needs, ignoring failure.
///
/// Scratch cleanup is best-effort: the run's result no longer depends on these
/// files, so a failure to remove one must not fail the run or mask its exit
/// code. Only filesystem failures are ignored; anything else is a programming
/// error and propagates.
void deleteScratchQuietly(FileSystemEntity entity) =>
    staging.deleteScratchQuietly(entity);

/// Checks whether environment variables requiring `package:test` were set on
/// a test running directly with a plain `main()`.
///
/// Returns 1 with an error message on stderr if an unsupported feature was
/// requested, or null if the test can proceed.
int? _checkPlainMainRequirements(
  Map<String, String> env, {
  bool debug = false,
}) {
  if (env.containsKey('TESTBRIDGE_TEST_ONLY')) {
    stderr.writeln(
      'dart_test: --test_filter needs a test written with package:test; this '
      'one has a plain main() and cannot select cases.',
    );
    return 1;
  }
  if (!debug && env.containsKey('TEST_TOTAL_SHARDS')) {
    stderr.writeln(
      'dart_test: shard_count needs a test written with package:test; this '
      'one has a plain main() and cannot be split.',
    );
    return 1;
  }
  final String? includeTags = env['RULES_DART_INCLUDE_TAGS'];
  if (includeTags != null && includeTags.isNotEmpty) {
    stderr.writeln(
      'dart_test: include_tags needs a test written with package:test; this '
      'one has a plain main() and cannot select cases.',
    );
    return 1;
  }
  final String? excludeTags = env['RULES_DART_EXCLUDE_TAGS'];
  if (excludeTags != null && excludeTags.isNotEmpty) {
    stderr.writeln(
      'dart_test: exclude_tags needs a test written with package:test; this '
      'one has a plain main() and cannot select cases.',
    );
    return 1;
  }
  return null;
}

/// The VM command line for a plain `main()` run.
List<String> directVmCommand({
  required String dart,
  required String packageConfig,
  required String dill,
  required List<String> args,
  bool debug = false,
  List<String> coverageFlags = const [],
  String? dartCli,
  String? dartSdkCli,
}) => [
  dart,
  ...resolvedExecutableFlags(dartCli, sdkCli: dartSdkCli),
  ...coverageFlags,
  if (debug) ...debugPlainMainVmFlags,
  '--packages=$packageConfig',
  '--enable-asserts',
  dill,
  ...args,
];

Future<int> _runDirectly(
  String dart,
  String dill,
  List<String> args, {
  required String? manifest,
  required List<String>? manifestLines,
  required String? workspace,
  required CoverageConfig? coverage,
  required bool debug,
  required String? dartCli,
  required String? dartSdkCli,
}) async {
  final Map<String, String> env = Platform.environment;
  // A plain `main` has no notion of test cases, so there is nothing to filter,
  // split or select by tag. Running every case anyway would report a filtered or
  // sharded run that never happened.
  final int? refusal = _checkPlainMainRequirements(env, debug: debug);
  if (refusal != null) return refusal;
  final bool inPlace = staging.workspaceInPlace(
    manifest: manifest,
    manifestLines: manifestLines,
    workspace: workspace,
  );
  // The scratch directory holds the runtime package config and, where the
  // runfiles are not usable in place, the workspace laid out from the manifest.
  final Directory scratch = Directory(
    env['TEST_TMPDIR'] ?? Directory.systemTemp.path,
  ).absolute.createTempSync('dart_test.');
  if (!inPlace) {
    staging.materializeWorkspace(
      manifest: manifestLines!,
      workspace: workspace!,
      into: scratch.path,
    );
  }
  // The program keeps the caller's environment (see above) with the parent
  // excluded, so no `RULES_DART_*` control variable reaches it (Dart would
  // otherwise merge the map over the parent); the resolved runfiles
  // locations still win over the inherited ones.
  final Map<String, String> childEnv = {
    ...withoutRulesDartControls(env),
    ..._childRunfilesEnv(env, manifest),
  };
  final packageConfig = File(
    '${scratch.path}/.package_config/package_config.json',
  );
  writePackageConfig(
    packageConfig,
    _packageConfigText(manifest, workspace, manifestLines: manifestLines),
  );
  final List<String> command = directVmCommand(
    dart: dart,
    packageConfig: packageConfig.path,
    dill: dill,
    args: args,
    debug: debug,
    coverageFlags: vmFlagsFor(coverage, env),
    dartCli: dartCli,
    dartSdkCli: dartSdkCli,
  );
  final Process vm = await Process.start(
    command.first,
    command.sublist(1),
    workingDirectory: _runDirectory(inPlace ? null : scratch.path, env),
    environment: childEnv.isEmpty ? null : childEnv,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  final CoverageSession? session = coverage == null
      ? null
      : CoverageSession.attach(coverage, vm);
  try {
    final int code = await vm.exitCode;
    return session == null ? code : await session.finish(code);
  } finally {
    if (!env.containsKey('TEST_TMPDIR')) deleteScratchQuietly(scratch);
  }
}

/// The runtime package config text: the packages of the roots list that have
/// files staged in runfiles, found through the runfiles this launcher resolved.
String _packageConfigText(
  String? manifest,
  String? workspace, {
  List<String>? manifestLines,
}) {
  final Map<String, String> env = Platform.environment;
  return runtimePackageConfig(
    env: {...env, ..._childRunfilesEnv(env, manifest)},
    runfiles: Runfiles.create(),
    manifest: manifest,
    manifestLines: manifestLines,
    workspace: workspace,
  );
}

/// The `DART_TEST_CONFIG` written for a browser test.
///
/// Chrome inside a container or running as root needs `--no-sandbox`.
const String browserTestConfig = '''
override_platforms:
  chrome:
    settings:
      arguments: --no-sandbox
''';

/// The environment a browser test's `package:test` runner gets besides the
/// launcher's own.
///
/// Points package:test at the pinned Chrome, gives the browser the pinned
/// runtime libraries and font configuration on Linux, and keeps the browser
/// profile and test-runner scratch files below [tmpDir] (each test's own
/// directory under `TEST_TMPDIR`).
Map<String, String> browserTestEnvironment({
  required String chrome,
  required String? fontconfig,
  required String tmpDir,
  required Map<String, String> env,
}) {
  final chromeFile = File(chrome);
  final result = {'CHROME_EXECUTABLE': chrome, 'TMPDIR': tmpDir};
  if (fontconfig != null && fontconfig.isNotEmpty) {
    result['FONTCONFIG_FILE'] = fontconfig;
    result['FONTCONFIG_PATH'] = File(fontconfig).parent.path;
  }
  if (Platform.isLinux) {
    final String repoRoot = chromeFile.parent.parent.path;
    // The libraries of the browser's own architecture.
    const arm = 'aarch64-linux-gnu';
    final libDir = Directory('$repoRoot/sysroot/usr/lib/$arm').existsSync()
        ? arm
        : 'x86_64-linux-gnu';
    result['LD_LIBRARY_PATH'] = [
      chromeFile.parent.path,
      '$repoRoot/sysroot/usr/lib/$libDir',
      '$repoRoot/sysroot/lib/$libDir',
      if ((env['LD_LIBRARY_PATH'] ?? '').isNotEmpty) env['LD_LIBRARY_PATH']!,
    ].join(':');
  }
  return result;
}

/// The executables for one suite run: the Dart VM and the `package:test`
/// runner that hosts the suite.
typedef _SuiteVm = ({String dart, String runner});

/// The suite under run: its precompiled dill, the base dill it extends, the
/// test source, and the test's workspace-relative path.
///
/// With `webModules` the dill is the list of a browser test's compiled modules
/// (see [layOutWebModules]).
typedef _SuiteSource = ({
  String dill,
  bool webModules,
  String? part,
  String? baseDill,
  String? suiteHost,
  String testSource,
  String testPath,
});

/// The runfiles context a suite runs in: the manifest file, its pre-read
/// lines, and the workspace name, each null outside Bazel.
typedef _SuiteWorkspace = ({
  String? manifest,
  List<String>? manifestLines,
  String? workspace,
});

Future<int> _runUnderRunner({
  required _SuiteVm vm,
  required _SuiteSource source,
  required _SuiteWorkspace workspace,
  required List<String> args,
  required String? seed,
  required bool debug,
  required CoverageConfig? coverage,
  required String? dartCli,
  required String? dartSdkCli,
  String? platform,
}) async {
  final Map<String, String> env = Platform.environment;
  final bool browser = platform != null && platform.isNotEmpty;

  if (!source.webModules &&
      !_isRunnableLayout(
        dill: source.dill,
        part: source.part,
        baseDill: source.baseDill,
        testPath: source.testPath,
        platform: platform,
      )) {
    return 1;
  }
  final Directory tmp = _createScratch(env);
  final String precompiled;
  final File? combined;
  if (source.webModules) {
    final String? served = _layOutWebModules(
      source,
      workspace.workspace,
      tmp,
      debug: debug,
    );
    if (served == null) return 1;
    precompiled = served;
    combined = null;
  } else if (browser) {
    final suffix = '/${source.testPath}.browser_test.dart.js';
    final String normalized = source.dill.replaceAll(r'\', '/');
    precompiled = normalized.substring(0, normalized.length - suffix.length);
    combined = null;
  } else {
    final _Precompiled pre = precompiledWithPackageConfig(
      dill: source.dill,
      part: source.part,
      baseDill: source.baseDill,
      suiteHost: source.suiteHost,
      testPath: source.testPath,
      tmp: tmp,
      json: _packageConfigText(
        workspace.manifest,
        workspace.workspace,
        manifestLines: workspace.manifestLines,
      ),
    );
    precompiled = pre.precompiled;
    combined = pre.combined;
  }
  final bool inPlace = _stageSuiteWorkspace(
    sources: [(testSource: source.testSource, testPath: source.testPath)],
    manifest: workspace.manifest,
    manifestLines: workspace.manifestLines,
    workspace: workspace.workspace,
    tmp: tmp,
  );
  final String report = staging.joinPaths(tmp.path, 'results.json');
  // Opened before the run: a test that empties `TEST_TMPDIR` removes the name,
  // not what this handle reads. The runner writes over the same file.
  final RandomAccessFile written = (File(report)..createSync()).openSync();
  final String configPath = staging.joinPaths(
    tmp.path,
    'no_global_config/DartTest.yaml',
  );
  String? packageConfig;
  final Map<String, String> childEnv = _runnerEnv(
    env,
    manifest: workspace.manifest,
    args: args,
    configPath: configPath,
  );
  if (browser) {
    final Map<String, String>? chrome = _prepareBrowser(env, tmp, configPath);
    if (chrome == null) return 1;
    packageConfig = staging.joinPaths(tmp.path, 'package_config.json');
    writePackageConfig(
      File(packageConfig),
      _packageConfigText(
        workspace.manifest,
        workspace.workspace,
        manifestLines: workspace.manifestLines,
      ),
    );
    childEnv.addAll(chrome);
  }
  final List<String> command = suiteVmCommand(
    dart: vm.dart,
    runner: vm.runner,
    precompiled: precompiled,
    testPath: source.testPath,
    report: report,
    env: env,
    seed: seed,
    debug: debug,
    coverageFlags: vmFlagsFor(coverage, env),
    platform: platform,
    packageConfig: packageConfig,
    dartCli: dartCli,
    dartSdkCli: dartSdkCli,
  );

  final Process vmProcess = await Process.start(
    command.first,
    command.sublist(1),
    workingDirectory: _runDirectory(inPlace ? null : tmp.path, env),
    environment: childEnv,
    // The map above is the complete filtered environment: the parent is
    // excluded, so no `RULES_DART_*` control variable reaches the suite.
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  final CoverageSession? session = coverage == null
      ? null
      : CoverageSession.attach(coverage, vmProcess, runnerIsRoot: true);
  final int suiteCode = await _waitForSuite(vmProcess, combined: combined);
  // The suite's code is mapped onto Bazel's first, so a coverage failure is
  // never hidden by the "no test ran" tolerance.
  final int code = _finishSuiteRun(
    code: suiteCode,
    report: _readAndClose(written),
    testPath: source.testPath,
    env: env,
  );
  return session == null ? code : await session.finish(code);
}

/// Writes the runner's settings of the pinned Chrome to [configPath] and returns
/// the environment that names it, or reports that there is none.
Map<String, String>? _prepareBrowser(
  Map<String, String> env,
  Directory tmp,
  String configPath,
) {
  final r = Runfiles.create();
  final String? chromeKey = env['RULES_DART_CHROME'];
  if (chromeKey == null || chromeKey.isEmpty) {
    stderr.writeln('dart_test: missing RULES_DART_CHROME for a browser test.');
    return null;
  }
  final String? fontKey = env['RULES_DART_CHROME_FONTCONFIG'];
  File(configPath).writeAsStringSync(browserTestConfig);
  return browserTestEnvironment(
    chrome: File(r.rlocation(chromeKey)).absolute.path,
    fontconfig: fontKey == null || fontKey.isEmpty
        ? null
        : File(r.rlocation(fontKey)).absolute.path,
    tmpDir: tmp.path,
    env: env,
  );
}

/// Lays out the modules of a browser test below [tmp] and returns the directory
/// to serve, or reports why they make no program and returns `null`.
String? _layOutWebModules(
  _SuiteSource source,
  String? workspace,
  Directory tmp, {
  required bool debug,
}) {
  final r = Runfiles.create();
  final directory = Directory(staging.joinPaths(tmp.path, 'precompiled'));
  try {
    layOutWebModules(
      spec: parseWebModulesSpec(File(source.dill).readAsLinesSync()),
      directory: directory,
      testPath: source.testPath,
      locate: (path) => _locateShortPath(r, workspace, path),
      // A debugger finds the source map of a script by the script's last line.
      join: !debug,
    );
  } on WebModulePageException catch (e) {
    stderr.writeln('dart_web_test: $e');
    return null;
  }
  return directory.path;
}

/// The runfile of a `short_path`.
String _locateShortPath(Runfiles r, String? workspace, String path) => File(
  r.rlocation(path.startsWith('../') ? path.substring(3) : '$workspace/$path'),
).absolute.path;

/// A new directory for one run's scratch files, below `TEST_TMPDIR` where
/// Bazel sets it.
Directory _createScratch(Map<String, String> env) =>
    Directory(env['TEST_TMPDIR'] ?? Directory.systemTemp.path).absolute
        .createTempSync('dart_test.');

/// The environment the runner, and so each suite, gets.
Map<String, String> _runnerEnv(
  Map<String, String> env, {
  required String? manifest,
  required List<String> args,
  required String configPath,
}) => {
  ...withoutRulesDartControls(env),
  ..._childRunfilesEnv(env, manifest),
  // The test's `main` gets the launcher's arguments less the seed and
  // `--debug`, which went to the runner.
  'RULES_DART_TEST_ARGS': jsonEncode(args),
  // The runner reads a per-user config (`~/.dart_test.yaml`, or
  // `%LOCALAPPDATA%\DartTest.yaml`) unless this names one. A path that
  // does not exist means none: a developer's own settings must not change
  // what a test does under Bazel, and Bazel's Windows test environment has
  // no LOCALAPPDATA for the runner to read at all. Browser tests write a
  // config there with the pinned Chrome's `--no-sandbox` setting.
  'DART_TEST_CONFIG': configPath,
};

/// Runs the files of a `dart_test_group`, listed in the runfile [specKey], in
/// one `package:test` process.
///
/// Each file's kernel is the one its own `dart_test` runs: they are joined with
/// their base kernels into one `--precompiled` directory, and the runner takes
/// all the files at once. The VM gets `--packages`: without it a second suite
/// waits for ever on a package config lookup that failed in the first one's
/// error zone.
Future<int> _runGroup(List<String> args, String specKey) async {
  final Map<String, String> env = Platform.environment;
  final r = Runfiles.create();
  String located(String key) => File(r.rlocation(key)).absolute.path;
  final GroupSpec spec = parseGroupSpec(
    File(located(specKey)).readAsStringSync(),
  );
  final String labels = spec.suites.map((s) => s.label).join(', ');
  if (args.contains('--debug')) {
    stderr.writeln(
      "dart_test_group: --debug debugs one file; run that file's own target: "
      '$labels',
    );
    return 64;
  }
  if ((env['COVERAGE_OUTPUT_FILE'] ?? '').isNotEmpty) {
    stderr.writeln(
      spec.browser
          ? 'dart_test_group: a group of browser tests writes no coverage.'
          : 'dart_test_group: a group writes no coverage; these targets do: '
                '$labels',
    );
  }
  if ((int.tryParse(env['TEST_TOTAL_SHARDS'] ?? '') ?? 1) > 1) {
    stderr.writeln(
      'dart_test_group: a group does not run in shards, as every shard would '
      'load all the files; leave --test_sharding_strategy=forced off for it.',
    );
    return 64;
  }
  final LauncherArgs launcherArgs = parseLauncherArgs(args, workspaceDir: null);

  final String? manifest = _findManifestFile(env);
  final List<String>? manifestLines = manifest == null
      ? null
      : File(manifest).readAsLinesSync();
  final String? workspace = _workspaceName(env, spec.suites.first.dill);
  if (spec.browser) {
    return await _BrowserGroup(
      spec,
      env: env,
      manifest: manifest,
      manifestLines: manifestLines,
      workspace: workspace,
      args: launcherArgs,
    ).run();
  }
  final Directory tmp = _createScratch(env);
  final String precompiled = staging.joinPaths(tmp.path, 'precompiled');
  final kernels = <File>[];
  for (final GroupSuite suite in spec.suites) {
    final kernel = File(
      staging.joinPaths(precompiled, '${suite.path}.vm_test.vm.app.dill'),
    );
    final String? partPath = suite.part.isNotEmpty ? located(suite.part) : null;
    if (partPath != null && !File(partPath).existsSync()) {
      stderr.writeln('dart_test_group: part dill not found: $partPath');
      return 1;
    }
    concatenateFiles(kernel, [
      File(located(suite.dill)),
      if (partPath != null) File(partPath),
      if (suite.baseDill.isNotEmpty) File(located(suite.baseDill)),
    ]);
    kernels.add(kernel);
  }
  final packageConfig = File(
    staging.joinPaths(precompiled, '.dart_tool/package_config.json'),
  );
  writePackageConfig(
    packageConfig,
    runtimePackageConfig(
      env: {...env, ..._childRunfilesEnv(env, manifest)},
      runfiles: r,
      manifest: manifest,
      manifestLines: manifestLines,
      workspace: workspace,
      rootsKeys: [for (final s in spec.suites) s.packageRoots],
    ),
  );
  final bool inPlace = _stageSuiteWorkspace(
    sources: [
      for (final GroupSuite suite in spec.suites)
        (testSource: located(suite.main), testPath: suite.path),
    ],
    manifest: manifest,
    manifestLines: manifestLines,
    workspace: workspace,
    tmp: tmp,
  );
  final String report = staging.joinPaths(tmp.path, 'results.json');
  final RandomAccessFile written = (File(report)..createSync()).openSync();
  final String? dartCliKey = env['RULES_DART_DART_CLI'];
  final String? dartSdkCliKey = env['RULES_DART_DART_SDK_CLI'];
  final List<String> paths = [for (final s in spec.suites) s.path];
  final List<String> command = suiteVmCommand(
    dart: located(env['RULES_DART_DART']!),
    runner: located(env['RULES_DART_TEST_RUNNER']!),
    precompiled: precompiled,
    testPath: paths.first,
    morePaths: paths.sublist(1),
    concurrency: spec.concurrency,
    report: report,
    env: env,
    seed: launcherArgs.seed,
    coverageFlags: vmFlagsFor(null, env),
    packageConfig: packageConfig.path,
    dartCli: dartCliKey == null || dartCliKey.isEmpty
        ? null
        : located(dartCliKey),
    dartSdkCli: dartSdkCliKey == null || dartSdkCliKey.isEmpty
        ? null
        : located(dartSdkCliKey),
  );
  final Process vm = await Process.start(
    command.first,
    command.sublist(1),
    workingDirectory: _runDirectory(inPlace ? null : tmp.path, env),
    environment: _runnerEnv(
      env,
      manifest: manifest,
      args: launcherArgs.rest,
      configPath: staging.joinPaths(tmp.path, 'no_global_config/DartTest.yaml'),
    ),
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  final int code = await vm.exitCode;
  kernels.forEach(deleteScratchQuietly);
  return _finishSuiteRun(
    code: code,
    report: _readAndClose(written),
    testPath: paths.first,
    group: {for (final suite in spec.suites) suite.path: suite.label},
    env: env,
  );
}

/// Runs the files of a `dart_test_group` of browser tests in one `package:test`
/// process and one Chrome, one after another.
///
/// A file can take the browser from those that come after it. Each of them then
/// runs in a browser of its own, and that result counts. The file that had the
/// browser counts as failed whatever it does alone: in the group it did break it.
class _BrowserGroup {
  _BrowserGroup(
    this.spec, {
    required this.env,
    required this.manifest,
    required this.manifestLines,
    required this.workspace,
    required this.args,
  }) : tmp = _createScratch(env);

  final GroupSpec spec;
  final Map<String, String> env;
  final String? manifest;
  final List<String>? manifestLines;
  final String? workspace;
  final LauncherArgs args;
  final Directory tmp;
  final Runfiles runfiles = Runfiles.create();

  late final Map<String, String> labels = {
    for (final suite in spec.suites) suite.path: suite.label,
  };
  late final String precompiled = staging.joinPaths(tmp.path, 'precompiled');
  late final String packageConfig = staging.joinPaths(
    tmp.path,
    'package_config.json',
  );
  late final String configPath = staging.joinPaths(
    tmp.path,
    'no_global_config/DartTest.yaml',
  );
  late final bool selecting = env['TESTBRIDGE_TEST_ONLY'] != null;

  /// Whether Bazel asked the group to end, as it does when its time is over.
  bool stopped = false;
  var _runs = 0;

  String _located(String key) => File(runfiles.rlocation(key)).absolute.path;

  Future<int> run() async {
    final Map<String, String>? chrome = _prepareBrowser(env, tmp, configPath);
    if (chrome == null || !_layOut()) return 1;
    writePackageConfig(
      File(packageConfig),
      runtimePackageConfig(
        env: {...env, ..._childRunfilesEnv(env, manifest)},
        runfiles: runfiles,
        manifest: manifest,
        manifestLines: manifestLines,
        workspace: workspace,
        rootsKeys: [for (final s in spec.suites) s.packageRoots],
      ),
    );
    final bool inPlace = _stageSuiteWorkspace(
      sources: [
        for (final GroupSuite suite in spec.suites)
          (testSource: _located(suite.main), testPath: suite.path),
      ],
      manifest: manifest,
      manifestLines: manifestLines,
      workspace: workspace,
      tmp: tmp,
    );
    final String? directory = _runDirectory(inPlace ? null : tmp.path, env);
    final List<String> paths = [...labels.keys];

    final (int code, List<int> report) = await _run(
      paths,
      directory,
      chrome,
      before: const [],
    );
    if (stopped) return code;
    final List<String> lines = _reportLines(report);
    final LostBrowser? lost = report.isEmpty
        ? null
        : lostBrowser(_reportEvents(lines), paths, selecting: selecting);
    if (lost == null) {
      return _finishSuiteRun(
        code: code,
        report: report,
        testPath: paths.first,
        group: labels,
        env: env,
      );
    }
    return await _finishWithout(lost, lines, directory, chrome);
  }

  /// Writes the pages of all the files, or reports why a program is none.
  bool _layOut() {
    try {
      layOutWebModuleGroup(
        tests: [
          for (final suite in spec.suites)
            (
              testPath: suite.path,
              spec: parseWebModulesSpec(
                File(_located(suite.dill)).readAsLinesSync(),
              ),
            ),
        ],
        directory: Directory(precompiled),
        locate: (path) => _locateShortPath(runfiles, workspace, path),
      );
      return true;
    } on WebModulePageException catch (e) {
      stderr.writeln('dart_test_group: $e');
      return false;
    }
  }

  /// Runs [paths] in a new browser and returns the exit code and the report.
  ///
  /// When Bazel asks the group to end, the file that is running is named and the
  /// JUnit report is written at once, with the events [before]: only seconds are
  /// left.
  Future<(int, List<int>)> _run(
    List<String> paths,
    String? directory,
    Map<String, String> chrome, {
    required List<Map<String, dynamic>> before,
  }) async {
    final String report = staging.joinPaths(
      tmp.path,
      'results_${_runs++}.json',
    );
    final RandomAccessFile written = (File(report)..createSync()).openSync();
    final List<String> command = suiteVmCommand(
      dart: _located(env['RULES_DART_DART']!),
      runner: _located(env['RULES_DART_TEST_RUNNER']!),
      precompiled: precompiled,
      testPath: paths.first,
      morePaths: paths.sublist(1),
      concurrency: 1,
      report: report,
      env: env,
      seed: args.seed,
      coverageFlags: vmFlagsFor(null, env),
      platform: browserTestPlatform,
      packageConfig: packageConfig,
    );
    final Process vm = await Process.start(
      command.first,
      command.sublist(1),
      workingDirectory: directory,
      environment: {
        ..._runnerEnv(
          env,
          manifest: manifest,
          args: args.rest,
          configPath: configPath,
        ),
        ...chrome,
      },
      includeParentEnvironment: false,
      mode: ProcessStartMode.inheritStdio,
    );
    final StreamSubscription<ProcessSignal>? signals = Platform.isWindows
        ? null
        : ProcessSignal.sigterm.watch().listen((_) {
            if (stopped) return;
            stopped = true;
            written.setPositionSync(0);
            _reportStop(
              _reportLines(written.readSync(written.lengthSync())),
              paths,
              before,
            );
            vm.kill();
          });
    final int code = await vm.exitCode;
    await signals?.cancel();
    final List<int> result = _readAndClose(written);
    return (stopped ? _terminated : code, result);
  }

  /// Names what has no result when the group has to end during a run of [paths].
  void _reportStop(
    List<String> lines,
    List<String> paths,
    List<Map<String, dynamic>> before,
  ) {
    final LostBrowser? lost = lostBrowser(
      _reportEvents(lines),
      paths,
      selecting: selecting,
    );
    if (lost == null) return;
    stderr.writeln('dart_test_group: ${stoppedGroupMessage(lost, labels)}');
    final List<Map<String, dynamic>> joined = joinReports(
      before,
      more: [_reportEvents(_withLostBrowser(lines, lost, stoppedGroupError))],
    );
    _writeXml(
      [
        for (final event in joined) jsonEncode(event),
        ..._missingFileEvents(
          [for (final event in joined) jsonEncode(event)],
          lost.notStarted,
          const [],
          'did not start: the group was stopped',
        ),
      ],
      env,
      suiteName: null,
    );
  }

  /// Runs each file that never started alone, after a run with [lines] lost its
  /// browser, and reports the whole.
  Future<int> _finishWithout(
    LostBrowser lost,
    List<String> lines,
    String? directory,
    Map<String, String> chrome,
  ) async {
    stderr.writeln('dart_test_group: ${lostBrowserMessage(lost, labels)}');
    List<Map<String, dynamic>> joined = joinReports(
      _reportEvents(_withLostBrowser(lines, lost, brokeBrowserError)),
      without: lost.notStarted,
    );
    for (final String path in lost.notStarted) {
      final (int code, List<int> report) = await _run(
        [path],
        directory,
        chrome,
        before: joined,
      );
      if (stopped) return code;
      final (int verdict, List<String>? result) = _judgeSuiteRun(
        code: code,
        report: report,
        testPath: path,
        env: env,
      );
      final String label = labels[path]!;
      stderr.writeln(
        'dart_test_group: $label alone: ${verdict == 0 ? 'passed' : 'failed'}',
      );
      joined = joinReports(
        joined,
        more: [
          _reportEvents(
            result ??
                _missingFileEvents(
                  const [],
                  [path],
                  const [],
                  'left no report',
                ),
          ),
        ],
      );
    }
    final List<String> silent = filesWithoutTest(joined, [
      for (final path in labels.keys)
        if (path != lost.running && !lost.notStarted.contains(path)) path,
    ], selecting: selecting);
    if (silent.isNotEmpty) {
      stderr.writeln(
        silentMembersMessage([for (final f in silent) labels[f]!]),
      );
    }
    final List<String> events = [for (final event in joined) jsonEncode(event)];
    _writeXml(
      [
        ...events,
        ..._missingFileEvents(events, silent, const [], 'reported no test'),
      ],
      env,
      suiteName: null,
    );
    return 1;
  }
}

/// The exit code of a process that SIGTERM ended, as a shell reports it.
const _terminated = 143;

/// [lines] with an [error] for each test that has no result of its own, and for
/// the file that had the browser.
List<String> _withLostBrowser(
  List<String> lines,
  LostBrowser lost,
  String error,
) => [
  ...lines,
  for (final id in lost.cutOff)
    jsonEncode({
      'type': 'error',
      'testID': id,
      'error': error,
      'stackTrace': '',
    }),
  ..._errorEvents(unfinishedTests(lines) ?? const [], error),
  ..._missingFileEvents(lines, [?lost.running], const [], error),
];

/// The directory the VM runs in: [base] (the workspace's runfiles, `null` for
/// this process's own directory), or the test's project directory in it.
String? _runDirectory(String? base, Map<String, String> env) {
  final String project = env['RULES_DART_TEST_PROJECT_DIR'] ?? '';
  if (project.isEmpty) return base;
  return [
    base ?? Directory.current.path,
    ...project.split('/'),
  ].join(Platform.pathSeparator);
}

/// Whether the dill is laid out where the runner loads it from.
///
/// Reports the layout problem and returns false when it is not.
bool _isRunnableLayout({
  required String dill,
  required String? baseDill,
  required String testPath,
  String? part,
  String? platform,
}) {
  // The runner loads the precompiled suite from `<dir>/<path>.vm_test.vm.app.dill`
  // — which is where `dart_test` put the dill, so it is loaded in place — and
  // reads the test's source at `<path>` relative to its working directory for
  // its annotations. The suite runs as an isolate inside the runner, so the
  // runner's working directory is the test's: its project's directory in the
  // runfiles, or the runfiles workspace root for a test without one.
  // Only where runfiles cannot hold the source at that relative path (Windows
  // or `--noenable_runfiles` has only a manifest) is the workspace's runfiles
  // laid out in a scratch directory from the manifest, to run in.
  final suffix = platform == browserTestPlatform
      ? '/$testPath.browser_test.dart.js'
      : '/$testPath.vm_test.vm.app.dill';
  final String normalized = dill.replaceAll(r'\', '/');
  if (!normalized.endsWith(suffix)) {
    stderr.writeln('dart_test: $dill is not laid out for $testPath');
    return false;
  }
  if (part != null && !File(part).existsSync()) {
    stderr.writeln('dart_test: part dill not found: $part');
    return false;
  }
  if (baseDill != null && !File(baseDill).existsSync()) {
    stderr.writeln('dart_test: base dill not found: $baseDill');
    return false;
  }
  return true;
}

/// The precompiled suite directory and the combined dill, when one is needed.
typedef _Precompiled = ({String precompiled, File? combined});

/// Prepares the precompiled suite directory (see [_Precompiled]).
///
/// With a [suiteHost] the runner finds a link to that snapshot where it looks
/// for the test's kernel, and the host finds the kernel as its own path with
/// `.suite` after it, and the optional shared part with `.suite.part`. No
/// kernel is copied.
///
/// The layout is already checked by [_isRunnableLayout].
_Precompiled _preparePrecompiled({
  required String dill,
  required String? part,
  required String? baseDill,
  required String? suiteHost,
  required String testPath,
  required Directory tmp,
  bool copy = false,
}) {
  final suffix = '/$testPath.vm_test.vm.app.dill';
  if (suiteHost != null) {
    final String directory = staging.joinPaths(tmp.path, 'precompiled');
    final script = Link(staging.joinPaths(tmp.path, 'precompiled$suffix'));
    script
      ..parent.createSync(recursive: true)
      ..createSync(suiteHost);
    Link('${script.path}.suite').createSync(dill);
    if (part != null) Link('${script.path}.suite.part').createSync(part);
    return (precompiled: directory, combined: null);
  }
  String precompiled = dill.substring(0, dill.length - suffix.length);
  File? combined;
  final bool hasPart = part != null && File(part).lengthSync() > 0;
  if (hasPart || baseDill != null || copy) {
    final String combinedPath = staging.joinPaths(
      tmp.path,
      'precompiled/$testPath.vm_test.vm.app.dill',
    );
    precompiled = combinedPath.substring(
      0,
      combinedPath.length - suffix.length,
    );
    combined = File(combinedPath);
    concatenateFiles(combined, [
      File(dill),
      if (hasPart) File(part),
      if (baseDill != null) File(baseDill),
    ]);
    // The suite's code-asset libraries sit in the precompiled directory, and
    // its kernel names them relative to itself: they come along.
    final String original = dill.substring(0, dill.length - suffix.length);
    final assets = Directory('$original/native_assets');
    if (assets.existsSync()) {
      Link('$precompiled/native_assets').createSync(assets.absolute.path);
    }
  }
  return (precompiled: precompiled, combined: combined);
}

const int _copyBufferBytes = 65536;

/// Streams [sources] sequentially into [target] using a fixed-size buffer.
///
/// Writes to a process-scoped temporary file first and renames it onto
/// [target], without `fsync`, so concurrent writers never observe a partial
/// file and the scratch kernel avoids unnecessary disk syncs.
void concatenateFiles(File target, List<File> sources) {
  target.parent.createSync(recursive: true);
  final partial = File('${target.path}.$pid.partial');
  var renamed = false;
  try {
    final RandomAccessFile out = partial.openSync(mode: FileMode.write);
    try {
      final buffer = Uint8List(_copyBufferBytes);
      for (final source in sources) {
        _copyFileInto(source, out, buffer);
      }
    } finally {
      out.closeSync();
    }
    partial.renameSync(target.path);
    renamed = true;
  } finally {
    if (!renamed) deleteScratchQuietly(partial);
  }
}

void _copyFileInto(File source, RandomAccessFile target, Uint8List buffer) {
  final RandomAccessFile input = source.openSync();
  try {
    while (true) {
      final int read = input.readIntoSync(buffer);
      if (read == 0) break;
      target.writeFromSync(buffer, 0, read);
    }
  } finally {
    input.closeSync();
  }
}

/// The precompiled suite directory with the runtime package config in it.
///
/// The runner gives the suite isolate the config found at
/// `<precompiled>/.dart_tool/package_config.json`, so that is where [json] goes.
/// A directory in runfiles is written in place, which leaves the dill where its
/// code-asset paths expect it; where that cannot be written, the suite runs
/// from a copy of the dill in [tmp] instead, beside a link to its code assets.
/// Prepares the precompiled suite directory with [json] written to
/// `<precompiled>/.dart_tool/package_config.json`.
///
/// Exposed for unit tests exercising the read-only fallback.
({String precompiled, File? combined}) precompiledWithPackageConfig({
  required String dill,
  required String testPath,
  required Directory tmp,
  required String json,
  String? part,
  String? baseDill,
  String? suiteHost,
}) {
  _Precompiled prepare({required bool copy}) => _preparePrecompiled(
    dill: dill,
    part: part,
    baseDill: baseDill,
    suiteHost: suiteHost,
    testPath: testPath,
    tmp: tmp,
    copy: copy,
  );
  _Precompiled pre = prepare(copy: false);
  File target(_Precompiled p) =>
      File('${p.precompiled}/.dart_tool/package_config.json');
  try {
    writePackageConfig(target(pre), json);
  } on FileSystemException catch (e) {
    stderr.writeln(
      'dart_test: cannot write the package config in ${pre.precompiled} ($e); '
      'running the suite from a copy of its kernel',
    );
    pre = prepare(copy: true);
    writePackageConfig(target(pre), json);
  }
  return pre;
}

/// Lays out the workspace's runfiles in [tmp] unless every test source in
/// [sources] is usable in place. A `testPath` is relative to the test's project
/// directory, where it has one.
///
/// Returns whether the suites run in place.
bool _stageSuiteWorkspace({
  required List<({String testSource, String testPath})> sources,
  required String? manifest,
  required List<String>? manifestLines,
  required String? workspace,
  required Directory tmp,
}) {
  final String project =
      Platform.environment['RULES_DART_TEST_PROJECT_DIR'] ?? '';
  final List<({String testSource, String testPath})> staged = [
    for (final source in sources)
      (
        testSource: source.testSource,
        testPath: project.isEmpty
            ? source.testPath
            : '$project/${source.testPath}',
      ),
  ];
  final bool inPlace = staged.every(
    (source) => staging.workspaceInPlace(
      testPath: source.testPath,
      manifest: manifest,
      manifestLines: manifestLines,
      workspace: workspace,
    ),
  );
  if (!inPlace) {
    // The workspace's runfiles are laid out in the scratch directory, so `data`
    // is found by workspace-relative path as it is in a runfiles tree.
    final List<String>? lines =
        manifestLines ??
        (manifest == null ? null : File(manifest).readAsLinesSync());
    if (lines != null && workspace != null) {
      staging.materializeWorkspace(
        manifest: lines,
        workspace: workspace,
        into: tmp.path,
      );
    }
    for (final source in staged) {
      final inScratch = File(staging.joinPaths(tmp.path, source.testPath));
      if (!inScratch.existsSync()) {
        staging.copyFollowingLinks(source.testSource, inScratch.path);
      }
    }
  }
  return inPlace;
}

/// The prefix of Bazel's `--test-randomize-ordering-seed=<value>` launcher
/// argument, which is also the option `package:test`'s runner takes.
const _seedFlag = '--test-randomize-ordering-seed=';

/// The seed values `package:test`'s runner takes: `random`, or a decimal
/// integer (which it reduces to 32 bits and prints back).
final _seedValue = RegExp(r'^(?:random|[+-]?[0-9]+)$');

/// The launcher's arguments: the ordering seed for `package:test`'s runner,
/// whether `--debug` was asked for, and the arguments the test's own `main`
/// gets.
typedef LauncherArgs = ({bool debug, String? seed, List<String> rest});

/// Takes the runner's own options out of [args]: the ordering seed and
/// `--debug`.
///
/// Every `--test-randomize-ordering-seed=<value>` whose value the runner takes
/// is taken out of [args]. The last one wins, as a repeated flag does on any
/// command line, so a seed given with `--test_arg` overrides one in the
/// target's own `args`. A seed flag with a value the runner would not take
/// stays where it was.
///
/// `--debug` is refused unless [workspaceDir] (`BUILD_WORKSPACE_DIRECTORY`) is
/// set, because a debug run waits for a person and a `bazel test` action has
/// no person to wait for. Throws [FormatException] for that case.
LauncherArgs parseLauncherArgs(
  List<String> args, {
  required String? workspaceDir,
}) {
  String? seed;
  var debug = false;
  final rest = <String>[];
  for (final arg in args) {
    if (arg == '--debug') {
      debug = true;
      continue;
    }
    final String? value = arg.startsWith(_seedFlag)
        ? arg.substring(_seedFlag.length)
        : null;
    if (value != null && _seedValue.hasMatch(value)) {
      seed = value;
    } else {
      rest.add(arg);
    }
  }
  if (debug && (workspaceDir == null || workspaceDir.isEmpty)) {
    throw const FormatException('--debug waits for a person; use bazel run');
  }
  return (debug: debug, seed: seed, rest: rest);
}

/// [args] without any `--test-randomize-ordering-seed=...` argument.
///
/// A plain `main` has no cases to shuffle, and must not be handed an option
/// meant for `package:test`'s runner that it would read as its own argument.
List<String> _withoutSeedFlags(List<String> args) => [
  for (final arg in args)
    if (!arg.startsWith(_seedFlag)) arg,
];

/// The runner command line for one suite run.
///
/// A [seed] goes to the runner as its one `--test-randomize-ordering-seed`.
/// Under [debug] the runner waits before the first test (`--pause-after-load`)
/// and turns off the suite's and cases' time limits, and sharding is skipped
/// so a sharded target runs every case.
List<String> suiteCommand({
  required String runner,
  required String precompiled,
  required String testPath,
  required String report,
  required Map<String, String> env,
  required String? seed,
  bool debug = false,
  String? platform,
  List<String> morePaths = const [],
  int? concurrency,
}) {
  final String? filter = env['TESTBRIDGE_TEST_ONLY'];
  final String? totalShards = env['TEST_TOTAL_SHARDS'];
  final String? shardIndex = env['TEST_SHARD_INDEX'];
  final String? shardStatus = env['TEST_SHARD_STATUS_FILE'];
  final String? includeTags = env['RULES_DART_INCLUDE_TAGS'];
  final String? excludeTags = env['RULES_DART_EXCLUDE_TAGS'];

  // Touched before the run, as Bazel asks: it is how a test runner says it
  // supports sharding at all.
  if (shardStatus != null) {
    File(shardStatus).writeAsStringSync('');
  }
  return [
    '--enable-asserts',
    runner,
    if (platform != null && platform.isNotEmpty) ...['-p', platform],
    '--precompiled=$precompiled',
    '--reporter=expanded',
    // Bazel's timeout replaces `package:test`'s 30-second default. Not
    // `none` normally: in `package:test` a suite-level `none` also overrides
    // the timeout a test states on its own case, and that one is the author's.
    // `--debug` waits for a person, so every limit is off then.
    '--timeout=${debug ? 'none' : _suiteTimeout(env)}',
    if (debug) '--pause-after-load',
    '--file-reporter=json:$report',
    if (filter != null && filter.isNotEmpty) ...['--name', filter],
    if (includeTags != null && includeTags.isNotEmpty) ...[
      '--tags',
      includeTags,
    ],
    if (excludeTags != null && excludeTags.isNotEmpty) ...[
      '--exclude-tags',
      excludeTags,
    ],
    if (!debug && totalShards != null && shardIndex != null) ...[
      '--total-shards',
      totalShards,
      '--shard-index',
      shardIndex,
    ],
    // The runner prints the seed it shuffled with, a concrete one for
    // `random` too, straight into the test log.
    if (seed != null) '$_seedFlag$seed',
    if (concurrency != null) '--concurrency=$concurrency',
    testPath,
    ...morePaths,
  ];
}

/// The VM command line for one `package:test` suite run.
List<String> suiteVmCommand({
  required String dart,
  required String runner,
  required String precompiled,
  required String testPath,
  required String report,
  required Map<String, String> env,
  required String? seed,
  bool debug = false,
  List<String> coverageFlags = const [],
  String? platform,
  String? packageConfig,
  String? dartCli,
  String? dartSdkCli,
  List<String> morePaths = const [],
  int? concurrency,
}) => [
  dart,
  ...resolvedExecutableFlags(dartCli, sdkCli: dartSdkCli),
  ...coverageFlags,
  if (debug) ...debugVmServiceFlags,
  if (packageConfig != null) '--packages=$packageConfig',
  ...suiteCommand(
    runner: runner,
    precompiled: precompiled,
    testPath: testPath,
    report: report,
    env: env,
    seed: seed,
    debug: debug,
    platform: platform,
    morePaths: morePaths,
    concurrency: concurrency,
  ),
];

/// Waits for the suite VM, deleting the combined dill it no longer needs.
Future<int> _waitForSuite(Process vm, {required File? combined}) async {
  try {
    return await vm.exitCode;
  } finally {
    if (combined != null) {
      deleteScratchQuietly(combined);
    }
  }
}

/// What is in [file] now, closing it.
List<int> _readAndClose(RandomAccessFile file) {
  try {
    return file.readSync(file.lengthSync());
  } finally {
    file.closeSync();
  }
}

/// Maps the suite's exit code onto Bazel's and writes the JUnit report.
int _finishSuiteRun({
  required int code,
  required List<int> report,
  required String testPath,
  required Map<String, String> env,
  Map<String, String>? group,
}) {
  final (int exitCode, List<String>? lines) = _judgeSuiteRun(
    code: code,
    report: report,
    testPath: testPath,
    env: env,
    group: group,
  );
  if (lines != null) {
    _writeXml(lines, env, suiteName: group == null ? testPath : null);
  }
  return exitCode;
}

/// Writes the JUnit report where Bazel asks for it.
void _writeXml(
  List<String> lines,
  Map<String, String> env, {
  required String? suiteName,
}) {
  final String? xmlOutput = env['XML_OUTPUT_FILE'];
  if (xmlOutput == null) return;
  File(xmlOutput).writeAsStringSync(junitXml(lines, suiteName: suiteName));
}

/// The lines of a report. A process that ended inside a character leaves half
/// of it in the file.
List<String> _reportLines(List<int> report) =>
    const LineSplitter().convert(utf8.decode(report, allowMalformed: true));

/// Maps the suite's exit code onto Bazel's, and returns it with the lines of the
/// report: null where there is none, otherwise with what was found out added.
(int, List<String>?) _judgeSuiteRun({
  required int code,
  required List<int> report,
  required String testPath,
  required Map<String, String> env,
  Map<String, String>? group,
}) {
  // A filter that selects nothing here, or a shard that drew no cases, is not
  // a failure: `bazel test //... --test_filter=x` has to pass every target the
  // filter does not touch.
  final bool selecting =
      env['TESTBRIDGE_TEST_ONLY'] != null || env['TEST_TOTAL_SHARDS'] != null;
  var exitCode = code == _noTestsRan && selecting ? 0 : code;

  // `package:test` writes its report from the start. A run that left none
  // failed already, or ended as if it had passed without having run as one.
  if (report.isEmpty && exitCode != 0) return (exitCode, null);
  List<String> lines = _reportLines(report);
  final List<UnfinishedTest>? unfinished = unfinishedTests(lines);
  if (unfinished != null) {
    if (exitCode == 0) exitCode = 1;
    if (group == null) {
      stderr.writeln(prematureExitMessage(testPath, unfinished));
      lines = withEarlyExitErrors(lines, unfinished, testPath: testPath);
    } else {
      final List<String> paths = [...group.keys];
      final List<String> missing = filesWithoutResult(
        _reportEvents(lines),
        paths,
      );
      final labels = <String>[for (final path in missing) group[path]!];
      stderr.writeln(groupExitMessage(labels, unfinished));
      lines = withEarlyExitGroupErrors(lines, unfinished, missing, paths);
    }
  } else {
    // The exit code is the whole process's: any isolate left over can
    // overwrite the runner's, or end the process with its own.
    if (exitCode == 0) {
      final List<String>? failed = reportedFailures(lines);
      if (failed != null) {
        final subject = group == null
            ? 'dart_test: $testPath'
            : 'dart_test_group: the group';
        stderr.writeln(overruledExitMessage(subject, failed));
        exitCode = 1;
      } else if (code == 0 && !_reportsATest(lines)) {
        // `package:test` ends every run without a test with 79, also when a
        // filter or a shard left nothing to run: a 0 is not its own. A group's
        // files are named below.
        exitCode = _noTestsRan;
        final subject = group == null
            ? 'dart_test: $testPath'
            : 'dart_test_group: the group';
        stderr.writeln(
          '$subject ran no test, although the process ended as if it had '
          'passed.',
        );
        if (group == null) {
          lines = _withSuiteError(lines, testPath, 'no test ran');
        } else if (selecting) {
          // Otherwise every member is named below.
          lines = [
            ...lines,
            ..._missingFileEvents(
              lines,
              [group.keys.first],
              const [],
              'no test ran',
            ),
          ];
        }
      }
    }
    // A member alone ends with 79 when it reports no test; with others that
    // do, only the report tells.
    if (group != null) {
      final List<String> silent = filesWithoutTest(_reportEvents(lines), [
        ...group.keys,
      ], selecting: selecting);
      if (silent.isNotEmpty) {
        stderr.writeln(
          silentMembersMessage([for (final f in silent) group[f]!]),
        );
        if (exitCode == 0) exitCode = 1;
        lines = [
          ...lines,
          ..._missingFileEvents(lines, silent, const [], 'reported no test'),
        ];
      }
    }
  }

  return (exitCode, lines);
}

/// A test the report says started and does not say finished.
typedef UnfinishedTest = ({int id, String name, int time});

/// The events of `package:test`'s JSON report, skipping lines that are not one.
Iterable<Map<String, dynamic>> _reportEvents(List<String> lines) sync* {
  for (final line in lines) {
    if (line.trim().isEmpty) continue;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      continue;
    }
    if (decoded is Map<String, dynamic>) yield decoded;
  }
}

/// The tests still running where the report ends, or null when the report has
/// the `done` event with which `package:test` ends every run.
///
/// A test that calls `exit()` ends the runner's process without it, with
/// whatever exit code the test chose, 0 included.
List<UnfinishedTest>? unfinishedTests(List<String> report) {
  final running = <int, UnfinishedTest>{};
  for (final Map<String, dynamic> event in _reportEvents(report)) {
    switch (event['type']) {
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        final id = test['id'] as int;
        running[id] = (
          id: id,
          name: test['name'] as String,
          time: event['time'] as int,
        );
      case 'testDone':
        running.remove(event['testID']);
      case 'done':
        return null;
    }
  }
  return running.values.toList();
}

/// The tests a finished report records as not passed, or null when it records a
/// passing run.
///
/// A retried test has one `testDone`, with the result of its last attempt. An
/// error after a test's `testDone` is a failure after it had completed, which
/// only the `done` event's `success` sums up.
List<String>? reportedFailures(List<String> report) {
  final names = <int, String>{};
  final done = <int>{};
  final failed = <int>{};
  var success = true;
  for (final Map<String, dynamic> event in _reportEvents(report)) {
    switch (event['type']) {
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        names[test['id'] as int] = test['name'] as String;
      case 'testDone':
        final id = event['testID'] as int;
        done.add(id);
        if (event['result'] != 'success') failed.add(id);
      case 'error' when done.contains(event['testID']):
        failed.add(event['testID'] as int);
      case 'done':
        // Null where the run was cut short, by a signal for one.
        success = event['success'] == true;
    }
  }
  if (success && failed.isEmpty) return null;
  return [for (final id in failed) names[id] ?? 'test $id'];
}

/// What the launcher prints when the report of [subject] shows a failure and
/// the exit code a pass.
String overruledExitMessage(String subject, List<String> failed) {
  final what =
      "$subject failed: package:test's report records a failure, "
      'but the process ended as if it had passed. Something set `exitCode` or '
      'called `exit` after the runner, such as an isolate left over.';
  return [what, for (final name in failed) '  $name'].join('\n');
}

/// What the launcher prints for a run of [testPath] that ended early.
String prematureExitMessage(String testPath, List<UnfinishedTest> unfinished) {
  final what =
      'dart_test: $testPath did not run to the end: the test process exited '
      'before package:test finished, as a call to exit() makes it do.';
  return [
    what,
    if (unfinished.isEmpty)
      'The tests not listed above have no result.'
    else ...[
      'No result for:',
      for (final t in unfinished) '  ${t.name}',
      'nor for any test that had not started.',
    ],
  ].join('\n');
}

bool _hasFailedCase(List<String> report) => _reportEvents(
  report,
).any((event) => event['type'] == 'testDone' && event['result'] != 'success');

/// [report], which ended early, with an error for each test of [unfinished].
///
/// An `exit()` can also take the report's last events with it. Where none is
/// known to be unfinished and none failed, one error for the suite [testPath]
/// is added, so that the XML of a failed target does not claim success.
List<String> withEarlyExitErrors(
  List<String> report,
  List<UnfinishedTest> unfinished, {
  required String testPath,
}) {
  if (unfinished.isNotEmpty) return [...report, ..._errorEvents(unfinished)];
  return _hasFailedCase(report)
      ? report
      : _withSuiteError(report, testPath, _exitedError);
}

/// Whether [report] has a test that `package:test` shows: not one it hides, as
/// it does loading a suite.
bool _reportsATest(List<String> report) =>
    _reportEvents(report)
        .any((event) => event['type'] == 'testDone' && event['hidden'] != true);

/// [report] with an [error] under the name of the suite [testPath].
List<String> _withSuiteError(
  List<String> report,
  String testPath,
  String error,
) {
  var lastId = 0;
  for (final Map<String, dynamic> event in _reportEvents(report)) {
    if (event['type'] == 'testStart') {
      final test = event['test'] as Map<String, dynamic>;
      lastId = math.max(lastId, test['id'] as int);
    }
  }
  final int id = lastId + 1;
  return [
    ...report,
    jsonEncode({
      'type': 'testStart',
      'test': {'id': id, 'name': testPath},
      'time': 0,
    }),
    ..._errorEvents([(id: id, name: testPath, time: 0)], error),
  ];
}

/// What the launcher prints for a group's members [labels] that ran nothing.
String silentMembersMessage(List<String> labels) {
  const what =
      'dart_test_group: these members reported no test, which each fails on its '
      'own (no `test()` declared before `main` returned, `@TestOn` for another '
      'platform, every test excluded by tags, or the run stopped before it got '
      'to them):';
  return [what, for (final label in labels) '  $label'].join('\n');
}

/// What the launcher prints for a group's run that ended early: the members
/// [missing] have no complete result.
String groupExitMessage(List<String> missing, List<UnfinishedTest> unfinished) {
  const what =
      'dart_test_group: the group did not run to the end: the test process '
      'exited before package:test finished, as a call to exit() in any of the '
      'files makes it do.';
  return [
    what,
    if (missing.isEmpty)
      'Every member had reported its tests.'
    else ...[
      'No complete result for:',
      for (final label in missing) '  $label',
    ],
    if (unfinished.isNotEmpty) ...[
      'Running when it ended:',
      for (final t in unfinished) '  ${t.name}',
    ],
  ].join('\n');
}

/// [report] of a group that ended early, with an error for each test of
/// [unfinished] and for each file of [missing]. Where neither names anything
/// and no case failed, the error goes to the first of [files].
List<String> withEarlyExitGroupErrors(
  List<String> report,
  List<UnfinishedTest> unfinished,
  List<String> missing,
  List<String> files,
) {
  final bool nothingShown =
      unfinished.isEmpty && missing.isEmpty && !_hasFailedCase(report);
  return [
    ...report,
    ..._errorEvents(unfinished),
    ..._missingFileEvents(
      report,
      nothingShown ? [files.first] : missing,
      unfinished,
    ),
  ];
}

/// Report events that record as an error each file of [missing] that none of
/// [unfinished] already marks, so that the XML lists every file without a
/// complete result.
List<String> _missingFileEvents(
  List<String> report,
  List<String> missing,
  List<UnfinishedTest> unfinished, [
  String error = _exitedError,
]) {
  final suiteIds = <String, int>{};
  final suiteOf = <int, int>{};
  var lastSuite = -1;
  var lastTest = 0;
  for (final Map<String, dynamic> event in _reportEvents(report)) {
    if (event['type'] == 'suite') {
      final suite = event['suite'] as Map<String, dynamic>;
      final id = suite['id'] as int;
      suiteIds['${suite['path']}'.replaceAll(r'\', '/')] = id;
      lastSuite = math.max(lastSuite, id);
    } else if (event['type'] == 'testStart') {
      final test = event['test'] as Map<String, dynamic>;
      suiteOf[test['id'] as int] = test['suiteID'] as int;
      lastTest = math.max(lastTest, test['id'] as int);
    }
  }
  final Set<int?> marked = {for (final t in unfinished) suiteOf[t.id]};
  final events = <String>[];
  for (final file in missing) {
    final int suite = suiteIds[file] ?? ++lastSuite;
    if (marked.contains(suite)) continue;
    final int test = ++lastTest;
    events.addAll([
      if (!suiteIds.containsKey(file))
        jsonEncode({
          'type': 'suite',
          'suite': {'id': suite, 'path': file},
        }),
      jsonEncode({
        'type': 'testStart',
        'test': {'id': test, 'name': file, 'suiteID': suite},
        'time': 0,
      }),
      ..._errorEvents([(id: test, name: file, time: 0)], error),
    ]);
  }
  return events;
}

const _exitedError = 'did not finish: the test process exited';

/// Report events that record each of [unfinished] as an error, so that the XML
/// does not list a failed target with only passing cases.
List<String> _errorEvents(
  List<UnfinishedTest> unfinished, [
  String error = _exitedError,
]) => [
  for (final t in unfinished) ...[
    jsonEncode({
      'type': 'error',
      'testID': t.id,
      'error': error,
      'stackTrace': '',
    }),
    jsonEncode({
      'type': 'testDone',
      'testID': t.id,
      'result': 'error',
      'time': t.time,
    }),
  ],
];

String? _findManifestFile(Map<String, String> env) {
  final String? fromEnv = env['RUNFILES_MANIFEST_FILE'];
  if (fromEnv != null && fromEnv.isNotEmpty && File(fromEnv).existsSync()) {
    return fromEnv;
  }
  final String? runfilesDir = env['RUNFILES_DIR'];
  if (runfilesDir != null && runfilesDir.isNotEmpty) {
    for (final candidate in [
      '$runfilesDir/MANIFEST',
      '${runfilesDir}_manifest',
    ]) {
      if (File(candidate).existsSync()) return candidate;
    }
  }
  final String exe = Platform.executable;
  for (final candidate in [
    '$exe.runfiles_manifest',
    '$exe.exe.runfiles_manifest',
    '$exe.runfiles/MANIFEST',
    '$exe.exe.runfiles/MANIFEST',
  ]) {
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

String? _workspaceName(Map<String, String> env, String dillKey) {
  final String? fromEnv = env['TEST_WORKSPACE'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  final int slash = dillKey.indexOf('/');
  return slash > 0 ? dillKey.substring(0, slash) : null;
}

Map<String, String> _childRunfilesEnv(
  Map<String, String> env,
  String? manifest,
) {
  final out = <String, String>{};
  final String? runfilesDir = env['RUNFILES_DIR'];
  if (runfilesDir != null &&
      runfilesDir.isNotEmpty &&
      Directory(runfilesDir).existsSync()) {
    out['RUNFILES_DIR'] = Directory(runfilesDir).resolveSymbolicLinksSync();
  } else {
    final String exe = Platform.executable;
    for (final candidate in ['$exe.runfiles', '$exe.exe.runfiles']) {
      if (Directory(candidate).existsSync()) {
        out['RUNFILES_DIR'] = Directory(candidate).resolveSymbolicLinksSync();
        break;
      }
    }
  }
  if (manifest != null) {
    out['RUNFILES_MANIFEST_FILE'] = File(manifest).absolute.path;
  }
  return out;
}

/// Lays out `workspace`'s runfiles under [into] from the lines of a runfiles
/// manifest, each `<runfiles path> <real path>`.
///
/// Where Bazel builds no runfiles tree (Windows by default, or
/// `--noenable_runfiles`) the manifest is all there is, and a test's working
/// directory would hold none of its `data`. A real path that is a directory (a
/// tree artifact is one entry) is copied whole.
void materializeWorkspace({
  required List<String> manifest,
  required String workspace,
  required String into,
}) {
  staging.materializeWorkspace(
    manifest: manifest,
    workspace: workspace,
    into: into,
  );
}

/// Converts `package:test`'s JSON reporter output into JUnit XML, one
/// `testcase` per test the runner did not hide (it hides its own "loading"
/// pseudo-tests unless they fail).
///
/// With a [suiteName] every case is in the one `testsuite` of that name.
/// Without one, the report's own suites are used: one `testsuite` per file.
String junitXml(List<String> lines, {required String? suiteName}) {
  final names = <int, String>{};
  final starts = <int, int>{};
  final paths = <int, String>{};
  final suiteOf = <int, int>{};
  final cases = <_Case>[];
  final byId = <int, _Case>{};
  for (final Map<String, dynamic> event in _reportEvents(lines)) {
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map<String, dynamic>;
        paths[suite['id'] as int] = '${suite['path']}'.replaceAll(r'\', '/');
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        final id = test['id'] as int;
        names[id] = test['name'] as String;
        starts[id] = event['time'] as int;
        if (test['suiteID'] case final int suite) suiteOf[id] = suite;
      case 'error':
        final id = event['testID'] as int;
        final _Case c = byId[id] ??= _Case(id);
        c.errors.add('${event['error']}\n${event['stackTrace']}');
        // After its `testDone`: the case failed after it had completed.
        if (c.done && c.result == 'success') c.result = 'error';
      case 'print':
        final id = event['testID'] as int;
        (byId[id] ??= _Case(id)).output.writeln(event['message']);
      case 'testDone':
        final id = event['testID'] as int;
        final _Case c = byId[id] ??= _Case(id);
        c
          ..done = true
          ..hidden = event['hidden'] as bool? ?? false
          ..skipped = event['skipped'] as bool? ?? false
          ..result = event['result'] as String? ?? 'success'
          ..millis = (event['time'] as int) - (starts[id] ?? 0);
        cases.add(c);
    }
  }

  final List<_Case> shown = [
    for (final c in cases)
      if (!c.hidden || c.result != 'success') c,
  ];
  final out = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<testsuites>');
  if (suiteName != null) {
    _writeTestSuiteElement(out, shown, names: names, suiteName: suiteName);
  } else {
    for (final int suite in paths.keys.toList()..sort()) {
      _writeTestSuiteElement(
        out,
        [
          for (final c in shown)
            if (suiteOf[c.id] == suite) c,
        ],
        names: names,
        suiteName: paths[suite]!,
      );
    }
  }
  out.writeln('</testsuites>');
  return out.toString();
}

/// One `<testsuite>` element holding the [shown] cases.
void _writeTestSuiteElement(
  StringBuffer out,
  List<_Case> shown, {
  required Map<int, String> names,
  required String suiteName,
}) {
  String seconds(int ms) => (ms / 1000).toStringAsFixed(3);
  final int failures = shown.where((c) => c.result == 'failure').length;
  final int errors = shown.where((c) => c.result == 'error').length;
  final int skipped = shown
      .where((c) => c.skipped && c.result == 'success')
      .length;
  final int total = shown.fold<int>(0, (sum, c) => sum + c.millis);

  out.writeln(
    '  <testsuite name="${_attr(suiteName)}" tests="${shown.length}" '
    'failures="$failures" errors="$errors" skipped="$skipped" '
    'time="${seconds(total)}">',
  );
  for (final c in shown) {
    _writeTestCaseElement(
      out,
      c,
      names: names,
      suiteName: suiteName,
      seconds: seconds,
    );
  }
  out.writeln('  </testsuite>');
}

/// One `<testcase>` element for a shown case: open tag, skipped/failure
/// details, captured output, and close tag.
void _writeTestCaseElement(
  StringBuffer out,
  _Case c, {
  required Map<int, String> names,
  required String suiteName,
  required String Function(int) seconds,
}) {
  out.write(
    '    <testcase name="${_attr(names[c.id] ?? 'test ${c.id}')}" '
    'classname="${_attr(suiteName)}" time="${seconds(c.millis)}">',
  );
  if (c.skipped && c.result == 'success') {
    out.write('<skipped/>');
  } else if (c.result != 'success') {
    final tag = c.result == 'failure' ? 'failure' : 'error';
    final String message = c.errors.isEmpty ? c.result : c.errors.first;
    out.write(
      '<$tag message="${_attr(message.split('\n').first)}">'
      '${_text(c.errors.join('\n'))}</$tag>',
    );
  }
  if (c.output.isNotEmpty) {
    out.write('<system-out>${_text(c.output.toString())}</system-out>');
  }
  out.writeln('</testcase>');
}

class _Case {
  _Case(this.id);

  final int id;
  final List<String> errors = [];
  final StringBuffer output = StringBuffer();
  bool done = false;
  bool hidden = false;
  bool skipped = false;
  String result = 'success';
  int millis = 0;
}

/// What XML 1.0 has no way to write, not even as a character reference.
final _notXml = RegExp('[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]');

String _text(String s) => s
    .replaceAll(_notXml, '\uFFFD')
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');

String _attr(String s) => _text(s).replaceAll('"', '&quot;');
