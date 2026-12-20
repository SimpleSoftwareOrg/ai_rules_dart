/// Shared stock Flutter SDK lookup and `flutter pub get` runner.
///
/// Used by `@rules_flutter//tools/flutter_dev` and the three pin tools
/// (`android_pin`, `apple_pin`, `swiftpm_pin`). Never downloads the SDK itself;
/// without a fitting tool it directs the user to
/// `bazel run @rules_flutter//flutter:flutter -- --version`.
library;

import 'dart:convert';
import 'dart:io';

String _joinPath(String a, String b, [String? c]) {
  final String sep = Platform.pathSeparator;
  final parts = <String>[a, b, ?c];
  final buffer = StringBuffer();
  for (final raw in parts) {
    if (raw.isEmpty) continue;
    if (buffer.isEmpty) {
      buffer.write(raw);
    } else {
      final current = buffer.toString();
      if (!current.endsWith('/') && !current.endsWith(r'\')) {
        buffer.write(sep);
      }
      buffer.write(raw);
    }
  }
  return buffer.toString();
}

String _dirname(String path) => File(path).parent.path;

bool _isAbsolutePath(String path) =>
    path.startsWith('/') ||
    path.startsWith(r'\') ||
    RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path);

/// The name of the file in an IDE SDK shim's `bin/` that names the real SDK.
const String shimConfigName = 'flutter_dev_shim.json';

/// The command users run once to download the pinned stock Flutter SDK.
const String fetchFlutterCommand =
    'bazel run @rules_flutter//flutter:flutter -- --version';

/// Raised when no fitting stock Flutter SDK is available or `flutter pub get` fails.
class StockFlutterException implements Exception {
  /// Creates an exception with user-facing [message].
  StockFlutterException(this.message);

  /// The message printed to the user.
  final String message;

  @override
  String toString() => message;
}

/// How [findStockFlutter] located an SDK root.
enum StockFlutterSource {
  /// Explicit `--bazel-flutter` flag.
  flag('--bazel-flutter'),

  /// IDE SDK shim beside the invoked binary.
  ideShim('IDE shim'),

  /// `FLUTTER_ROOT` environment variable.
  flutterRootEnv('FLUTTER_ROOT'),

  /// `flutter` executable found on `PATH`.
  pathEnv('PATH'),

  /// Pinned SDK unpacked by `@rules_flutter//flutter:flutter`.
  cache('cache'),

  /// Workspace `flutter.toolchain(local_path = ...)` SDK.
  localPath('local_path');

  const StockFlutterSource(this.label);

  /// Human-readable label for logs.
  final String label;
}

/// Resolved stock Flutter SDK directory and how it was discovered.
class ResolvedStockFlutter {
  /// Creates a resolved SDK record.
  const ResolvedStockFlutter({
    required this.root,
    required this.source,
    required this.version,
    required this.isWindows,
  });

  /// Root directory of the Flutter SDK.
  final String root;

  /// Discovery source.
  final StockFlutterSource source;

  /// Version read from the SDK, or null if not yet initialized.
  final String? version;

  /// Whether Windows executable/path conventions apply.
  final bool isWindows;

  /// Path to the `flutter` executable inside [root].
  String get executable => sdkExecutablePath(root, isWindows: isWindows);
}

/// Returns the `flutter` executable path under [root].
String sdkExecutablePath(String root, {bool? isWindows}) {
  final bool win = isWindows ?? Platform.isWindows;
  return _joinPath(root, 'bin', win ? 'flutter.bat' : 'flutter');
}

/// Whether [root] contains `bin/flutter` (or `bin\flutter.bat` on Windows).
bool hasSdkExecutable(String root, {bool? isWindows}) {
  final bool win = isWindows ?? Platform.isWindows;
  if (File(sdkExecutablePath(root, isWindows: win)).existsSync()) {
    return true;
  }
  // In Windows-targeted unit tests on POSIX, fake fixtures may still sit under
  // POSIX temp paths; `sdkExecutablePath` already checks `flutter.bat`.
  return false;
}

/// Returns the per-user directory holding unpacked Flutter SDK versions.
///
/// Only `bazel run` tools call this, never a build action: the SDK cache is
/// per user and must sit outside the output base (#489), so it is found from
/// the home directory variables, as stock Flutter and Dart do.
String defaultSdkCacheParent(
  Map<String, String> environment, {
  bool? isWindows,
  bool? isMacOS,
}) {
  final bool win = isWindows ?? Platform.isWindows;
  final bool mac = isMacOS ?? Platform.isMacOS;
  // ignore: no_home_env_reads — `bazel run` tool, not an action: the per-user SDK cache (#489)
  final String xdg = environment['XDG_CACHE_HOME'] ?? '';
  final String base;
  if (xdg.isNotEmpty) {
    base = xdg;
  } else if (win) {
    // ignore: no_home_env_reads — `bazel run` tool, not an action: the per-user SDK cache (#489)
    final String local = environment['LOCALAPPDATA'] ?? '';
    final String home =
        // ignore: no_home_env_reads — `bazel run` tool, not an action: the per-user SDK cache (#489)
        environment['USERPROFILE'] ?? environment['HOME'] ?? '.';
    base = local.isNotEmpty ? local : _joinPath(home, 'AppData', 'Local');
  } else {
    // ignore: no_home_env_reads — `bazel run` tool, not an action: the per-user SDK cache (#489)
    final String home = environment['HOME'] ?? '.';
    base = mac
        ? _joinPath(home, 'Library', 'Caches')
        : _joinPath(home, '.cache');
  }
  return _joinPath(base, 'rules_flutter', 'sdk');
}

/// Reads the SDK's version from `bin/cache/flutter.version.json` or `version`.
String? readSdkVersion(String root) {
  final cached = File('$root/bin/cache/flutter.version.json');
  if (cached.existsSync()) {
    try {
      final json =
          jsonDecode(cached.readAsStringSync()) as Map<String, Object?>;
      final Object? v = json['flutterVersion'] ?? json['frameworkVersion'];
      if (v is String && v.isNotEmpty) return v;
    } on FormatException {
      return null;
    }
  }
  final plain = File('$root/version');
  if (!plain.existsSync()) return null;
  final String text = plain.readAsStringSync().trim();
  return text.isEmpty ? null : text;
}

/// Returns the real SDK root an IDE shim names, when [self] is a shim's `bin/flutter`.
String? shimSdkRoot(String self) {
  final config = File('${File(self).parent.path}/$shimConfigName');
  if (!config.existsSync()) return null;
  return (jsonDecode(config.readAsStringSync())
          as Map<String, Object?>)['flutterRoot']
      as String?;
}

bool _isShimDir(String root) => File('$root/bin/$shimConfigName').existsSync();

/// Searches `PATH` in [environment] for an executable named [name].
String? findOnPath(
  String name,
  Map<String, String> environment, {
  bool? isWindows,
  String? skipSelf,
  bool skipFlutterShims = false,
}) {
  final bool win = isWindows ?? Platform.isWindows;
  final String rawPath = environment['PATH'] ?? environment['Path'] ?? '';
  final sep = win ? ';' : ':';
  for (final String dir in rawPath.split(sep)) {
    if (dir.isEmpty) continue;
    final String candidatePath = _joinPath(dir, name);
    final candidate = File(candidatePath);
    if (!candidate.existsSync()) continue;
    final String real = candidate.resolveSymbolicLinksSync();
    if (skipSelf != null && real == File(skipSelf).absolute.path) {
      continue;
    }
    if (skipFlutterShims && _isShimDir(_dirname(_dirname(real)))) {
      continue;
    }
    return real;
  }
  return null;
}

/// Finds a stock Flutter SDK in lookup order without ever downloading:
/// `--bazel-flutter` [flag], IDE shim beside [self], `FLUTTER_ROOT`, `PATH`
/// (matching [wantedVersion] when known), then the unpacked cache under
/// [defaultSdkCacheParent] (and optional [localPath]).
ResolvedStockFlutter findStockFlutter({
  required String self,
  required Map<String, String> environment,
  String? flag,
  String? wantedVersion,
  String? localPath,
  String? workspaceDir,
  bool allowMismatch = false,
  bool? isWindows,
  bool? isMacOS,
}) {
  final bool win = isWindows ?? Platform.isWindows;

  ResolvedStockFlutter resultOf(String root, StockFlutterSource source) {
    final String abs = Directory(root).absolute.path;
    return ResolvedStockFlutter(
      root: abs,
      source: source,
      version: readSdkVersion(abs),
      isWindows: win,
    );
  }

  void ensureComplete(String root, String contextLabel) {
    if (!hasSdkExecutable(root, isWindows: win)) {
      final binName = win ? r'bin\flutter.bat' : 'bin/flutter';
      throw StockFlutterException(
        'cannot find the stock `flutter` tool ($contextLabel has no $binName in $root). '
        'Run `$fetchFlutterCommand`, put Flutter on PATH, set FLUTTER_ROOT, or pass --bazel-flutter=<path>.',
      );
    }
  }

  if (flag != null && flag.isNotEmpty) {
    final String root = FileSystemEntity.isDirectorySync(flag)
        ? flag
        : _dirname(_dirname(File(flag).absolute.path));
    ensureComplete(root, '--bazel-flutter');
    return resultOf(root, StockFlutterSource.flag);
  }

  if (shimSdkRoot(self) case final String shimmed when shimmed.isNotEmpty) {
    ensureComplete(shimmed, 'IDE shim');
    return resultOf(shimmed, StockFlutterSource.ideShim);
  }

  if (environment['FLUTTER_ROOT'] case final String envRoot
      when envRoot.isNotEmpty && !_isShimDir(envRoot)) {
    ensureComplete(envRoot, 'FLUTTER_ROOT');
    return resultOf(envRoot, StockFlutterSource.flutterRootEnv);
  }

  // PATH lookup: split by `;` on Windows (`flutter.bat`) and `:` on POSIX (`flutter`).
  final exeName = win ? 'flutter.bat' : 'flutter';
  String? firstPathRoot;
  String? firstPathVersion;
  final String rawPath = environment['PATH'] ?? environment['Path'] ?? '';
  final sep = win ? ';' : ':';
  for (final String dir in rawPath.split(sep)) {
    if (dir.isEmpty) continue;
    final candidate = File(_joinPath(dir, exeName));
    if (!candidate.existsSync()) continue;
    final String real = candidate.resolveSymbolicLinksSync();
    if (real == File(self).absolute.path) continue;
    final String candidateRoot = _dirname(_dirname(real));
    if (_isShimDir(candidateRoot)) continue;
    final String? candidateVersion = readSdkVersion(candidateRoot);
    firstPathRoot ??= candidateRoot;
    firstPathVersion ??= candidateVersion;
    if (wantedVersion == null || candidateVersion == wantedVersion) {
      return resultOf(candidateRoot, StockFlutterSource.pathEnv);
    }
  }

  // Unpacked cache lookup: `$XDG_CACHE_HOME/rules_flutter/sdk/<version>`.
  final String cacheParent = defaultSdkCacheParent(
    environment,
    isWindows: win,
    isMacOS: isMacOS,
  );
  if (wantedVersion != null && wantedVersion.isNotEmpty) {
    final String cachedRoot = _joinPath(cacheParent, wantedVersion);
    if (hasSdkExecutable(cachedRoot, isWindows: win)) {
      return resultOf(cachedRoot, StockFlutterSource.cache);
    }
  }

  // Optional `local_path` from workspace `flutter.toolchain(local_path = ...)`.
  if (localPath != null && localPath.isNotEmpty) {
    final String resolvedLocal =
        _isAbsolutePath(localPath) || workspaceDir == null
        ? localPath
        : _joinPath(workspaceDir, localPath);
    if (hasSdkExecutable(resolvedLocal, isWindows: win)) {
      return resultOf(resolvedLocal, StockFlutterSource.localPath);
    }
  }

  if (firstPathRoot != null) {
    if (allowMismatch || wantedVersion == null) {
      return resultOf(firstPathRoot, StockFlutterSource.pathEnv);
    }
    throw StockFlutterException(
      'the stock flutter in $firstPathRoot is ${firstPathVersion ?? 'of unknown version'}, '
      'and the rules build with Flutter $wantedVersion. Fetch the pinned SDK with:\n'
      '  $fetchFlutterCommand\n'
      'Or install Flutter $wantedVersion, pass --bazel-flutter=<path>, or run with --bazel-allow-version-mismatch.',
    );
  }

  throw StockFlutterException(
    'cannot find the stock `flutter` tool. Fetch the pinned SDK with:\n'
    '  $fetchFlutterCommand\n'
    'Or install Flutter, put it on PATH, set FLUTTER_ROOT, or pass --bazel-flutter=<path>.',
  );
}

/// Whether any candidate stock Flutter exists on `--bazel-flutter`, shim,
/// `FLUTTER_ROOT`, `PATH`, or in the unpacked SDK cache directory.
bool hasAnyStockFlutterCandidate({
  required String self,
  required Map<String, String> environment,
  String? flag,
  bool? isWindows,
  bool? isMacOS,
}) {
  if (flag != null && flag.isNotEmpty) return true;
  if (shimSdkRoot(self) != null) return true;
  final String? envRoot = environment['FLUTTER_ROOT'];
  if (envRoot != null && envRoot.isNotEmpty && !_isShimDir(envRoot)) {
    return true;
  }
  final bool win = isWindows ?? Platform.isWindows;
  if (findOnPath(
        win ? 'flutter.bat' : 'flutter',
        environment,
        isWindows: win,
        skipSelf: self,
        skipFlutterShims: true,
      ) !=
      null) {
    return true;
  }
  final cacheDir = Directory(
    defaultSdkCacheParent(environment, isWindows: win, isMacOS: isMacOS),
  );
  if (cacheDir.existsSync()) {
    for (final FileSystemEntity entry in cacheDir.listSync()) {
      if (entry is Directory && hasSdkExecutable(entry.path, isWindows: win)) {
        return true;
      }
    }
  }
  return false;
}

/// Metadata parsed from `@flutter_cli_sdk//:cli_info.json`.
class CliSdkInfo {
  /// Creates metadata for the pinned Flutter SDK.
  const CliSdkInfo({
    required this.version,
    required this.localPath,
    required this.isCustom,
    required this.archives,
  });

  /// Decodes [jsonText].
  factory CliSdkInfo.fromJson(String jsonText) {
    final map = jsonDecode(jsonText) as Map<String, Object?>;
    final Object? rawArchives = map['archives'];
    final parsed = <String, ({String archive, String sha256})>{};
    if (rawArchives is Map) {
      for (final MapEntry<Object?, Object?> e in rawArchives.entries) {
        if (e.key is String && e.value is Map) {
          final v = e.value! as Map;
          final Object? a = v['archive'];
          final Object? s = v['sha256'];
          if (a is String && s is String) {
            parsed[e.key! as String] = (archive: a, sha256: s);
          }
        }
      }
    }
    return CliSdkInfo(
      version: (map['version'] as String?) ?? '',
      localPath: (map['local_path'] as String?) ?? '',
      isCustom: (map['is_custom'] as bool?) ?? false,
      archives: parsed,
    );
  }

  /// Pinned Flutter release version, or empty when `local_path` is used.
  final String version;

  /// `flutter.toolchain(local_path = ...)` value, or empty.
  final String localPath;

  /// Whether [version] came from a custom `flutter.version(...)` tag.
  final bool isCustom;

  /// Supported host -> `(archive, sha256)` map for stock releases.
  final Map<String, ({String archive, String sha256})> archives;
}

/// Runs `flutter --suppress-analytics --no-version-check pub get` in [appDir]
/// using the resolved stock Flutter SDK (never downloading it).
Future<void> runFlutterPubGet({
  required String toolName,
  required String appDir,
  required String self,
  required Map<String, String> environment,
  String? wantedVersion,
  String? localPath,
  String? workspaceDir,
  StringSink? log,
  Future<ProcessResult> Function(
    String executable,
    List<String> args,
    String workingDirectory,
    Map<String, String> env,
  )?
  runner,
}) async {
  final StringSink err = log ?? stderr;
  final ResolvedStockFlutter sdk = findStockFlutter(
    self: self,
    environment: environment,
    wantedVersion: (wantedVersion != null && wantedVersion.isNotEmpty)
        ? wantedVersion
        : null,
    localPath: localPath,
    workspaceDir: workspaceDir,
  );
  if (runner == null &&
      findOnPath(
            sdk.isWindows ? 'git.exe' : 'git',
            environment,
            isWindows: sdk.isWindows,
          ) ==
          null) {
    throw StockFlutterException(
      '`git` must be on PATH to run `flutter pub get`.',
    );
  }
  final String versionLabel = sdk.version ?? 'unknown';
  err.writeln(
    '$toolName: running `flutter pub get` with Flutter $versionLabel '
    '(${sdk.source.label}: ${sdk.root})',
  );
  final childEnv = <String, String>{
    ...environment,
    'FLUTTER_SUPPRESS_ANALYTICS': 'true',
    'FLUTTER_ROOT': sdk.root,
  };
  const args = <String>[
    '--suppress-analytics',
    '--no-version-check',
    'pub',
    'get',
  ];
  if (runner != null) {
    final ProcessResult res = await runner(
      sdk.executable,
      args,
      appDir,
      childEnv,
    );
    if (res.exitCode != 0) {
      throw StockFlutterException(
        '`flutter pub get` failed in $appDir (exit ${res.exitCode})',
      );
    }
    return;
  }
  final Process p = await Process.start(
    sdk.executable,
    args,
    workingDirectory: appDir,
    environment: childEnv,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  final int code = await p.exitCode;
  if (code != 0) {
    throw StockFlutterException(
      '`flutter pub get` failed in $appDir (exit $code)',
    );
  }
}
