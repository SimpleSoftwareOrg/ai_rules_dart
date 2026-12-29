/// End-to-end proof for `@rules_flutter//tools/init` on fresh `flutter create`
/// projects.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

/// Environment variables of an outer `bazel run` that nested Bazel calls must
/// not inherit.
const List<String> outerBazelEnvironment = <String>[
  'BUILD_WORKSPACE_DIRECTORY',
  'BUILD_WORKING_DIRECTORY',
  'BAZELISK_SKIP_WRAPPER',
  'RUNFILES_DIR',
  'RUNFILES_MANIFEST_FILE',
  'JAVA_RUNFILES',
  'TEST_SRCDIR',
  'TEST_TMPDIR',
  'TEST_UNDECLARED_OUTPUTS_DIR',
  'TEST_BINARY',
  'TEST_TARGET',
  'TEST_WORKSPACE',
  'XML_OUTPUT_FILE',
];

/// One supported Flutter release line and the release version selected for it.
class FlutterLineRelease {
  /// Creates a [FlutterLineRelease].
  const FlutterLineRelease({required this.line, required this.version});

  /// The release line, `<major>.<minor>`.
  final String line;

  /// The highest listed Flutter release of [line].
  final String version;

  /// JSON-serializable map of this entry.
  Map<String, String> toJson() => <String, String>{
    'line': line,
    'version': version,
  };
}

/// A snippet `init` printed for an existing file it refused to overwrite.
class InitFileAddition {
  /// Creates an [InitFileAddition].
  const InitFileAddition({required this.path, required this.snippet});

  /// Project-relative path named by `init`.
  final String path;

  /// Exact text `init` printed to add to that file.
  final String snippet;
}

/// One command printed by `init` under `Next commands:`.
class InitCommand {
  /// Creates an [InitCommand].
  const InitCommand({required this.raw, required this.tokens});

  /// The command line without its trailing `#` comment.
  final String raw;

  /// Whitespace-separated command tokens.
  final List<String> tokens;

  bool get _isBazel =>
      tokens.isNotEmpty &&
      (tokens.first == 'bazel' || p.basename(tokens.first) == 'bazel');

  bool get _isFlutter =>
      tokens.isNotEmpty &&
      (tokens.first == 'flutter' || p.basename(tokens.first) == 'flutter');

  /// The Bazel subcommand (`run`, `build`, `test`, ...), or `null`.
  String? get bazelSubcommand {
    if (!_isBazel) return null;
    for (var i = 1; i < tokens.length; i++) {
      if (!tokens[i].startsWith('-')) return tokens[i];
    }
    return null;
  }

  /// Whether this is `bazel build ...`.
  bool get isBazelBuild => bazelSubcommand == 'build';

  /// Whether this is `bazel test ...`.
  bool get isBazelTest => bazelSubcommand == 'test';

  /// Whether this is `bazel run ...`.
  bool get isBazelRun => bazelSubcommand == 'run';

  /// Whether this is `flutter ...`.
  bool get isFlutterCommand => _isFlutter;
}

/// Parsed stdout of `bazel run @rules_flutter//tools/init`.
class InitOutput {
  /// Creates an [InitOutput].
  const InitOutput({required this.additions, required this.commands});

  /// Additions keyed by project-relative path.
  final Map<String, InitFileAddition> additions;

  /// Commands under `Next commands:`, in printed order.
  final List<InitCommand> commands;
}

/// Commands `init` printed, grouped by when the end-to-end run executes them.
class InitRunPlan {
  /// Creates an [InitRunPlan].
  const InitRunPlan({
    required this.preparation,
    required this.tests,
    required this.builds,
  });

  /// Commands that prepare the project (pins, Gazelle, pub get).
  final List<InitCommand> preparation;

  /// Commands that run the project's tests.
  final List<InitCommand> tests;

  /// Commands that build the app's platform targets.
  final List<InitCommand> builds;
}

/// Parsed options for the `init_e2e` tool.
class InitE2eOptions {
  /// Creates [InitE2eOptions].
  const InitE2eOptions({
    required this.line,
    required this.outDir,
    required this.rulesFlutter,
    required this.rulesDart,
    required this.bazel,
    required this.org,
    required this.projectName,
    required this.matrix,
    required this.help,
    this.template = 'app',
  });

  /// Flutter release line to prove.
  final String? line;

  /// Scratch output directory outside the checkout.
  final String? outDir;

  /// Checkout's `rules_flutter/` directory.
  final String rulesFlutter;

  /// Checkout's `rules_dart/` directory.
  final String rulesDart;

  /// Bazel executable.
  final String bazel;

  /// Application organization passed to `flutter create`.
  final String org;

  /// Project name passed to `flutter create`.
  final String projectName;

  /// Whether to print the supported matrix as JSON.
  final bool matrix;

  /// Whether help was requested.
  final bool help;

  /// Flutter project template passed to `flutter create -t`.
  final String template;
}

/// Flutter project templates accepted by `--template`.
const List<String> initE2eTemplates = <String>[
  'app',
  'package',
  'plugin',
  'plugin_ffi',
];

/// Platform folders passed to `flutter create --platforms` for [template].
///
/// Returns `null` when `flutter create` must not receive `--platforms`.
List<String>? flutterCreatePlatforms(String template) {
  switch (template) {
    case 'app':
      return <String>['android', 'web', 'linux'];
    case 'plugin':
    case 'plugin_ffi':
      return <String>['android', 'linux'];
    case 'package':
      return null;
    default:
      throw ArgumentError.value(template, 'template');
  }
}

/// Builds the `flutter create` arguments for a project of [template].
List<String> buildFlutterCreateArgs({
  required String template,
  required String org,
  required String projectName,
  required String projectDir,
}) {
  final List<String>? platforms = flutterCreatePlatforms(template);
  return <String>[
    'create',
    '-t',
    template,
    if (platforms != null) '--platforms=${platforms.join(',')}',
    '--org',
    org,
    '--project-name',
    projectName,
    projectDir,
  ];
}

/// Build platforms required in `init` output for [template].
List<String> initBuildPlatformsForTemplate(String template) {
  switch (template) {
    case 'app':
      return <String>['android', 'linux', 'web'];
    case 'package':
    case 'plugin':
    case 'plugin_ffi':
      return <String>[];
    default:
      throw ArgumentError.value(template, 'template');
  }
}

