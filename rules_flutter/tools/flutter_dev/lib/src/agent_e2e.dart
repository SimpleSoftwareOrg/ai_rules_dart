/// Shared hot-reload and debug-agent e2e verification driver helpers.
///
/// Supports driving `flutter_dev run --machine` across platforms (`linux`,
/// `emulator-5554`, iOS simulator, macOS, Windows), copying the target workspace
/// to a temporary directory before mutating Dart/`.arb` sources, verifying first
/// frame, Dart edit + hot reload preserving state, `.arb` edit + hot reload
/// visibility, VM service breakpoint binding, hot restart resetting state, and
/// clean process teardown with zero orphaned child processes.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/kernel_seed.dart' show registrantLookupLibrary;
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';

/// Command-line configuration for `agent_e2e`.
class AgentE2eOptions {
  /// Creates parsed options for the shared hot-reload driver.
  const AgentE2eOptions({
    required this.cwd,
    required this.command,
    required this.bazel,
    required this.copyWorkspace,
    required this.startTimeout,
    required this.rpcTimeout,
    required this.pollTimeout,
    this.screenshot,
    this.flutterVersion,
    this.bootIosSimulator = false,
    this.iosSimulatorBoot,
    this.flutter,
    this.expectEnv,
  });

  /// Parses CLI [argv].
  ///
  /// Accepts either explicit `-- <command...>` or parameterized flags
  /// `--device=<id>` / `-d <id>` and `--target=<label>` (plus optional
  /// `--flutter-dev=<path>`, `--flutter=<path>`, `--bazel=<path>`,
  /// `--boot-ios-simulator`, `--ios-simulator-boot=<path>`).
  factory AgentE2eOptions.parse(
    List<String> argv, {
    required Map<String, String> environment,
    required String currentDirectory,
  }) {
    final int sep = argv.indexOf('--');
    final List<String> flagArgs = sep < 0 ? argv : argv.sublist(0, sep);
    final List<String> trailingArgs = sep < 0
        ? const <String>[]
        : argv.sublist(sep + 1);

    String? cwd;
    String? screenshot;
    String? device;
    String? target;
    String? flutterDev;
    String? flutter;
    String? bazel;
    String? flutterVersion;
    String? iosSimulatorBoot;
    String? expectEnv;
    var bootIosSimulator = false;
    var copyWorkspace = true;
    var startTimeout = const Duration(minutes: 10);
    var rpcTimeout = const Duration(minutes: 2);
    var pollTimeout = const Duration(seconds: 30);

    for (var i = 0; i < flagArgs.length; i++) {
      final String a = flagArgs[i];
      String takeValue(String prefix) {
        if (a.length > prefix.length && a[prefix.length] == '=') {
          return a.substring(prefix.length + 1);
        }
        if (i + 1 >= flagArgs.length) {
          throw FormatException('$prefix requires a value');
        }
        return flagArgs[++i];
      }

      if (a.startsWith('--cwd=') || a == '--cwd') {
        cwd = takeValue('--cwd');
      } else if (a.startsWith('--workspace=') || a == '--workspace') {
        cwd = takeValue('--workspace');
      } else if (a.startsWith('--screenshot=') || a == '--screenshot') {
        screenshot = takeValue('--screenshot');
      } else if (a.startsWith('--device=') || a == '--device') {
        device = takeValue('--device');
      } else if (a.startsWith('-d=') || a == '-d') {
        device = takeValue('-d');
      } else if (a.startsWith('--target=') || a == '--target') {
        target = takeValue('--target');
      } else if (a.startsWith('--bazel-target=') || a == '--bazel-target') {
        target = takeValue('--bazel-target');
      } else if (a.startsWith('--flutter-dev=') || a == '--flutter-dev') {
        flutterDev = takeValue('--flutter-dev');
      } else if (a.startsWith('--flutter=') || a == '--flutter') {
        flutter = takeValue('--flutter');
      } else if (a.startsWith('--bazel=') || a == '--bazel') {
        bazel = takeValue('--bazel');
      } else if (a.startsWith('--flutter-version=') ||
          a == '--flutter-version') {
        flutterVersion = takeValue('--flutter-version');
      } else if (a.startsWith('--expect-env=') || a == '--expect-env') {
        expectEnv = takeValue('--expect-env');
      } else if (a == '--boot-ios-simulator') {
        bootIosSimulator = true;
      } else if (a.startsWith('--ios-simulator-boot=') ||
          a == '--ios-simulator-boot') {
        iosSimulatorBoot = takeValue('--ios-simulator-boot');
      } else if (a == '--in-place' || a == '--no-copy-workspace') {
        copyWorkspace = false;
      } else if (a == '--copy-workspace') {
        copyWorkspace = true;
      } else if (a.startsWith('--start-timeout=') || a == '--start-timeout') {
        startTimeout = _parseSeconds(
          takeValue('--start-timeout'),
          '--start-timeout',
        );
      } else if (a.startsWith('--rpc-timeout=') || a == '--rpc-timeout') {
        rpcTimeout = _parseSeconds(takeValue('--rpc-timeout'), '--rpc-timeout');
      } else if (a.startsWith('--poll-timeout=') || a == '--poll-timeout') {
        pollTimeout = _parseSeconds(
          takeValue('--poll-timeout'),
          '--poll-timeout',
        );
      } else {
        throw FormatException('unknown flag: $a');
      }
    }

    final String rawCwd =
        cwd ?? environment['BUILD_WORKING_DIRECTORY'] ?? currentDirectory;
    final String resolvedCwd = p.isAbsolute(rawCwd)
        ? p.normalize(rawCwd)
        : p.normalize(p.join(currentDirectory, rawCwd));
    final String? resolvedScreenshot = screenshot == null
        ? null
        : (p.isAbsolute(screenshot)
              ? p.normalize(screenshot)
              : p.normalize(p.join(currentDirectory, screenshot)));

    final bool hasDevice = device != null && device.isNotEmpty;
    final bool hasTarget = target != null && target.isNotEmpty;
    final List<String> command;
    if (!hasDevice && !hasTarget && sep >= 0 && trailingArgs.isNotEmpty) {
      command = trailingArgs;
    } else {
      if (!hasDevice) {
        throw const FormatException(
          'pass either --device=<id> --target=<label> or -- <flutter_dev run --machine ...>',
        );
      }
      if (!hasTarget) {
        throw const FormatException(
          'pass --target=<bazel-label> when -- <command...> is omitted',
        );
      }
      if (device == 'ios-simulator') {
        bootIosSimulator = true;
      }
      final bool needsIosSimCpu =
          device == 'ios-simulator' &&
          !trailingArgs.any((String a) => a.contains('--ios_multi_cpus='));
      command = <String>[
        flutterDev ?? environment['FLUTTER_DEV'] ?? 'flutter_dev',
        'run',
        '--machine',
        '--bazel-target=$target',
        if (flutter != null && flutter.isNotEmpty) '--bazel-flutter=$flutter',
        if (bazel != null && bazel.isNotEmpty) '--bazel=$bazel',
        if (needsIosSimCpu) '--bazel-arg=--ios_multi_cpus=sim_arm64',
        '-d',
        device,
        ...trailingArgs,
      ];
    }

    final String? extractedBazel = bazel ?? _extractBazelFlag(command);
    final String? resolvedBoot = iosSimulatorBoot == null
        ? null
        : _resolveBootPath(iosSimulatorBoot, currentDirectory);
    final String? resolvedFlutter = flutter == null || flutter.isEmpty
        ? _extractFlagValue(command, '--bazel-flutter=')
        : (p.isAbsolute(flutter) || !flutter.contains('/')
              ? flutter
              : p.normalize(p.join(currentDirectory, flutter)));
    return AgentE2eOptions(
      cwd: resolvedCwd,
      command: _absolutizeCommandPaths(command, currentDirectory),
      bazel: extractedBazel ?? environment['BAZEL'] ?? 'bazel',
      copyWorkspace: copyWorkspace,
      startTimeout: startTimeout,
      rpcTimeout: rpcTimeout,
      pollTimeout: pollTimeout,
      screenshot: resolvedScreenshot,
      flutterVersion: flutterVersion,
      bootIosSimulator: bootIosSimulator,
      iosSimulatorBoot: resolvedBoot,
      flutter: resolvedFlutter,
      expectEnv: expectEnv,
    );
  }

  /// Project root directory to drive (copied to temp unless [copyWorkspace] is false).
  final String cwd;

  /// Command and arguments launching the `--machine` session.
  final List<String> command;

  /// Bazel binary used for cleanup shutdown of copied workspaces.
  final String bazel;

  /// Whether to copy [cwd] into a fresh temporary directory before editing sources.
  final bool copyWorkspace;

  /// Maximum wait for `app.started`.
  final Duration startTimeout;

  /// Maximum wait per daemon JSON-RPC or VM service request.
  final Duration rpcTimeout;

  /// Maximum wait when polling for reloaded/restarted UI or log updates.
  final Duration pollTimeout;

  /// Optional PNG output path prefix for screenshots.
  final String? screenshot;

  /// Optional Flutter version override applied to `MODULE.bazel` in the copied workspace.
  final String? flutterVersion;

  /// Whether to boot/resolve an iOS simulator before launching `flutter_dev`.
  final bool bootIosSimulator;

  /// Optional override path to the `ios_simulator_boot` executable or `.dart` script.
  final String? iosSimulatorBoot;

  /// `<flavor>/<build name>/<build number>` that the app must read at every step, or null.
  final String? expectEnv;

  /// Optional stock `flutter` executable path (used to locate sibling `dart` when booting).
  final String? flutter;
}

String _resolveBootPath(String candidate, String baseDir) {
  if (p.isAbsolute(candidate) || !candidate.contains('/')) return candidate;
  return p.normalize(p.join(baseDir, candidate));
}

String? _extractFlagValue(List<String> command, String prefix) {
  for (final arg in command) {
    if (arg.startsWith(prefix)) {
      return arg.substring(prefix.length);
    }
  }
  return null;
}

Duration _parseSeconds(String raw, String flag) {
  final int? seconds = int.tryParse(raw);
  if (seconds == null || seconds <= 0) {
    throw FormatException(
      '$flag must be a positive integer (seconds), got "$raw"',
    );
  }
  return Duration(seconds: seconds);
}

String? _extractBazelFlag(List<String> command) {
  for (final arg in command) {
    if (arg.startsWith('--bazel=')) {
      return arg.substring('--bazel='.length);
    }
  }
  return null;
}

List<String> _absolutizeCommandPaths(List<String> command, String baseDir) {
  if (command.isEmpty) return command;
  String resolveIfPath(String candidate) {
    if (p.isAbsolute(candidate) || !candidate.contains('/')) return candidate;
    return p.normalize(p.join(baseDir, candidate));
  }

  final out = <String>[resolveIfPath(command.first)];
  for (final String arg in command.sublist(1)) {
    const pathFlags = <String>['--bazel-flutter=', '--bazel='];
    var rewritten = arg;
    for (final flag in pathFlags) {
      if (arg.startsWith(flag)) {
        final String val = arg.substring(flag.length);
        rewritten = '$flag${resolveIfPath(val)}';
        break;
      }
    }
    out.add(rewritten);
  }
  return out;
}

