/// Runnable launcher for `flutter_symbols_upload`: resolves iOS `.dSYM`
/// bundles and optional Dart `.symbols` / `.obfuscation_map.json` files from
/// Bazel runfiles and invokes Crashlytics, Sentry, or a custom upload tool.
///
/// Tokens and credentials are never read from `BUILD` files or build actions;
/// the invoked uploader inherits the caller's runtime environment.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

const String _configEnvVar = 'FLUTTER_SYMBOLS_UPLOAD_CONFIG';

/// Supported symbol upload presets for `flutter_symbols_upload.service`.
enum UploadService {
  /// Firebase Crashlytics `upload-symbols -gsp <plist> -p ios <dsyms>`.
  crashlytics,

  /// Sentry `sentry-cli debug-files upload <paths>`.
  sentry,

  /// Custom tool `<tool> <paths>`.
  custom,
}

/// Resolved inputs and configuration for one `flutter_symbols_upload` target.
class UploadConfig {
  /// Creates a resolved upload configuration.
  const UploadConfig({
    required this.targetLabel,
    required this.appLabel,
    required this.service,
    required this.compilationMode,
    required this.toolPath,
    required this.dsymPaths,
    this.configPath,
    this.debugInfoPaths = const <String>[],
    this.obfuscationMapPaths = const <String>[],
  });

  /// Bazel label of the `flutter_symbols_upload` target.
  final String targetLabel;

  /// Bazel label of the `app` target.
  final String appLabel;

  /// Upload preset selected on the rule.
  final UploadService service;

  /// Bazel compilation mode (`opt`, `fastbuild`, `dbg`, or empty).
  final String compilationMode;

  /// Resolved path to the executable upload tool.
  final String toolPath;

  /// Optional resolved path to the service config file (required for Crashlytics).
  final String? configPath;

  /// Resolved `.dSYM` paths from `app`'s `dsyms` output group.
  final List<String> dsymPaths;

  /// Resolved `.symbols` paths from `split_debug_info = True`.
  final List<String> debugInfoPaths;

  /// Resolved `.obfuscation_map.json` paths from `obfuscate = True`.
  final List<String> obfuscationMapPaths;
}

/// User-facing failure printed to stderr before exiting non-zero.
class SymbolsUploadException implements Exception {
  /// Creates an upload failure with [message].
  const SymbolsUploadException(this.message);

  /// Diagnostic shown to the user.
  final String message;

  @override
  String toString() => message;
}

/// Parsed CLI options for `symbols_upload`.
class ParsedUploadArgs {
  /// Creates parsed CLI options.
  const ParsedUploadArgs({
    required this.dryRun,
    required this.help,
    this.configOverride,
  });

  /// Whether `--dry-run` was passed.
  final bool dryRun;

  /// Whether `-h` or `--help` was passed.
  final bool help;

  /// Optional `--config` override path or rlocation.
  final String? configOverride;
}

/// Parses `flutter_symbols_upload` CLI arguments (`--dry-run`, `--config`,
/// `--help`), mirroring Android `CrashlyticsUpload` option names.
ParsedUploadArgs parseUploadArgs(List<String> args) {
  var dryRun = false;
  var help = false;
  String? configOverride;

  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '--dry-run') {
      dryRun = true;
    } else if (arg == '-h' || arg == '--help') {
      help = true;
    } else if (arg == '--config') {
      if (i + 1 >= args.length || args[i + 1].isEmpty) {
        throw const SymbolsUploadException('--config requires a manifest path');
      }
      configOverride = args[++i];
    } else if (arg.startsWith('--config=')) {
      final String value = arg.substring('--config='.length);
      if (value.isEmpty) {
        throw const SymbolsUploadException('--config requires a manifest path');
      }
      configOverride = value;
    } else {
      throw SymbolsUploadException(
        'unknown argument `$arg` (known: --dry-run, --config <path>, --help)',
      );
    }
  }
  return ParsedUploadArgs(
    dryRun: dryRun,
    help: help,
    configOverride: configOverride,
  );
}

/// Parses [raw] into an [UploadService] preset.
UploadService parseUploadService(String raw) {
  return switch (raw) {
    'crashlytics' => UploadService.crashlytics,
    'sentry' => UploadService.sentry,
    'custom' => UploadService.custom,
    _ => throw SymbolsUploadException(
      'unsupported service `$raw` (expected crashlytics, sentry, or custom)',
    ),
  };
}

