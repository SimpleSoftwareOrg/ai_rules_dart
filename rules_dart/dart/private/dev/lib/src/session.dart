/// Runs the hot reload session for `@rules_dart//dart:dev`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_dev/src/bazel.dart';
import 'package:rules_dart_dev/src/build_events.dart';
import 'package:rules_dart_dev/src/keys.dart';
import 'package:rules_dart_dev/src/options.dart';
import 'package:rules_dart_dev/src/reload.dart';
import 'package:rules_dart_dev/src/source_watch.dart';
import 'package:rules_dart_dev/src/target.dart';
import 'package:rules_dart_dev/src/vm_service.dart';

/// Runs the dev command with [argv] and returns its exit code.
Future<int> runDev(List<String> argv, {required String rulesDartRepo}) async {
  try {
    final options = DevOptions.parse(argv);
    if (options.help) {
      stdout.write(devUsage);
      return 0;
    }
    final Map<String, String> env = Platform.environment;
    final String? workspace = _resolveWorkspace(env);
    if (workspace == null) {
      throw DevUsageException(
        'cannot find the Bazel workspace root (run from inside a workspace '
        'or via `bazel run @rules_dart//dart:dev`).',
      );
    }
    final String workingDirectory = env['BUILD_WORKING_DIRECTORY'] ?? workspace;
    final autoBinaryModeFlag = rulesDartRepo.isEmpty
        ? '//dart:auto_binary_mode'
        : '@@$rulesDartRepo//dart:auto_binary_mode';
    final Directory scratch = Directory(_tempDirRoot(env))
        .createTempSync('rules_dart_dev_');
    try {
      final bazel = Bazel(
        executable: options.bazel ?? env['BAZEL'] ?? 'bazel',
        workspace: workspace,
        autoBinaryModeFlag: autoBinaryModeFlag,
        extraArgs: options.bazelArgs,
        startupArgs: options.bazelStartupArgs,
        environment: _withoutRulesDartControls(env),
        scratch: scratch.path,
        log: stderr,
      );
      final session = _DevSession(
        options: options,
        workspace: workspace,
        workingDirectory: workingDirectory,
        bazel: bazel,
        environment: env,
        out: stdout,
        err: stderr,
        input: stdin,
        terminalInput: _stdinIsTerminal(),
      );
      return await session.run();
    } finally {
      if (scratch.existsSync()) scratch.deleteSync(recursive: true);
    }
  } on DevUsageException catch (e) {
    stderr.writeln('dev: $e');
    return 64;
  }
}