/// Top-level workspace entries skipped when cloning into a temporary workspace.
const Set<String> _skippedWorkspaceEntries = <String>{
  '.dart_tool',
  '.git',
  '.idea',
  '.vscode',
  '.flutter-plugins',
  '.flutter-plugins-dependencies',
  'build',
};

/// Copies [sourceDir] into a fresh temporary directory so source edits during the
/// e2e run leave the source tree clean.
///
/// Rewrites relative `local_path_override` / `flutter.toolchain(local_path = ...)`
/// paths in `MODULE.bazel` to absolute paths against [sourceDir], and optionally
/// sets [flutterVersion] in `MODULE.bazel`.
Directory prepareTempWorkspace(
  String sourceDir, {
  String? flutterVersion,
  String? tempParent,
  Map<String, String>? environment,
}) {
  final String canonicalSource = Directory(sourceDir)
      .resolveSymbolicLinksSync();
  final String? resolvedParent =
      tempParent ??
      environment?['TEST_TMPDIR'] ??
      environment?['RUNNER_TEMP'] ??
      environment?['TMPDIR'];
  final Directory parent = resolvedParent != null && resolvedParent.isNotEmpty
      ? Directory(resolvedParent)
      // agent_e2e is an interactive test driver, not a Bazel build action.
      // ignore: no_wall_clock_in_actions
      : Directory.systemTemp;
  final Directory tempRoot = parent.createTempSync('agent_e2e_');
  final String destPath = p.join(tempRoot.path, p.basename(canonicalSource));
  final destDir = Directory(destPath)..createSync(recursive: true);

  _copyTree(Directory(canonicalSource), destDir, isRoot: true);
  if (flutterVersion != null && flutterVersion.isNotEmpty) {
    useLineLock(destDir, flutterVersion);
  }

  final moduleFile = File(p.join(destDir.path, 'MODULE.bazel'));
  if (moduleFile.existsSync()) {
    String content = rewriteModuleBazelPaths(
      moduleFile.readAsStringSync(),
      sourceDir: canonicalSource,
    );
    if (flutterVersion != null && flutterVersion.isNotEmpty) {
      content = setModuleFlutterVersion(content, flutterVersion);
    }
    moduleFile.writeAsStringSync(content);
  }
  return destDir;
}

void _copyTree(Directory src, Directory dst, {required bool isRoot}) {
  for (final FileSystemEntity entity in src.listSync(followLinks: false)) {
    final String name = p.basename(entity.path);
    if (isRoot &&
        (_skippedWorkspaceEntries.contains(name) ||
            name.startsWith('bazel-'))) {
      continue;
    }
    final String targetPath = p.join(dst.path, name);
    if (entity is Link) {
      final String target = entity.targetSync();
      final String resolvedTarget = p.isAbsolute(target)
          ? target
          : p.normalize(p.join(src.path, target));
      if (Directory(resolvedTarget).existsSync()) {
        final subDst = Directory(targetPath)..createSync(recursive: true);
        _copyTree(Directory(resolvedTarget), subDst, isRoot: false);
      } else if (File(resolvedTarget).existsSync()) {
        _copyFileWithMode(File(resolvedTarget), targetPath);
      }
    } else if (entity is Directory) {
      final subDst = Directory(targetPath)..createSync(recursive: true);
      _copyTree(entity, subDst, isRoot: false);
    } else if (entity is File) {
      _copyFileWithMode(entity, targetPath);
    }
  }
}

void _copyFileWithMode(File src, String destPath) {
  src.copySync(destPath);
  if (!Platform.isWindows) {
    final int mode = src.statSync().mode;
    if ((mode & 0x49) != 0) {
      Process.runSync(
        'chmod',
        <String>['+x', destPath],
        environment: const <String, String>{},
        includeParentEnvironment: false,
      );
    }
  }
}

/// Rewrites relative `path = "..."` / `local_path = "..."` attributes inside
/// [moduleContent] to absolute paths anchored at [sourceDir].
String rewriteModuleBazelPaths(
  String moduleContent, {
  required String sourceDir,
}) {
  final pattern = RegExp(r'''(\b(?:path|local_path)\s*=\s*")([^"]+)(")''');
  return moduleContent.replaceAllMapped(pattern, (Match m) {
    final String rawPath = m.group(2)!;
    if (p.isAbsolute(rawPath)) return m.group(0)!;
    final String resolved = p.normalize(p.join(sourceDir, rawPath));
    final String posix = resolved.replaceAll(r'\', '/');
    return '${m.group(1)}$posix${m.group(3)}';
  });
}

/// Ensures [moduleContent] requests [flutterVersion] on `flutter.toolchain(...)`.
String setModuleFlutterVersion(String moduleContent, String flutterVersion) {
  final existing = RegExp(
    r'''(flutter\.toolchain\([^)]*flutter_version\s*=\s*")([^"]+)(")''',
  );
  if (existing.hasMatch(moduleContent)) {
    return moduleContent.replaceAllMapped(
      existing,
      (Match m) => '${m.group(1)}$flutterVersion${m.group(3)}',
    );
  }
  final useExt = RegExp(
    r'''^([ \t]*(\w+)\s*=\s*use_extension\([^)]*extensions\.bzl",\s*"flutter"\)\s*)$''',
    multiLine: true,
  );
  final Match? extMatch = useExt.firstMatch(moduleContent);
  if (extMatch != null) {
    final String varName = extMatch.group(2)!;
    final insert =
        '${extMatch.group(1)}\n$varName.toolchain(flutter_version = "$flutterVersion")';
    return moduleContent.replaceRange(extMatch.start, extMatch.end, insert);
  }
  throw FormatException(
    'cannot set flutter_version = "$flutterVersion": MODULE.bazel has no flutter extension usage',
  );
}

/// Copies `<workspace>/line_<major>_<minor>/pubspec.lock` over
/// `<workspace>/pubspec.lock` when a per-line lock exists for [flutterVersion],
/// returning whether the file was replaced.
///
/// Leaves [workspace] unchanged and returns `false` when no lock folder exists
/// for the line or when [flutterVersion] is not `<digits>.<digits>...`. Does
/// not modify `MODULE.bazel`.
bool useLineLock(Directory workspace, String flutterVersion) {
  final Match? version = RegExp(
    r'^(\d+)\.(\d+)(?:\.\d+)*$',
  ).firstMatch(flutterVersion);
  if (version == null) return false;
  final lineDir = 'line_${version.group(1)}_${version.group(2)}';
  final lineLock = File(p.join(workspace.path, lineDir, 'pubspec.lock'));
  if (!lineLock.existsSync()) return false;
  lineLock.copySync(p.join(workspace.path, 'pubspec.lock'));
  return true;
}

/// Shuts down any Bazel server started for [tempWorkspace] and removes its temp root.
Future<void> cleanupTempWorkspace(
  Directory tempWorkspace, {
  required String bazelExecutable,
  Map<String, String>? environment,
}) async {
  try {
    await Process.run(
      bazelExecutable,
      const <String>['shutdown'],
      workingDirectory: tempWorkspace.path,
      environment: environment ?? Platform.environment,
      includeParentEnvironment: false,
    ).timeout(const Duration(seconds: 30));
  } on Object {
    // Best-effort shutdown; temp directory may not have started Bazel.
  }
  final Directory parent = tempWorkspace.parent;
  if (parent.existsSync()) {
    try {
      parent.deleteSync(recursive: true);
    } on FileSystemException {
      // Best-effort cleanup.
    }
  }
}

/// Extracts the WebSocket VM Service URI from an `app.debugPort` event parameter map.
String? normalizeVmServiceWsUri(Map<String, Object?> params) {
  final wsUri = params['wsUri'] as String?;
  if (wsUri != null && wsUri.isNotEmpty) return wsUri;
  final httpUri = params['httpUri'] as String?;
  if (httpUri == null || httpUri.isEmpty) return null;
  final Uri parsed = Uri.parse(httpUri);
  final wsScheme = parsed.scheme == 'https' ? 'wss' : 'ws';
  final List<String> segments = parsed.pathSegments
      .where((String s) => s.isNotEmpty)
      .toList();
  if (segments.isEmpty || segments.last != 'ws') {
    segments.add('ws');
  }
  return parsed.replace(scheme: wsScheme, pathSegments: segments).toString();
}

/// Bounded ring buffer holding recent app/tool output lines for failure diagnostics.
class AppLogTail {
  /// Keeps up to [capacity] most recent lines.
  AppLogTail({this.capacity = 100});

  /// Maximum number of retained lines.
  final int capacity;
  final List<String> _lines = <String>[];

  /// Appends [line] to the tail buffer.
  void add(String line) {
    if (capacity <= 0) return;
    if (_lines.length >= capacity) _lines.removeAt(0);
    _lines.add(line);
  }

  /// Snapshot of retained lines, oldest to newest.
  List<String> get lines => List<String>.unmodifiable(_lines);

  /// Formats the last [maxLines] lines for diagnostics.
  String formatTail({int maxLines = 60}) {
    final int start = _lines.length > maxLines ? _lines.length - maxLines : 0;
    return _lines.sublist(start).join('\n');
  }
}

/// Minimal Dart VM Service JSON-RPC 2.0 client over WebSocket (stdlib only).
class VmServiceClient {
  /// Wraps an already-connected WebSocket (caller owns socket lifetime).
  VmServiceClient(this._socket) {
    _sub = _socket.listen(
      _onMessage,
      onDone: _onDone,
      onError: (_) => _onDone(),
    );
  }

  final WebSocket _socket;
  late final StreamSubscription<Object?> _sub;
  final Map<int, Completer<Map<String, Object?>>> _pending =
      <int, Completer<Map<String, Object?>>>{};
  final StreamController<Map<String, Object?>> _events =
      StreamController<Map<String, Object?>>.broadcast();
  var _nextId = 0;

  /// Stream of VM service events (`streamNotify` params).
  Stream<Map<String, Object?>> get events => _events.stream;

  void _onMessage(Object? raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return;
    }
    if (decoded is! Map<String, Object?>) return;
    final Object? id = decoded['id'];
    if (id is int && _pending.containsKey(id)) {
      final Completer<Map<String, Object?>> c = _pending.remove(id)!;
      if (decoded.containsKey('error')) {
        c.completeError(
          StateError('VM service error: ${jsonEncode(decoded['error'])}'),
        );
      } else {
        c.complete(
          (decoded['result'] as Map<Object?, Object?>?)
                  ?.cast<String, Object?>() ??
              const <String, Object?>{},
        );
      }
      return;
    }
    if (decoded['method'] == 'streamNotify') {
      final Map<String, Object?>? params =
          (decoded['params'] as Map<Object?, Object?>?)
              ?.cast<String, Object?>();
      if (params != null && !_events.isClosed) {
        _events.add(params);
      }
    }
  }

  void _onDone() {
    for (final Completer<Map<String, Object?>> c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('VM service socket closed'));
      }
    }
    _pending.clear();
    if (!_events.isClosed) {
      unawaited(_events.close());
    }
  }

  /// Sends [method] with optional [params] and awaits its JSON-RPC result.
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
    Duration timeout = const Duration(seconds: 30),
  ]) {
    final int id = ++_nextId;
    final c = Completer<Map<String, Object?>>();
    _pending[id] = c;
    _socket.add(
      jsonEncode(<String, Object?>{
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return c.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(id);
        throw TimeoutException('VM service $method timed out', timeout);
      },
    );
  }

  /// Detaches listeners and closes the event stream.
  Future<void> close() async {
    await _sub.cancel();
    if (!_events.isClosed) {
      await _events.close();
    }
  }
}