/// Error raised by an end-to-end `init` run.
class InitE2eException implements Exception {
  /// Creates an [InitE2eException].
  const InitE2eException(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => message;
}

/// Extracts the keys of a top-level Starlark dictionary assignment.
List<String> _starlarkDictKeys(String text, String marker) {
  final List<String> lines = text.split(RegExp(r'\r?\n'));
  final keyPattern = RegExp(r'^\s*"([^"]+)"\s*:\s*struct\(');
  final keys = <String>[];
  var inside = false;
  for (final line in lines) {
    if (!inside) {
      if (line.trim() == marker) inside = true;
      continue;
    }
    if (line.startsWith('}')) break;
    final Match? match = keyPattern.firstMatch(line);
    if (match != null) keys.add(match.group(1)!);
  }
  if (!inside) {
    throw FormatException('could not find `$marker` in the Starlark source');
  }
  return keys;
}

(int, int, int)? _parseRelease(String version) {
  final RegExpMatch? match = RegExp(
    r'^([0-9]+)\.([0-9]+)\.([0-9]+)$',
  ).firstMatch(version);
  if (match == null) return null;
  return (
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
  );
}

(int, int)? _parseLine(String line) {
  final RegExpMatch? match = RegExp(
    r'^([0-9]+)\.([0-9]+)$',
  ).firstMatch(line);
  if (match == null) return null;
  return (int.parse(match.group(1)!), int.parse(match.group(2)!));
}

/// Resolves each supported Flutter line from the checkout's SDK tables.
List<FlutterLineRelease> parseFlutterLineReleases(
  String sdkLinesBzl,
  String versionsBzl,
) {
  final List<String> lineKeys = _starlarkDictKeys(
    sdkLinesBzl,
    'FLUTTER_SDK_LINES = {',
  );
  final List<String> versionKeys = _starlarkDictKeys(
    versionsBzl,
    'FLUTTER_VERSIONS = {',
  );
  final versionsByLine = <String, List<String>>{};
  for (final version in versionKeys) {
    final (int, int, int)? parsed = _parseRelease(version);
    if (parsed == null) continue;
    final line = '${parsed.$1}.${parsed.$2}';
    versionsByLine.putIfAbsent(line, () => <String>[]).add(version);
  }
  final releases = <FlutterLineRelease>[];
  for (final line in lineKeys) {
    final (int, int)? parsedLine = _parseLine(line);
    if (parsedLine == null) continue;
    final List<String> versions = versionsByLine[line] ?? const <String>[];
    if (versions.isEmpty) {
      throw FormatException(
        'Flutter line $line has no release in FLUTTER_VERSIONS',
      );
    }
    versions.sort((String a, String b) {
      final (int, int, int) pa = _parseRelease(a)!;
      final (int, int, int) pb = _parseRelease(b)!;
      final int major = pa.$1.compareTo(pb.$1);
      if (major != 0) return major;
      final int minor = pa.$2.compareTo(pb.$2);
      if (minor != 0) return minor;
      return pa.$3.compareTo(pb.$3);
    });
    releases.add(
      FlutterLineRelease(line: line, version: versions.last),
    );
  }
  releases.sort((FlutterLineRelease a, FlutterLineRelease b) {
    final (int, int) pa = _parseLine(a.line)!;
    final (int, int) pb = _parseLine(b.line)!;
    final int major = pa.$1.compareTo(pb.$1);
    if (major != 0) return major;
    return pa.$2.compareTo(pb.$2);
  });
  return releases;
}

/// Selects the release version for [line], failing on an unlisted line.
String flutterVersionForLine(
  List<FlutterLineRelease> releases,
  String line,
) {
  for (final release in releases) {
    if (release.line == line) return release.version;
  }
  final String known = releases
      .map((FlutterLineRelease r) => r.line)
      .join(', ');
  throw FormatException('unknown Flutter line `$line` (listed: $known)');
}

/// Renders the `--matrix` JSON output.
String renderMatrixJson(List<FlutterLineRelease> releases) => jsonEncode(
  <String, Object>{
    'include': releases
        .map((FlutterLineRelease r) => r.toJson())
        .toList(growable: false),
  },
);

String _starlarkString(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll('"', r'\"')
    .replaceAll('\n', r'\n');

/// Reads the `ai_rules_dart` floor version from a checkout `MODULE.bazel`.
String readRulesDartFloor(String moduleBazel) {
  final pattern = RegExp(
    r'bazel_dep\s*\(\s*name\s*=\s*"ai_rules_dart"[^)]*?version\s*=\s*"([^"]+)"',
    dotAll: true,
  );
  final Match? match = pattern.firstMatch(moduleBazel);
  if (match == null) {
    throw const FormatException('no ai_rules_dart bazel_dep version found');
  }
  return match.group(1)!;
}

/// Reads the package `name:` from a project `pubspec.yaml`.
String readPubspecName(String pubspecYaml) {
  final pattern = RegExp(
    r'^name:\s*([A-Za-z_][A-Za-z0-9_]*)\s*(?:#.*)?$',
    multiLine: true,
  );
  final Match? match = pattern.firstMatch(pubspecYaml);
  if (match == null) {
    throw const FormatException('no package name in pubspec.yaml');
  }
  return match.group(1)!;
}

/// Renders the bootstrap workspace's `MODULE.bazel` for one Flutter line.
String renderBootstrapModuleBazel({
  required String flutterVersion,
  required String rulesFlutterPath,
  required String rulesDartPath,
  required String rulesDartVersion,
}) {
  final String flutter = _starlarkString(rulesFlutterPath);
  final String dart = _starlarkString(rulesDartPath);
  return 'module(name = "init_e2e_bootstrap")\n'
      '\n'
      'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")\n'
      'bazel_dep(name = "ai_rules_dart", version = "$rulesDartVersion", repo_name = "rules_dart")\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_flutter",\n'
      '    path = "$flutter",\n'
      ')\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_dart",\n'
      '    path = "$dart",\n'
      ')\n'
      '\n'
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
      'flutter.toolchain(flutter_version = "$flutterVersion")\n'
      'use_repo(flutter, "flutter_toolchains")\n'
      'register_toolchains("@flutter_toolchains//:all")\n';
}

/// Renders the project's `MODULE.bazel` from the README quick-start block, with
/// `local_path_override` blocks onto the checkout instead of archive overrides.
String renderProjectModuleBazel({
  required String flutterVersion,
  required String rulesFlutterPath,
  required String rulesDartPath,
  required String rulesDartVersion,
  String? packageName,
}) {
  assert(
    packageName == null || packageName.isNotEmpty,
    'packageName must not be empty',
  );
  final String flutter = _starlarkString(rulesFlutterPath);
  final String dart = _starlarkString(rulesDartPath);
  return 'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")\n'
      'bazel_dep(name = "ai_rules_dart", version = "$rulesDartVersion", repo_name = "rules_dart")\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_flutter",\n'
      '    path = "$flutter",\n'
      ')\n'
      '\n'
      'local_path_override(\n'
      '    module_name = "ai_rules_dart",\n'
      '    path = "$dart",\n'
      ')\n'
      '\n'
      'flutter = use_extension("@rules_flutter//flutter:extensions.bzl", "flutter")\n'
      'flutter.toolchain(flutter_version = "$flutterVersion")\n'
      'use_repo(flutter, "flutter_toolchains")\n'
      'register_toolchains("@flutter_toolchains//:all")\n';
}

/// Parses the stdout of `init` for printed additions and next commands.
InitOutput parseInitOutput(String output) {
  final List<String> lines = output.split(RegExp(r'\r?\n'));
  final additions = <String, InitFileAddition>{};
  final commands = <InitCommand>[];
  final additionStart = RegExp(
    r'^Existing file left unchanged: (.*?) \(',
  );
  var i = 0;
  while (i < lines.length) {
    final String line = lines[i];
    final Match? match = additionStart.firstMatch(line);
    if (match != null) {
      final String path = match.group(1)!;
      if (i + 2 < lines.length &&
          lines[i + 1] == 'Add to $path:' &&
          lines[i + 2] == '---') {
        final snippet = <String>[];
        int j = i + 3;
        var closed = false;
        while (j < lines.length) {
          if (lines[j] == '---') {
            closed = true;
            j++;
            break;
          }
          snippet.add(lines[j]);
          j++;
        }
        if (closed) {
          additions[path] = InitFileAddition(
            path: path,
            snippet: snippet.join('\n'),
          );
          i = j;
          continue;
        }
      }
    }
    if (line.trim() == 'Next commands:') {
      int j = i + 1;
      while (j < lines.length) {
        final String trimmed = lines[j].trim();
        j++;
        if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
        final String withoutComment = trimmed
            .replaceFirst(RegExp(r'\s+#.*$'), '')
            .trim();
        if (withoutComment.isEmpty) continue;
        final List<String> tokens = withoutComment
            .split(RegExp(r'\s+'))
            .toList(growable: false);
        if (tokens.isEmpty) continue;
        if (tokens.first == 'bazel' ||
            tokens.first == 'flutter' ||
            p.basename(tokens.first) == 'bazel' ||
            p.basename(tokens.first) == 'flutter') {
          commands.add(
            InitCommand(raw: withoutComment, tokens: tokens),
          );
        }
      }
      i = j;
      continue;
    }
    i++;
  }
  return InitOutput(additions: additions, commands: commands);
}

/// Groups [initOutput]'s commands into preparation, test, and build phases.
InitRunPlan planInitRun(InitOutput initOutput) {
  final preparation = <InitCommand>[];
  final tests = <InitCommand>[];
  final builds = <InitCommand>[];
  for (final InitCommand command in initOutput.commands) {
    if (command.isBazelBuild) {
      builds.add(command);
    } else if (command.isBazelTest) {
      tests.add(command);
    } else {
      preparation.add(command);
    }
  }
  return InitRunPlan(
    preparation: preparation,
    tests: tests,
    builds: builds,
  );
}

/// Returns fallback Bazel check arguments when [plan] printed no tests and no
/// wildcard build command.
///
/// A project without test files prints `bazel build //...` as its check; when
/// that command is already in [InitRunPlan.builds] it runs with the other
/// printed builds, so this returns `null` instead of running a duplicate.
List<String>? initFallbackCheckArgs(InitRunPlan plan) {
  if (plan.tests.isNotEmpty) return null;
  for (final InitCommand command in plan.builds) {
    if (!command.isBazelBuild) continue;
    if (command.tokens.any(
      (String token) => token == '//...' || token.endsWith('/...'),
    )) {
      return null;
    }
  }
  return const <String>['build', '//...'];
}

/// Applies `init`'s printed additions to the project in [projectDir].
///
/// Only the files of [paths] are appended to; suggestions for every other
/// existing file are left unapplied and reported as skipped.
void applyInitAdditions({
  required InitOutput initOutput,
  required String projectDir,
  Set<String> paths = const <String>{'MODULE.bazel'},
  StringSink? out,
}) {
  for (final InitFileAddition addition in initOutput.additions.values) {
    if (paths.contains(addition.path)) {
      final file = File(p.join(projectDir, addition.path));
      final String existing = file.readAsStringSync();
      if (existing.contains(addition.snippet)) {
        out?.writeln('init_e2e: ${addition.path} additions already applied');
        continue;
      }
      final separator = existing.isEmpty || existing.endsWith('\n') ? '' : '\n';
      final trailer = addition.snippet.endsWith('\n') ? '' : '\n';
      file.writeAsStringSync(
        '$existing$separator${addition.snippet}$trailer',
      );
      out?.writeln('init_e2e: applied additions to ${addition.path}');
    } else {
      out?.writeln(
        'init_e2e: skipped additions to ${addition.path} (left unchanged)',
      );
    }
  }
}

/// [build] without the Flutter targets: a BUILD file that was set up for Gazelle
/// before the project had any.
String withoutFlutterTargets(String build) => build
    .replaceAll(
      RegExp(r'^flutter_\w+\((?:.*\)|\n(?:.*\n)*?\))\n+', multiLine: true),
      '',
    )
    .replaceAll(
      RegExp(
        r'^load\("@(?:rules_flutter|android_model)//.*\n',
        multiLine: true,
      ),
      '',
    );

/// Returns the platforms whose `init`-written build target is missing from
/// [builds] for [template].
///
/// An app requires `android`, `linux`, and `web`; packages, plugins, and FFI
/// plugins require none.
List<String> missingInitBuildPlatforms(
  List<InitCommand> builds, {
  String template = 'app',
}) {
  final targets = <String>[
    for (final InitCommand command in builds)
      ...command.tokens.where((String t) => t.startsWith('//')),
  ];
  return <String>[
    for (final String platform in initBuildPlatformsForTemplate(template))
      if (!targets.any((String t) => t.endsWith('_$platform'))) platform,
  ];
}

String? _testLogPathForLabel(String projectDir, String label) {
  final String target;
  if (label.startsWith('//')) {
    target = label.substring(2);
  } else {
    final int repoEnd = label.indexOf('//');
    if (repoEnd < 0) return null;
    final String repo = label.substring(1, repoEnd);
    if (repo.isEmpty) return null;
    target = 'external/$repo/${label.substring(repoEnd + 2)}';
  }
  final int colon = target.indexOf(':');
  final String pkg = colon < 0 ? target : target.substring(0, colon);
  final String name = colon < 0
      ? pkg.substring(pkg.lastIndexOf('/') + 1)
      : target.substring(colon + 1);
  if (name.isEmpty) return null;
  return p.joinAll(<String>[
    projectDir,
    'bazel-testlogs',
    if (pkg.isNotEmpty) ...pkg.split('/'),
    name,
    'test.log',
  ]);
}

List<String> _allTestLogs(String projectDir) {
  final root = Directory(p.join(projectDir, 'bazel-testlogs'));
  if (!root.existsSync()) return <String>[];
  final logs = <String>[];
  try {
    for (final FileSystemEntity entity in root.listSync(
      recursive: true,
    )) {
      if (entity is File && p.basename(entity.path) == 'test.log') {
        logs.add(p.normalize(entity.path));
      }
    }
  } on FileSystemException {
    return <String>[];
  }
  logs.sort();
  return logs;
}

/// Returns the `test.log` files of the tests that failed in a `bazel test` run
/// in [projectDir].
///
/// [commandOutput] is the captured output of the failed run. Each
/// `FAIL: <label> (see <path>)` line names its log directly, falling back to
/// the log's path under the project's `bazel-testlogs/`; when no `FAIL:` line
/// yields an existing log, every `test.log` under `bazel-testlogs/` is
/// returned.
List<String> failedTestLogs({
  required String projectDir,
  required String commandOutput,
}) {
  final failLine = RegExp(r'^\s*FAIL:\s+(\S+)\s+\(see\s+(.+)\)\s*$');
  final logs = <String>[];
  final seen = <String>{};
  for (final String line in const LineSplitter().convert(commandOutput)) {
    final RegExpMatch? match = failLine.firstMatch(line);
    if (match == null) continue;
    final String label = match.group(1)!;
    final String reported = match.group(2)!;
    final candidates = <String>[
      if (p.isAbsolute(reported))
        p.normalize(reported)
      else
        p.normalize(p.join(projectDir, reported)),
      ?_testLogPathForLabel(projectDir, label),
    ];
    for (final candidate in candidates) {
      if (!File(candidate).existsSync() || !seen.add(candidate)) continue;
      logs.add(candidate);
      break;
    }
  }
  if (logs.isNotEmpty) return logs;
  return _allTestLogs(projectDir);
}

/// Removes variables of an outer `bazel run` from [environment] for child
/// processes, optionally prepending the unpacked SDK's `bin` to `PATH`.
Map<String, String> childEnvironment(
  Map<String, String> environment, {
  String? sdkBin,
  String? sdkRoot,
}) {
  final result = Map<String, String>.of(environment);
  outerBazelEnvironment.forEach(result.remove);
  if (sdkRoot != null && sdkRoot.isNotEmpty) {
    result['FLUTTER_ROOT'] = sdkRoot;
    result['FLUTTER_SUPPRESS_ANALYTICS'] = 'true';
  }
  if (sdkBin != null && sdkBin.isNotEmpty) {
    final String? path = result['PATH'];
    result['PATH'] = path == null || path.isEmpty ? sdkBin : '$sdkBin:$path';
  }
  return result;
}

ArgParser _buildParser() {
  return ArgParser()
    ..addOption(
      'line',
      valueHelp: 'major.minor',
      help: 'Flutter release line to prove (for example 3.47).',
    )
    ..addOption(
      'out',
      valueHelp: 'dir',
      help: 'Scratch output directory outside the checkout.',
    )
    ..addOption(
      'rules-flutter',
      valueHelp: 'path',
      help: 'Checkout rules_flutter directory (defaults to the workspace).',
    )
    ..addOption(
      'rules-dart',
      valueHelp: 'path',
      help: 'Checkout rules_dart directory (defaults to the sibling).',
    )
    ..addOption(
      'bazel',
      valueHelp: 'path',
      help: r'Bazel executable (defaults to $BAZEL, then `bazel`).',
    )
    ..addOption(
      'org',
      valueHelp: 'org',
      defaultsTo: 'dev.rdf',
      help: 'Organization passed to `flutter create --org`.',
    )
    ..addOption(
      'project-name',
      valueHelp: 'name',
      defaultsTo: 'init_e2e',
      help: 'Project name passed to `flutter create --project-name`.',
    )
    ..addOption(
      'template',
      valueHelp: 'app|package|plugin|plugin_ffi',
      defaultsTo: 'app',
      allowed: initE2eTemplates,
      help: 'Project template passed to `flutter create -t`.',
    )
    ..addFlag(
      'matrix',
      negatable: false,
      help: 'Print the supported Flutter lines and versions as matrix JSON.',
    )
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show this help message.',
    );
}

/// Parses [args] for the end-to-end init proof.
InitE2eOptions parseInitE2eOptions(
  List<String> args, {
  required Map<String, String> environment,
  required String fallbackCwd,
}) {
  final ArgParser parser = _buildParser();
  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (error) {
    throw InitE2eException('${error.message}\n\n${parser.usage}');
  }
  if (results.rest.isNotEmpty) {
    throw InitE2eException(
      'Unexpected positional arguments: ${results.rest.join(' ')}',
    );
  }
  final flutterOption = results['rules-flutter'] as String?;
  final String? envWorkspace = environment['BUILD_WORKSPACE_DIRECTORY'];
  final String rulesFlutterRaw =
      flutterOption != null && flutterOption.isNotEmpty
      ? flutterOption
      : envWorkspace != null && envWorkspace.isNotEmpty
      ? envWorkspace
      : fallbackCwd;
  final String rulesFlutter = p.normalize(p.absolute(rulesFlutterRaw));
  final dartOption = results['rules-dart'] as String?;
  final String rulesDart = p.normalize(
    p.absolute(
      dartOption != null && dartOption.isNotEmpty
          ? dartOption
          : p.join(p.dirname(rulesFlutter), 'rules_dart'),
    ),
  );
  final bazelOption = results['bazel'] as String?;
  final String? bazelEnv = environment['BAZEL'];
  final String bazel = bazelOption != null && bazelOption.isNotEmpty
      ? bazelOption
      : bazelEnv != null && bazelEnv.isNotEmpty
      ? bazelEnv
      : 'bazel';
  final outRaw = results['out'] as String?;
  final lineRaw = results['line'] as String?;
  return InitE2eOptions(
    line: lineRaw == null || lineRaw.isEmpty ? null : lineRaw,
    outDir: outRaw == null || outRaw.isEmpty
        ? null
        : p.normalize(p.absolute(outRaw)),
    rulesFlutter: rulesFlutter,
    rulesDart: rulesDart,
    bazel: bazel,
    org: results['org'] as String,
    projectName: results['project-name'] as String,
    matrix: results['matrix'] as bool,
    help: results['help'] as bool,
    template: results['template'] as String,
  );
}

List<String> _repoEnvFlags(Map<String, String> environment) {
  final flags = <String>[];
  final String androidHome = environment['ANDROID_HOME'] ?? '';
  if (androidHome.isNotEmpty) {
    flags.add('--repo_env=ANDROID_HOME=$androidHome');
    String ndk = environment['ANDROID_NDK_HOME'] ?? '';
    if (ndk.isEmpty) {
      final ndkRoot = Directory(p.join(androidHome, 'ndk'));
      if (ndkRoot.existsSync()) {
        final List<String> names =
            ndkRoot
                .listSync()
                .whereType<Directory>()
                .map((Directory d) => p.basename(d.path))
                .toList()
              ..sort();
        if (names.isNotEmpty) {
          ndk = p.join(ndkRoot.path, names.last);
        }
      }
    }
    if (ndk.isNotEmpty) {
      flags.add('--repo_env=ANDROID_NDK_HOME=$ndk');
    }
  }
  return flags;
}

/// Puts [repoEnvFlags] right after the Bazel subcommand that [args] starts
/// with, before options that take their value as the next argument (`-c dbg`).
List<String> withRepoEnv(List<String> args, List<String> repoEnvFlags) {
  if (repoEnvFlags.isEmpty || args.length < 2) return args;
  return <String>[args.first, ...repoEnvFlags, ...args.skip(1)];
}

Future<ProcessResult> _capture(
  String executable,
  List<String> args, {
  required String workingDirectory,
  required Map<String, String> environment,
}) {
  return Process.run(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
  );
}

Future<int> _inherit(
  String executable,
  List<String> args, {
  required String workingDirectory,
  required Map<String, String> environment,
}) async {
  final Process process = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return await process.exitCode;
}

Future<(int, String)> _inheritCapturing(
  String executable,
  List<String> args, {
  required String workingDirectory,
  required Map<String, String> environment,
  required StringSink stdoutSink,
  required StringSink stderrSink,
}) async {
  final Process process = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
    environment: environment,
    includeParentEnvironment: false,
  );
  final captured = StringBuffer();
  final Future<void> stdoutDone = process.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach((String chunk) {
        stdoutSink.write(chunk);
        captured.write(chunk);
      });
  final Future<void> stderrDone = process.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .forEach((String chunk) {
        stderrSink.write(chunk);
        captured.write(chunk);
      });
  final int exitCode = await process.exitCode;
  await Future.wait(<Future<void>>[stdoutDone, stderrDone]);
  return (exitCode, captured.toString());
}

