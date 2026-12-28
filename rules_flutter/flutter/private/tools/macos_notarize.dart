/// Notarizes and staples a macOS `.app` bundle via `xcrun notarytool` and
/// `xcrun stapler` after running local pre-upload `codesign` checks.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';

import 'app_archive.dart';

/// Documentation link included in pre-upload failure messages.
const String notarizationDocsHint =
    'See https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/macos-notarization.md';

/// Callback executing a host tool (injectable for unit tests).
typedef CommandRunner = Future<ProcessResult> Function(
  String executable,
  List<String> args, {
  String? workingDirectory,
  Map<String, String>? environment,
});

/// Parsed CLI options for `flutter_macos_notarize`.
class NotarizeOptions {
  /// Creates parsed options.
  const NotarizeOptions({
    this.app,
    this.keychainProfile,
    this.output,
    this.dryRun = false,
    this.help = false,
  });

  /// Parses [argv]; throws [FormatException] on invalid or unknown flags.
  factory NotarizeOptions.parse(List<String> argv) {
    String? app;
    String? keychainProfile;
    String? output;
    var dryRun = false;
    var help = false;
    for (var i = 0; i < argv.length; i++) {
      final String arg = argv[i];
      if (arg == '-h' || arg == '--help') {
        help = true;
      } else if (arg == '--dry-run') {
        dryRun = true;
      } else if (arg == '--app') {
        if (i + 1 >= argv.length) {
          throw const FormatException('--app requires a .zip or .app path.');
        }
        app = argv[++i];
      } else if (arg.startsWith('--app=')) {
        app = arg.substring('--app='.length);
      } else if (arg == '--keychain-profile') {
        if (i + 1 >= argv.length) {
          throw const FormatException(
            '--keychain-profile requires a notarytool keychain profile name.',
          );
        }
        keychainProfile = argv[++i];
      } else if (arg.startsWith('--keychain-profile=')) {
        keychainProfile = arg.substring('--keychain-profile='.length);
      } else if (arg == '--output') {
        if (i + 1 >= argv.length) {
          throw const FormatException('--output requires a directory path.');
        }
        output = argv[++i];
      } else if (arg.startsWith('--output=')) {
        output = arg.substring('--output='.length);
      } else {
        throw FormatException('unknown option: $arg');
      }
    }
    return NotarizeOptions(
      app: app,
      keychainProfile: keychainProfile,
      output: output,
      dryRun: dryRun,
      help: help,
    );
  }

  /// Optional override of the built macOS `.zip` or `.app` path.
  final String? app;

  /// Keychain profile created via `xcrun notarytool store-credentials`.
  final String? keychainProfile;

  /// Output directory receiving `<App>.app` and `<App>.zip`.
  final String? output;

  /// When `true`, runs pre-upload checks and prints commands without uploading.
  final bool dryRun;

  /// Whether `--help` / `-h` was requested.
  final bool help;
}

/// Usage help for `bazel run -c opt //:notarize -- ...`.
const String notarizeUsage = '''
Usage: bazel run -c opt //:notarize -- --keychain-profile=<name> --output=<dir> [options]

Unpacks the built macOS app, verifies hardened runtime + Developer ID timestamp
signing on the bundle and all nested binaries, submits to Apple notarization via
`xcrun notarytool`, staples and validates the ticket, and writes the stapled
`.app` and `.zip` to `--output`.

Options:
  --keychain-profile=<name>  Keychain profile created with `xcrun notarytool store-credentials`
  --output=<dir>             Output directory for stapled `.app` and `.zip`
  --dry-run                  Run pre-upload codesign checks and print commands without uploading
  --app=<path>               Override path or runfiles rlocation to `.zip` or `.app`
  -h, --help                 Show this help message
''';

/// Exception thrown when notarization preflight, submission, or stapling fails.
class NotarizeException implements Exception {
  /// Creates an exception with user-facing [message].
  const NotarizeException(this.message);

  /// User-facing diagnostic message.
  final String message;

  @override
  String toString() => message;
}