/// Binds a breakpoint on [line] in an isolate script matching [scriptSuffix]
/// (e.g. `/lib/main.dart`) whose resolved URI uses the `file:` scheme, verifies
/// it resolves, and removes it cleanly before returning details.
Future<Map<String, Object?>> verifyBreakpointBinding(
  String wsUri, {
  required String scriptSuffix,
  required int line,
  Duration timeout = const Duration(seconds: 30),
  Duration resolveTimeout = const Duration(seconds: 10),
}) async {
  final WebSocket socket = await WebSocket.connect(wsUri).timeout(timeout);
  final client = VmServiceClient(socket);
  try {
    final Map<String, Object?> vm = await client.call(
      'getVM',
      const {},
      timeout,
    );
    final List<Object?> isolates =
        (vm['isolates'] as List<Object?>?) ?? const <Object?>[];
    final int lastSlash = scriptSuffix.lastIndexOf('/');
    final String baseSuffix = lastSlash >= 0
        ? scriptSuffix.substring(lastSlash)
        : '/$scriptSuffix';
    String? matchedIsolate;
    String? matchedScriptId;
    String? matchedScriptUri;
    for (final rawIso in isolates) {
      final Map<String, Object?>? iso = (rawIso as Map<Object?, Object?>?)
          ?.cast<String, Object?>();
      final isoId = iso?['id'] as String?;
      if (isoId == null) continue;
      final Map<String, Object?> scriptsResult = await client.call(
        'getScripts',
        <String, Object?>{'isolateId': isoId},
        timeout,
      );
      final List<Object?> scripts =
          (scriptsResult['scripts'] as List<Object?>?) ?? const <Object?>[];
      final packageCandidates = <(String id, String uri)>[];
      for (final rawScript in scripts) {
        final script = rawScript as Map<Object?, Object?>?;
        final uri = script?['uri'] as String?;
        final id = script?['id'] as String?;
        if (uri == null || id == null) continue;
        if (uri.endsWith(scriptSuffix)) {
          matchedIsolate = isoId;
          matchedScriptId = id;
          matchedScriptUri = uri;
          break;
        }
        if (uri.startsWith('package:') && uri.endsWith(baseSuffix)) {
          packageCandidates.add((id, uri));
        }
      }
      if ((matchedScriptUri == null || !matchedScriptUri.startsWith('file:')) &&
          packageCandidates.isNotEmpty) {
        // From a kernel with a package: importUri, the VM reports that URI in
        // ScriptRef.uri rather than the source file URI.
        try {
          final Map<String, Object?> lookup = await client.call(
            'lookupResolvedPackageUris',
            <String, Object?>{
              'isolateId': isoId,
              'uris': <String>[for (final (_, uri) in packageCandidates) uri],
            },
            timeout,
          );
          final List<Object?> resolvedUris =
              (lookup['uris'] as List<Object?>?) ?? const <Object?>[];
          for (
            var i = 0;
            i < packageCandidates.length && i < resolvedUris.length;
            i++
          ) {
            final resolved = resolvedUris[i] as String?;
            if (resolved != null && resolved.endsWith(scriptSuffix)) {
              matchedIsolate = isoId;
              matchedScriptId = packageCandidates[i].$1;
              matchedScriptUri = resolved;
              if (resolved.startsWith('file:')) break;
            }
          }
        } on Object {
          // Keep any direct match or fall through to the missing-script failure.
        }
      }
      if (matchedScriptUri != null && matchedScriptUri.startsWith('file:')) {
        break;
      }
    }

    if (matchedIsolate == null ||
        matchedScriptId == null ||
        matchedScriptUri == null) {
      return <String, Object?>{
        'ok': false,
        'reason': 'no loaded script ending with $scriptSuffix',
      };
    }
    if (!matchedScriptUri.startsWith('file:')) {
      return <String, Object?>{
        'ok': false,
        'reason': 'expected file: URI for $scriptSuffix, got $matchedScriptUri',
        'scriptUri': matchedScriptUri,
      };
    }

    try {
      await client.call(
        'streamListen',
        const <String, Object?>{'streamId': 'Debug'},
        timeout,
      );
    } on Object {
      // Stream may already be active.
    }

    final Map<String, Object?> bp = await client.call(
      'addBreakpoint',
      <String, Object?>{
        'isolateId': matchedIsolate,
        'scriptId': matchedScriptId,
        'line': line,
      },
      timeout,
    );
    final bpId = bp['id'] as String?;
    var resolved = bp['resolved'] == true;
    if (!resolved && bpId != null) {
      try {
        await client.events
            .firstWhere((Map<String, Object?> evt) {
              if (evt['streamId'] != 'Debug') return false;
              final Map<String, Object?>? event =
                  (evt['event'] as Map<Object?, Object?>?)
                      ?.cast<String, Object?>();
              if (event?['kind'] != 'BreakpointResolved') return false;
              final Map<String, Object?>? eventBp =
                  (event?['breakpoint'] as Map<Object?, Object?>?)
                      ?.cast<String, Object?>();
              return eventBp?['id'] == bpId;
            })
            .timeout(resolveTimeout);
        resolved = true;
      } on Object {
        resolved = false;
      }
    }

    if (bpId != null) {
      try {
        await client.call(
          'removeBreakpoint',
          <String, Object?>{
            'isolateId': matchedIsolate,
            'breakpointId': bpId,
          },
          timeout,
        );
      } on Object {
        // Best-effort cleanup.
      }
    }

    return <String, Object?>{
      'ok': resolved,
      'resolved': resolved,
      'isolateId': matchedIsolate,
      'scriptId': matchedScriptId,
      'scriptUri': matchedScriptUri,
      'line': line,
      'breakpointId': bpId,
    };
  } finally {
    await client.close();
    await socket.close();
  }
}

/// Compares the source text a debugger shows with the files, for every script
/// that an isolate has loaded and that names a file: `compared` counts them by
/// package, `wrong` names those that differ (`<script uri>: no text`,
/// `: another text` or `: no file <path>`).
///
/// Leaves out `dart:`, the libraries of the debug agent that only the build
/// has, and [registrantLookupLibrary], which the seed holds without text on
/// purpose.
Future<({Map<String, int> compared, List<String> wrong})> compareSources(
  String wsUri, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final WebSocket socket = await WebSocket.connect(wsUri).timeout(timeout);
  final client = VmServiceClient(socket);
  final compared = <String, int>{};
  final wrong = <String>[];
  try {
    final Map<String, Object?> vm = await client.call(
      'getVM',
      const <String, Object?>{},
      timeout,
    );
    for (final Map<String, Object?> isolate in _maps(vm['isolates'])) {
      final target = <String, Object?>{'isolateId': isolate['id']};
      final Map<String, Object?> loaded = await client.call(
        'getScripts',
        target,
        timeout,
      );
      final scripts = <(String id, String uri)>[
        for (final Map<String, Object?> script in _maps(loaded['scripts']))
          if ('${script['uri']}' case final String uri
              when !uri.startsWith('dart:') && uri != registrantLookupLibrary)
            ('${script['id']}', uri),
      ];
      final Map<String, Object?> lookup = await client.call(
        'lookupResolvedPackageUris',
        <String, Object?>{
          ...target,
          'uris': <String>[for (final (_, uri) in scripts) uri],
        },
        timeout,
      );
      final List<Object?> resolved =
          lookup['uris'] as List<Object?>? ?? const <Object?>[];
      for (final (int i, (String id, String uri)) in scripts.indexed) {
        final Uri? at = Uri.tryParse(
          '${resolved.elementAtOrNull(i) ?? uri}',
        );
        if (at == null || !at.isScheme('file')) continue;
        final file = File.fromUri(at);
        if (!file.existsSync()) {
          if (uri.startsWith('package:')) {
            wrong.add('$uri: no file ${file.path}');
          }
          continue;
        }
        final String package = uri.startsWith('package:')
            ? uri.substring('package:'.length).split('/').first
            : '';
        compared[package] = (compared[package] ?? 0) + 1;
        final Map<String, Object?> script = await client.call(
          'getObject',
          <String, Object?>{...target, 'objectId': id},
          timeout,
        );
        final String source = script['source'] as String? ?? '';
        final String text = utf8.decode(
          file.readAsBytesSync(),
          allowMalformed: true,
        );
        if (source != text) {
          wrong.add('$uri: ${source.isEmpty ? 'no text' : 'another text'}');
        }
      }
    }
    return (compared: compared, wrong: wrong);
  } finally {
    await client.close();
    await socket.close();
  }
}

/// What a debugger sees of a program that stops at a breakpoint.
///
/// Stops at [line] of the script [scriptId], which [trigger] runs, evaluates
/// [expression] in the top frame, steps to another line, reads which lines of
/// the script ran, and lets the program go on. Returns `pausedLine`,
/// `shownText` (the line a debugger shows there), `frames` (each
/// `<script uri>:<line>`), `value`, `steppedLine`, `steppedScript` and
/// `hitLines`; on a failure what came before it and `error`. The program runs again in either
/// case.
Future<Map<String, Object?>> debugAtBreakpoint(
  String wsUri, {
  required String isolateId,
  required String scriptId,
  required int line,
  required String expression,
  required Future<void> Function() trigger,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final WebSocket socket = await WebSocket.connect(wsUri).timeout(timeout);
  final client = VmServiceClient(socket);
  final seen = <String, Object?>{};
  final target = <String, Object?>{'isolateId': isolateId};
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> params = const <String, Object?>{},
  ]) => client.call(method, <String, Object?>{...target, ...params}, timeout);
  Future<Map<String, Object?>> nextPause() => client.events
      .where((Map<String, Object?> e) => e['streamId'] == 'Debug')
      .map((Map<String, Object?> e) => _map(e['event']))
      .firstWhere((Map<String, Object?> e) {
        return '${e['kind']}'.startsWith('Pause') &&
            _map(e['isolate'])['id'] == isolateId;
      })
      .timeout(timeout);
  int? lineOf(Object? frame) => _map(_map(frame)['location'])['line'] as int?;
  Object? scriptOf(Object? frame) =>
      _map(_map(_map(frame)['location'])['script'])['uri'];

  String? breakpoint;
  Future<void>? triggered;
  try {
    await client.call(
      'streamListen',
      const <String, Object?>{'streamId': 'Debug'},
      timeout,
    );
    final Future<Map<String, Object?>> pause = nextPause()..ignore();
    breakpoint =
        (await call('addBreakpoint', <String, Object?>{
              'scriptId': scriptId,
              'line': line,
            }))['id']
            as String?;
    triggered = trigger();
    // Its reply comes only once the program runs again; a failure shows there.
    triggered.ignore();
    final int? pausedLine = lineOf((await pause)['topFrame']);
    seen['pausedLine'] = pausedLine;
    final List<String> shown = const LineSplitter().convert(
      (await call('getObject', <String, Object?>{
                'objectId': scriptId,
              }))['source']
              as String? ??
          '',
    );
    if (pausedLine != null) {
      seen['shownText'] = shown.elementAtOrNull(pausedLine - 1)?.trim();
    }
    seen['frames'] = <String>[
      for (final Map<String, Object?> frame in _maps(
        (await call('getStack'))['frames'],
      ))
        if (lineOf(frame) case final int at) '${scriptOf(frame)}:$at',
    ];
    final Map<String, Object?> value = await call(
      'evaluateInFrame',
      <String, Object?>{'frameIndex': 0, 'expression': expression},
    );
    seen['value'] = value['valueAsString'] ?? value['message'];
    // The VM steps by expression: `i++` reads and writes, both on its line.
    for (var i = 0; i < 5 && (seen['steppedLine'] ?? line) == line; i++) {
      final Future<Map<String, Object?>> stepped = nextPause()..ignore();
      await call('resume', const <String, Object?>{'step': 'Over'});
      final Object? frame = (await stepped)['topFrame'];
      seen['steppedLine'] = lineOf(frame);
      seen['steppedScript'] = scriptOf(frame);
    }
    final Map<String, Object?> report = await call(
      'getSourceReport',
      <String, Object?>{
        'reports': const <String>['Coverage'],
        'scriptId': scriptId,
        'reportLines': true,
      },
    );
    seen['hitLines'] = <int>{
      for (final Map<String, Object?> range in _maps(report['ranges']))
        ...(_map(range['coverage'])['hits'] as List<Object?>? ??
                const <Object?>[])
            .cast<int>(),
    }.toList()..sort();
  } on Object catch (e) {
    seen['error'] = '$e';
  } finally {
    if (breakpoint != null) {
      try {
        await call('removeBreakpoint', <String, Object?>{
          'breakpointId': breakpoint,
        });
      } on Object {
        // The session is gone; the checks after this one say so.
      }
    }
    try {
      final Map<String, Object?> isolate = await call('getIsolate');
      final kind = '${_map(isolate['pauseEvent'])['kind']}';
      if (kind.startsWith('Pause')) await call('resume');
    } on Object catch (e) {
      seen['error'] ??= '$e';
    }
    try {
      await triggered?.timeout(timeout);
    } on Object catch (e) {
      seen['error'] ??= '$e';
    }
    await client.close();
    await socket.close();
  }
  return seen;
}