void _printFailedTestLogs({
  required String projectDir,
  required String commandOutput,
  required StringSink out,
}) {
  final List<String> logs = failedTestLogs(
    projectDir: projectDir,
    commandOutput: commandOutput,
  );
  for (final path in logs) {
    out.writeln('init_e2e: failed test log $path:');
    try {
      final String content = File(path).readAsStringSync();
      out.write(content);
      if (!content.endsWith('\n')) out.writeln();
    } on FileSystemException catch (error) {
      out.writeln('init_e2e: could not read $path: ${error.message}');
    }
  }
}

Future<int> _runBazel(
  InitE2eOptions options,
  List<String> args, {
  required String workingDirectory,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
}) {
  return _inherit(
    options.bazel,
    <String>['--output_base=$outputBase', ...withRepoEnv(args, repoEnvFlags)],
    workingDirectory: workingDirectory,
    environment: environment,
  );
}

Future<(int, String)> _runBazelCapturing(
  InitE2eOptions options,
  List<String> args, {
  required String workingDirectory,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
  required StringSink stdoutSink,
  required StringSink stderrSink,
}) {
  return _inheritCapturing(
    options.bazel,
    <String>['--output_base=$outputBase', ...withRepoEnv(args, repoEnvFlags)],
    workingDirectory: workingDirectory,
    environment: environment,
    stdoutSink: stdoutSink,
    stderrSink: stderrSink,
  );
}

