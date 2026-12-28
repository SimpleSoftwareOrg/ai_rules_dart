/// Host environment checks for `@rules_flutter//tools/doctor`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

/// Minimum supported Bazel major version.
const int minBazelMajor = 9;

/// Severity reported for a single doctor check.
enum CheckStatus {
  /// Check passed.
  ok('ok'),

  /// Non-fatal issue; builds may still succeed.
  warning('warning'),

  /// Blocking problem; doctor exits with 1.
  fail('fail');

  const CheckStatus(this.label);

  /// Display tag printed before the check summary.
  final String label;
}

/// Result of one host check in [runDoctor].
class DoctorCheckResult {
  /// Creates a check result.
  const DoctorCheckResult({
    required this.name,
    required this.status,
    required this.summary,
    this.fix,
  });

  /// Short check name.
  final String name;

  /// Outcome severity.
  final CheckStatus status;

  /// One-line human summary.
  final String summary;

  /// Optional one-line remediation command or instruction.
  final String? fix;
}

/// Parsed `@flutter_cli_sdk//:cli_info.json` metadata needed by doctor.
class DoctorSdkMetadata {
  /// Creates SDK metadata.
  const DoctorSdkMetadata({
    required this.version,
    required this.localPath,
    required this.isCustom,
  });

  /// Parses JSON text from `cli_info.json`.
  factory DoctorSdkMetadata.fromJson(String jsonText) {
    final Object? decoded = jsonDecode(jsonText);
    if (decoded is! Map<String, Object?>) {
      return const DoctorSdkMetadata(
        version: '',
        localPath: '',
        isCustom: false,
      );
    }
    return DoctorSdkMetadata(
      version: (decoded['version'] as String?) ?? '',
      localPath: (decoded['local_path'] as String?) ?? '',
      isCustom: (decoded['is_custom'] as bool?) ?? false,
    );
  }

  /// Pinned Flutter release version, or empty when `local_path` is used.
  final String version;

  /// Configured `flutter.toolchain(local_path = ...)`, or empty.
  final String localPath;

  /// Whether [version] came from `flutter.version(...)`.
  final bool isCustom;
}

/// Callback executing a host tool (injectable for unit tests).
typedef CommandRunner = Future<ProcessResult> Function(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
});

/// Parsed CLI options for `bazel run @rules_flutter//tools/doctor`.
class DoctorOptions {
  /// Creates parsed options.
  const DoctorOptions({
    this.workspace,
    this.bazel,
    this.cliInfo,
    this.help = false,
  });

  /// Parses [argv]; throws [FormatException] on unknown flags.
  factory DoctorOptions.parse(List<String> argv) {
    String? workspace;
    String? bazel;
    String? cliInfo;
    var help = false;
    for (var i = 0; i < argv.length; i++) {
      final String arg = argv[i];
      if (arg == '-h' || arg == '--help') {
        help = true;
      } else if (arg == '--workspace') {
        if (i + 1 >= argv.length) {
          throw const FormatException('--workspace requires a directory path.');
        }
        workspace = argv[++i];
      } else if (arg.startsWith('--workspace=')) {
        workspace = arg.substring('--workspace='.length);
      } else if (arg == '--bazel') {
        if (i + 1 >= argv.length) {
          throw const FormatException('--bazel requires an executable path.');
        }
        bazel = argv[++i];
      } else if (arg.startsWith('--bazel=')) {
        bazel = arg.substring('--bazel='.length);
      } else if (arg == '--cli-info') {
        if (i + 1 >= argv.length) {
          throw const FormatException('--cli-info requires an rlocation path.');
        }
        cliInfo = argv[++i];
      } else if (arg.startsWith('--cli-info=')) {
        cliInfo = arg.substring('--cli-info='.length);
      } else {
        throw FormatException('unknown option: $arg');
      }
    }
    return DoctorOptions(
      workspace: workspace,
      bazel: bazel,
      cliInfo: cliInfo,
      help: help,
    );
  }