/// Builds the exact executable + argument vector for [config].
///
/// Fails with a diagnostic naming `--apple_generate_dsym` (and `-c opt` when
/// not in release mode) if no `.dSYM` bundles were produced.
List<String> buildUploadCommand(UploadConfig config) {
  if (config.dsymPaths.isEmpty) {
    if (config.compilationMode != 'opt') {
      final String modeLabel = config.compilationMode.isEmpty
          ? 'non-release'
          : config.compilationMode;
      throw SymbolsUploadException(
        'no dSYM files were built for ${config.appLabel} (built in '
        '$modeLabel mode). Build in release mode with --apple_generate_dsym: '
        'bazel run -c opt --apple_generate_dsym ${config.targetLabel}',
      );
    }
    throw SymbolsUploadException(
      'no dSYM files were built for ${config.appLabel}. Pass '
      '--apple_generate_dsym: bazel run -c opt --apple_generate_dsym '
      '${config.targetLabel}',
    );
  }

  final allSymbolPaths = <String>[
    ...config.dsymPaths,
    ...config.debugInfoPaths,
    ...config.obfuscationMapPaths,
  ];

  switch (config.service) {
    case UploadService.crashlytics:
      final String? plist = config.configPath;
      if (plist == null || plist.isEmpty) {
        throw SymbolsUploadException(
          '${config.targetLabel}: `config` is required when '
          'service = "crashlytics"',
        );
      }
      return <String>[
        config.toolPath,
        '-gsp',
        plist,
        '-p',
        'ios',
        ...config.dsymPaths,
      ];
    case UploadService.sentry:
      return <String>[
        config.toolPath,
        'debug-files',
        'upload',
        ...allSymbolPaths,
      ];
    case UploadService.custom:
      return <String>[
        config.toolPath,
        ...allSymbolPaths,
      ];
  }
}

/// Formats [argv] safely for display (`--dry-run` or error messages), quoting
/// arguments containing whitespace or shell metacharacters.
String formatUploadCommand(List<String> argv) {
  return argv.map(_quoteArg).join(' ');
}

String _quoteArg(String arg) {
  if (arg.isEmpty) return "''";
  if (RegExp(r'^[A-Za-z0-9_./:@=+-]+$').hasMatch(arg)) {
    return arg;
  }
  return "'${arg.replaceAll("'", r"'\''")}'";
}

/// Prints CLI usage to [sink].
void printUploadUsage(StringSink sink, {String target = '//:upload_symbols'}) {
  sink
    ..writeln(
      'Usage: bazel run -c opt --apple_generate_dsym $target -- [options]',
    )
    ..writeln()
    ..writeln('Options:')
    ..writeln(
      '  --dry-run       Print the upload command and symbol paths without running the tool',
    )
    ..writeln(
      '  --config <path> Upload manifest rlocation or path (default: Bazel-injected manifest)',
    )
    ..writeln('  --help, -h      Print this help message');
}

String _resolvePathOrRlocation(String value, String what, Runfiles? runfiles) {
  if (FileSystemEntity.typeSync(value) != FileSystemEntityType.notFound) {
    return value;
  }
  if (runfiles != null) {
    final String resolved = runfiles.rlocation(value);
    if (resolved.isNotEmpty &&
        FileSystemEntity.typeSync(resolved) != FileSystemEntityType.notFound) {
      return resolved;
    }
  }
  throw SymbolsUploadException('cannot find $what `$value`');
}