Future<ProcessResult> _captureBazel(
  InitE2eOptions options,
  List<String> args, {
  required String workingDirectory,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
}) {
  return _capture(
    options.bazel,
    <String>['--output_base=$outputBase', ...withRepoEnv(args, repoEnvFlags)],
    workingDirectory: workingDirectory,
    environment: environment,
  );
}

Future<void> _shutdownBazel(
  InitE2eOptions options,
  String outputBase, {
  required String workingDirectory,
  required Map<String, String> environment,
}) async {
  try {
    await _capture(
      options.bazel,
      <String>['--output_base=$outputBase', 'shutdown'],
      workingDirectory: workingDirectory,
      environment: environment,
    );
  } on ProcessException {
    // A server that never started has nothing to stop; keep the run's result.
  }
}

/// Deletes what an earlier run left in [outPath].
///
/// A run that was killed leaves its Bazel servers, so the ones of its two output
/// bases are shut down first. Bazel makes folders of an output base read-only,
/// and a plain recursive delete stops at them (`e2e_runner` has the same cure,
/// but a release leaves that tool out). The repository cache is not in
/// [outPath], so the next run still has the downloads.
Future<void> _removeEarlierRun(
  InitE2eOptions options,
  String outPath, {
  required Map<String, String> environment,
}) async {
  for (final name in <String>['_bootstrap_ob', '_app_ob']) {
    final String outputBase = p.join(outPath, name);
    if (!File(p.join(outputBase, 'server', 'server.pid.txt')).existsSync()) {
      continue;
    }
    await _shutdownBazel(
      options,
      outputBase,
      workingDirectory: outPath,
      environment: environment,
    );
  }
  if (!Platform.isWindows) {
    // `chmod -R` does not follow symbolic links.
    Process.runSync(
      'chmod',
      <String>['-R', 'u+rwx', outPath],
      environment: environment,
      includeParentEnvironment: false,
    );
  }
  Directory(outPath).deleteSync(recursive: true);
}