String? _resolveWorkspace(Map<String, String> env) {
  final String? fromEnv = env['BUILD_WORKSPACE_DIRECTORY'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;
  Directory dir = Directory.current;
  while (true) {
    for (final marker in const <String>[
      'MODULE.bazel',
      'REPO.bazel',
      'WORKSPACE.bazel',
      'WORKSPACE',
    ]) {
      if (File('${dir.path}/$marker').existsSync()) return dir.path;
    }
    final Directory parent = dir.parent;
    if (parent.path == dir.path) return null;
    dir = parent;
  }
}

Map<String, String> _withoutRulesDartControls(Map<String, String> env) =>
    <String, String>{
      for (final MapEntry<String, String> entry in env.entries)
        if (!entry.key.startsWith('RULES_DART_')) entry.key: entry.value,
    };

String _tempDirRoot(Map<String, String> env) {
  for (final key in const <String>['TEST_TMPDIR', 'TMPDIR', 'TEMP', 'TMP']) {
    final String? value = env[key];
    if (value != null && value.isNotEmpty) return value;
  }
  return Platform.isWindows
      ? '${env['SystemRoot'] ?? r'C:\Windows'}\\Temp'
      : '/tmp';
}

bool _stdinIsTerminal() {
  try {
    return stdin.hasTerminal;
  } on StdinException {
    return false;
  }
}

class _DevSession {
  _DevSession({
    required this.options,
    required this.workspace,
    required this.workingDirectory,
    required this.bazel,
    required this.environment,
    required this.out,
    required this.err,
    required this.input,
    required this.terminalInput,
  });

  final DevOptions options;
  final String workspace;
  final String workingDirectory;
  final Bazel bazel;
  final Map<String, String> environment;
  final StringSink out;
  final StringSink err;
  final Stream<List<int>> input;
  final bool terminalInput;

  final Completer<int> _exitCompleter = Completer<int>();
  final List<StreamSubscription<Object?>> _signalSubs =
      <StreamSubscription<Object?>>[];
  List<StreamSubscription<String>> _outputSubs = <StreamSubscription<String>>[];

  String? _launcher;
  String? _kernel;
  Process? _child;
  Process? _starting;
  VmServiceClient? _service;
  Uri? _serviceUri;
  int? _vmPid;
  bool _stopping = false;
  bool _quitting = false;
  bool _shutdownDone = false;
  bool _handling = false;
  DevTrigger? _queuedTrigger;
  Future<void>? _stopFuture;
  Future<void>? _startOperation;
  StreamSubscription<String>? _inputSub;
  SourceWatcher? _watcher;
  StreamSubscription<void>? _watchSub;
  bool? _oldEchoMode;
  bool? _oldLineMode;

  Future<int> run() async {
    final String target = options.target!;
    try {
      final BuildOutputs outputs = await bazel.build(target);
      final DevTargetOutputs resolved = await resolveDevTarget(
        outputs,
        target,
        compileModeOf: bazel.compileMode,
      );
      _launcher = resolved.launcher;
      _kernel = resolved.kernel;
    } on DevUsageException catch (e) {
      err.writeln('dev: $e');
      return 64;
    } on BuildFailure catch (e) {
      err.writeln('dev: $e');
      return e.exitCode == 0 ? 1 : e.exitCode;
    }
    try {
      await _startProgram();
    } on _StartFailure catch (e) {
      await _shutdown();
      return e.exitCode;
    }
    if (_quitting) return await _exitCompleter.future;
    _setupInput();
    _setupSignals();
    if (options.watch) _setupWatch();
    return await _exitCompleter.future;
  }

  void _setupInput() {
    if (terminalInput) {
      try {
        _oldEchoMode = stdin.echoMode;
        stdin.echoMode = false;
      } on Exception {
        _oldEchoMode = null;
      }
      try {
        _oldLineMode = stdin.lineMode;
        stdin.lineMode = false;
      } on Exception {
        _oldLineMode = null;
      }
    }
    _inputSub = input
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(_onInput, onError: (Object error) {});
  }

  void _restoreTerminal() {
    final bool? echo = _oldEchoMode;
    if (echo != null) {
      try {
        stdin.echoMode = echo;
      } on Exception {
        // The terminal is gone.
      }
      _oldEchoMode = null;
    }
    final bool? line = _oldLineMode;
    if (line != null) {
      try {
        stdin.lineMode = line;
      } on Exception {
        // The terminal is gone.
      }
      _oldLineMode = null;
    }
  }

  void _setupSignals() {
    final signals = Platform.isWindows
        ? <ProcessSignal>[ProcessSignal.sigint]
        : <ProcessSignal>[
            ProcessSignal.sigint,
            ProcessSignal.sigterm,
            ProcessSignal.sighup,
          ];
    for (final signal in signals) {
      try {
        _signalSubs.add(
          signal.watch().listen(
            (ProcessSignal received) =>
                unawaited(_quit(_signalExitCode(received))),
          ),
        );
      } on Exception {
        // This signal is not supported on this platform.
      }
    }
  }

  void _setupWatch() {
    final watcher = SourceWatcher(workspace);
    _watcher = watcher;
    _watchSub = watcher.changes.listen(
      (_) => _requestTrigger(DevTrigger.sourceChange),
      onError: (Object error) {
        err.writeln('dev: source watcher error: $error');
      },
    );
    try {
      watcher.start();
    } on Exception catch (e) {
      err.writeln('dev: cannot watch sources for changes: $e');
    }
  }

  void _onInput(String text) {
    for (final DevKey key in decodeKeys(text)) {
      switch (key) {
        case DevKey.reload:
          _requestTrigger(DevTrigger.reload);
        case DevKey.restart:
          _requestTrigger(DevTrigger.restart);
        case DevKey.quit:
          unawaited(_quit(0));
      }
    }
  }

  void _requestTrigger(DevTrigger trigger) {
    if (_quitting) return;
    if (_handling) {
      final DevTrigger? queued = _queuedTrigger;
      _queuedTrigger = queued == null
          ? trigger
          : mergeTriggers(queued, trigger);
      return;
    }
    unawaited(_processTriggers(trigger));
  }

  Future<void> _processTriggers(DevTrigger first) async {
    _handling = true;
    var trigger = first;
    try {
      while (!_quitting) {
        await _handleTrigger(trigger);
        final DevTrigger? next = _queuedTrigger;
        _queuedTrigger = null;
        if (next == null || _quitting) break;
        trigger = next;
      }
    } finally {
      _handling = false;
    }
  }

  Future<void> _handleTrigger(DevTrigger trigger) async {
    if (_quitting) return;
    switch (trigger) {
      case DevTrigger.reload:
        err.writeln('dev: rebuilding to reload');
      case DevTrigger.restart:
        err.writeln('dev: rebuilding to restart');
      case DevTrigger.sourceChange:
        err.writeln('dev: source changed; rebuilding to reload');
    }
    final String target = options.target!;
    final BuildOutputs outputs;
    try {
      outputs = await bazel.build(target);
    } on BuildFailure catch (e) {
      if (_quitting) return;
      err.writeln('dev: $e');
      err.writeln('dev: the build failed; the running program is unchanged');
      return;
    } on DevUsageException catch (e) {
      if (_quitting) return;
      err.writeln('dev: $e');
      err.writeln('dev: the running program is unchanged');
      return;
    }
    if (_quitting) return;
    final DevTargetOutputs resolved;
    try {
      resolved = await resolveDevTarget(
        outputs,
        target,
        compileModeOf: bazel.compileMode,
      );
    } on DevUsageException catch (e) {
      err.writeln('dev: $e');
      err.writeln('dev: the running program is unchanged');
      return;
    }
    _launcher = resolved.launcher;
    _kernel = resolved.kernel;
    final DevAction afterBuild = decideAfterBuild(
      trigger: trigger,
      buildSucceeded: true,
    );
    if (afterBuild == DevAction.restart) {
      await _restartProgram('restarting the program because R was pressed');
      return;
    }
    if (afterBuild != DevAction.reload) return;
    final String kernel = _kernel!;
    final ReloadOutcome outcome = await _reload(kernel);
    if (_quitting) return;
    final DevAction afterReload = decideAfterReload(outcome);
    if (afterReload == DevAction.keepRunning) {
      err.writeln('dev: reloaded');
      return;
    }
    err.writeln('dev: reload rejected: ${outcome.reason}');
    await _restartProgram(
      'starting the program again because the reload was rejected',
    );
  }

  Future<ReloadOutcome> _reload(String kernel) async {
    try {
      final VmServiceClient service = await _ensureService();
      final ReloadOutcome outcome = await service.reloadSources(
        rootLibUri: Uri.file(kernel).toString(),
      );
      _vmPid = service.pid ?? _vmPid;
      return outcome;
    } on Exception catch (e) {
      return ReloadOutcome.rejected('$e');
    }
  }

  Future<VmServiceClient> _ensureService() async {
    final VmServiceClient? existing = _service;
    if (existing != null && existing.isOpen) return existing;
    await _disposeService();
    if (_child == null) throw VmServiceException('the program is not running');
    final Uri? uri = _serviceUri;
    if (uri == null) {
      throw VmServiceException('the program printed no VM service address');
    }
    final VmServiceClient client = await VmServiceClient.connect(uri);
    _service = client;
    _vmPid = client.pid;
    return client;
  }

  Future<void> _restartProgram(String reason) async {
    if (_quitting) return;
    err.writeln('dev: $reason');
    await _stopChild();
    if (_quitting) return;
    final Future<void> starting = _startProgram();
    _startOperation = starting.then<void>((_) {}, onError: (Object error) {});
    try {
      await starting;
      err.writeln('dev: the program started again');
    } on _StartFailure catch (e) {
      await _quit(e.exitCode);
    } finally {
      _startOperation = null;
    }
  }

  Future<void> _startProgram() async {
    if (_quitting) throw const _StartFailure(0);
    final String? launcher = _launcher;
    if (launcher == null) throw const _StartFailure(1);
    _serviceUri = null;
    _vmPid = null;
    final serviceUri = Completer<Uri>();
    final Process process;
    try {
      process = await Process.start(
        launcher,
        options.programArgs,
        workingDirectory: workingDirectory,
        environment: _programEnvironment(launcher),
        includeParentEnvironment: false,
      );
    } on ProcessException catch (e) {
      err.writeln('dev: cannot start $launcher: ${e.message}');
      throw const _StartFailure(1);
    }
    _starting = process;
    if (_quitting) {
      await _killProcess(process);
      if (identical(_starting, process)) _starting = null;
      throw const _StartFailure(0);
    }
    unawaited(process.stdin.close());
    final outDone = Completer<void>();
    final errDone = Completer<void>();
    final outForwarder = _OutputForwarder(
      out,
      (String line) => _onProgramLine(line, serviceUri),
    );
    final errForwarder = _OutputForwarder(
      err,
      (String line) => _onProgramLine(line, serviceUri),
    );
    final StreamSubscription<String> outSub = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          outForwarder.add,
          onDone: outDone.complete,
          onError: (Object error) {},
        );
    final StreamSubscription<String> errSub = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .listen(
          errForwarder.add,
          onDone: errDone.complete,
          onError: (Object error) {},
        );
    _outputSubs
      ..clear()
      ..add(outSub)
      ..add(errSub);

    final Object outcome;
    try {
      outcome =
          await Future.any<Object>(<Future<Object>>[
            serviceUri.future.then<Object>((Uri uri) => uri),
            process.exitCode.then<Object>(_ProcessExit.new),
          ]).timeout(
            const Duration(seconds: 30),
            onTimeout: () => const _NoService(),
          );
    } on Exception catch (e) {
      await _killProcess(process);
      if (identical(_starting, process)) _starting = null;
      await _cancelOutput();
      err.writeln('dev: could not start the VM service: $e');
      throw const _StartFailure(1);
    }
    if (outcome is Uri) {
      if (_quitting) {
        await _killProcess(process);
        if (identical(_starting, process)) _starting = null;
        await _cancelOutput();
        throw const _StartFailure(0);
      }
      if (identical(_starting, process)) _starting = null;
      _child = process;
      _serviceUri = outcome;
      err.writeln('dev: VM service listening on $outcome');
      unawaited(
        process.exitCode.then((int code) => _onProcessExit(process, code)),
      );
      return;
    }
    if (_quitting) {
      await _killProcess(process);
      if (identical(_starting, process)) _starting = null;
      await _cancelOutput();
      throw const _StartFailure(0);
    }
    await Future.wait(<Future<void>>[outDone.future, errDone.future])
        .timeout(const Duration(seconds: 2), onTimeout: () => const <void>[]);
    outForwarder.flush();
    errForwarder.flush();
    await _cancelOutput();
    if (outcome is _ProcessExit) {
      if (identical(_starting, process)) _starting = null;
      err.writeln(
        'dev: the program exited before printing a VM service address '
        '(code ${outcome.code}).',
      );
      throw _StartFailure(outcome.code);
    }
    err.writeln(
      'dev: the program did not print a Dart VM service address within 30 '
      'seconds.',
    );
    await _killProcess(process);
    if (identical(_starting, process)) _starting = null;
    throw const _StartFailure(1);
  }

  Map<String, String> _programEnvironment(String launcher) {
    final env = <String, String>{
      for (final MapEntry<String, String> entry in environment.entries)
        if (!entry.key.startsWith('RULES_DART_') &&
            entry.key != 'RUNFILES_DIR' &&
            entry.key != 'RUNFILES_MANIFEST_FILE')
          entry.key: entry.value,
    };
    final String? existing = environment['RULES_DART_VM_OPTIONS'];
    env['RULES_DART_VM_OPTIONS'] = existing == null || existing.trim().isEmpty
        ? '--enable-vm-service=0'
        : '${existing.trim()} --enable-vm-service=0';
    final String? manifest = _findRunfilesManifest(launcher);
    if (manifest != null) env['RUNFILES_MANIFEST_FILE'] = manifest;
    return env;
  }

  String? _findRunfilesManifest(String launcher) {
    final bases = <String>[launcher];
    if (launcher.toLowerCase().endsWith('.exe')) {
      bases.add(launcher.substring(0, launcher.length - 4));
    } else {
      bases.add('$launcher.exe');
    }
    for (final base in bases) {
      for (final candidate in <String>[
        '$base.runfiles_manifest',
        '$base.runfiles/MANIFEST',
      ]) {
        if (File(candidate).existsSync()) return candidate;
      }
    }
    return null;
  }

  void _onProgramLine(String line, Completer<Uri> serviceUri) {
    if (!serviceUri.isCompleted) {
      final Uri? uri = vmServiceUriFromLine(line);
      if (uri != null) serviceUri.complete(uri);
    }
    final String? devtools = devToolsUrlFromLine(line);
    if (devtools != null) err.writeln('dev: DevTools: $devtools');
  }

  void _onProcessExit(Process process, int code) {
    if (_stopping || _quitting) return;
    if (!identical(_child, process)) return;
    _child = null;
    err.writeln('dev: the program exited with code $code');
    unawaited(_quit(code));
  }

  Future<void> _stopChild() {
    final Future<void>? running = _stopFuture;
    if (running != null) return running;
    late final Future<void> guarded;
    final Future<void> future = _stopChildNow();
    guarded = future.whenComplete(() {
      if (identical(_stopFuture, guarded)) _stopFuture = null;
    });
    _stopFuture = guarded;
    return guarded;
  }

  Future<void> _stopChildNow() async {
    _stopping = true;
    try {
      final VmServiceClient? service = _service;
      final int? vmPid = service?.pid ?? _vmPid;
      await _disposeService();
      final Process? process = _child ?? _starting;
      _child = null;
      _starting = null;
      if (process != null) await _killProcess(process, vmPid: vmPid);
      await _cancelOutput();
      _vmPid = null;
    } finally {
      _stopping = false;
    }
  }

  Future<void> _killProcess(Process process, {int? vmPid}) async {
    try {
      process.kill();
      await process.exitCode.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      final pid = vmPid;
      if (pid != null) {
        try {
          Process.killPid(pid, ProcessSignal.sigkill);
        } on Exception {
          // The VM already ended.
        }
      }
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
  }

  Future<void> _cancelOutput() async {
    final List<StreamSubscription<String>> subs = _outputSubs;
    _outputSubs = <StreamSubscription<String>>[];
    for (final sub in subs) {
      await sub.cancel();
    }
  }

  Future<void> _disposeService() async {
    final VmServiceClient? service = _service;
    _service = null;
    if (service != null) await service.dispose();
  }

  Future<void> _quit(int code) async {
    if (_quitting) return;
    _quitting = true;
    await _shutdown();
    final Future<void>? starting = _startOperation;
    if (starting != null) {
      await starting;
      await _stopChild();
    }
    if (!_exitCompleter.isCompleted) _exitCompleter.complete(code);
  }

  Future<void> _shutdown() async {
    if (_shutdownDone) return;
    _shutdownDone = true;
    _quitting = true;
    await bazel.cancel();
    await _inputSub?.cancel();
    _inputSub = null;
    await _watchSub?.cancel();
    _watchSub = null;
    final SourceWatcher? watcher = _watcher;
    _watcher = null;
    if (watcher != null) await watcher.dispose();
    final signalSubs = List<StreamSubscription<Object?>>.of(_signalSubs);
    _signalSubs.clear();
    for (final sub in signalSubs) {
      await sub.cancel();
    }
    _restoreTerminal();
    await _stopChild();
  }

  static int _signalExitCode(ProcessSignal signal) {
    if (signal == ProcessSignal.sigint) return 130;
    if (signal == ProcessSignal.sigterm) return 143;
    if (signal == ProcessSignal.sighup) return 129;
    return 1;
  }
}

class _OutputForwarder {
  _OutputForwarder(this._sink, this._onLine);

  final StringSink _sink;
  final void Function(String) _onLine;
  final StringBuffer _buffer = StringBuffer();

  void add(String text) {
    _sink.write(text);
    var start = 0;
    for (var i = 0; i < text.length; i++) {
      final int unit = text.codeUnitAt(i);
      if (unit != 0x0a && unit != 0x0d) continue;
      _buffer.write(text.substring(start, i));
      _onLine(_buffer.toString());
      _buffer.clear();
      start = i + 1;
    }
    _buffer.write(text.substring(start));
  }

  void flush() {
    if (_buffer.isEmpty) return;
    _onLine(_buffer.toString());
    _buffer.clear();
  }
}

class _StartFailure implements Exception {
  const _StartFailure(this.exitCode);

  final int exitCode;
}

class _ProcessExit {
  const _ProcessExit(this.code);

  final int code;
}

class _NoService {
  const _NoService();
}
