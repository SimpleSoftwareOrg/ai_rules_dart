/// Launcher for `@rules_flutter//flutter:flutter`.
///
/// Downloads and verifies the official Flutter SDK archive of the pinned
/// version on first use into `$XDG_CACHE_HOME/rules_flutter/sdk/<version>`
/// (or platform per-user cache dir on macOS/Windows), then invokes `flutter`
/// in `BUILD_WORKING_DIRECTORY` with analytics and version checks disabled.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:rules_flutter_stock_flutter/stock_flutter.dart';
import 'package:runfiles/runfiles.dart';

/// Default base storage URL for Flutter SDK archives.
const String defaultStorageBaseUrl = 'https://storage.googleapis.com';

const Set<String> _blockedSubcommands = <String>{
  'upgrade',
  'downgrade',
  'channel',
};

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Formats an archive byte length for display before downloading.
String formatArchiveSize(int bytes) {
  if (bytes < 0) return 'unknown size';
  if (bytes >= 1000 * 1000 * 1000) {
    return '${(bytes / (1000 * 1000 * 1000)).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1000 * 1000) {
    return '${(bytes / (1000 * 1000)).toStringAsFixed(1)} MB';
  }
  return '$bytes B';
}

/// Returns the normalized host platform key (`linux-x64`, `linux-arm64`,
/// `darwin-x64`, `darwin-arm64`, `windows-x64`, `windows-arm64`).
String detectHostPlatform({
  String? osOverride,
  String? archOverride,
  Map<String, String>? environment,
}) {
  final String os = osOverride ?? Platform.operatingSystem;
  var arch = archOverride;
  if (arch == null) {
    final Map<String, String> env = environment ?? Platform.environment;
    if (os == 'windows') {
      arch =
          env['PROCESSOR_ARCHITEW6432'] ?? env['PROCESSOR_ARCHITECTURE'] ?? '';
    } else {
      final ProcessResult res = Process.runSync(
        'uname',
        const <String>['-m'],
        environment: env,
        includeParentEnvironment: false,
      );
      arch = res.exitCode == 0 ? (res.stdout as String).trim() : '';
    }
  }
  final String normArch = switch (arch.toLowerCase()) {
    'x86_64' || 'amd64' || 'x64' => 'x64',
    'arm64' || 'aarch64' => 'arm64',
    _ => arch.toLowerCase(),
  };
  final normOs = os == 'macos' ? 'darwin' : os;
  return '$normOs-$normArch';
}

/// Returns the first non-flag positional command in [args] (before `--`), or null.
String? firstCommand(List<String> args) {
  for (final arg in args) {
    if (arg == '--') break;
    if (arg.startsWith('-')) continue;
    return arg;
  }
  return null;
}

/// Checks whether [args] includes `--print-root` (before `--`).
bool wantsPrintRoot(List<String> args) {
  for (final arg in args) {
    if (arg == '--') break;
    if (arg == '--print-root') return true;
  }
  return false;
}

/// Returns [args] with `--suppress-analytics` and `--no-version-check`
/// prepended (before any command) when not already present before `--`.
List<String> withDisabledTelemetryArgs(List<String> args) {
  final int sep = args.indexOf('--');
  final List<String> head = sep == -1 ? args : args.sublist(0, sep);
  final prefix = <String>[
    if (!head.contains('--suppress-analytics')) '--suppress-analytics',
    if (!head.contains('--no-version-check')) '--no-version-check',
  ];
  return <String>[...prefix, ...args];
}

/// Builds the full archive download URL respecting `FLUTTER_STORAGE_BASE_URL`.
Uri archiveDownloadUri(
  String archivePath,
  Map<String, String> environment,
) {
  final String rawBase = environment['FLUTTER_STORAGE_BASE_URL'] ?? '';
  final String base = rawBase.trim().isEmpty
      ? defaultStorageBaseUrl
      : rawBase.trim().replaceAll(RegExp(r'/+$'), '');
  final Uri parsed = Uri.parse(
    '$base/flutter_infra_release/releases/$archivePath',
  );
  final bool isLoopback =
      parsed.host == '127.0.0.1' ||
      parsed.host == 'localhost' ||
      parsed.host == '::1';
  if (parsed.scheme != 'https' && !(parsed.scheme == 'http' && isLoopback)) {
    throw StockFlutterException(
      'refusing insecure FLUTTER_STORAGE_BASE_URL ($base): HTTPS is required.',
    );
  }
  return parsed;
}