Map<String, Object?> _map(Object? json) =>
    (json as Map<Object?, Object?>?)?.cast<String, Object?>() ??
    const <String, Object?>{};

List<Map<String, Object?>> _maps(Object? json) => <Map<String, Object?>>[
  for (final Object? item in json as List<Object?>? ?? const <Object?>[])
    _map(item),
];

/// Finds the 1-based line number of [needle] in [file], or null if absent.
int? findLineNumber(File file, String needle) {
  if (!file.existsSync()) return null;
  final List<String> lines = file.readAsLinesSync();
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].contains(needle)) return i + 1;
  }
  return null;
}

/// Result of listing processes: `pids` found, or an `error` when listing failed.
typedef PidList = ({Set<int> pids, String? error});

/// Returns all current descendant PIDs of [rootPid], or an error if listing failed.
PidList tryCollectDescendantPids(int rootPid) {
  try {
    if (Platform.isLinux) {
      return (pids: _collectDescendantPidsLinux(rootPid), error: null);
    }
    if (Platform.isMacOS) {
      return _collectDescendantPidsPosixPs(rootPid);
    }
    return (pids: const <int>{}, error: null);
  } on FileSystemException catch (e) {
    return (pids: const <int>{}, error: 'could not list /proc: $e');
  } on ProcessException catch (e) {
    return (pids: const <int>{}, error: 'could not run ps: $e');
  }
}

/// Returns all current descendant PIDs of [rootPid].
Set<int> collectDescendantPids(int rootPid) {
  if (Platform.isLinux) {
    return _collectDescendantPidsLinux(rootPid);
  }
  if (Platform.isMacOS) {
    return _collectDescendantPidsPosixPs(rootPid).pids;
  }
  return const <int>{};
}

/// Parses Linux `/proc/<pid>/stat` parent-child edges into descendant PIDs.
Set<int> _collectDescendantPidsLinux(int rootPid) {
  final procDir = Directory('/proc');
  if (!procDir.existsSync()) {
    throw const FileSystemException('/proc does not exist', '/proc');
  }
  final childrenByParent = <int, List<int>>{};
  for (final FileSystemEntity entry in _listProc(procDir)) {
    final String name = p.basename(entry.path);
    final int? pid = int.tryParse(name);
    if (pid == null || pid <= 0) continue;
    final statFile = File('${entry.path}/stat');
    final int? ppid = _parseLinuxStatPpid(statFile);
    if (ppid != null) {
      childrenByParent.putIfAbsent(ppid, () => <int>[]).add(pid);
    }
  }
  return _bfsDescendants(rootPid, childrenByParent);
}

/// The entries of [procDir]. Any process of the machine that ends while they are read makes the
/// whole listing throw, so it is read again; the tenth failure is not that, and is thrown.
List<FileSystemEntity> _listProc(Directory procDir) {
  for (var attempt = 1; ; attempt++) {
    try {
      return procDir.listSync(followLinks: false);
    } on FileSystemException {
      if (attempt == 10) rethrow;
    }
  }
}

int? _parseLinuxStatPpid(File statFile) {
  try {
    final String content = statFile.readAsStringSync();
    final int rparen = content.lastIndexOf(')');
    if (rparen < 0 || rparen + 2 >= content.length) return null;
    final List<String> rest = content
        .substring(rparen + 2)
        .trimLeft()
        .split(RegExp(r'\s+'));
    if (rest.length < 2) return null;
    return int.tryParse(rest[1]);
  } on FileSystemException {
    return null;
  }
}

/// Returns true if [command] targets a macOS desktop device (`-d macos` / `--device=macos` / `--device-id=macos`).
bool commandTargetsMacos(List<String> command) {
  for (var i = 0; i < command.length; i++) {
    final String arg = command[i];
    if ((arg == '-d' || arg == '--device-id' || arg == '--device') &&
        i + 1 < command.length &&
        command[i + 1] == 'macos') {
      return true;
    }
    if (arg == '-d=macos' ||
        arg == '-dmacos' ||
        arg == '--device=macos' ||
        arg == '--device-id=macos') {
      return true;
    }
  }
  return false;
}

/// Parses `ps -axo pid=,args=` output for macOS `.app` processes launched by
/// Flutter tooling, within [workspacePath], or matching [appName].
Set<int> parseMacosLaunchedAppPids(
  String psOutput, {
  String? appName,
  String? workspacePath,
}) {
  final pids = <int>{};
  final String? appBinaryMarker = (appName != null && appName.isNotEmpty)
      ? '$appName.app/Contents/MacOS/'
      : null;
  for (final String rawLine in const LineSplitter().convert(psOutput)) {
    final String line = rawLine.trimLeft();
    if (line.isEmpty) continue;
    final Match? m = RegExp(r'^(\d+)\s+(.*)$').firstMatch(line);
    if (m == null) continue;
    final int? pid = int.tryParse(m.group(1)!);
    final String args = m.group(2)!;
    if (pid == null || pid <= 0 || !args.contains('.app/Contents/MacOS/')) {
      continue;
    }
    final bool matchesFlutterTmp =
        args.contains('flutter_tools') ||
        args.contains('.dart_tool/flutter_dev');
    final bool matchesWorkspace =
        workspacePath != null &&
        workspacePath.isNotEmpty &&
        args.contains(
          workspacePath.endsWith('/') ? workspacePath : '$workspacePath/',
        );
    final bool matchesAppName =
        appBinaryMarker != null && args.contains(appBinaryMarker);
    if (matchesFlutterTmp || matchesWorkspace || matchesAppName) {
      pids.add(pid);
    }
  }
  return pids;
}