/// Runs `flutter_macos_notarize` with [argv] and returns exit code `0` or `1`.
Future<int> runMacosNotarize(
  List<String> argv, {
  Map<String, String>? environment,
  String? operatingSystem,
  CommandRunner? runner,
  StringSink? out,
  StringSink? err,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final String os = operatingSystem ?? Platform.operatingSystem;
  final CommandRunner runCmd = runner ?? _defaultRunner;
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;

  final NotarizeOptions options;
  try {
    options = NotarizeOptions.parse(argv);
  } on FormatException catch (e) {
    stderrSink.writeln('macos_notarize: ${e.message}');
    stderrSink.write(notarizeUsage);
    return 1;
  }
  if (options.help) {
    stdoutSink.write(notarizeUsage);
    return 0;
  }

  final String profile = options.keychainProfile ?? '';
  if (!options.dryRun && profile.isEmpty) {
    stderrSink.writeln(
      'macos_notarize: --keychain-profile <name> is required. Create one once with:\n'
      '  xcrun notarytool store-credentials <profile> --apple-id <id> --team-id <team>\n'
      '$notarizationDocsHint',
    );
    return 1;
  }

  final String outputFlag = options.output ?? '';
  if (!options.dryRun && outputFlag.isEmpty) {
    stderrSink.writeln(
      'macos_notarize: --output <dir> is required to write the stapled .app and .zip.',
    );
    return 1;
  }

  if (runner == null && os != 'macos') {
    stderrSink.writeln(
      'macos_notarize: Apple codesign, ditto, notarytool, and stapler require macOS (current host: $os).',
    );
    return 1;
  }

  final String? appInput = options.app ?? env['MACOS_NOTARIZE_APP'];
  if (appInput == null || appInput.isEmpty) {
    stderrSink.writeln(
      'macos_notarize: no app bundle path provided (MACOS_NOTARIZE_APP is unset; run via `bazel run` on a `flutter_macos_notarize` target or pass --app=<path>).',
    );
    return 1;
  }

  final String resolvedInput = _resolveAppInput(appInput, env);
  // ignore: no_wall_clock_in_actions — bazel run launcher scratch directory for unpacking and stapling
  final Directory workDir = Directory.systemTemp.createTempSync(
    'macos_notarize_',
  );
  try {
    final String unpackDir = _joinPath(workDir.path, 'unpack');
    Directory(unpackDir).createSync(recursive: true);

    final String appBundlePath = await _prepareAppBundle(
      inputPath: resolvedInput,
      unpackDir: unpackDir,
      environment: env,
      runner: runCmd,
    );
    final String appDirName = _basename(appBundlePath);

    await verifyCodesignForNotarization(
      appBundlePath: appBundlePath,
      environment: env,
      runner: runCmd,
    );

    final String uploadZip = _joinPath(
      workDir.path,
      _joinPath('upload', '$appDirName.zip'),
    );
    Directory(_dirname(uploadZip)).createSync(recursive: true);

    final effectiveProfile = profile.isNotEmpty
        ? profile
        : '<keychain-profile>';
    final String effectiveOutput = outputFlag.isNotEmpty
        ? _resolveUserPath(outputFlag, env)
        : '<output-dir>';

    final packArgs = <String>[
      '-c',
      '-k',
      '--keepParent',
      appBundlePath,
      uploadZip,
    ];
    final submitArgs = <String>[
      'notarytool',
      'submit',
      uploadZip,
      '--keychain-profile',
      effectiveProfile,
      '--wait',
      '--output-format',
      'json',
    ];
    final stapleArgs = <String>['stapler', 'staple', appBundlePath];
    final validateArgs = <String>['stapler', 'validate', appBundlePath];

    if (options.dryRun) {
      stdoutSink.writeln(
        'macos_notarize: pre-upload codesign checks passed for $appDirName.',
      );
      stdoutSink.writeln('Dry run — would execute:');
      stdoutSink.writeln('  ${_formatCommand('ditto', packArgs)}');
      stdoutSink.writeln('  ${_formatCommand('xcrun', submitArgs)}');
      stdoutSink.writeln('  ${_formatCommand('xcrun', stapleArgs)}');
      stdoutSink.writeln('  ${_formatCommand('xcrun', validateArgs)}');
      stdoutSink.writeln(
        '  write ${_joinPath(effectiveOutput, appDirName)} and ${_joinPath(effectiveOutput, '$appDirName.zip')}',
      );
      return 0;
    }

    await _runChecked(
      'ditto',
      packArgs,
      environment: env,
      runner: runCmd,
      stepLabel: 'pack $appDirName for notarization',
    );

    final ProcessResult submitRes = await runCmd(
      'xcrun',
      submitArgs,
      environment: env,
    );
    final String submitOut = '${submitRes.stdout}'.trim();
    final String submitErr = '${submitRes.stderr}'.trim();
    final ({String? id, String? status, String? message}) parsed =
        parseNotarytoolSubmitJson(submitOut);

    if (submitRes.exitCode != 0 || parsed.status != 'Accepted') {
      final String statusText = parsed.status ?? 'exit ${submitRes.exitCode}';
      stderrSink.writeln(
        'macos_notarize: notarization failed (status: $statusText'
        '${parsed.id != null ? ', id: ${parsed.id}' : ''})'
        '${parsed.message != null ? ': ${parsed.message}' : ''}.',
      );
      if (parsed.id == null && submitOut.isNotEmpty) {
        stderrSink.writeln(submitOut);
      }
      if (submitErr.isNotEmpty) {
        stderrSink.writeln(submitErr);
      }
      if (parsed.id != null && parsed.id!.isNotEmpty) {
        final ProcessResult logRes = await runCmd(
          'xcrun',
          <String>[
            'notarytool',
            'log',
            parsed.id!,
            '--keychain-profile',
            effectiveProfile,
          ],
          environment: env,
        );
        final String logOut = '${logRes.stdout}'.trim();
        final String logErr = '${logRes.stderr}'.trim();
        if (logOut.isNotEmpty) {
          stderrSink.writeln(logOut);
        }
        if (logErr.isNotEmpty) {
          stderrSink.writeln(logErr);
        }
      }
      return 1;
    }

    await _runChecked(
      'xcrun',
      stapleArgs,
      environment: env,
      runner: runCmd,
      stepLabel: 'staple $appDirName',
    );
    await _runChecked(
      'xcrun',
      validateArgs,
      environment: env,
      runner: runCmd,
      stepLabel: 'validate stapled $appDirName',
    );

    Directory(effectiveOutput).createSync(recursive: true);
    final String destApp = _joinPath(effectiveOutput, appDirName);
    final String destZip = _joinPath(effectiveOutput, '$appDirName.zip');
    _deleteExistingPath(destApp);
    _deleteExistingPath(destZip);

    await _runChecked(
      'ditto',
      <String>[appBundlePath, destApp],
      environment: env,
      runner: runCmd,
      stepLabel: 'copy stapled $appDirName to $effectiveOutput',
    );
    await _runChecked(
      'ditto',
      <String>['-c', '-k', '--keepParent', destApp, destZip],
      environment: env,
      runner: runCmd,
      stepLabel: 'write stapled archive $destZip',
    );

    stdoutSink.writeln('macos_notarize: notarized and stapled $destApp');
    stdoutSink.writeln('macos_notarize: wrote $destZip');
    return 0;
  } on NotarizeException catch (e) {
    stderrSink.writeln('macos_notarize: ${e.message}');
    return 1;
  } finally {
    if (workDir.existsSync()) {
      workDir.deleteSync(recursive: true);
    }
  }
}

/// Parses `xcrun notarytool submit --output-format json` stdout.
({String? id, String? status, String? message}) parseNotarytoolSubmitJson(
  String rawStdout,
) {
  if (rawStdout.isEmpty) {
    return (id: null, status: null, message: null);
  }
  try {
    final Object? decoded = jsonDecode(rawStdout);
    if (decoded is! Map<String, Object?>) {
      return (id: null, status: null, message: null);
    }
    return (
      id: decoded['id'] is String ? decoded['id']! as String : null,
      status: decoded['status'] is String ? decoded['status']! as String : null,
      message: decoded['message'] is String
          ? decoded['message']! as String
          : null,
    );
  } on FormatException {
    return (id: null, status: null, message: null);
  }
}

/// Verifies hardened runtime, non-adhoc signature, and timestamp on
/// [appBundlePath] and all nested bundles/libraries/executables.
Future<void> verifyCodesignForNotarization({
  required String appBundlePath,
  required Map<String, String> environment,
  required CommandRunner runner,
}) async {
  final List<String> targets = collectSignedTargets(appBundlePath);
  for (final target in targets) {
    final ProcessResult res = await runner(
      'codesign',
      <String>['-dvvv', target],
      environment: environment,
    );
    final String details = '${res.stdout}\n${res.stderr}'.trim();
    final String shown = _displayTargetPath(appBundlePath, target);
    if (res.exitCode != 0) {
      throw NotarizeException(
        '$shown: `codesign -dvvv` failed (exit ${res.exitCode}): $details. '
        '$notarizationDocsHint',
      );
    }
    final String? failure = validateCodesignOutput(details);
    if (failure != null) {
      throw NotarizeException('$shown: $failure. $notarizationDocsHint');
    }
  }
}

/// Validates `codesign -dvvv` output for notarization requirements; returns
/// a concise failure reason or `null` when valid.
String? validateCodesignOutput(String output) {
  final RegExpMatch? flagsMatch = RegExp(
    r'(?:^|\n)CodeDirectory\b[^\n]*\bflags=[^\n]*',
  ).firstMatch(output);
  final String flagsLine = flagsMatch?.group(0) ?? '';
  if (RegExp(
        r'(?:^|\n)\s*Signature=adhoc\b',
        caseSensitive: false,
      ).hasMatch(output) ||
      RegExp(
        r'flags=0x[0-9a-fA-F]+\([^)]*\badhoc\b[^)]*\)',
        caseSensitive: false,
      ).hasMatch(flagsLine)) {
    return 'ad-hoc signature (`adhoc`) cannot be notarized; sign with a Developer ID Application certificate';
  }
  if (!RegExp(
    r'flags=0x[0-9a-fA-F]+\([^)]*\bruntime\b[^)]*\)',
  ).hasMatch(flagsLine)) {
    return 'missing hardened runtime flag (`--options=runtime`)';
  }
  if (!RegExp(
    r'(?:^|\n)\s*Timestamp=(?!none\b)\S',
    caseSensitive: false,
  ).hasMatch(output)) {
    return 'missing secure timestamp (`--timestamp`, expected non-`none` `Timestamp=...` in codesign output)';
  }
  return null;
}

/// Collects nested bundles, shared libraries, and Mach-O/executable binaries
/// inside [appBundlePath], with [appBundlePath] last.
List<String> collectSignedTargets(String appBundlePath) {
  final targets = <String>[];
  final contentsDir = Directory(_joinPath(appBundlePath, 'Contents'));
  if (contentsDir.existsSync()) {
    void walk(Directory dir) {
      final List<FileSystemEntity> entries = dir.listSync(followLinks: false);
      entries.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in entries) {
        if (entity is Link) continue;
        final String name = _basename(entity.path);
        if (entity is Directory) {
          if (name == '_CodeSignature' || name.endsWith('.lproj')) continue;
          if (_isBundleDirName(name)) {
            targets.add(entity.path);
          }
          walk(entity);
        } else if (entity is File) {
          if (_isSignableFile(entity, name)) {
            targets.add(entity.path);
          }
        }
      }
    }

    walk(contentsDir);
  }
  targets.add(appBundlePath);
  return targets;
}