Future<void> _defaultUnpack(
  File archiveFile,
  Directory unpackDir,
  String url,
  Map<String, String> environment,
) async {
  final String lower = url.toLowerCase();
  final ProcessResult res;
  if (lower.endsWith('.tar.xz')) {
    res = await Process.run(
      'tar',
      <String>['-xJf', archiveFile.path, '-C', unpackDir.path],
      environment: environment,
      includeParentEnvironment: false,
    );
  } else if (lower.endsWith('.zip')) {
    if (Platform.isWindows) {
      res = await Process.run(
        'tar',
        <String>['-xf', archiveFile.path, '-C', unpackDir.path],
        environment: environment,
        includeParentEnvironment: false,
      );
    } else {
      res = await Process.run(
        'unzip',
        <String>['-q', archiveFile.path, '-d', unpackDir.path],
        environment: environment,
        includeParentEnvironment: false,
      );
    }
  } else {
    throw StockFlutterException('unsupported Flutter archive format: $url');
  }
  if (res.exitCode != 0) {
    throw StockFlutterException(
      'failed to extract Flutter archive ${archiveFile.path}: ${res.stderr}',
    );
  }
}

/// Ensures the pinned Flutter SDK root is present on disk and returns its path.
Future<String> ensureFlutterSdkRoot({
  required CliSdkInfo info,
  required Map<String, String> environment,
  required String workspaceDir,
  String? hostOverride,
  bool? isWindows,
  bool? isMacOS,
  StringSink? log,
  Future<void> Function(File archive, Directory unpackDir, String url)?
  unpacker,
}) async {
  final StringSink err = log ?? stderr;
  final bool win = isWindows ?? Platform.isWindows;
  if (info.localPath.isNotEmpty) {
    final String resolved = p.isAbsolute(info.localPath)
        ? info.localPath
        : p.normalize(p.join(workspaceDir, info.localPath));
    if (!hasSdkExecutable(resolved, isWindows: win)) {
      throw StockFlutterException(
        'flutter.toolchain(local_path = "${info.localPath}") resolves to $resolved, '
        'which is not a complete Flutter SDK (missing ${win ? r'bin\flutter.bat' : 'bin/flutter'}).',
      );
    }
    return resolved;
  }

  final String version = info.version;
  if (info.isCustom || version.isEmpty) {
    throw StockFlutterException(
      'Flutter version "$version" is a custom `flutter.version` registration and has no official SDK archive. '
      'Install Flutter $version manually and set FLUTTER_ROOT, pass --bazel-flutter=<path>, or use `flutter.toolchain(local_path = ...)`.',
    );
  }

  final String host =
      hostOverride ?? detectHostPlatform(environment: environment);
  final ({String archive, String sha256})? archiveInfo = info.archives[host];
  if (archiveInfo == null) {
    throw StockFlutterException(
      'Flutter publishes no official SDK archive for $host (404 for Flutter $version). '
      'Check out tag $version with git (`git clone --branch $version https://github.com/flutter/flutter.git`), '
      'put it on PATH or FLUTTER_ROOT, pass --bazel-flutter=<path> to flutter_dev, '
      'or set `flutter.toolchain(local_path = ...)` in MODULE.bazel.',
    );
  }

  final String cacheParent = defaultSdkCacheParent(
    environment,
    isWindows: win,
    isMacOS: isMacOS,
  );
  final String sdkRoot = p.join(cacheParent, version);
  if (hasSdkExecutable(sdkRoot, isWindows: win)) {
    return sdkRoot;
  }

  Directory(cacheParent).createSync(recursive: true);
  final lockFile = File('$sdkRoot.lock');
  final RandomAccessFile raf = lockFile.openSync(mode: FileMode.write);
  try {
    try {
      raf.lockSync();
    } on FileSystemException {
      err.writeln(
        'flutter: waiting for another process unpacking Flutter $version...',
      );
      raf.lockSync(FileLock.blockingExclusive);
    }

    if (hasSdkExecutable(sdkRoot, isWindows: win)) {
      return sdkRoot;
    }

    final Uri uri = archiveDownloadUri(archiveInfo.archive, environment);
    final archiveFile = File(
      p.join(
        cacheParent,
        '.download-$version-$pid${uri.path.endsWith('.tar.xz') ? '.tar.xz' : '.zip'}',
      ),
    );
    final unpackDir = Directory(p.join(cacheParent, '.unpack-$version-$pid'));
    final subs = <StreamSubscription<ProcessSignal>>[];

    void cleanupStaging() {
      if (archiveFile.existsSync()) {
        try {
          archiveFile.deleteSync();
        } on FileSystemException {
          // Best-effort cleanup on abort.
        }
      }
      if (unpackDir.existsSync()) {
        try {
          unpackDir.deleteSync(recursive: true);
        } on FileSystemException {
          // Best-effort cleanup on abort.
        }
      }
    }

    void handleSignal(ProcessSignal signal) {
      cleanupStaging();
      exit(130);
    }

    if (!Platform.isWindows) {
      subs.add(ProcessSignal.sigint.watch().listen(handleSignal));
      subs.add(ProcessSignal.sigterm.watch().listen(handleSignal));
    } else {
      subs.add(ProcessSignal.sigint.watch().listen(handleSignal));
    }

    final client = HttpClient();
    client.findProxy = (Uri target) =>
        HttpClient.findProxyFromEnvironment(target, environment: environment);
    try {
      final HttpClientResponse response = await _getFollowingRedirects(
        client,
        uri,
      );
      if (response.statusCode != 200) {
        await response.drain<void>();
        throw StockFlutterException(
          'failed to download Flutter $version from $uri (HTTP ${response.statusCode}).',
        );
      }
      err.writeln(
        'flutter: downloading Flutter $version (${formatArchiveSize(response.contentLength)}) from $uri',
      );
      final digestSink = _DigestSink();
      final ByteConversionSink hashSink = sha256.startChunkedConversion(
        digestSink,
      );
      final IOSink fileSink = archiveFile.openWrite();
      try {
        await for (final List<int> chunk in response) {
          hashSink.add(chunk);
          fileSink.add(chunk);
        }
        await fileSink.flush();
      } finally {
        await fileSink.close();
        hashSink.close();
      }
      final String actualSha = digestSink.value?.toString() ?? '';
      if (actualSha != archiveInfo.sha256) {
        throw StockFlutterException(
          'checksum mismatch for Flutter $version ($uri): got $actualSha, expected ${archiveInfo.sha256}.',
        );
      }

      unpackDir.createSync(recursive: true);
      await (unpacker != null
          ? unpacker(archiveFile, unpackDir, uri.toString())
          : _defaultUnpack(
              archiveFile,
              unpackDir,
              uri.toString(),
              environment,
            ));
      final String extractedFlutter = p.join(unpackDir.path, 'flutter');
      if (!hasSdkExecutable(extractedFlutter, isWindows: win)) {
        throw StockFlutterException(
          'extracted archive $uri did not contain flutter/${win ? r'bin\flutter.bat' : 'bin/flutter'}.',
        );
      }
      Directory(extractedFlutter).renameSync(sdkRoot);
      return sdkRoot;
    } finally {
      for (final sub in subs) {
        await sub.cancel();
      }
      client.close(force: true);
      cleanupStaging();
    }
  } finally {
    try {
      raf.unlockSync();
    } on FileSystemException {
      // Lock may already be released on error.
    }
    raf.closeSync();
  }
}