PidList _tryCollectMacosLaunchedAppPids({
  String? appName,
  String? workspacePath,
}) {
  if (!Platform.isMacOS) return (pids: const <int>{}, error: null);
  try {
    final ProcessResult res = Process.runSync(
      'ps',
      const <String>['-axo', 'pid=,args='],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    if (res.exitCode != 0) {
      return (
        pids: const <int>{},
        error: 'ps exited ${res.exitCode}: ${'${res.stderr}'.trim()}',
      );
    }
    return (
      pids: parseMacosLaunchedAppPids(
        '${res.stdout}',
        appName: appName,
        workspacePath: workspacePath,
      ),
      error: null,
    );
  } on ProcessException catch (e) {
    return (pids: const <int>{}, error: 'could not run ps: $e');
  }
}

PidList _collectDescendantPidsPosixPs(int rootPid) {
  final ProcessResult res = Process.runSync(
    'ps',
    const <String>['-axo', 'pid=,ppid='],
    environment: const <String, String>{},
    includeParentEnvironment: false,
  );
  if (res.exitCode != 0) {
    return (
      pids: const <int>{},
      error: 'ps exited ${res.exitCode}: ${'${res.stderr}'.trim()}',
    );
  }
  final childrenByParent = <int, List<int>>{};
  for (final String line in (res.stdout as String).split('\n')) {
    final List<String> parts = line.trim().split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final int? pid = int.tryParse(parts[0]);
    final int? ppid = int.tryParse(parts[1]);
    if (pid != null && ppid != null) {
      childrenByParent.putIfAbsent(ppid, () => <int>[]).add(pid);
    }
  }
  return (pids: _bfsDescendants(rootPid, childrenByParent), error: null);
}

Set<int> _bfsDescendants(int rootPid, Map<int, List<int>> childrenByParent) {
  final descendants = <int>{};
  final queue = <int>[rootPid];
  while (queue.isNotEmpty) {
    final int cur = queue.removeLast();
    for (final int child in childrenByParent[cur] ?? const <int>[]) {
      if (descendants.add(child)) queue.add(child);
    }
  }
  return descendants;
}

/// Returns whether process [pid] currently appears alive (ignoring zombies).
bool isPidAlive(int pid) {
  if (Platform.isLinux) {
    final statFile = File('/proc/$pid/stat');
    if (!statFile.existsSync()) return false;
    try {
      final String content = statFile.readAsStringSync();
      final int rparen = content.lastIndexOf(')');
      if (rparen >= 0 && rparen + 2 < content.length) {
        final String state = content.substring(rparen + 2).trimLeft();
        if (state.startsWith('Z')) return false;
      }
      return true;
    } on FileSystemException {
      return false;
    }
  }
  if (Platform.isMacOS) {
    final ProcessResult res = Process.runSync(
      'ps',
      <String>['-p', '$pid', '-o', 'stat='],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    if (res.exitCode != 0) return false;
    final String stat = (res.stdout as String).trim();
    return stat.isNotEmpty && !stat.startsWith('Z');
  }
  if (Platform.isWindows) {
    final ProcessResult res = Process.runSync(
      'tasklist',
      <String>['/FI', 'PID eq $pid', '/NH'],
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    return res.exitCode == 0 && (res.stdout as String).contains('$pid');
  }
  return false;
}

/// Result collector for one `agent_e2e` session.
class AgentE2eReport {
  /// Ordered list of assertions run during the session.
  final List<Map<String, Object?>> checks = <Map<String, Object?>>[];

  /// Platform-unsupported extensions encountered (non-failing).
  final List<Map<String, Object?>> unsupportedOn = <Map<String, Object?>>[];

  /// Measured step timings in milliseconds.
  final Map<String, int> timings = <String, int>{};

  /// Whether any assertion failed.
  bool get failed => checks.any((Map<String, Object?> c) => c['ok'] != true);

  /// Records one check outcome and writes a summary line to [err].
  void check(
    String phase,
    String name,
    bool ok,
    Object? detail, {
    StringSink? err,
  }) {
    checks.add(<String, Object?>{
      'phase': phase,
      'command': name,
      'ok': ok,
      if (!ok) 'detail': detail,
    });
    (err ?? stderr).writeln(
      'agent_e2e: ${ok ? 'ok  ' : 'FAIL'} $phase: $name${ok ? '' : ' $detail'}',
    );
  }

  /// Records an intentionally unsupported operation on the target platform.
  void unsupported(
    String phase,
    String name,
    String why, {
    StringSink? err,
  }) {
    unsupportedOn.add(<String, Object?>{
      'phase': phase,
      'command': name,
      'why': why,
    });
    (err ?? stderr).writeln('agent_e2e: n/a  $phase: $name ($why)');
  }

  /// Serializes the JSON report printed to stdout at the end of a run.
  Map<String, Object?> toJson() => <String, Object?>{
    'passed': !failed,
    'checks': checks,
    'unsupported': unsupportedOn,
    'timingsMs': timings,
  };
}

/// What the tool answered to a request that failed.
class RpcError implements Exception {
  /// An error that says [message].
  RpcError(this.message);

  /// The tool's words.
  final String message;

  @override
  String toString() => message;
}

/// One `--machine` session driving `flutter_dev run --machine`.
class AppSession {
  AppSession._(
    this._process,
    this._err,
    this._rpcTimeout,
  ) {
    _stdoutSub = _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_line, onDone: _done);
    _stderrSub = _process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((String l) {
          logTail.add('stderr: $l');
          diagnostics.add('stderr: $l');
          _err.writeln('  | $l');
        });
    unawaited(_process.stdin.done.catchError((Object _) {}));
  }

  /// Starts [command] in [cwd].
  static Future<AppSession> start(
    List<String> command,
    String cwd, {
    required Map<String, String> environment,
    required Duration rpcTimeout,
    required StringSink err,
  }) async {
    final Process process = await Process.start(
      command.first,
      command.sublist(1),
      workingDirectory: cwd,
      environment: environment,
      includeParentEnvironment: false,
    );
    return AppSession._(process, err, rpcTimeout);
  }

  final Process _process;
  final StringSink _err;
  final Duration _rpcTimeout;
  late final StreamSubscription<String> _stdoutSub;
  late final StreamSubscription<String> _stderrSub;
  final Map<int, Completer<Object?>> _pending = <int, Completer<Object?>>{};
  final Completer<void> _started = Completer<void>();

  /// Last N lines from stdout, stderr, and `app.log`.
  final AppLogTail logTail = AppLogTail(capacity: 120);

  /// All `app.log` and non-protocol stdout lines received in arrival order.
  final List<String> appLogs = <String>[];

  /// Non-protocol stdout, stderr, and `app.log` messages captured in order.
  final List<String> diagnostics = <String>[];

  var _id = 0;
  var _exited = false;

  /// Process ID of the top-level tool process.
  int get pid => _process.pid;

  /// App ID reported by `app.start`.
  String? appId;

  /// Device ID reported by `app.start`.
  String? deviceId;

  /// VM Service WebSocket URI reported by `app.debugPort`.
  String? vmServiceUri;

  /// Completes when `app.started` is emitted.
  Future<void> get started => _started.future;

  void _line(String line) {
    final String trimmed = line.trim();
    if (!trimmed.startsWith('[{') || !trimmed.endsWith('}]')) {
      if (trimmed.isNotEmpty) {
        appLogs.add(line);
        logTail.add('stdout: $line');
        diagnostics.add('stdout: $line');
      }
      return;
    }
    final List<Object?> messages;
    try {
      messages = jsonDecode(trimmed) as List<Object?>;
    } on FormatException {
      appLogs.add(line);
      logTail.add('stdout: $line');
      diagnostics.add('stdout: $line');
      return;
    }
    for (final Map<String, Object?> m
        in messages.whereType<Map<String, Object?>>()) {
      final Object? id = m['id'];
      if (id is int && _pending.containsKey(id) && m['event'] == null) {
        final Completer<Object?> c = _pending.remove(id)!;
        if (m.containsKey('error')) {
          c.completeError(RpcError('${m['error']}'));
        } else {
          c.complete(m['result']);
        }
        continue;
      }
      final Map<String, Object?> params =
          (m['params'] as Map<Object?, Object?>?)?.cast<String, Object?>() ??
          const <String, Object?>{};
      switch (m['event']) {
        case 'app.start':
          appId = params['appId'] as String?;
          deviceId = params['deviceId'] as String?;
        case 'app.debugPort':
          vmServiceUri = normalizeVmServiceWsUri(params) ?? vmServiceUri;
        case 'app.started':
          if (!_started.isCompleted) _started.complete();
        case 'app.log':
          final log = '${params['log']}';
          appLogs.add(log);
          logTail.add('app: $log');
          diagnostics.add('app: $log');
          if (log.contains('rdf-')) _err.writeln('  app: $log');
        case 'daemon.logMessage':
          final msg = '${params['message'] ?? ''}';
          if (msg.isNotEmpty) {
            final level = '${params['level'] ?? 'info'}';
            logTail.add('daemon($level): $msg');
            diagnostics.add('daemon($level): $msg');
          }
      }
    }
  }

  void _done() {
    _exited = true;
    if (!_started.isCompleted) {
      _started.completeError(StateError('the tool exited before app.started'));
    }
    for (final Completer<Object?> c in _pending.values) {
      c.completeError(RpcError('the tool exited'));
    }
    _pending.clear();
  }

  /// Sends one `--machine` RPC request and awaits its response.
  Future<Object?> request(String method, Map<String, Object?> params) {
    if (_exited) {
      return Future<Object?>.error(RpcError('$method: the tool exited'));
    }
    final int id = ++_id;
    final Completer<Object?> c = _pending[id] = Completer<Object?>();
    try {
      _process.stdin.writeln(
        jsonEncode(<Object?>[
          <String, Object?>{'id': id, 'method': method, 'params': params},
        ]),
      );
    } on Object catch (e) {
      _pending.remove(id);
      return Future<Object?>.error(RpcError('$method: tool pipe closed ($e)'));
    }
    return c.future.timeout(
      _rpcTimeout,
      onTimeout: () {
        _pending.remove(id);
        throw RpcError('$method: no reply in ${_rpcTimeout.inSeconds}s');
      },
    );
  }

  /// Calls `app.callServiceExtension` on [name] (auto-prefixing `ext.rules_flutter.`).
  Future<Map<String, Object?>> ext(
    String name,
    Map<String, String> params,
    AgentE2eReport report,
    String phase,
  ) async {
    final watch = Stopwatch()..start();
    try {
      final Object? r = await request(
        'app.callServiceExtension',
        <String, Object?>{
          'appId': appId,
          'methodName': name.startsWith('ext.')
              ? name
              : 'ext.rules_flutter.$name',
          'params': params,
        },
      );
      report.timings['$phase $name'] = watch.elapsedMilliseconds;
      return (r as Map<Object?, Object?>?)?.cast<String, Object?>() ??
          const <String, Object?>{};
    } on RpcError catch (e) {
      return <String, Object?>{'rpcError': e.message};
    }
  }

  /// Stops the app and tool cleanly, recording exit status and orphan-process checks.
  Future<void> stopAndVerify(
    AgentE2eReport report, {
    bool checkMacosApps = false,
    Set<int> baselineMacosAppPids = const <int>{},
    String? baselineMacosAppError,
    String? workspacePath,
  }) async {
    final PidList tracked = tryCollectDescendantPids(_process.pid);
    final Set<int> trackedDescendants = tracked.pids;
    String? listError = tracked.error ?? baselineMacosAppError;
    var timedOut = false;

    if (appId != null) {
      try {
        await request('app.stop', <String, Object?>{'appId': appId});
      } on Object {
        // Proceed to daemon shutdown / stdin close.
      }
    }

    int? code;
    try {
      code = await _process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      try {
        await request('daemon.shutdown', const <String, Object?>{});
      } on Object {
        // Ignore if daemon already stopped reading.
      }
    }

    try {
      await _process.stdin.close();
    } on Object {
      // Tool may have closed stdin already.
    }
    code ??= await _process.exitCode.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        timedOut = true;
        _process.kill();
        return -1;
      },
    );
    await _stdoutSub.cancel();
    await _stderrSub.cancel();

    report.check(
      'shutdown',
      'clean exit',
      !timedOut && code == 0,
      <String, Object?>{'timedOut': timedOut, 'exitCode': code},
      err: _err,
    );

    if (Platform.isWindows) {
      report.unsupported(
        'shutdown',
        'no orphan child processes',
        'not looked for on Windows',
        err: _err,
      );
      return;
    }
    final orphanWatch = Stopwatch()..start();
    var alive = <int>{};
    final bool canCheckMacosApps =
        checkMacosApps && baselineMacosAppError == null;
    while (true) {
      final PidList current = tryCollectDescendantPids(_process.pid);
      final PidList macosApps = canCheckMacosApps
          ? _tryCollectMacosLaunchedAppPids(workspacePath: workspacePath)
          : (pids: const <int>{}, error: null);
      listError = current.error ?? macosApps.error ?? listError;
      final Set<int> extraMacos = canCheckMacosApps
          ? macosApps.pids.difference(baselineMacosAppPids)
          : const <int>{};
      alive = <int>{
        for (final childPid in <int>{
          ...trackedDescendants,
          ...current.pids,
          ...extraMacos,
        })
          if (isPidAlive(childPid)) childPid,
      };
      if (alive.isEmpty || orphanWatch.elapsed >= const Duration(seconds: 3)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    for (final orphan in alive) {
      Process.killPid(orphan, ProcessSignal.sigkill);
    }
    report.check(
      'shutdown',
      'no orphan child processes',
      alive.isEmpty && listError == null,
      <String, Object?>{
        'remainingPids': alive.toList()..sort(),
        'error': ?listError,
      },
      err: _err,
    );
  }
}

/// Runs the shared hot-reload and debug-agent e2e suite against [options].
Future<AgentE2eReport> runAgentE2e(
  AgentE2eOptions options, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
}) async {
  final StringSink errSink = err ?? stderr;
  final Map<String, String> env = environment ?? Platform.environment;
  final report = AgentE2eReport();

  Directory? tempWorkspace;
  final String workDir;
  if (options.copyWorkspace) {
    tempWorkspace = prepareTempWorkspace(
      options.cwd,
      flutterVersion: options.flutterVersion,
      environment: env,
    );
    workDir = tempWorkspace.path;
  } else {
    workDir = options.cwd;
  }

  AppSession? app;
  var checkMacosApps = false;
  var baselineMacosAppPids = const <int>{};
  String? baselineMacosAppError;
  try {
    List<String> launchCommand = options.command;
    if (options.bootIosSimulator) {
      final String? udid = await bootIosSimulatorFor(
        options,
        report: report,
        workDir: workDir,
        environment: env,
        err: errSink,
      );
      if (udid == null) {
        launchCommand = const <String>[];
      } else {
        launchCommand = rewriteIosSimulatorDevice(launchCommand, udid);
      }
    }

    if (launchCommand.isNotEmpty) {
      checkMacosApps = Platform.isMacOS && commandTargetsMacos(launchCommand);
      if (checkMacosApps) {
        final PidList baseline = _tryCollectMacosLaunchedAppPids(
          workspacePath: workDir,
        );
        baselineMacosAppPids = baseline.pids;
        baselineMacosAppError = baseline.error;
      }
      app = await AppSession.start(
        launchCommand,
        workDir,
        environment: env,
        rpcTimeout: options.rpcTimeout,
        err: errSink,
      );

      final started = Stopwatch()..start();
      await app.started.timeout(options.startTimeout);
      report.timings['app.started'] = started.elapsedMilliseconds;
      report.check(
        'launch',
        'app.started',
        app.appId != null && app.appId!.isNotEmpty,
        <String, Object?>{'appId': app.appId, 'deviceId': app.deviceId},
        err: errSink,
      );

      // 1. Launch round + baseline UI state.
      final AppSession session = app;
      Future<void> checkEnv(String phase) =>
          _verifyEnv(session, report, phase, options.expectEnv, errSink);
      await _runAgentRound(
        app,
        report,
        'launch',
        options.pollTimeout,
        options.screenshot,
        errSink,
      );
      await checkEnv('launch');

      // Text and program are the built kernel's here; a reload brings the
      // stock compiler's own for the libraries it compiles.
      final Duration resolveTimeout =
          options.pollTimeout < const Duration(seconds: 10)
          ? options.pollTimeout
          : const Duration(seconds: 10);
      if (app.vmServiceUri case final String wsUri) {
        await _verifySources(wsUri, report, options.rpcTimeout, errSink);
      }
      await _verifyBreakpoint(
        app: app,
        report: report,
        phase: 'debugger, as built',
        workDir: workDir,
        rpcTimeout: options.rpcTimeout,
        resolveTimeout: resolveTimeout,
        err: errSink,
      );
      final int? countBeforeReload = _parseCount(
        await app.ext(
          'getText',
          const <String, String>{'key': 'count'},
          report,
          'launch',
        ),
      );
      final Map<String, Object?> initialGreeting = await app.ext(
        'getText',
        const <String, String>{'key': 'greeting'},
        report,
        'launch',
      );
      report.check(
        'launch',
        'baseline state ready',
        countBeforeReload != null &&
            countBeforeReload > 0 &&
            initialGreeting['text'] == 'hello agentx',
        <String, Object?>{
          'count': countBeforeReload,
          'greeting': initialGreeting,
        },
        err: errSink,
      );

      // 2. Dart edit + hot reload preserves state.
      final Duration logWait = options.pollTimeout < const Duration(seconds: 5)
          ? options.pollTimeout
          : const Duration(seconds: 5);
      await _verifyDartReload(
        app: app,
        report: report,
        workDir: workDir,
        expectedCount: countBeforeReload,
        pollTimeout: options.pollTimeout,
        logTimeout: logWait,
        err: errSink,
      );

      await checkEnv('dart reload');

      // 3. .arb edit + hot reload visible.
      await _verifyArbReload(
        app: app,
        report: report,
        workDir: workDir,
        expectedCount: countBeforeReload,
        pollTimeout: options.pollTimeout,
        logTimeout: logWait,
        err: errSink,
      );

      await checkEnv('arb reload');

      // 4. Breakpoint bound to a line over VM service.
      await _verifyBreakpoint(
        app: app,
        report: report,
        phase: 'debugger',
        workDir: workDir,
        rpcTimeout: options.rpcTimeout,
        resolveTimeout: resolveTimeout,
        err: errSink,
      );

      // 5. Hot restart resets state, then re-verify debug-agent interactions.
      await _verifyHotRestart(
        app: app,
        report: report,
        pollTimeout: options.pollTimeout,
        screenshot: options.screenshot,
        err: errSink,
      );

      await checkEnv('hot restart');

      // 6. Syntax error fails reload loudly without ending the session; repair recovers.
      await _verifySyntaxErrorAndRepair(
        app: app,
        report: report,
        workDir: workDir,
        pollTimeout: options.pollTimeout,
        logTimeout: logWait,
        err: errSink,
      );
      await checkEnv('syntax error');
    }
  } on Object catch (e) {
    report.check('session', 'run', false, '$e', err: errSink);
  } finally {
    if (app != null) {
      await app.stopAndVerify(
        report,
        checkMacosApps: checkMacosApps,
        baselineMacosAppPids: baselineMacosAppPids,
        baselineMacosAppError: baselineMacosAppError,
        workspacePath: workDir,
      );
    }
    if (report.failed && app != null) {
      final String tail = app.logTail.formatTail();
      if (tail.isNotEmpty) {
        errSink.writeln('=== app log tail ===');
        errSink.writeln(tail);
        errSink.writeln('=== end app log tail ===');
      }
    }
    if (tempWorkspace != null) {
      await cleanupTempWorkspace(
        tempWorkspace,
        bazelExecutable: options.bazel,
        environment: env,
      );
    }
  }
  (out ?? stdout).writeln(
    const JsonEncoder.withIndent('  ').convert(report.toJson()),
  );
  return report;
}

/// CLI entrypoint helper returning process exit code (0 on pass, 1 on fail, 64 on usage error).
Future<int> runAgentE2eCli(
  List<String> argv, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
}) async {
  final StringSink errSink = err ?? stderr;
  final AgentE2eOptions options;
  try {
    options = AgentE2eOptions.parse(
      argv,
      environment: environment ?? Platform.environment,
      currentDirectory: Directory.current.path,
    );
  } on FormatException catch (e) {
    errSink.writeln('usage error: ${e.message}');
    errSink.writeln(
      'usage: agent_e2e [--cwd=<dir>] [--device=<id> --target=<label>] '
      '[--screenshot=<out.png>] [--in-place] [--flutter-version=<ver>] '
      '[--boot-ios-simulator] [--ios-simulator-boot=<path>] '
      '[--expect-env=<flavor>/<name>/<number>] '
      '[--start-timeout=<sec>] [--rpc-timeout=<sec>] '
      '[-- <flutter_dev run --machine ...>]',
    );
    return 64;
  }
  final AgentE2eReport report = await runAgentE2e(
    options,
    environment: environment,
    out: out,
    err: errSink,
  );
  return report.failed ? 1 : 0;
}