String _collapseDsymBundlePath(String resolvedPath) {
  final String normalized = resolvedPath.replaceAll(r'\', '/');
  final int marker = normalized.lastIndexOf('.dSYM/');
  if (marker == -1) return resolvedPath;
  final String bundlePath = resolvedPath.substring(0, marker + '.dSYM'.length);
  if (FileSystemEntity.typeSync(bundlePath) == FileSystemEntityType.directory) {
    return bundlePath;
  }
  return resolvedPath;
}

List<String> _resolveDsymBundles(List<String> rawDsyms, Runfiles? runfiles) {
  final seen = <String>{};
  final bundles = <String>[];
  for (final r in rawDsyms) {
    final String resolved = _resolvePathOrRlocation(r, 'dSYM', runfiles);
    final String bundle = _collapseDsymBundlePath(resolved);
    if (seen.add(bundle)) {
      bundles.add(bundle);
    }
  }
  return bundles;
}

List<String> _stringListField(Map<String, Object?> raw, String key) {
  final List<Object?> items = raw[key] as List<Object?>? ?? const <Object?>[];
  return <String>[
    for (final item in items)
      if (item is String && item.isNotEmpty) item,
  ];
}

UploadConfig _loadConfigFromManifest(String manifestPath, Runfiles? runfiles) {
  final Object? decoded = jsonDecode(File(manifestPath).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw SymbolsUploadException(
      'invalid upload manifest in $manifestPath: expected JSON object',
    );
  }
  final String refusal = decoded['refusal'] as String? ?? '';
  if (refusal.isNotEmpty) {
    throw SymbolsUploadException(refusal);
  }
  final String targetLabel =
      decoded['target_label'] as String? ?? '//:upload_symbols';
  final String appLabel = decoded['app_label'] as String? ?? '';
  final UploadService service = parseUploadService(
    decoded['service'] as String? ?? '',
  );
  final String compilationMode = decoded['compilation_mode'] as String? ?? '';

  final List<String> rawDsyms = _stringListField(decoded, 'dsyms');
  final List<String> rawDebugInfo = _stringListField(decoded, 'debug_info');
  final List<String> rawMaps = _stringListField(decoded, 'obfuscation_map');

  // Check dSYM presence before resolving files so missing --apple_generate_dsym
  // always surfaces the user-facing flag diagnostic first.
  if (rawDsyms.isEmpty) {
    return UploadConfig(
      targetLabel: targetLabel,
      appLabel: appLabel,
      service: service,
      compilationMode: compilationMode,
      toolPath: decoded['tool'] as String? ?? '',
      configPath: decoded['config'] as String?,
      dsymPaths: const <String>[],
    );
  }

  final String rawTool = decoded['tool'] as String? ?? '';
  if (rawTool.isEmpty) {
    throw SymbolsUploadException('$targetLabel: upload manifest has no tool');
  }
  final String toolPath = _resolvePathOrRlocation(
    rawTool,
    'upload tool',
    runfiles,
  );

  final rawConfig = decoded['config'] as String?;
  final String? configPath = (rawConfig == null || rawConfig.isEmpty)
      ? null
      : _resolvePathOrRlocation(rawConfig, 'config file', runfiles);

  return UploadConfig(
    targetLabel: targetLabel,
    appLabel: appLabel,
    service: service,
    compilationMode: compilationMode,
    toolPath: toolPath,
    configPath: configPath,
    dsymPaths: _resolveDsymBundles(rawDsyms, runfiles),
    debugInfoPaths: <String>[
      for (final r in rawDebugInfo)
        _resolvePathOrRlocation(r, 'Dart symbols', runfiles),
    ],
    obfuscationMapPaths: <String>[
      for (final r in rawMaps)
        _resolvePathOrRlocation(r, 'obfuscation map', runfiles),
    ],
  );
}

String _locateManifestPath({
  required String? configOverride,
  required Map<String, String> env,
  required String executablePath,
  required Runfiles? runfiles,
}) {
  final String? candidate =
      (configOverride != null && configOverride.isNotEmpty)
      ? configOverride
      : env[_configEnvVar];
  if (candidate != null && candidate.isNotEmpty) {
    return _resolvePathOrRlocation(candidate, 'upload manifest', runfiles);
  }
  final fallback = '$executablePath.symbols_upload.json';
  if (File(fallback).existsSync()) {
    return fallback;
  }
  if (executablePath.toLowerCase().endsWith('.exe')) {
    final String exeStem = executablePath.substring(
      0,
      executablePath.length - 4,
    );
    final windowsFallback = '$exeStem.symbols_upload.json';
    if (File(windowsFallback).existsSync()) {
      return windowsFallback;
    }
  }
  throw const SymbolsUploadException(
    'missing `$_configEnvVar` environment variable or `--config` flag; '
    'run via `bazel run -c opt --apple_generate_dsym //:<target>`',
  );
}

/// Runs the upload workflow and returns a process exit code.
///
/// Exposed with injectable environment, streams, and process runner so unit
/// tests can verify every preset without spawning Bazel.
Future<int> runUpload(
  List<String> args, {
  Map<String, String>? env,
  StringSink? out,
  StringSink? err,
  String? executablePath,
  Runfiles? runfiles,
  Future<int> Function(List<String> cmd)? processRunner,
}) async {
  final Map<String, String> activeEnv = env ?? Platform.environment;
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final String exe = executablePath ?? Platform.executable;

  try {
    final ParsedUploadArgs parsed = parseUploadArgs(args);
    if (parsed.help) {
      printUploadUsage(stdoutSink);
      return 0;
    }

    final Runfiles? rf = runfiles ?? _tryCreateRunfiles();
    final String manifestPath = _locateManifestPath(
      configOverride: parsed.configOverride,
      env: activeEnv,
      executablePath: exe,
      runfiles: rf,
    );
    final UploadConfig config = _loadConfigFromManifest(manifestPath, rf);
    final List<String> cmd = buildUploadCommand(config);

    stdoutSink.writeln(formatUploadCommand(cmd));
    if (parsed.dryRun) {
      return 0;
    }

    final int rc = processRunner != null
        ? await processRunner(cmd)
        : await _runInherited(cmd, activeEnv);
    if (rc != 0) {
      throw SymbolsUploadException(
        'command exited with code $rc: ${formatUploadCommand(cmd)}',
      );
    }
    return 0;
  } on SymbolsUploadException catch (e) {
    stderrSink.writeln('symbols_upload: ${e.message}');
    return 1;
  }
}

Runfiles? _tryCreateRunfiles() {
  try {
    return Runfiles.create();
  } on Object {
    return null;
  }
}

Future<int> _runInherited(List<String> cmd, Map<String, String> env) async {
  final Process proc = await Process.start(
    cmd.first,
    cmd.sublist(1),
    environment: env,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return await proc.exitCode;
}

Future<void> main(List<String> args) async {
  exitCode = await runUpload(args);
}