bool _isBundleDirName(String name) =>
    name.endsWith('.app') ||
    name.endsWith('.appex') ||
    name.endsWith('.framework') ||
    name.endsWith('.xpc') ||
    name.endsWith('.bundle') ||
    name.endsWith('.kext') ||
    name.endsWith('.plugin');

bool _isSignableFile(File file, String name) {
  if (name.endsWith('.dylib') || name.endsWith('.so')) return true;
  if (_basename(_dirname(file.path)) == 'MacOS') return true;
  return _hasMachOMagic(file);
}

bool _hasMachOMagic(File file) {
  try {
    final RandomAccessFile raf = file.openSync();
    try {
      final Uint8List bytes = raf.readSync(4);
      if (bytes.length < 4) return false;
      final int be =
          (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
      return be == 0xFEEDFACE ||
          be == 0xFEEDFACF ||
          be == 0xCEFAEDFE ||
          be == 0xCFFAEDFE ||
          be == 0xCAFEBABE ||
          be == 0xBEBAFECA;
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return false;
  }
}

Future<String> _prepareAppBundle({
  required String inputPath,
  required String unpackDir,
  required Map<String, String> environment,
  required CommandRunner runner,
}) async {
  final String cleanInput = inputPath.replaceAll(RegExp(r'[/\\]+$'), '');
  if (_basename(cleanInput).endsWith('.app') &&
      Directory(cleanInput).existsSync()) {
    final String dest = _joinPath(unpackDir, _basename(cleanInput));
    await _runChecked(
      'ditto',
      <String>[cleanInput, dest],
      environment: environment,
      runner: runner,
      stepLabel: 'copy $cleanInput into temporary directory',
    );
    return dest;
  }
  if (!File(inputPath).existsSync()) {
    throw NotarizeException('app archive or bundle not found: $inputPath');
  }
  try {
    checkAppArchive(File(inputPath).readAsBytesSync());
  } on FormatException catch (e) {
    throw NotarizeException('refusing to unpack $inputPath: ${e.message}');
  }
  await _runChecked(
    'ditto',
    <String>['-x', '-k', inputPath, unpackDir],
    environment: environment,
    runner: runner,
    stepLabel: 'unpack $inputPath',
  );
  final found = <String>[];
  for (final FileSystemEntity entity in Directory(unpackDir).listSync(
    followLinks: false,
  )) {
    if (entity is Directory && entity.path.endsWith('.app')) {
      found.add(entity.path);
    }
  }
  found.sort();
  if (found.isEmpty) {
    throw NotarizeException(
      'expected a .app bundle at the top level of $inputPath, found none.',
    );
  }
  return found.first;
}

Future<void> _runChecked(
  String executable,
  List<String> args, {
  required Map<String, String> environment,
  required CommandRunner runner,
  required String stepLabel,
}) async {
  final ProcessResult res = await runner(
    executable,
    args,
    environment: environment,
  );
  if (res.exitCode != 0) {
    final String details = '${res.stderr}\n${res.stdout}'.trim();
    throw NotarizeException(
      'failed to $stepLabel ($executable exited with ${res.exitCode})'
      '${details.isEmpty ? '' : ': $details'}',
    );
  }
}

void _deleteExistingPath(String path) {
  switch (FileSystemEntity.typeSync(path, followLinks: false)) {
    case FileSystemEntityType.notFound:
      return;
    case FileSystemEntityType.directory:
      Directory(path).deleteSync(recursive: true);
    case FileSystemEntityType.link:
      Link(path).deleteSync();
    case FileSystemEntityType.file:
    case FileSystemEntityType.pipe:
    case FileSystemEntityType.unixDomainSock:
      File(path).deleteSync();
  }
}

String _resolveAppInput(String raw, Map<String, String> env) {
  if (_isAbsolutePath(raw) ||
      File(raw).existsSync() ||
      Directory(raw).existsSync()) {
    return raw;
  }
  try {
    final runfiles = Runfiles.create();
    final String resolved = runfiles.rlocation(raw);
    if (File(resolved).existsSync() || Directory(resolved).existsSync()) {
      return resolved;
    }
  } on Object {
    // Fall back to workspace/cwd relative lookup below.
  }
  return _resolveUserPath(raw, env);
}

String _resolveUserPath(String raw, Map<String, String> env) {
  if (_isAbsolutePath(raw)) return raw;
  final String? bwd = env['BUILD_WORKSPACE_DIRECTORY'];
  final String base = (bwd != null && bwd.isNotEmpty)
      ? bwd
      : Directory.current.path;
  return _joinPath(base, raw);
}

String _displayTargetPath(String appBundlePath, String target) {
  final String appName = _basename(appBundlePath);
  if (target == appBundlePath) return appName;
  final prefix = '$appBundlePath${Platform.pathSeparator}';
  if (target.startsWith(prefix)) {
    final String rel = target.substring(prefix.length).replaceAll(r'\', '/');
    return '$appName/$rel';
  }
  return target;
}

String _formatCommand(String exe, List<String> args) =>
    <String>[exe, ...args].map(_shellQuoteForDisplay).join(' ');

String _shellQuoteForDisplay(String arg) {
  if (RegExp(r'^[A-Za-z0-9_./:=+-]+$').hasMatch(arg)) return arg;
  return "'${arg.replaceAll("'", r"'\''")}'";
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
  environment: environment ?? Platform.environment,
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

String _dirname(String path) => File(path).parent.path;

String _basename(String path) {
  final String trimmed = path.replaceAll(RegExp(r'[/\\]+$'), '');
  final int idx = trimmed.lastIndexOf(RegExp(r'[/\\]'));
  return idx == -1 ? trimmed : trimmed.substring(idx + 1);
}

bool _isAbsolutePath(String path) =>
    path.startsWith('/') ||
    path.startsWith(r'\') ||
    RegExp(r'^[a-zA-Z]:[/\\]').hasMatch(path);

Future<void> main(List<String> args) async {
  exit(await runMacosNotarize(args));
}