Future<int> _runInitCommand(
  InitCommand command,
  InitE2eOptions options, {
  required String projectDir,
  required String outputBase,
  required String sdkBin,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
}) {
  if (command.isFlutterCommand) {
    final String executable =
        File(
          p.join(sdkBin, 'flutter'),
        ).existsSync()
        ? p.join(sdkBin, 'flutter')
        : command.tokens.first;
    final List<String> flutterArgs = command.tokens.sublist(1);
    return _inherit(
      executable,
      <String>[
        if (!flutterArgs.contains('--suppress-analytics'))
          '--suppress-analytics',
        if (!flutterArgs.contains('--no-version-check')) '--no-version-check',
        ...flutterArgs,
      ],
      workingDirectory: projectDir,
      environment: environment,
    );
  }
  if (command.bazelSubcommand != null) {
    return _runBazel(
      options,
      command.tokens.sublist(1),
      workingDirectory: projectDir,
      outputBase: outputBase,
      environment: environment,
      repoEnvFlags: repoEnvFlags,
    );
  }
  return _inherit(
    command.tokens.first,
    command.tokens.sublist(1),
    workingDirectory: projectDir,
    environment: environment,
  );
}

Future<int> _runGit(
  List<String> args, {
  required String projectDir,
  required Map<String, String> environment,
}) {
  return _inherit(
    'git',
    args,
    workingDirectory: projectDir,
    environment: environment,
  );
}