  /// Optional override of the workspace directory.
  final String? workspace;

  /// Optional override of the Bazel executable.
  final String? bazel;

  /// Runfiles rlocation of `@flutter_cli_sdk//:cli_info.json`.
  final String? cliInfo;

  /// Whether `--help` / `-h` was passed.
  final bool help;
}

/// Usage help printed for `--help` and CLI parse failures.
const String doctorUsage = r'''
Usage: bazel run @rules_flutter//tools/doctor -- [options]

Checks whether this host and workspace satisfy rules_flutter's requirements,
and lists the apps that `bazel test //...` compiles for release, without
starting a Bazel build or hitting the network.

Options:
  --workspace=<dir>  Workspace directory to inspect (default: $BUILD_WORKSPACE_DIRECTORY)
  --bazel=<path>     Bazel executable to query for version (default: $BAZEL or bazel)
  -h, --help         Show this help message
''';

/// Runs the doctor checks and prints results to [out] (errors to [err]).
///
/// Returns `1` when any check reports [CheckStatus.fail], `0` otherwise
/// (`2` on CLI argument errors).
Future<int> runDoctor(
  List<String> argv, {
  Map<String, String>? environment,
  String? operatingSystem,
  String? dartVersionOverride,
  DoctorSdkMetadata? sdkMetadata,
  CommandRunner? runner,
  StringSink? out,
  StringSink? err,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final String os = operatingSystem ?? Platform.operatingSystem;
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;

  final DoctorOptions options;
  try {
    options = DoctorOptions.parse(argv);
  } on FormatException catch (e) {
    stderrSink.writeln('doctor: ${e.message}');
    stderrSink.write(doctorUsage);
    return 2;
  }
  if (options.help) {
    stdoutSink.write(doctorUsage);
    return 0;
  }

  final String workspace = _resolveWorkspace(options.workspace, env);
  final String bazelExe =
      options.bazel ??
      ((env['BAZEL'] != null && env['BAZEL']!.isNotEmpty)
          ? env['BAZEL']!
          : 'bazel');
  final CommandRunner runCmd = runner ?? _defaultRunner;

  final DoctorSdkMetadata? resolvedSdk =
      sdkMetadata ?? _loadCliSdkMetadata(options.cliInfo, env);
  final String dartVer = dartVersionOverride ?? _currentDartVersion();
  stdoutSink.writeln(
    formatToolchainBanner(
      resolvedSdk,
      dartVersion: dartVer,
      workspace: workspace,
    ),
  );

  final results = <DoctorCheckResult>[
    await checkBazelVersion(
      bazelExecutable: bazelExe,
      workspace: workspace,
      environment: env,
      runner: runCmd,
    ),
    await checkAndroidSdk(
      workspace: workspace,
      environment: env,
      operatingSystem: os,
    ),
    await checkAppleToolchain(
      operatingSystem: os,
      environment: env,
      runner: runCmd,
    ),
    if (File(_joinPath(workspace, 'MODULE.bazel')).existsSync())
      await checkReleaseApps(
        bazelExecutable: bazelExe,
        workspace: workspace,
        environment: env,
        os: os,
        runner: runCmd,
      ),
  ];

  var hasFailure = false;
  for (final result in results) {
    stdoutSink.writeln(
      '[${result.status.label}] ${result.name}: ${result.summary}',
    );
    if (result.fix != null && result.fix!.isNotEmpty) {
      stdoutSink.writeln('  Fix: ${result.fix}');
    }
    if (result.status == CheckStatus.fail) {
      hasFailure = true;
    }
  }
  return hasFailure ? 1 : 0;
}

/// Formats the pinned Flutter and Dart SDK version summary line.
String formatToolchainBanner(
  DoctorSdkMetadata? sdk, {
  required String dartVersion,
  required String workspace,
}) {
  if (sdk == null) {
    return 'Flutter toolchain: unknown (Dart $dartVersion)';
  }
  if (sdk.version.isNotEmpty) {
    final suffix = sdk.isCustom ? ' [custom]' : '';
    return 'Flutter toolchain: ${sdk.version}$suffix (Dart $dartVersion)';
  }
  if (sdk.localPath.isNotEmpty) {
    final String resolved = _isAbsolutePath(sdk.localPath)
        ? sdk.localPath
        : _joinPath(workspace, sdk.localPath);
    final String? localVer = _readLocalFlutterVersion(resolved);
    final String label = localVer != null
        ? '$localVer at ${sdk.localPath}'
        : sdk.localPath;
    return 'Flutter toolchain: local ($label, Dart $dartVersion)';
  }
  return 'Flutter toolchain: unknown (Dart $dartVersion)';
}

/// Checks that [bazelExecutable] reports Bazel 9 or newer.
Future<DoctorCheckResult> checkBazelVersion({
  required String bazelExecutable,
  required String workspace,
  required Map<String, String> environment,
  required CommandRunner runner,
}) async {
  final ProcessResult res;
  try {
    res = await runner(
      bazelExecutable,
      const <String>['--version'],
      workingDirectory: workspace,
      environment: environment,
    );
  } on ProcessException catch (e) {
    return DoctorCheckResult(
      name: 'Bazel',
      status: CheckStatus.fail,
      summary: 'cannot run "$bazelExecutable --version" (${e.message})',
      fix: 'Install Bazel $minBazelMajor+ on PATH or pass --bazel=<path>.',
    );
  }
  final String combined = '${res.stdout}\n${res.stderr}'.trim();
  if (res.exitCode != 0) {
    return DoctorCheckResult(
      name: 'Bazel',
      status: CheckStatus.fail,
      summary:
          '"$bazelExecutable --version" exited with ${res.exitCode}'
          '${combined.isEmpty ? '' : ': $combined'}',
      fix: 'Install Bazel $minBazelMajor+ (see .bazelversion).',
    );
  }
  final ({String version, int major})? parsed = parseBazelVersion(combined);
  if (parsed == null) {
    return DoctorCheckResult(
      name: 'Bazel',
      status: CheckStatus.warning,
      summary:
          'unrecognized version output'
          '${combined.isEmpty ? '' : ' ($combined)'}',
      fix: 'Ensure Bazel $minBazelMajor or newer is installed.',
    );
  }
  if (parsed.major < minBazelMajor) {
    return DoctorCheckResult(
      name: 'Bazel',
      status: CheckStatus.fail,
      summary: '${parsed.version} (below Bazel $minBazelMajor)',
      fix: 'Install Bazel $minBazelMajor or newer (update .bazelversion).',
    );
  }
  return DoctorCheckResult(
    name: 'Bazel',
    status: CheckStatus.ok,
    summary: parsed.version,
  );
}

/// Parses `bazel <ver>` or `Build label: <ver>` into `(version, major)`.
({String version, int major})? parseBazelVersion(String output) {
  final RegExpMatch? labelMatch = RegExp(
    r'(?:^|\n)\s*(?:bazel|Build label:)\s+([0-9]+(?:\.[0-9]+)*[^\s]*)',
  ).firstMatch(output);
  if (labelMatch == null) return null;
  final String full = labelMatch.group(1)!;
  final RegExpMatch? majorMatch = RegExp('^([0-9]+)').firstMatch(full);
  if (majorMatch == null) return null;
  final int? major = int.tryParse(majorMatch.group(1)!);
  if (major == null) return null;
  return (version: full, major: major);
}

/// Checks Android SDK requirements when `android_model.json` exists in [workspace].
Future<DoctorCheckResult> checkAndroidSdk({
  required String workspace,
  required Map<String, String> environment,
  required String operatingSystem,
}) async {
  final List<File> pins = findAndroidModelPins(workspace);
  if (pins.isEmpty) {
    return const DoctorCheckResult(
      name: 'Android SDK',
      status: CheckStatus.ok,
      summary: 'not required (no android_model.json found)',
    );
  }

  final neededPlatforms = <String>{};
  final neededBuildTools = <String>{};
  final neededNdks = <String>{};
  for (final pin in pins) {
    final Object? decoded;
    try {
      decoded = jsonDecode(pin.readAsStringSync());
    } on FormatException catch (e) {
      return DoctorCheckResult(
        name: 'Android SDK',
        status: CheckStatus.fail,
        summary: 'invalid ${pin.path} (${e.message})',
        fix: 'Re-generate ${pin.path} with bazel run //:android_pin.',
      );
    }
    if (decoded is! Map<String, Object?>) continue;
    final Object? projects = decoded['projects'];
    if (projects is! Map<String, Object?>) continue;
    for (final Object? rawProject in projects.values) {
      if (rawProject is! Map<String, Object?>) continue;
      final Object? compileSdk = rawProject['compile_sdk'];
      if (compileSdk is String && compileSdk.isNotEmpty) {
        neededPlatforms.add(compileSdk);
      }
      final Object? buildTools = rawProject['build_tools'];
      if (buildTools is String && buildTools.isNotEmpty) {
        neededBuildTools.add(buildTools);
      }
      if (rawProject['type'] == 'application') {
        final Object? ndk = rawProject['ndk_version'];
        if (ndk is String && ndk.isNotEmpty) {
          neededNdks.add(ndk);
        }
      }
    }
  }

  final String rawHome = environment['ANDROID_HOME'] ?? '';
  final String rawSdkRoot = environment['ANDROID_SDK_ROOT'] ?? '';
  final sdk = rawHome.isNotEmpty ? rawHome : rawSdkRoot;
  if (sdk.isEmpty) {
    final List<String> allPackages = _sdkManagerPackages(
      neededPlatforms,
      neededBuildTools,
      neededNdks,
    );
    final pkgNote = allPackages.isEmpty
        ? ''
        : ' (pin requires ${allPackages.join(', ')})';
    return DoctorCheckResult(
      name: 'Android SDK',
      status: CheckStatus.fail,
      summary: 'ANDROID_HOME is not set$pkgNote',
      fix: 'Set ANDROID_HOME=<path-to-android-sdk> (or pass --repo_env=ANDROID_HOME=<path>).',
    );
  }

  if (!Directory(sdk).existsSync()) {
    return DoctorCheckResult(
      name: 'Android SDK',
      status: CheckStatus.fail,
      summary: 'ANDROID_HOME points to missing directory: $sdk',
      fix:
          'Install the Android SDK at $sdk or point ANDROID_HOME to a valid SDK.',
    );
  }

  final missing = <String>[];
  for (final String platform in neededPlatforms.toList()..sort()) {
    if (!File(_joinPath(sdk, 'platforms/$platform/android.jar')).existsSync()) {
      missing.add('platforms;$platform');
    }
  }
  for (final String tools in neededBuildTools.toList()..sort()) {
    if (!Directory(_joinPath(sdk, 'build-tools/$tools')).existsSync()) {
      missing.add('build-tools;$tools');
    }
  }
  final String? ndkHost = _ndkHostTag(operatingSystem);
  final exeSuffix = operatingSystem == 'windows' ? '.exe' : '';
  for (final String ndk in neededNdks.toList()..sort()) {
    final bool exists = ndkHost != null
        ? File(
            _joinPath(
              sdk,
              'ndk/$ndk/toolchains/llvm/prebuilt/$ndkHost/bin/llvm-strip$exeSuffix',
            ),
          ).existsSync()
        : Directory(_joinPath(sdk, 'ndk/$ndk')).existsSync();
    if (!exists) {
      missing.add('ndk;$ndk');
    }
  }

  if (missing.isNotEmpty) {
    final String args = missing.map((String p) => '"$p"').join(' ');
    return DoctorCheckResult(
      name: 'Android SDK',
      status: CheckStatus.fail,
      summary: '$sdk is missing ${missing.join(', ')}',
      fix: 'sdkmanager $args',
    );
  }

  return DoctorCheckResult(
    name: 'Android SDK',
    status: CheckStatus.ok,
    summary:
        '$sdk (${pins.length} pin${pins.length == 1 ? '' : 's'} satisfied)',
  );
}

/// Finds `android_model.json` files in [workspace] (shallow search, skipping build dirs).
List<File> findAndroidModelPins(String workspace) {
  final root = Directory(workspace);
  if (!root.existsSync()) return const <File>[];
  final found = <File>[];
  void walk(Directory dir, int depth) {
    final candidate = File(_joinPath(dir.path, 'android_model.json'));
    if (candidate.existsSync()) {
      found.add(candidate);
    }
    if (depth >= 3) return;
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    entries.sort(
      (FileSystemEntity a, FileSystemEntity b) => a.path.compareTo(b.path),
    );
    for (final entity in entries) {
      if (entity is! Directory) continue;
      final String base = _basename(entity.path);
      if (base.isEmpty ||
          base.startsWith('.') ||
          base.startsWith('bazel-') ||
          base == 'build' ||
          base == 'e2e' ||
          base == 'node_modules') {
        continue;
      }
      walk(entity, depth + 1);
    }
  }

  walk(root, 0);
  return found;
}

/// Checks Xcode availability on macOS; skipped on non-macOS hosts.
Future<DoctorCheckResult> checkAppleToolchain({
  required String operatingSystem,
  required Map<String, String> environment,
  required CommandRunner runner,
}) async {
  if (operatingSystem != 'macos') {
    return DoctorCheckResult(
      name: 'Apple (Xcode)',
      status: CheckStatus.ok,
      summary: 'skipped on $operatingSystem',
    );
  }

  final ProcessResult selectRes;
  try {
    selectRes = await runner(
      'xcode-select',
      const <String>['-p'],
      environment: environment,
    );
  } on ProcessException catch (e) {
    return DoctorCheckResult(
      name: 'Apple (Xcode)',
      status: CheckStatus.fail,
      summary: 'xcode-select -p failed (${e.message})',
      fix: 'Install Xcode and run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.',
    );
  }
  final String devDir = '${selectRes.stdout}'.trim();
  if (selectRes.exitCode != 0 || devDir.isEmpty) {
    return const DoctorCheckResult(
      name: 'Apple (Xcode)',
      status: CheckStatus.fail,
      summary: 'no active Xcode developer directory (`xcode-select -p` failed)',
      fix: 'Install Xcode and run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.',
    );
  }

  final ProcessResult xcodeRes;
  try {
    xcodeRes = await runner(
      'xcodebuild',
      const <String>['-version'],
      environment: environment,
    );
  } on ProcessException catch (e) {
    return DoctorCheckResult(
      name: 'Apple (Xcode)',
      status: CheckStatus.fail,
      summary: 'xcodebuild -version failed (${e.message})',
      fix: 'Install full Xcode (not only Command Line Tools) and run `sudo xcodebuild -license accept`.',
    );
  }
  final String out = '${xcodeRes.stdout}'.trim();
  if (xcodeRes.exitCode != 0 || out.isEmpty) {
    return const DoctorCheckResult(
      name: 'Apple (Xcode)',
      status: CheckStatus.fail,
      summary: '`xcodebuild -version` failed (Command Line Tools alone cannot build Apple apps)',
      fix: 'Install full Xcode and point xcode-select to /Applications/Xcode.app/Contents/Developer.',
    );
  }

  final String firstLine = const LineSplitter().convert(out).first.trim();
  return DoctorCheckResult(
    name: 'Apple (Xcode)',
    status: CheckStatus.ok,
    summary: '$firstLine ($devDir)',
  );
}

/// The apps under `//...` that a wildcard compiles for release: without the tag
/// `manual`, not an Android app of a debug variant, and not limited to another
/// system than [os] by its `target_compatible_with`.
String releaseAppsQuery(String os) {
  final here = os == 'macos' ? '(macos|osx)' : os;
  return '(kind("^(ios_application|macos_application|flutter_linux_bundle_rule|'
      'flutter_windows_bundle_rule|flutter_web_bundle|'
      '_?flutter_application(_rule)?) ", //...)'
      r' union attr("flutter_mode", "^(profile|release)$", kind("^rdf_apk ", //...)))'
      r' except attr("tags", "[\[ ]manual[,\]]", //...)'
      ' except (attr("target_compatible_with", "//os:", //...)'
      ' except attr("target_compatible_with", "//os:$here\\b", //...))';
}

/// Lists the apps that `bazel build //...` and `bazel test //...` compile for
/// release.
Future<DoctorCheckResult> checkReleaseApps({
  required String bazelExecutable,
  required String workspace,
  required Map<String, String> environment,
  required String os,
  required CommandRunner runner,
}) async {
  const name = 'Release builds';
  Future<ProcessResult> bazel(List<String> args) => runner(
    bazelExecutable,
    args,
    workingDirectory: workspace,
    environment: environment,
  );

  final ProcessResult query;
  try {
    final ProcessResult mode = await bazel(const <String>[
      'info',
      '--show_make_env',
      'COMPILATION_MODE',
    ]);
    if ('${mode.stdout}'.trim().endsWith('dbg')) {
      return const DoctorCheckResult(
        name: name,
        status: CheckStatus.ok,
        summary: 'none by accident, .bazelrc makes debug builds the default',
      );
    }
    query = await bazel(<String>[
      'query',
      '--nofetch',
      '--keep_going',
      '--output=streamed_jsonproto',
      releaseAppsQuery(os),
    ]);
  } on ProcessException catch (e) {
    return DoctorCheckResult(
      name: name,
      status: CheckStatus.warning,
      summary: 'not checked, cannot run "$bazelExecutable" (${e.message})',
    );
  }

  final List<String> apps = parseReleaseApps('${query.stdout}');
  final partial = query.exitCode == 0
      ? ''
      : ' (not all packages load: run `bazel query //...` to see why)';
  if (apps.isEmpty) {
    return DoctorCheckResult(
      name: name,
      status: query.exitCode == 0 ? CheckStatus.ok : CheckStatus.warning,
      summary: '`bazel test //...` compiles no app for release$partial',
    );
  }
  return DoctorCheckResult(
    name: name,
    status: CheckStatus.warning,
    summary:
        '`bazel test //...` compiles ${apps.length} '
        'app${apps.length == 1 ? '' : 's'} for release$partial:\n'
        '${apps.map((String a) => '    $a').join('\n')}',
    fix:
        'Add `tags = ["manual"],` to each, and build the app by name '
        '(`bazel build -c dbg //:<app>`) where you check that it builds.',
  );
}

/// The apps in the `streamed_jsonproto` output of a `bazel query`, each as the
/// target its BUILD file names and the line it is on.
List<String> parseReleaseApps(String output) {
  final apps = <String>{};
  for (final String line in const LineSplitter().convert(output)) {
    if (!line.startsWith('{')) continue;
    final Object? target = jsonDecode(line);
    if (target case {
      'rule': {'name': final String label} && final Map<String, Object?> rule,
    }) {
      final int colon = label.lastIndexOf(':');
      // The app that `flutter_integration_test` builds is part of the test.
      if (label.startsWith('__', colon + 1)) continue;
      var written = label;
      if (rule['attribute'] case final List<Object?> attributes) {
        for (final attribute in attributes) {
          if (attribute
              case {
                'name': 'generator_name',
                'stringValue': final String macro,
              }
              when macro.isNotEmpty) {
            written = '${label.substring(0, colon + 1)}$macro';
          }
        }
      }
      final String location = switch (rule['location']) {
        final String at =>
          RegExp(r'[^/\\]+:\d+(?=:\d+$)').stringMatch(at) ?? '',
        _ => '',
      };
      apps.add(location.isEmpty ? written : '$written ($location)');
    }
  }
  return apps.toList()..sort();
}

List<String> _sdkManagerPackages(
  Set<String> platforms,
  Set<String> buildTools,
  Set<String> ndks,
) => <String>[
  for (final String p in platforms.toList()..sort()) 'platforms;$p',
  for (final String b in buildTools.toList()..sort()) 'build-tools;$b',
  for (final String n in ndks.toList()..sort()) 'ndk;$n',
];

String? _ndkHostTag(String os) => switch (os) {
  'linux' => 'linux-x86_64',
  'macos' => 'darwin-x86_64',
  'windows' => 'windows-x86_64',
  _ => null,
};

String _resolveWorkspace(String? flag, Map<String, String> env) {
  if (flag != null && flag.isNotEmpty) return flag;
  final String? bwd = env['BUILD_WORKSPACE_DIRECTORY'];
  if (bwd != null && bwd.isNotEmpty) return bwd;
  return Directory.current.path;
}

DoctorSdkMetadata? _loadCliSdkMetadata(
  String? cliInfoRlocation,
  Map<String, String> env,
) {
  final String? infoLoc =
      (cliInfoRlocation != null && cliInfoRlocation.isNotEmpty)
      ? cliInfoRlocation
      : env['FLUTTER_CLI_INFO'];
  if (infoLoc == null || infoLoc.isEmpty) return null;
  try {
    final runfiles = Runfiles.create();
    final String path = runfiles.rlocation(infoLoc);
    final file = File(path);
    if (!file.existsSync()) return null;
    return DoctorSdkMetadata.fromJson(file.readAsStringSync());
  } on Object {
    return null;
  }
}

String _currentDartVersion() {
  final String raw = Platform.version.trim();
  final int space = raw.indexOf(' ');
  return space == -1 ? raw : raw.substring(0, space);
}

String? _readLocalFlutterVersion(String sdkRoot) {
  final jsonFile = File(_joinPath(sdkRoot, 'bin/cache/flutter.version.json'));
  if (jsonFile.existsSync()) {
    try {
      final Object? decoded = jsonDecode(jsonFile.readAsStringSync());
      if (decoded is Map<String, Object?>) {
        final Object? v =
            decoded['flutterVersion'] ?? decoded['frameworkVersion'];
        if (v is String && v.isNotEmpty) return v;
      }
    } on FormatException {
      return null;
    }
  }
  final plain = File(_joinPath(sdkRoot, 'version'));
  if (!plain.existsSync()) return null;
  final String text = plain.readAsStringSync().trim();
  return text.isEmpty ? null : text;
}

Future<ProcessResult> _defaultRunner(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
}) => Process.run(
  executable,
  args,
  workingDirectory: workingDirectory,
  environment: environment,
  includeParentEnvironment: false,
);

String _joinPath(String base, String rel) {
  if (base.isEmpty) return rel;
  final String cleanRel = rel.replaceAll('/', Platform.pathSeparator);
  if (base.endsWith('/') || base.endsWith(r'\')) {
    return '$base$cleanRel';
  }
  return '$base${Platform.pathSeparator}$cleanRel';
}

String _basename(String path) {
  final String trimmed = path.replaceAll(RegExp(r'[/\\]+$'), '');
  final int idx = trimmed.lastIndexOf(RegExp(r'[/\\]'));
  return idx == -1 ? trimmed : trimmed.substring(idx + 1);
}

bool _isAbsolutePath(String path) =>
    path.startsWith('/') ||
    path.startsWith(r'\') ||
    RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path);