int? _parseCount(Map<String, Object?> r) {
  final Match? m = RegExp(r'^count (\d+)').firstMatch('${r['text']}');
  return m == null ? null : int.parse(m.group(1)!);
}

/// Asks [probe] until it says yes, or until [timeout].
Future<bool> pollUntil(
  Duration timeout,
  Future<bool> Function() probe,
) async {
  final watch = Stopwatch()..start();
  while (true) {
    if (await probe()) return true;
    if (watch.elapsed >= timeout) return false;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
}

/// Checks what the app, its own library and the library of another package read of the flavor and the
/// version (the text `env` of `e2e/stock_dev_loop`), when [expected] says what it must be.
Future<void> _verifyEnv(
  AppSession app,
  AgentE2eReport report,
  String phase,
  String? expected,
  StringSink err,
) async {
  if (expected == null) return;
  final Map<String, Object?> env = await app.ext(
    'getText',
    const <String, String>{'key': 'env'},
    report,
    phase,
  );
  report.check(
    phase,
    'flavor and version',
    env['text'] == 'main=$expected app=$expected lib=$expected',
    <String, Object?>{'expected': expected, ...env},
    err: err,
  );
}

Future<void> _verifyDartReload({
  required AppSession app,
  required AgentE2eReport report,
  required String workDir,
  required int? expectedCount,
  required Duration pollTimeout,
  required Duration logTimeout,
  required StringSink err,
}) async {
  final counterLibFile = File(
    p.join(workDir, 'packages', 'counter_lib', 'lib', 'counter_lib.dart'),
  );
  if (!counterLibFile.existsSync()) {
    report.check(
      'dart reload',
      'edit source',
      false,
      'missing ${counterLibFile.path}',
      err: err,
    );
    return;
  }
  final String beforeLib = counterLibFile.readAsStringSync();
  if (!beforeLib.contains("'lib0'")) {
    report.check(
      'dart reload',
      'edit source',
      false,
      "expected 'lib0' marker in ${counterLibFile.path}",
      err: err,
    );
    return;
  }
  counterLibFile.writeAsStringSync(beforeLib.replaceFirst("'lib0'", "'lib1'"));

  final marksFile = File(p.join(workDir, 'lib', 'marks.dart'));
  final bool editedMarks =
      marksFile.existsSync() && marksFile.readAsStringSync().contains("'app0'");
  if (editedMarks) {
    marksFile.writeAsStringSync(
      marksFile.readAsStringSync().replaceFirst("'app0'", "'app1'"),
    );
  }

  final int logStart = app.appLogs.length;
  final watch = Stopwatch()..start();
  final Object? reply = await app.request('app.restart', <String, Object?>{
    'appId': app.appId,
    'fullRestart': false,
    'reason': 'manual',
  });
  report.timings['dart reload (app.restart)'] = watch.elapsedMilliseconds;
  final bool rpcOk = reply is Map && reply['code'] == 0;
  report.check('dart reload', 'hot reload rpc', rpcOk, reply, err: err);

  var lastCount = const <String, Object?>{};
  var lastRender = const <String, Object?>{};
  final expectedText = 'count $expectedCount (lib1)';
  final bool uiUpdated =
      expectedCount != null &&
      await pollUntil(pollTimeout, () async {
        lastRender = await app.ext(
          'renderState',
          const <String, String>{},
          report,
          'dart reload',
        );
        if (lastRender['firstFrameBuilt'] != true) return false;
        lastCount = await app.ext(
          'getText',
          const <String, String>{'key': 'count'},
          report,
          'dart reload',
        );
        return lastCount['text'] == expectedText;
      });
  report.check(
    'dart reload',
    'edit visible and state preserved',
    uiUpdated,
    <String, Object?>{
      'expected': expectedText,
      'actualCount': lastCount,
      'renderState': lastRender,
    },
    err: err,
  );

  final Map<String, Object?> greeting = await app.ext(
    'getText',
    const <String, String>{'key': 'greeting'},
    report,
    'dart reload',
  );
  report.check(
    'dart reload',
    'text field state preserved',
    greeting['text'] == 'hello agentx',
    greeting,
    err: err,
  );

  final bool logSeen = await pollUntil(logTimeout, () async {
    return app.appLogs
        .sublist(logStart)
        .any(
          (String l) =>
              l.contains('lib=lib1') &&
              (!editedMarks || l.contains('app=app1')),
        );
  });
  report.check(
    'dart reload',
    'log reflects edit',
    logSeen,
    app.appLogs.sublist(logStart),
    err: err,
  );
}

Future<void> _verifyArbReload({
  required AppSession app,
  required AgentE2eReport report,
  required String workDir,
  required int? expectedCount,
  required Duration pollTimeout,
  required Duration logTimeout,
  required StringSink err,
}) async {
  final arbFile = File(p.join(workDir, 'lib', 'l10n', 'app_en.arb'));
  if (!arbFile.existsSync()) {
    report.check(
      'arb reload',
      'edit arb',
      false,
      'missing ${arbFile.path}',
      err: err,
    );
    return;
  }
  final String beforeArb = arbFile.readAsStringSync();
  if (!beforeArb.contains('"Counter"') || !beforeArb.contains('"gen0"')) {
    report.check(
      'arb reload',
      'edit arb',
      false,
      'expected "Counter" and "gen0" in ${arbFile.path}',
      err: err,
    );
    return;
  }
  arbFile.writeAsStringSync(
    beforeArb
        .replaceFirst('"Counter"', '"Counter gen1"')
        .replaceFirst('"gen0"', '"gen1"'),
  );

  final int logStart = app.appLogs.length;
  final watch = Stopwatch()..start();
  final Object? reply = await app.request('app.restart', <String, Object?>{
    'appId': app.appId,
    'fullRestart': false,
    'reason': 'manual',
  });
  report.timings['arb reload (app.restart)'] = watch.elapsedMilliseconds;
  report.check(
    'arb reload',
    'hot reload rpc',
    reply is Map && reply['code'] == 0,
    reply,
    err: err,
  );

  var lastWait = const <String, Object?>{};
  final bool arbVisible = await pollUntil(pollTimeout, () async {
    lastWait = await app.ext(
      'waitFor',
      const <String, String>{'text': 'Counter gen1', 'timeoutMs': '1500'},
      report,
      'arb reload',
    );
    return lastWait['rpcError'] == null;
  });
  report.check(
    'arb reload',
    'l10n edit visible',
    arbVisible,
    lastWait,
    err: err,
  );

  final Map<String, Object?> count = await app.ext(
    'getText',
    const <String, String>{'key': 'count'},
    report,
    'arb reload',
  );
  report.check(
    'arb reload',
    'state preserved',
    expectedCount != null && count['text'] == 'count $expectedCount (lib1)',
    count,
    err: err,
  );

  final bool genLogSeen = await pollUntil(
    logTimeout,
    () async {
      return app.appLogs
          .sublist(logStart)
          .any((String l) => l.contains('gen=gen1'));
    },
  );
  report.check(
    'arb reload',
    'log reflects genMark',
    genLogSeen,
    app.appLogs.sublist(logStart),
    err: err,
  );
}

Future<void> _verifySources(
  String wsUri,
  AgentE2eReport report,
  Duration rpcTimeout,
  StringSink err,
) async {
  const name = 'every script has the text of its file';
  try {
    final (:Map<String, int> compared, :List<String> wrong) =
        await compareSources(wsUri, timeout: rpcTimeout);
    report.check(
      'debugger, as built',
      name,
      wrong.isEmpty && _comparedPackages.every(compared.containsKey),
      <String, Object?>{
        'wrong': wrong.length,
        'first': wrong.take(10).toList(),
        'compared': compared,
      },
      err: err,
    );
  } on Object catch (e) {
    report.check('debugger, as built', name, false, '$e', err: err);
  }
}

/// The application, a package it depends on, and the framework.
const Set<String> _comparedPackages = <String>{
  'counter',
  'counter_lib',
  'flutter',
};

Future<void> _verifyBreakpoint({
  required AppSession app,
  required AgentE2eReport report,
  required String phase,
  required String workDir,
  required Duration rpcTimeout,
  required Duration resolveTimeout,
  required StringSink err,
}) async {
  final String? wsUri = app.vmServiceUri;
  if (wsUri == null) {
    report.check(
      phase,
      'breakpoint bound to line',
      false,
      'no app.debugPort wsUri received',
      err: err,
    );
    return;
  }
  const marker = '_counter++;';
  final mainFile = File(p.join(workDir, 'lib', 'main.dart'));
  final int? line = findLineNumber(mainFile, marker);
  if (line == null) {
    report.check(
      phase,
      'breakpoint bound to line',
      false,
      'could not find $marker in ${mainFile.path}',
      err: err,
    );
    return;
  }
  final Map<String, Object?> bp = await verifyBreakpointBinding(
    wsUri,
    scriptSuffix: '/lib/main.dart',
    line: line,
    timeout: rpcTimeout,
    resolveTimeout: resolveTimeout,
  );
  report.check(
    phase,
    'breakpoint bound to line',
    bp['ok'] == true,
    bp,
    err: err,
  );
  if (bp['ok'] != true) return;

  final int? before = _parseCount(
    await app.ext(
      'getText',
      const <String, String>{'key': 'count'},
      report,
      phase,
    ),
  );
  final Map<String, Object?> seen = await debugAtBreakpoint(
    wsUri,
    isolateId: bp['isolateId']! as String,
    scriptId: bp['scriptId']! as String,
    line: line,
    expression: '_counter + 1000',
    trigger: () => app.ext(
      'tap',
      const <String, String>{'tooltip': 'Increment'},
      report,
      phase,
    ),
    timeout: rpcTimeout,
  );
  void check(String name, bool ok) =>
      report.check(phase, name, ok, seen, err: err);
  check('paused at the breakpoint', seen['pausedLine'] == line);
  check('the line shown is the one that runs', seen['shownText'] == marker);
  final List<String> frames =
      seen['frames'] as List<String>? ?? const <String>[];
  check(
    'stack names files and lines',
    frames.isNotEmpty &&
        frames.first.endsWith('/main.dart:$line') &&
        frames.any((String f) => f.startsWith('package:flutter/')),
  );
  check(
    'expression evaluated in the frame',
    before != null && seen['value'] == '${before + 1000}',
  );
  final stepped = seen['steppedLine'] as int?;
  check(
    'stepped over the line',
    stepped != null &&
        stepped > line &&
        '${seen['steppedScript']}'.endsWith('/main.dart'),
  );
  check(
    'coverage has the line',
    (seen['hitLines'] as List<int>? ?? const <int>[]).contains(line),
  );
  check('program goes on', seen['error'] == null);
}

Future<void> _verifyHotRestart({
  required AppSession app,
  required AgentE2eReport report,
  required Duration pollTimeout,
  required String? screenshot,
  required StringSink err,
}) async {
  final watch = Stopwatch()..start();
  final Object? reply = await app.request('app.restart', <String, Object?>{
    'appId': app.appId,
    'fullRestart': true,
    'reason': 'manual',
  });
  report.timings['hot restart (app.restart)'] = watch.elapsedMilliseconds;
  report.check(
    'hot restart',
    'app.restart',
    reply is Map && reply['code'] == 0,
    reply,
    err: err,
  );

  var lastCount = const <String, Object?>{};
  final bool resetOk = await pollUntil(pollTimeout, () async {
    final Map<String, Object?> render = await app.ext(
      'renderState',
      const <String, String>{},
      report,
      'hot restart',
    );
    if (render['firstFrameBuilt'] != true) return false;
    lastCount = await app.ext(
      'getText',
      const <String, String>{'key': 'count'},
      report,
      'hot restart',
    );
    return lastCount['text'] == 'count 0 (lib1)';
  });
  report.check(
    'hot restart',
    'state reset',
    resetOk,
    <String, Object?>{'expected': 'count 0 (lib1)', 'actual': lastCount},
    err: err,
  );

  final Map<String, Object?> greeting = await app.ext(
    'getText',
    const <String, String>{'key': 'greeting'},
    report,
    'hot restart',
  );
  report.check(
    'hot restart',
    'text field reset',
    greeting['text'] == 'hello ',
    greeting,
    err: err,
  );

  await _runAgentRound(
    app,
    report,
    'after restart',
    pollTimeout,
    screenshot,
    err,
  );
}

/// [command] for the simulator [udid] where it names `ios-simulator`.
List<String> rewriteIosSimulatorDevice(List<String> command, String udid) {
  final rewritten = List<String>.of(command);
  for (var i = 0; i < rewritten.length; i++) {
    final String arg = rewritten[i];
    if ((arg == '-d' || arg == '--device-id' || arg == '--device') &&
        i + 1 < rewritten.length &&
        rewritten[i + 1] == 'ios-simulator') {
      rewritten[i + 1] = udid;
      return rewritten;
    }
    if (arg == '--device-id=ios-simulator') {
      rewritten[i] = '--device-id=$udid';
      return rewritten;
    }
    if (arg == '--device=ios-simulator') {
      rewritten[i] = '--device=$udid';
      return rewritten;
    }
    if (arg == '-d=ios-simulator') {
      rewritten[i] = '-d=$udid';
      return rewritten;
    }
    if (arg == '-dios-simulator') {
      rewritten[i] = '-d$udid';
      return rewritten;
    }
  }
  return rewritten;
}

String? _resolveIosSimulatorBootTarget(
  AgentE2eOptions options, {
  required String workDir,
  required Map<String, String> environment,
}) {
  if (options.iosSimulatorBoot != null &&
      options.iosSimulatorBoot!.isNotEmpty) {
    return options.iosSimulatorBoot;
  }
  final String? envBoot = environment['IOS_SIMULATOR_BOOT'];
  if (envBoot != null && envBoot.isNotEmpty) return envBoot;
  try {
    final runfiles = Runfiles.create();
    for (final key in const <String>[
      '_main/flutter/private/tools/ios_simulator_boot.dart',
      'ai_rules_flutter/flutter/private/tools/ios_simulator_boot.dart',
      'rules_flutter/flutter/private/tools/ios_simulator_boot.dart',
    ]) {
      final String candidate = runfiles.rlocation(key);
      if (File(candidate).existsSync()) return candidate;
    }
  } on Object {
    // Outside Bazel runfiles: fall through to workspace-relative lookup.
  }
  for (final candidate in <String>[
    p.join(
      options.cwd,
      '..',
      '..',
      'flutter',
      'private',
      'tools',
      'ios_simulator_boot.dart',
    ),
    p.join(
      workDir,
      '..',
      '..',
      'flutter',
      'private',
      'tools',
      'ios_simulator_boot.dart',
    ),
    p.join(
      Directory.current.path,
      'flutter',
      'private',
      'tools',
      'ios_simulator_boot.dart',
    ),
  ]) {
    final String normalized = p.normalize(candidate);
    if (File(normalized).existsSync()) return normalized;
  }
  return null;
}

String _resolveDartExecutable(
  AgentE2eOptions options,
  Map<String, String> environment,
) {
  final String? flutter = options.flutter;
  if (flutter != null && flutter.isNotEmpty) {
    final sibling = File(p.join(p.dirname(flutter), 'dart'));
    if (sibling.existsSync()) return sibling.path;
    final sdkDart = File(p.join(flutter, 'bin', 'dart'));
    if (sdkDart.existsSync()) return sdkDart.path;
  }
  final String? envDart = environment['DART'];
  if (envDart != null && envDart.isNotEmpty) return envDart;
  return 'dart';
}

/// Boots the iOS simulator of [options] and returns its id, or null after a failed check in [report].
Future<String?> bootIosSimulatorFor(
  AgentE2eOptions options, {
  required AgentE2eReport report,
  required String workDir,
  required Map<String, String> environment,
  required StringSink err,
}) async {
  final String? target = _resolveIosSimulatorBootTarget(
    options,
    workDir: workDir,
    environment: environment,
  );
  if (target == null) {
    report.check(
      'launch',
      'boot iOS simulator',
      false,
      'ios_simulator_boot helper not found; pass --ios-simulator-boot=<path>',
      err: err,
    );
    return null;
  }
  final String exe;
  final List<String> args;
  if (target.endsWith('.dart')) {
    exe = _resolveDartExecutable(options, environment);
    args = <String>[target];
  } else {
    exe = target;
    args = const <String>[];
  }
  final watch = Stopwatch()..start();
  final ProcessResult res;
  try {
    res = await Process.run(
      exe,
      args,
      workingDirectory: workDir,
      environment: environment,
      includeParentEnvironment: false,
    ).timeout(options.startTimeout);
  } on Object catch (e) {
    report.check(
      'launch',
      'boot iOS simulator',
      false,
      'failed to run $exe ${args.join(' ')}: $e',
      err: err,
    );
    return null;
  }
  report.timings['boot iOS simulator'] = watch.elapsedMilliseconds;
  final stdoutText = '${res.stdout}';
  final stderrText = '${res.stderr}';
  String? udid;
  for (final String line in const LineSplitter().convert(stdoutText)) {
    final Match? m = RegExp(r'^booted\s+(\S+)\s*$').firstMatch(line.trim());
    if (m != null) udid = m.group(1);
  }
  final bool ok = res.exitCode == 0 && udid != null && udid.isNotEmpty;
  report.check(
    'launch',
    'boot iOS simulator',
    ok,
    <String, Object?>{
      'exitCode': res.exitCode,
      'udid': udid,
      if (!ok) 'stdout': stdoutText,
      if (!ok) 'stderr': stderrText,
    },
    err: err,
  );
  return ok ? udid : null;
}

Future<void> _verifySyntaxErrorAndRepair({
  required AppSession app,
  required AgentE2eReport report,
  required String workDir,
  required Duration pollTimeout,
  required Duration logTimeout,
  required StringSink err,
}) async {
  final counterLibFile = File(
    p.join(workDir, 'packages', 'counter_lib', 'lib', 'counter_lib.dart'),
  );
  if (!counterLibFile.existsSync()) {
    report.check(
      'syntax error',
      'edit source',
      false,
      'missing ${counterLibFile.path}',
      err: err,
    );
    return;
  }
  final String cleanSource = counterLibFile.readAsStringSync();
  if (!cleanSource.contains("'lib1'")) {
    report.check(
      'syntax error',
      'edit source',
      false,
      "expected 'lib1' marker in ${counterLibFile.path}",
      err: err,
    );
    return;
  }

  final Map<String, Object?> beforeCount = await app.ext(
    'getText',
    const <String, String>{'key': 'count'},
    report,
    'syntax error',
  );
  final expectedCountText = beforeCount['text'] as String?;

  var sessionAlive = false;
  counterLibFile.writeAsStringSync(
    '$cleanSource\nfinal String _agentE2eBrokenSyntax = ;\n',
  );
  try {
    final int diagStart = app.diagnostics.length;
    final watch = Stopwatch()..start();
    Object? reply;
    String? rpcError;
    try {
      reply = await app.request('app.restart', <String, Object?>{
        'appId': app.appId,
        'fullRestart': false,
        'reason': 'manual',
      });
    } on RpcError catch (e) {
      rpcError = e.message;
    }
    report.timings['syntax error (app.restart)'] = watch.elapsedMilliseconds;

    final String replyMessage =
        rpcError ?? (reply is Map ? '${reply['message'] ?? ''}' : '');
    if (replyMessage.trim().isEmpty && app.diagnostics.length == diagStart) {
      await pollUntil(logTimeout, () async {
        return app.diagnostics.length > diagStart;
      });
    }
    final List<String> newDiag = app.diagnostics.sublist(diagStart);
    final bool reloadRejected =
        rpcError != null || (reply is Map && reply['code'] != 0);
    final bool hasDiagnostic =
        replyMessage.trim().isNotEmpty ||
        newDiag.any((String l) => l.trim().isNotEmpty);
    report.check(
      'syntax error',
      'reload fails with build error',
      reloadRejected && hasDiagnostic,
      <String, Object?>{
        'reply': reply,
        'rpcError': ?rpcError,
        'diagnostics': newDiag,
      },
      err: err,
    );

    final Map<String, Object?> aliveRender = await app.ext(
      'renderState',
      const <String, String>{},
      report,
      'syntax error',
    );
    sessionAlive =
        aliveRender['rpcError'] == null &&
        aliveRender['firstFrameBuilt'] == true;
    report.check(
      'syntax error',
      'session stays alive',
      sessionAlive,
      aliveRender,
      err: err,
    );
  } finally {
    counterLibFile.writeAsStringSync(cleanSource);
  }

  if (!sessionAlive) return;

  final recoveryWatch = Stopwatch()..start();
  Object? recoveryReply;
  String? recoveryRpcError;
  try {
    recoveryReply = await app.request('app.restart', <String, Object?>{
      'appId': app.appId,
      'fullRestart': false,
      'reason': 'manual',
    });
  } on RpcError catch (e) {
    recoveryRpcError = e.message;
  }
  report.timings['syntax recovery (app.restart)'] =
      recoveryWatch.elapsedMilliseconds;
  report.check(
    'syntax error',
    'recovery reload rpc',
    recoveryRpcError == null &&
        recoveryReply is Map &&
        recoveryReply['code'] == 0,
    <String, Object?>{
      'reply': recoveryReply,
      'rpcError': ?recoveryRpcError,
    },
    err: err,
  );

  var lastRender = const <String, Object?>{};
  var lastCount = const <String, Object?>{};
  final bool recovered =
      expectedCountText != null &&
      await pollUntil(pollTimeout, () async {
        lastRender = await app.ext(
          'renderState',
          const <String, String>{},
          report,
          'syntax error',
        );
        if (lastRender['firstFrameBuilt'] != true) return false;
        lastCount = await app.ext(
          'getText',
          const <String, String>{'key': 'count'},
          report,
          'syntax error',
        );
        return lastCount['text'] == expectedCountText;
      });
  report.check(
    'syntax error',
    'recovery ui responsive',
    recovered,
    <String, Object?>{
      'expected': expectedCountText,
      'renderState': lastRender,
      'count': lastCount,
    },
    err: err,
  );
}

Future<void> _runAgentRound(
  AppSession app,
  AgentE2eReport report,
  String phase,
  Duration pollTimeout,
  String? screenshot,
  StringSink err,
) async {
  Future<Map<String, Object?>> ext(String name, Map<String, String> params) =>
      app.ext(name, params, report, phase);

  void check(String name, bool ok, Object? detail) =>
      report.check(phase, name, ok, detail, err: err);

  // The debug agent answers before the app's main() has made its binding and built a frame.
  var r = const <String, Object?>{};
  final asked = Stopwatch()..start();
  final bool rendered = await pollUntil(pollTimeout, () async {
    r = await ext('renderState', const <String, String>{});
    return r['firstFrameBuilt'] == true;
  });
  check(
    'renderState',
    rendered,
    <String, Object?>{...r, 'waited': '${asked.elapsedMilliseconds} ms'},
  );
  r = await ext('waitFor', const <String, String>{'key': 'count'});
  check('waitFor', r['rpcError'] == null, r);
  r = await ext('getText', const <String, String>{'key': 'count'});
  final int? before = _parseCount(r);
  check('getText', before != null, r);

  r = await ext('tap', const <String, String>{'tooltip': 'Increment'});
  final int? afterTap = _parseCount(
    await ext('getText', const <String, String>{'key': 'count'}),
  );
  check(
    'tap',
    before != null && afterTap == before + 1,
    <String, Object?>{'reply': r, 'before': before, 'after': afterTap},
  );
  r = await ext('doubleTap', const <String, String>{'tooltip': 'Increment'});
  final int? afterDouble = _parseCount(
    await ext('getText', const <String, String>{'key': 'count'}),
  );
  check(
    'doubleTap',
    afterTap != null && afterDouble != null && afterDouble > afterTap,
    <String, Object?>{'reply': r, 'before': afterTap, 'after': afterDouble},
  );
  r = await ext('longPress', const <String, String>{'tooltip': 'Increment'});
  check('longPress', r['rpcError'] == null, r);

  r = await ext('getRect', const <String, String>{'key': 'name'});
  check('getRect', r['rpcError'] == null && '$r'.contains('width'), r);
  r = await ext('enterText', const <String, String>{
    'key': 'name',
    'text': 'agent',
  });
  final Map<String, Object?> greeting = await ext(
    'getText',
    const <String, String>{'key': 'greeting'},
  );
  check(
    'enterText',
    greeting['text'] == 'hello agent',
    <String, Object?>{'reply': r, 'greeting': greeting},
  );
  r = await ext('pressKey', const <String, String>{
    'code': 'KeyX',
    'text': 'x',
  });
  final Map<String, Object?> typed = await ext(
    'getText',
    const <String, String>{'key': 'greeting'},
  );
  check(
    'pressKey',
    typed['text'] == 'hello agentx',
    <String, Object?>{'reply': r, 'greeting': typed},
  );

  r = await ext('hover', const <String, String>{'key': 'details'});
  check('hover', r['rpcError'] == null, r);
  r = await ext('hoverExit', const <String, String>{});
  check('hoverExit', r['rpcError'] == null, r);
  r = await ext('drag', const <String, String>{
    'key': 'count',
    'dx': '0',
    'dy': '20',
  });
  check('drag', r['rpcError'] == null, r);
  r = await ext('scrollIntoView', const <String, String>{'key': 'details'});
  check('scrollIntoView', r['rpcError'] == null, r);
  r = await ext('setWindowActive', const <String, String>{'active': 'false'});
  final Map<String, Object?> back = await ext(
    'setWindowActive',
    const <String, String>{'active': 'true'},
  );
  check(
    'setWindowActive',
    r['lifecycleState'] == 'inactive' && back['lifecycleState'] == 'resumed',
    <String, Object?>{'inactive': r, 'resumed': back},
  );
  r = await ext('settle', const <String, String>{});
  check('settle', r['settled'] == 'yes', r);

  r = await ext('tap', const <String, String>{'key': 'details'});
  final Map<String, Object?> shown = await ext(
    'waitFor',
    const <String, String>{'key': 'details_page'},
  );
  check('waitFor (pushed page)', shown['rpcError'] == null, shown);
  r = await ext('pageBack', const <String, String>{});
  check('pageBack', r['popped'] == true, r);
  r = await ext('waitForAbsent', const <String, String>{'key': 'details_page'});
  check('waitForAbsent', r['rpcError'] == null, r);

  r = await ext(
    'ext.flutter.inspector.getRootWidgetTree',
    const <String, String>{
      'groupName': 'agent_e2e',
      'isSummaryTree': 'true',
      'withPreviews': 'true',
    },
  );
  final String tree = jsonEncode(r);
  check(
    'widget tree',
    tree.contains('MyHomePage'),
    '${tree.length} characters',
  );
  r = await ext('ext.counter_plugin.mark', const <String, String>{});
  check('plugin answers', r['mark'] is String, r);

  if (app.deviceId case final String device) {
    try {
      final Object? shot = await app.request(
        'device.takeScreenshot',
        <String, Object?>{'deviceId': device},
      );
      final String? data = shot is String ? shot : null;
      final List<int> png = data == null ? const <int>[] : base64Decode(data);
      final bool isPng =
          png.length > 8 && png[0] == 0x89 && png[1] == 0x50 && png[2] == 0x4e;
      if (isPng && screenshot != null) {
        File(
          screenshot.replaceFirst(
            RegExp(r'\.png$'),
            '-${phase.replaceAll(' ', '_')}.png',
          ),
        ).writeAsBytesSync(png);
      }
      check('device.takeScreenshot', isPng, '${png.length} bytes');
    } on RpcError catch (e) {
      report.unsupported(phase, 'device.takeScreenshot', e.message, err: err);
    }
  }
}