Future<String> _mustRunBazel(
  InitE2eOptions options,
  List<String> args, {
  required String projectDir,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
  required StringSink out,
}) async {
  out.writeln('+ bazel ${args.join(' ')}');
  final ProcessResult result = await _captureBazel(
    options,
    args,
    workingDirectory: projectDir,
    outputBase: outputBase,
    environment: environment,
    repoEnvFlags: repoEnvFlags,
  );
  if (result.exitCode != 0) {
    throw InitE2eException(
      '`bazel ${args.join(' ')}` failed (exit ${result.exitCode}):\n'
      '${result.stdout}${result.stderr}',
    );
  }
  return result.stdout as String;
}

/// `flutter_dev ide --all` finds the app of every platform `init` wrote.
Future<void> _checkIdeFindsApps(
  InitE2eOptions options, {
  required String projectDir,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
  required StringSink out,
}) async {
  await _mustRunBazel(
    options,
    <String>['run', '@rules_flutter//tools/flutter_dev', '--', 'ide', '--all'],
    projectDir: projectDir,
    outputBase: outputBase,
    environment: environment,
    repoEnvFlags: repoEnvFlags,
    out: out,
  );
  final String launch = File(
    p.join(projectDir, '.vscode', 'launch.json'),
  ).readAsStringSync();
  final missing = <String>[
    for (final String platform in initBuildPlatformsForTemplate('app'))
      if (!launch.contains('//:${options.projectName}_$platform')) platform,
  ];
  if (missing.isNotEmpty) {
    throw InitE2eException(
      '`flutter_dev ide --all` found no app for: ${missing.join(', ')}',
    );
  }
}

/// In a project whose BUILD file has Gazelle but no Flutter target, the printed
/// snippet and the next commands give a package that loads, with a
/// `flutter_application` that has no `manual` tag.
Future<void> _checkExistingBuildFile(
  InitE2eOptions options, {
  required String projectDir,
  required String outputBase,
  required Map<String, String> environment,
  required List<String> repoEnvFlags,
  required StringSink out,
}) async {
  out.writeln('==> init on a BUILD file with Gazelle and no Flutter target');
  Future<String> bazel(List<String> args) => _mustRunBazel(
    options,
    args,
    projectDir: projectDir,
    outputBase: outputBase,
    environment: environment,
    repoEnvFlags: repoEnvFlags,
    out: out,
  );
  final build = File(p.join(projectDir, 'BUILD.bazel'));
  build.writeAsStringSync(withoutFlutterTargets(build.readAsStringSync()));
  final InitOutput printed = parseInitOutput(
    await bazel(<String>['run', '@rules_flutter//tools/init']),
  );
  applyInitAdditions(
    initOutput: printed,
    projectDir: projectDir,
    paths: const <String>{'BUILD.bazel'},
    out: out,
  );
  for (final InitCommand command in printed.commands) {
    if (command.raw.endsWith('//:gazelle')) {
      await bazel(command.tokens.sublist(1));
    }
  }
  final String apps = await bazel(<String>[
    'query',
    r'attr(tags, "\bmanual\b", kind("flutter_application", //...))',
  ]);
  if (apps.trim().isNotEmpty) {
    throw InitE2eException('the tagged flutter_application targets are: $apps');
  }
}