Future<HttpClientResponse> _getFollowingRedirects(
  HttpClient client,
  Uri uri, {
  int maxRedirects = 5,
}) async {
  var current = uri;
  for (var i = 0; i <= maxRedirects; i++) {
    final HttpClientRequest req = await client.getUrl(current);
    req.followRedirects = false;
    final HttpClientResponse resp = await req.close();
    if (resp.isRedirect || resp.statusCode == 307 || resp.statusCode == 308) {
      final String? loc = resp.headers.value(HttpHeaders.locationHeader);
      await resp.drain<void>();
      if (loc == null || loc.isEmpty) {
        throw StockFlutterException(
          'redirect without Location header for $current',
        );
      }
      current = current.resolve(loc);
      continue;
    }
    return resp;
  }
  throw StockFlutterException('too many redirects downloading $uri');
}

/// Executes `@rules_flutter//flutter:flutter` CLI logic and returns an exit code.
Future<int> runFlutterCli(
  List<String> args, {
  required CliSdkInfo info,
  required Map<String, String> environment,
  String? hostOverride,
  bool? isWindows,
  bool? isMacOS,
  StringSink? out,
  StringSink? err,
  Future<void> Function(File archive, Directory unpackDir, String url)?
  unpacker,
  Future<int> Function(
    String executable,
    List<String> cmdArgs,
    String workingDir,
    Map<String, String> childEnv,
  )?
  processRunner,
}) async {
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final bool win = isWindows ?? Platform.isWindows;
  final String workingDir =
      environment['BUILD_WORKING_DIRECTORY'] ?? Directory.current.path;
  final String workspaceDir =
      environment['BUILD_WORKSPACE_DIRECTORY'] ?? workingDir;

  final String? cmd = firstCommand(args);
  if (cmd != null && _blockedSubcommands.contains(cmd)) {
    stderrSink.writeln(
      'flutter: `flutter $cmd` is disabled because the Flutter SDK is pinned by '
      '`flutter_version` in MODULE.bazel. Edit `flutter.toolchain(flutter_version = "...")` '
      'in MODULE.bazel to change versions.',
    );
    return 1;
  }

  try {
    if (wantsPrintRoot(args)) {
      final String sdkRoot = await ensureFlutterSdkRoot(
        info: info,
        environment: environment,
        workspaceDir: workspaceDir,
        hostOverride: hostOverride,
        isWindows: win,
        isMacOS: isMacOS,
        log: stderrSink,
        unpacker: unpacker,
      );
      stdoutSink.writeln(sdkRoot);
      return 0;
    }

    if (processRunner == null &&
        findOnPath(
              win ? 'git.exe' : 'git',
              environment,
              isWindows: win,
            ) ==
            null) {
      throw StockFlutterException(
        '`git` must be on PATH to run `flutter`.',
      );
    }

    final String sdkRoot = await ensureFlutterSdkRoot(
      info: info,
      environment: environment,
      workspaceDir: workspaceDir,
      hostOverride: hostOverride,
      isWindows: win,
      isMacOS: isMacOS,
      log: stderrSink,
      unpacker: unpacker,
    );

    final String exe = sdkExecutablePath(sdkRoot, isWindows: win);
    final List<String> childArgs = withDisabledTelemetryArgs(args);
    final childEnv = <String, String>{
      ...environment,
      'FLUTTER_SUPPRESS_ANALYTICS': 'true',
      'FLUTTER_ROOT': sdkRoot,
    };

    if (processRunner != null) {
      return await processRunner(exe, childArgs, workingDir, childEnv);
    }
    final Process process = await Process.start(
      exe,
      childArgs,
      workingDirectory: workingDir,
      environment: childEnv,
      includeParentEnvironment: false,
      mode: ProcessStartMode.inheritStdio,
    );
    return await process.exitCode;
  } on StockFlutterException catch (e) {
    stderrSink.writeln('flutter: ${e.message}');
    return 1;
  }
}

Future<void> main(List<String> args) async {
  final String? infoEnv = Platform.environment['FLUTTER_CLI_INFO'];
  if (infoEnv == null || infoEnv.isEmpty) {
    stderr.writeln(
      'flutter: FLUTTER_CLI_INFO is not set; run via `bazel run @rules_flutter//flutter:flutter -- <args>`.',
    );
    exit(1);
  }
  final runfiles = Runfiles.create();
  final String infoPath = runfiles.rlocation(infoEnv);
  final info = CliSdkInfo.fromJson(
    File(infoPath).readAsStringSync(),
  );
  exit(
    await runFlutterCli(
      args,
      info: info,
      environment: Platform.environment,
    ),
  );
}