/// Runs the end-to-end init proof selected by [args].
Future<int> runInitE2e(
  List<String> args, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? fallbackCwd,
}) async {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;
  final InitE2eOptions options;
  try {
    options = parseInitE2eOptions(
      args,
      environment: env,
      fallbackCwd: fallbackCwd ?? Directory.current.path,
    );
  } on InitE2eException catch (error) {
    stderrSink.writeln('init_e2e: ${error.message}');
    stderrSink.writeln();
    stderrSink.writeln(_buildParser().usage);
    return 2;
  }
  if (options.help) {
    stdoutSink.writeln(_buildParser().usage);
    return 0;
  }
  final String sdkLinesPath = p.join(
    options.rulesFlutter,
    'flutter',
    'private',
    'sdk_lines.bzl',
  );
  final String versionsPath = p.join(
    options.rulesFlutter,
    'flutter',
    'private',
    'versions.bzl',
  );
  final String moduleBazelPath = p.join(
    options.rulesFlutter,
    'MODULE.bazel',
  );
  final List<FlutterLineRelease> releases;
  final String rulesDartVersion;
  try {
    releases = parseFlutterLineReleases(
      File(sdkLinesPath).readAsStringSync(),
      File(versionsPath).readAsStringSync(),
    );
    rulesDartVersion = readRulesDartFloor(
      File(moduleBazelPath).readAsStringSync(),
    );
  } on Object catch (error) {
    stderrSink.writeln('init_e2e: $error');
    return 1;
  }
  if (options.matrix) {
    stdoutSink.writeln(renderMatrixJson(releases));
    return 0;
  }
  final String? line = options.line;
  final String? outPath = options.outDir;
  if (line == null || outPath == null) {
    stderrSink.writeln('init_e2e: --line and --out are required');
    stderrSink.writeln();
    stderrSink.writeln(_buildParser().usage);
    return 2;
  }
  final String flutterVersion;
  try {
    flutterVersion = flutterVersionForLine(releases, line);
  } on FormatException catch (error) {
    stderrSink.writeln('init_e2e: ${error.message}');
    return 2;
  }
  final Map<String, String> baseEnv = childEnvironment(env);
  final String bootstrapDir = p.join(outPath, '_bootstrap');
  final String projectDir = p.join(outPath, 'app');
  String? bootstrapOutputBase;
  String? projectOutputBase;
  try {
    final outDir = Directory(outPath);
    if (outDir.existsSync()) {
      final marker = File(p.join(outPath, '.init_e2e'));
      if (!marker.existsSync()) {
        throw InitE2eException(
          'refusing to replace $outPath: it has no .init_e2e marker',
        );
      }
      await _removeEarlierRun(options, outPath, environment: baseEnv);
    }
    outDir.createSync(recursive: true);
    File(p.join(outPath, '.init_e2e')).writeAsStringSync('');
    bootstrapOutputBase = p.join(outPath, '_bootstrap_ob');
    projectOutputBase = p.join(outPath, '_app_ob');
    Directory(bootstrapDir).createSync(recursive: true);
    File(p.join(bootstrapDir, 'MODULE.bazel')).writeAsStringSync(
      renderBootstrapModuleBazel(
        flutterVersion: flutterVersion,
        rulesFlutterPath: options.rulesFlutter,
        rulesDartPath: options.rulesDart,
        rulesDartVersion: rulesDartVersion,
      ),
    );
    final List<String> repoEnvFlags = _repoEnvFlags(baseEnv);
    stdoutSink.writeln(
      '==> Flutter $flutterVersion (line $line) in $projectDir',
    );
    final ProcessResult rootResult = await _captureBazel(
      options,
      <String>[
        'run',
        '@rules_flutter//flutter:flutter',
        '--',
        '--print-root',
      ],
      workingDirectory: bootstrapDir,
      outputBase: bootstrapOutputBase,
      environment: baseEnv,
      repoEnvFlags: repoEnvFlags,
    );
    final rootStdout = rootResult.stdout as String;
    final rootStderr = rootResult.stderr as String;
    if (rootStderr.isNotEmpty) stderrSink.write(rootStderr);
    if (rootResult.exitCode != 0) {
      throw InitE2eException(
        'fetching Flutter $flutterVersion failed (exit ${rootResult.exitCode})',
      );
    }
    final List<String> rootLines = rootStdout
        .split(RegExp(r'\r?\n'))
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
    if (rootLines.isEmpty) {
      throw const InitE2eException('Flutter SDK root was not printed');
    }
    final String sdkRoot = rootLines.last;
    final String sdkBin = p.join(sdkRoot, 'bin');
    if (!File(p.join(sdkBin, 'flutter')).existsSync()) {
      throw InitE2eException(
        'Flutter SDK root $sdkRoot has no bin/flutter executable',
      );
    }
    final Map<String, String> sdkEnv = childEnvironment(
      env,
      sdkBin: sdkBin,
      sdkRoot: sdkRoot,
    );
    final int createCode = await _runBazel(
      options,
      <String>[
        'run',
        '@rules_flutter//flutter:flutter',
        '--',
        ...buildFlutterCreateArgs(
          template: options.template,
          org: options.org,
          projectName: options.projectName,
          projectDir: projectDir,
        ),
      ],
      workingDirectory: bootstrapDir,
      outputBase: bootstrapOutputBase,
      environment: baseEnv,
      repoEnvFlags: repoEnvFlags,
    );
    if (createCode != 0) {
      throw InitE2eException('flutter create failed (exit $createCode)');
    }
    final pubspec = File(p.join(projectDir, 'pubspec.yaml'));
    if (!pubspec.existsSync()) {
      throw const InitE2eException(
        'flutter create produced no pubspec.yaml',
      );
    }
    File(p.join(projectDir, 'MODULE.bazel')).writeAsStringSync(
      renderProjectModuleBazel(
        flutterVersion: flutterVersion,
        rulesFlutterPath: options.rulesFlutter,
        rulesDartPath: options.rulesDart,
        rulesDartVersion: rulesDartVersion,
      ),
    );
    final ProcessResult initResult = await _captureBazel(
      options,
      <String>[
        'run',
        '@rules_flutter//tools/init',
        '--',
        '--no-pub',
        '--no-gazelle',
      ],
      workingDirectory: projectDir,
      outputBase: projectOutputBase,
      environment: sdkEnv,
      repoEnvFlags: repoEnvFlags,
    );
    stdoutSink.write(initResult.stdout as String);
    stderrSink.write(initResult.stderr as String);
    if (initResult.exitCode != 0) {
      throw InitE2eException(
        'bazel run @rules_flutter//tools/init failed '
        '(exit ${initResult.exitCode})',
      );
    }
    final InitOutput initOutput = parseInitOutput(
      initResult.stdout as String,
    );
    applyInitAdditions(
      initOutput: initOutput,
      projectDir: projectDir,
      out: stdoutSink,
    );
    final InitRunPlan plan = planInitRun(initOutput);
    final List<String> missing = missingInitBuildPlatforms(
      plan.builds,
      template: options.template,
    );
    if (missing.isNotEmpty) {
      throw InitE2eException(
        'init printed no build target for: ${missing.join(', ')}',
      );
    }
    for (final InitCommand command in plan.preparation) {
      stdoutSink.writeln('+ ${command.raw}');
      final int code = await _runInitCommand(
        command,
        options,
        projectDir: projectDir,
        outputBase: projectOutputBase,
        sdkBin: sdkBin,
        environment: sdkEnv,
        repoEnvFlags: repoEnvFlags,
      );
      if (code != 0) {
        throw InitE2eException(
          'printed next step `${command.raw}` failed (exit $code)',
        );
      }
    }
    if (plan.tests.isNotEmpty) {
      for (final InitCommand command in plan.tests) {
        stdoutSink.writeln('+ ${command.raw}');
        final (int, String) result = await _runBazelCapturing(
          options,
          command.tokens.sublist(1),
          workingDirectory: projectDir,
          outputBase: projectOutputBase,
          environment: sdkEnv,
          repoEnvFlags: repoEnvFlags,
          stdoutSink: stdoutSink,
          stderrSink: stderrSink,
        );
        final int code = result.$1;
        if (code != 0) {
          _printFailedTestLogs(
            projectDir: projectDir,
            commandOutput: result.$2,
            out: stderrSink,
          );
          throw InitE2eException(
            'printed test `${command.raw}` failed (exit $code)',
          );
        }
      }
    } else {
      final List<String>? fallback = initFallbackCheckArgs(plan);
      if (fallback != null) {
        final raw = 'bazel ${fallback.join(' ')}';
        stdoutSink.writeln('+ $raw');
        final (int, String) result = await _runBazelCapturing(
          options,
          fallback,
          workingDirectory: projectDir,
          outputBase: projectOutputBase,
          environment: sdkEnv,
          repoEnvFlags: repoEnvFlags,
          stdoutSink: stdoutSink,
          stderrSink: stderrSink,
        );
        final int code = result.$1;
        if (code != 0) {
          throw InitE2eException('$raw failed (exit $code)');
        }
      }
    }
    for (final InitCommand command in plan.builds) {
      stdoutSink.writeln('+ ${command.raw}');
      final int code = await _runInitCommand(
        command,
        options,
        projectDir: projectDir,
        outputBase: projectOutputBase,
        sdkBin: sdkBin,
        environment: sdkEnv,
        repoEnvFlags: repoEnvFlags,
      );
      if (code != 0) {
        throw InitE2eException(
          'printed build `${command.raw}` failed (exit $code)',
        );
      }
    }
    final Map<String, String> gitEnv = childEnvironment(env);
    for (final gitArgs in <List<String>>[
      <String>['init', '-q'],
      <String>['add', '-A'],
      <String>[
        '-c',
        'user.name=init-e2e',
        '-c',
        'user.email=init-e2e@example.invalid',
        'commit',
        '-q',
        '-m',
        'init e2e project',
      ],
    ]) {
      final int code = await _runGit(
        gitArgs,
        projectDir: projectDir,
        environment: gitEnv,
      );
      if (code != 0) {
        throw InitE2eException('git ${gitArgs.join(' ')} failed (exit $code)');
      }
    }
    stdoutSink.writeln('==> Second init (must change no file)');
    final ProcessResult secondResult = await _captureBazel(
      options,
      <String>[
        'run',
        '@rules_flutter//tools/init',
        '--',
        '--no-pub',
        '--no-gazelle',
      ],
      workingDirectory: projectDir,
      outputBase: projectOutputBase,
      environment: sdkEnv,
      repoEnvFlags: repoEnvFlags,
    );
    stdoutSink.write(secondResult.stdout as String);
    stderrSink.write(secondResult.stderr as String);
    if (secondResult.exitCode != 0) {
      throw InitE2eException(
        'second init failed (exit ${secondResult.exitCode})',
      );
    }
    // Without Bazel's own links: they follow the last build's `-c`, which was `opt` for the release builds above.
    final ProcessResult statusResult = await _capture(
      'git',
      <String>['status', '--porcelain', '--', '.', ':(exclude)bazel-*'],
      workingDirectory: projectDir,
      environment: gitEnv,
    );
    final String status = (statusResult.stdout as String).trim();
    if (statusResult.exitCode != 0 || status.isNotEmpty) {
      throw InitE2eException(
        'second init changed project files:\n$status',
      );
    }
    if (options.template == 'app') {
      await _checkIdeFindsApps(
        options,
        projectDir: projectDir,
        outputBase: projectOutputBase,
        environment: sdkEnv,
        repoEnvFlags: repoEnvFlags,
        out: stdoutSink,
      );
      await _checkExistingBuildFile(
        options,
        projectDir: projectDir,
        outputBase: projectOutputBase,
        environment: sdkEnv,
        repoEnvFlags: repoEnvFlags,
        out: stdoutSink,
      );
    }
    stdoutSink.writeln(
      'init_e2e: line $line (Flutter $flutterVersion) passed',
    );
    return 0;
  } on InitE2eException catch (error) {
    stderrSink.writeln('init_e2e: ${error.message}');
    return 1;
  } on ProcessException catch (error) {
    stderrSink.writeln('init_e2e: ${error.message}');
    return 1;
  } finally {
    if (bootstrapOutputBase != null) {
      await _shutdownBazel(
        options,
        bootstrapOutputBase,
        workingDirectory: Directory(bootstrapDir).existsSync()
            ? bootstrapDir
            : outPath,
        environment: baseEnv,
      );
    }
    if (projectOutputBase != null) {
      await _shutdownBazel(
        options,
        projectOutputBase,
        workingDirectory: Directory(projectDir).existsSync()
            ? projectDir
            : outPath,
        environment: baseEnv,
      );
    }
  }
}
