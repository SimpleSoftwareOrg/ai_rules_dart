/// `real_apps launch <app>`: after the build, starts the app on the devices of
/// its `launch` entries (an Android emulator on Linux, the iOS simulator on
/// macOS), waits for its first screen and takes a picture of it.
///
/// The app is built where the build left it: the gate runs the build with
/// `E2E_KEEP_ROOT`, so the staged workspace and its output base stay, and the
/// launch builds the target there again, from the cache.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:e2e_runner/runner.dart';
import 'package:e2e_runner/staging.dart';
import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/build.dart';
import 'package:real_apps/screen.dart';

/// What became of one launch.
enum LaunchStatus {
  /// The app showed a first screen that is not blank and kept running.
  started,

  /// The app was not started: the command that builds it failed (its report
  /// says how).
  skipped,

  /// The app was built but did not show a first screen, or ended.
  failed,
}

/// The outcome of one launch, as the launch report holds it.
class LaunchResult {
  /// Creates a [LaunchResult].
  const LaunchResult({
    required this.device,
    required this.status,
    required this.message,
    this.screenshot,
    this.knownIssue,
  });

  /// `android_emulator` or `ios_simulator`.
  final String device;

  /// What became of it.
  final LaunchStatus status;

  /// What was seen, or why it failed or was skipped.
  final String message;

  /// The picture of the last screen seen, a file name in the shots
  /// directory.
  final String? screenshot;

  /// For a launch skipped because of a known failure of its build: the issue
  /// that tracks it.
  final String? knownIssue;

  /// This result of a second device, after [first] ended the first one.
  LaunchResult after(DeviceSilentException first) => LaunchResult(
    device: device,
    status: status,
    message: 'on a second device ($first); $message',
    screenshot: screenshot,
    knownIssue: knownIssue,
  );

  /// The report file's JSON.
  Map<String, Object?> toJson() => {
    'device': device,
    'status': status.name,
    'message': message,
    'screenshot': ?screenshot,
    'known_issue': ?knownIssue,
  };
}

/// What `real_apps launch` needs.
class LaunchOptions {
  /// Creates [LaunchOptions].
  const LaunchOptions({
    required this.app,
    required this.workDir,
    required this.keepRoot,
    required this.host,
    required this.shotsDir,
    this.bazel = 'bazel',
    this.androidRuntime,
    this.build,
    this.tools,
    this.answersIn = simulatorAnswersIn,
  });

  /// The app.
  final RealApp app;

  /// The `--work` directory of the build.
  final String workDir;

  /// The `E2E_KEEP_ROOT` of the build.
  final String keepRoot;

  /// The host: only the launches whose device runs here are started.
  final String host;

  /// Where the pictures, the logs and the report go.
  final String shotsDir;

  /// The Bazel client.
  final String bazel;

  /// The root of `@flutter_android_headless_runtime` (with `sdk/` and
  /// `sysroot/`): the pinned emulator, system image and `adb`.
  final String? androidRuntime;

  /// The report of the build, when there is one.
  final BuildResult? build;

  /// A directory whose `xcrun` and `unzip` are used instead of the machine's:
  /// the test's.
  final String? tools;

  /// How long the simulator may take for an answer.
  final Duration answersIn;

  String _tool(String name) => tools == null ? name : p.join(tools!, name);
}

/// The failure of the command that builds [launch]'s app in [build], if it
/// failed.
StepFailure? _buildFailure(LaunchTarget launch, BuildResult? build) {
  final String? command = launch.builtBy;
  if (command == null || build == null) return null;
  for (final StepFailure failure in build.failures) {
    if (failure.command == command) return failure;
  }
  return null;
}

/// `#667` for a link to issue 667, else the link itself.
String issueName(String link) {
  final RegExpMatch? m = RegExp(r'/issues/(\d+)$').firstMatch(link);
  return m == null ? link : '#${m.group(1)}';
}

/// Why a launch is skipped: the command that builds its app failed in
/// [build]. Null when it did not, or no command builds it.
String? skipReason(LaunchTarget launch, BuildResult? build) {
  final StepFailure? failure = _buildFailure(launch, build);
  if (failure == null) return null;
  final String? known = failure.knownIssue;
  return known == null
      ? 'not built: "${failure.command}" failed (see the build)'
      : 'not built: "${failure.command}" failed as known failure '
            '${issueName(known)} ($known)';
}

/// Starts the app on each device of its `launch` entries that runs on the
/// host, one after the other. An app with no such device is an error: the
/// workflow starts the launch only where the app has one.
Future<List<LaunchResult>> launchRealApp(LaunchOptions options) async {
  final List<LaunchTarget> here = [
    for (final LaunchTarget l in options.app.launch)
      if (l.host == options.host) l,
  ];
  if (here.isEmpty) {
    throw RealAppException(
      '${options.app.name} has no launch on ${options.host}: its app.yaml '
      'names ${options.app.launch.map((l) => l.device).join(', ').ifEmpty('no device')}',
    );
  }
  Directory(options.shotsDir).createSync(recursive: true);
  final results = <LaunchResult>[];
  final String kept = keptDirFor(
    options.keepRoot,
    p.join(options.workDir, 'app'),
  );
  final workspace = _Workspace(
    bazel: options.bazel,
    workspace: p.join(kept, 'ws'),
    outputBase: p.join(kept, 'ob'),
  );
  try {
    for (final launch in here) {
      final String? skip = skipReason(launch, options.build);
      if (skip != null) {
        results.add(
          LaunchResult(
            device: launch.device,
            status: LaunchStatus.skipped,
            message: skip,
            knownIssue: _buildFailure(launch, options.build)?.knownIssue,
          ),
        );
        continue;
      }
      results.add(await _launchOne(launch, workspace, options));
    }
  } finally {
    await workspace.shutdown();
  }
  return results;
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}

/// The job summary of the launches of [app] on [host], in Markdown. A
/// skipped launch names the issue of its known failure.
String launchSummary(String app, String host, List<LaunchResult> results) {
  final b = StringBuffer('### Launch of $app on $host\n\n');
  for (final r in results) {
    final String what = switch (r.status) {
      LaunchStatus.started => 'started',
      LaunchStatus.failed => '**failed**',
      LaunchStatus.skipped =>
        r.knownIssue == null
            ? 'skipped: its build failed'
            : 'skipped: known failure ${issueName(r.knownIssue!)}',
    };
    b.writeln('- `${r.device}`: $what. ${_oneLine(r.message)}');
  }
  return b.toString();
}

String _oneLine(String text) => text.replaceAll(RegExp(r'\s+'), ' ').trim();

Future<LaunchResult> _launchOne(
  LaunchTarget launch,
  _Workspace workspace,
  LaunchOptions options,
) async {
  final base = '${options.app.name}-${launch.device}';
  final android = launch.device == 'android_emulator';
  final String scratch = p.join(options.workDir, 'launch', launch.device);
  final String built;
  try {
    if (android && options.androidRuntime == null) {
      throw const RealAppException(
        'launch on the Android emulator needs --android-runtime',
      );
    }
    final String output = await workspace.output(
      launch,
      android ? '.apk' : '.ipa',
    );
    // The machine has no time for it while the simulator boots.
    built = android
        ? output
        : await unpackIpa(
            output,
            p.join(scratch, 'ipa'),
            unzip: options._tool('unzip'),
          );
  } on Object catch (error) {
    return LaunchResult(
      device: launch.device,
      status: LaunchStatus.failed,
      message: 'before the start: $error',
    );
  }
  // The device gets the memory of the Bazel server.
  await workspace.shutdown();
  return await launchOn(
    launch,
    built,
    (name) => android
        ? _Emulator(
            runtime: options.androidRuntime!,
            scratch: scratch,
            logs: p.join(options.shotsDir, name),
          )
        : _Simulator(
            name: 'real-apps-$name',
            xcrun: options._tool('xcrun'),
            answersIn: options.answersIn,
            scratch: scratch,
            logs: p.join(options.shotsDir, name),
          ),
    (name) => p.join(options.shotsDir, '$name.png'),
    base,
  );
}

/// Starts [built] on a new device and watches it. A device that did not
/// answer ([DeviceSilentException]) says nothing about the app: it is removed,
/// and the app is started once more, on another new device. Any other failure
/// is the app's, and stays. [device] makes the device and [picture] the path
/// of the picture for a name: [base], then `<base>-2`.
Future<LaunchResult> launchOn(
  LaunchTarget launch,
  String built,
  LaunchDevice Function(String name) device,
  String Function(String name) picture,
  String base, {
  Future<LaunchResult> Function(LaunchTarget, LaunchDevice, String) watch =
      watchLaunch,
}) async {
  DeviceSilentException? first;
  while (true) {
    final name = first == null ? base : '$base-2';
    final LaunchDevice on = device(name);
    LaunchResult failed(String message) => LaunchResult(
      device: launch.device,
      status: LaunchStatus.failed,
      message: message,
    );
    LaunchResult result;
    var started = false;
    try {
      await on.boot();
      await on.install(built);
      started = true;
      result = await watch(launch, on, picture(name));
    } on DeviceSilentException catch (error) {
      await _quietly(on.collectLogs);
      if (first == null) {
        first = error;
        stderr.writeln('real_apps: $error: once more, on a new device');
        continue;
      }
      result = failed('$error');
    } on Object catch (error) {
      result = failed(started ? '$error' : 'before the start: $error');
    } finally {
      await _quietly(on.dispose);
    }
    return first == null ? result : result.after(first);
  }
}

/// The device, not the app, is at fault: it did not answer in time.
class DeviceSilentException extends RealAppException {
  /// Creates a [DeviceSilentException].
  const DeviceSilentException(super.message);
}

/// A device the app starts on: the Android emulator or the iOS simulator.
abstract class LaunchDevice {
  /// Boots the device.
  Future<void> boot();

  /// Installs the built app: an `.apk`, or on iOS an `.app` directory.
  Future<void> install(String built);

  /// Starts the app [id] and returns the id of its process.
  Future<int> start(String id);

  /// What the report says about the start, or null: a start that did not
  /// answer in time.
  String? get startNote;

  /// The id of the process of the app [id], or null when it does not run.
  Future<int?> pid(String id);

  /// Null when the app [id] is in front (its window has the focus), else
  /// what is.
  Future<String?> foreground(String id);

  /// Whether the app has said anything: a crash before that looks like a
  /// device that never started it.
  bool get spoke;

  /// Null when the device saw the app [id] draw its first Flutter frame,
  /// else what it waits for. A silent simulator still answers this: the app
  /// itself is asked.
  Future<String?> firstFrame(String id);

  /// The screen now.
  Future<Screen> screen();

  /// Saves a picture of the screen as PNG at [path].
  Future<void> picture(String path);

  /// Saves the device's log next to the pictures.
  Future<void> collectLogs();

  /// Stops and removes the device.
  Future<void> dispose();
}

/// What the app [id] still lacks for a first screen, or null: its first frame,
/// then the front. For a [device] that does not answer. The app and the log are
/// asked instead, every [poll] for as long as [patience], as a whole machine
/// that stalls makes a good app slow too.
Future<String?> missing(
  LaunchDevice device,
  String id, {
  Duration patience = simulatorAnswersIn,
  Duration poll = const Duration(seconds: 3),
}) async {
  final clock = Stopwatch()..start();
  while (true) {
    String? lacks = await device.firstFrame(id);
    if (lacks == null) {
      final String? front = await device.foreground(id);
      if (front == null) return null;
      lacks = 'the app is not in front: $front';
    }
    if (clock.elapsed >= patience) return lacks;
    await Future<void>.delayed(poll);
  }
}

/// Runs [step], which only informs or cleans up: whatever it fails with is
/// logged and decides nothing.
Future<void> _quietly(Future<void> Function() step) async {
  try {
    await step();
  } on Object catch (error) {
    stderr.writeln('real_apps: $error');
  }
}

/// Starts the app on [device] and looks at it every [poll], for at most
/// [budget]. The first screen counts when, all at once:
///
/// - the process that started still runs (not a new one after a crash),
/// - the app is in front, not the launcher, a system dialog or another app,
/// - the device saw the app draw its first Flutter frame, so a native
///   launch screen no longer shows,
/// - the screen is not blank, and it is the same as [poll] before (at most
///   [maxChange] of it changed): a splash animation or a page that still
///   loads is waited out,
/// - and [settle] has passed since the start.
///
/// After it, the same process must still run, in front, [after] later.
///
/// A device that is silent at the end is at fault ([DeviceSilentException])
/// only when nothing speaks against the app: the last screen seen was not blank
/// and the app did not end. An app that [LaunchDevice.spoke] is then asked for
/// [patience] what is [missing]. One that did not counts as failed when the
/// device had seen it without a first frame, or not in front, [slow] after its
/// start.
Future<LaunchResult> watchLaunch(
  LaunchTarget launch,
  LaunchDevice device,
  String picture, {
  Duration budget = const Duration(seconds: 150),
  Duration poll = const Duration(seconds: 3),
  Duration settle = const Duration(seconds: 10),
  Duration after = const Duration(seconds: 5),
  Duration gone = const Duration(seconds: 20),
  Duration slow = const Duration(minutes: 1),
  Duration patience = simulatorAnswersIn,
  double maxChange = 0.02,
}) async {
  final clock = Stopwatch()..start();
  final int started = await device.start(launch.id);
  final String? note = device.startNote;
  // A device that is slow to start the app takes nothing from the time of the
  // first screen.
  clock.reset();
  ScreenVerdict? verdict;
  Screen? previous;
  String? waiting;
  String? fatal;
  DeviceSilentException? silent;
  // What the device's last answers say against the app: it ended, or it was
  // late.
  String? ended;
  String? late;
  var ok = false;

  // Whether [silence] is the device's fault, else what the app did.
  Future<String> appFault(DeviceSilentException silence) async {
    var fault = ended;
    if (verdict?.blank ?? false) {
      fault ??= 'the screen is blank ($verdict)';
    }
    fault ??= device.spoke
        ? await missing(device, launch.id, patience: patience, poll: poll)
        : late;
    if (fault == null) {
      try {
        final int? now = await device.pid(launch.id);
        if (now != started) {
          fault = now == null ? 'the app ended' : 'the app started again';
        }
      } on DeviceSilentException {
        // As before.
      }
    }
    if (fault == null) {
      throw DeviceSilentException(
        '$silence; last seen of the app: ${waiting ?? 'its process'}',
      );
    }
    return '$fault; then $silence';
  }

  while (clock.elapsed < budget) {
    silent = null;
    await Future<void>.delayed(poll);
    final int? now;
    try {
      now = await device.pid(launch.id);
    } on DeviceSilentException catch (error) {
      silent = error;
      previous = null;
      continue;
    }
    ended = late = null;
    if (now == null) {
      ended = waiting = 'the app does not run (it ended, or never started)';
      previous = null;
      if (clock.elapsed > gone) break;
      continue;
    }
    if (now != started) {
      fatal = 'the app started again (process $started, then $now)';
      break;
    }
    final String? front = await device.foreground(launch.id);
    if (front != null) {
      waiting = 'the app is not in front: $front';
      if (clock.elapsed >= slow) late = waiting;
      previous = null;
      continue;
    }
    final String? frame = await device.firstFrame(launch.id);
    if (frame != null) {
      waiting = frame;
      if (clock.elapsed >= slow) late = waiting;
      previous = null;
      continue;
    }
    final Screen screen;
    try {
      screen = await device.screen();
    } on FormatException catch (error) {
      waiting = 'screen capture failed: $error';
      previous = null;
      continue;
    } on DeviceSilentException catch (error) {
      silent = error;
      previous = null;
      continue;
    } on RealAppException catch (error) {
      waiting = 'screen capture failed: $error';
      previous = null;
      continue;
    }
    verdict = judgeScreen(screen);
    final before = previous;
    previous = screen;
    if (verdict.blank) {
      waiting = 'the screen is blank ($verdict)';
      continue;
    }
    if (before == null) {
      waiting = 'one picture of the screen so far';
      continue;
    }
    final double change = screenChange(before, screen);
    if (change > maxChange) {
      waiting =
          'the screen still changes (${(change * 100).toStringAsFixed(1)}% '
          'in ${poll.inSeconds}s)';
      continue;
    }
    if (clock.elapsed < settle) {
      waiting = 'settling';
      continue;
    }
    ok = true;
    break;
  }
  if (silent != null) waiting = await appFault(silent);
  final int firstScreen = clock.elapsed.inSeconds;
  if (ok) {
    waiting = 'its first screen';
    await Future<void>.delayed(after);
    try {
      final int? now = await device.pid(launch.id);
      if (now != started) {
        fatal = now == null
            ? 'the app ended after its first screen'
            : 'the app started again after its first screen';
      } else {
        final String? front = await device.foreground(launch.id);
        if (front != null) {
          fatal = 'the app left the front after its first screen: $front';
        }
      }
    } on DeviceSilentException catch (error) {
      fatal = 'after its first screen: ${await appFault(error)}';
    }
    ok = fatal == null;
  }
  await device.picture(picture);
  await _quietly(device.collectLogs);
  return LaunchResult(
    device: launch.device,
    status: ok ? LaunchStatus.started : LaunchStatus.failed,
    message: [
      ?note,
      if (ok)
        'first screen after ${firstScreen}s, in front, stable for '
            '${poll.inSeconds}s, $verdict'
      else
        fatal ?? 'no first screen in ${firstScreen}s: $waiting',
    ].join('; '),
    screenshot: p.basename(picture),
  );
}

/// The staged workspace and the output base the build kept.
class _Workspace {
  _Workspace({
    required this.bazel,
    required this.workspace,
    required this.outputBase,
  });

  final String bazel;
  final String workspace;
  final String outputBase;
  final Map<String, String> _env = buildSanitizedChildEnv(
    Platform.environment,
  );
  var _started = false;

  Future<String> _bazel(List<String> args) async {
    if (!Directory(workspace).existsSync()) {
      throw RealAppException(
        'no kept workspace at $workspace: run the build with E2E_KEEP_ROOT '
        'set to the same --keep',
      );
    }
    _started = true;
    final ProcessResult r = await Process.run(
      bazel,
      ['--output_base=$outputBase', ...args],
      workingDirectory: workspace,
      environment: _env,
      includeParentEnvironment: false,
    );
    stderr.write(r.stderr);
    if (r.exitCode != 0) {
      throw RealAppException(
        'bazel ${args.join(' ')} failed with exit code ${r.exitCode}',
      );
    }
    return r.stdout as String;
  }

  /// Builds [launch]'s target (from the cache, after the build) and returns
  /// its one output that ends in [extension].
  Future<String> output(LaunchTarget launch, String extension) async {
    final String execroot = (await _bazel(['info', 'execution_root'])).trim();
    await _bazel(['build', ...launch.flags, launch.target]);
    final List<String> files = const LineSplitter()
        .convert(
          await _bazel([
            'cquery',
            ...launch.flags,
            launch.target,
            '--output=files',
          ]),
        )
        .where((f) => f.endsWith(extension))
        .toList();
    if (files.length != 1) {
      throw RealAppException(
        '${launch.target} has ${files.length} outputs ending in $extension',
      );
    }
    return p.join(execroot, files.single);
  }

  Future<void> shutdown() async {
    if (!_started) return;
    _started = false;
    await Process.run(
      bazel,
      ['--output_base=$outputBase', 'shutdown'],
      workingDirectory: workspace,
      environment: _env,
      includeParentEnvironment: false,
    );
  }
}

/// What [runCommand] returns: the exit code (-1 after a timeout), standard
/// output and standard error.
typedef CommandResult = ({int code, Uint8List out, String err});

/// Runs [executable] and returns its result; a run that takes longer than
/// [timeout] is killed and fails. Without [environment] it gets this
/// process's.
Future<CommandResult> runCommand(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
  Duration timeout = const Duration(seconds: 60),
  String? workingDirectory,
}) async {
  final Process process = await Process.start(
    executable,
    args,
    environment: environment ?? Platform.environment,
    includeParentEnvironment: false,
    workingDirectory: workingDirectory,
  );
  final out = BytesBuilder(copy: false);
  final err = BytesBuilder(copy: false);
  final StreamSubscription<List<int>> outRead = process.stdout.listen(out.add);
  final StreamSubscription<List<int>> errRead = process.stderr.listen(err.add);
  final Future<void> read = Future.wait([
    outRead.asFuture<void>(),
    errRead.asFuture<void>(),
  ]);
  final int code = await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -1;
    },
  );
  if (code == -1) {
    // What it started can keep the pipes open, and an open pipe this program.
    await outRead.cancel();
    await errRead.cancel();
  } else {
    await read;
  }
  return (
    code: code,
    out: out.takeBytes(),
    err: utf8.decode(err.takeBytes(), allowMalformed: true),
  );
}

Future<String> _checked(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final CommandResult r = await runCommand(
    executable,
    args,
    environment: environment,
    timeout: timeout,
  );
  if (r.code != 0) {
    throw RealAppException(
      '${p.basename(executable)} ${args.join(' ')} failed '
      '(${r.code == -1 ? 'timed out after ${timeout.inSeconds}s' : 'exit ${r.code}'})'
      ': ${r.err.trim()}',
    );
  }
  return utf8.decode(r.out, allowMalformed: true);
}

/// The pinned headless Android emulator of `flutter_integration_test`
/// (`flutter_integration_test_android.dart`: the same AVD, x86_64 API 35
/// `aosp_atd`, with KVM), booted in a scratch home of its own.
class _Emulator implements LaunchDevice {
  _Emulator({required this.runtime, required this.scratch, required this.logs});

  @override
  String? get startNote => null;

  @override
  bool get spoke => true;

  final String runtime;
  final String scratch;
  final String logs;
  late final Map<String, String> _env;
  late final String _serial;
  Process? _emulator;
  int? _exit;

  String get _sdk => p.join(runtime, 'sdk');
  String get _adb => p.join(_sdk, 'platform-tools', 'adb');

  Future<String> _shell(List<String> args, {Duration? timeout}) => _checked(
    _adb,
    ['-s', _serial, ...args],
    environment: _env,
    timeout: timeout ?? const Duration(seconds: 60),
  );

  @override
  Future<void> boot() async {
    try {
      File('/dev/kvm').openSync(mode: FileMode.append).closeSync();
    } on FileSystemException catch (error) {
      throw RealAppException(
        '/dev/kvm is not writable (${error.osError?.message}): the emulator '
        'needs KVM',
      );
    }
    final String avdHome = p.join(scratch, '.android', 'avd');
    final String avd = p.join(avdHome, 'test.avd');
    Directory(avd).createSync(recursive: true);
    for (final d in ['.config', '.cache', 'xdg-runtime']) {
      Directory(p.join(scratch, d)).createSync(recursive: true);
    }
    File(p.join(avdHome, 'test.ini')).writeAsStringSync(
      'avd.ini.encoding=UTF-8\npath=$avd\npath.rel=avd/test.avd\n'
      'target=android-35\n',
    );
    File(p.join(avd, 'config.ini')).writeAsStringSync(launcherAvdConfig);
    final int adbServer = await _freePort();
    final int console = await _freeConsolePort();
    _serial = 'emulator-$console';
    _env = {
      'PATH': '$_sdk/platform-tools:$_sdk/emulator:/usr/bin:/bin',
      'LD_LIBRARY_PATH': [
        '$_sdk/emulator/lib64',
        '$_sdk/emulator/lib64/gles_swiftshader',
        '$runtime/sysroot/usr/lib/x86_64-linux-gnu',
        '$runtime/sysroot/lib/x86_64-linux-gnu',
      ].join(':'),
      'HOME': scratch,
      'TMPDIR': scratch,
      'ANDROID_SDK_ROOT': _sdk,
      'ANDROID_HOME': _sdk,
      'ANDROID_AVD_HOME': avdHome,
      'ANDROID_EMULATOR_HOME': p.join(scratch, '.android'),
      'ANDROID_USER_HOME': p.join(scratch, '.android'),
      'ANDROID_ADB_SERVER_PORT': '$adbServer',
      'ADB_VENDOR_KEYS': p.join(scratch, '.android'),
      'XDG_CONFIG_HOME': p.join(scratch, '.config'),
      'XDG_CACHE_HOME': p.join(scratch, '.cache'),
      'XDG_RUNTIME_DIR': p.join(scratch, 'xdg-runtime'),
    };
    await _checked(_adb, ['start-server'], environment: _env);
    Directory(p.dirname(logs)).createSync(recursive: true);
    final IOSink log = File('$logs.emulator.txt').openWrite();
    final Process emulator = await Process.start(
      p.join(_sdk, 'emulator', 'emulator'),
      [
        '-avd', 'test', '-no-window', '-no-audio', '-no-boot-anim', //
        '-cores', '2', '-no-snapshot', '-no-snapshot-save', //
        '-no-snapshot-load', '-wipe-data', //
        '-gpu', 'swiftshader_indirect', '-accel', 'on', //
        '-ports', '$console,${console + 1}', '-no-metrics',
      ],
      workingDirectory: scratch,
      environment: _env,
      includeParentEnvironment: false,
    );
    _emulator = emulator;
    unawaited(emulator.stdout.pipe(log));
    unawaited(emulator.stderr.drain<void>());
    unawaited(emulator.exitCode.then((c) => _exit = c));
    final boot = Stopwatch()..start();
    while (boot.elapsed < const Duration(minutes: 10)) {
      if (_exit != null) {
        throw RealAppException(
          'the emulator ended with exit code $_exit while it booted (see '
          '${p.basename(logs)}.emulator.txt)',
        );
      }
      final CommandResult r = await runCommand(
        _adb,
        ['-s', _serial, 'shell', 'getprop', 'sys.boot_completed'],
        environment: _env,
        timeout: const Duration(seconds: 10),
      );
      if (r.code == 0 && utf8.decode(r.out).trim() == '1') return;
      await Future<void>.delayed(const Duration(seconds: 2));
    }
    throw const RealAppException('the emulator did not boot in 10 minutes');
  }

  @override
  Future<void> install(String built) async {
    await _shell(['install', '-r', built], timeout: const Duration(minutes: 5));
  }

  @override
  Future<int> start(String id) async {
    final String resolved = await _shell([
      'shell',
      'cmd',
      'package',
      'resolve-activity',
      '--brief',
      '-c',
      'android.intent.category.LAUNCHER',
      id,
    ]);
    final String component = const LineSplitter()
        .convert(resolved)
        .map((l) => l.trim())
        .lastWhere(
          (l) => l.startsWith('$id/'),
          orElse: () => throw RealAppException(
            '$id has no launcher activity: $resolved',
          ),
        );
    final String started = await _shell([
      'shell',
      'am',
      'start',
      '-W',
      '-n',
      component,
    ], timeout: const Duration(minutes: 2));
    if (!started.contains('Status: ok')) {
      throw RealAppException('am start did not start $component: $started');
    }
    for (var i = 0; i < 10; i++) {
      final int? found = await pid(id);
      if (found != null) return found;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw RealAppException('$id has no process after am start');
  }

  @override
  Future<int?> pid(String id) async {
    final CommandResult r = await runCommand(
      _adb,
      ['-s', _serial, 'shell', 'pidof', id],
      environment: _env,
    );
    if (r.code != 0) return null;
    final List<String> pids = utf8.decode(r.out).trim().split(RegExp(r'\s+'));
    return pids.length == 1 ? int.tryParse(pids.single) : null;
  }

  @override
  Future<String?> foreground(String id) async {
    final String activities = await _shell([
      'shell',
      'dumpsys',
      'activity',
      'activities',
    ]);
    String windows = await _shell(['shell', 'dumpsys', 'window', 'displays']);
    if (!windows.contains('mCurrentFocus=')) {
      windows = await _shell(['shell', 'dumpsys', 'window', 'windows']);
    }
    return androidForeground(activities, windows, id);
  }

  /// `FlutterActivity` holds back the first draw of its window until Flutter
  /// has drawn its first frame (`delayFirstAndroidViewDraw`, with the
  /// default render mode `surface`), so the system's "Displayed" line comes
  /// after it. The SurfaceView shows that Flutter draws into the window.
  @override
  Future<String?> firstFrame(String id) async {
    final String log = await _shell([
      'logcat',
      '-d',
      '-s',
      'ActivityTaskManager:I',
    ]);
    if (!log.contains('Displayed $id/')) {
      return 'the system has not displayed the app (no "Displayed $id/" in '
          'the log)';
    }
    final String layers = await _shell([
      'shell',
      'dumpsys',
      'SurfaceFlinger',
      '--list',
    ]);
    return const LineSplitter()
            .convert(layers)
            .any((l) => l.contains('SurfaceView') && l.contains(id))
        ? null
        : 'the app has no SurfaceView (Flutter has not attached)';
  }

  @override
  Future<Screen> screen() async {
    final CommandResult r = await runCommand(
      _adb,
      ['-s', _serial, 'exec-out', 'screencap'],
      environment: _env,
    );
    if (r.code != 0) throw RealAppException('screencap failed: ${r.err}');
    return decodeAndroidScreencap(r.out);
  }

  @override
  Future<void> picture(String path) async {
    final CommandResult r = await runCommand(
      _adb,
      ['-s', _serial, 'exec-out', 'screencap', '-p'],
      environment: _env,
    );
    if (r.code == 0) File(path).writeAsBytesSync(r.out);
  }

  @override
  Future<void> collectLogs() async {
    final CommandResult r = await runCommand(
      _adb,
      ['-s', _serial, 'logcat', '-d', '-t', '5000'],
      environment: _env,
    );
    File('$logs.logcat.txt').writeAsBytesSync(r.out);
  }

  @override
  Future<void> dispose() async {
    await runCommand(_adb, ['-s', _serial, 'emu', 'kill'], environment: _env);
    final Process? emulator = _emulator;
    if (emulator != null) {
      await emulator.exitCode.timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          emulator.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
    }
    await runCommand(_adb, ['kill-server'], environment: _env);
  }

  static Future<int> _freePort() async {
    final ServerSocket s = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = s.port;
    await s.close();
    return port;
  }

  /// An even console port of adb's emulator range (5554 to 5680) that is
  /// free, with the adb port after it.
  static Future<int> _freeConsolePort() async {
    for (var port = 5554; port < 5680; port += 2) {
      try {
        final ServerSocket a = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        final ServerSocket b = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          port + 1,
        );
        await a.close();
        await b.close();
        return port;
      } on SocketException {
        continue;
      }
    }
    throw const RealAppException('no free emulator port in 5554..5680');
  }
}

/// The AVD of `buildAndroidAvdConfigContent` in
/// `flutter/private/tools/flutter_integration_test_android.dart`, word for
/// word (`real_apps_test` compares them).
const String launcherAvdConfig =
    'AvdId=test\n'
    'PlayStore.enabled=false\n'
    'abi.type=x86_64\n'
    'avd.ini.displayname=test\n'
    'avd.ini.encoding=UTF-8\n'
    'disk.dataPartition.size=4096M\n'
    'fastboot.chosenSnapshotFile=\n'
    'fastboot.forceChosenSnapshotBoot=no\n'
    'fastboot.forceColdBoot=yes\n'
    'fastboot.forceFastBoot=no\n'
    'hw.accelerometer=yes\n'
    'hw.arc=false\n'
    'hw.audioInput=no\n'
    'hw.audioOutput=no\n'
    'hw.battery=yes\n'
    'hw.camera.back=none\n'
    'hw.camera.front=none\n'
    'hw.cpu.arch=x86_64\n'
    'hw.cpu.ncore=4\n'
    'hw.dPad=no\n'
    'hw.gps=no\n'
    'hw.gpu.enabled=yes\n'
    'hw.gpu.mode=swiftshader_indirect\n'
    'hw.initialOrientation=Portrait\n'
    'hw.keyboard=yes\n'
    'hw.lcd.density=160\n'
    'hw.lcd.height=800\n'
    'hw.lcd.width=480\n'
    'hw.mainKeys=no\n'
    'hw.ramSize=2048\n'
    'hw.sdCard=no\n'
    'hw.sensors.orientation=yes\n'
    'hw.sensors.proximity=yes\n'
    'hw.trackBall=no\n'
    'image.sysdir.1=system-images/android-35/aosp_atd/x86_64/\n'
    'runtime.network.latency=none\n'
    'runtime.network.speed=full\n'
    'showDeviceFrame=no\n'
    'tag.display=AOSP ATD\n'
    'tag.id=aosp_atd\n'
    'vm.heapSize=256\n';

/// How long the simulator may take to answer a command. In launches that went
/// well on a hosted Mac (3 cores, 7 GB, both full after the boot) answers took
/// up to 71 seconds, and `bootstatus` up to 139 (#1616).
///
/// At worst a device takes 43 minutes: list, create and boot 6, bootstatus 5,
/// install 5, log stream, launch and pid 6, the watch 15 (its budget 2.5, the
/// commands after it 8, the questions to the app 4), picture and machine 2,
/// shutdown and delete 4. Two take 86, after a build of 20 to 30, in a job of
/// 150 (real-apps.yaml).
const simulatorAnswersIn = Duration(minutes: 2);

/// Runs `xcrun simctl [args]`. No answer in [timeout] is the simulator's
/// fault, an error is not. A slow answer is noted in the job's log.
Future<String> simctl(
  List<String> args, {
  String xcrun = 'xcrun',
  Duration timeout = simulatorAnswersIn,
}) async {
  final clock = Stopwatch()..start();
  final CommandResult r = await runCommand(xcrun, [
    'simctl',
    ...args,
  ], timeout: timeout);
  final command = '`simctl ${args.join(' ')}`';
  if (r.code == -1) {
    throw DeviceSilentException(
      'the simulator did not answer $command in ${timeout.inSeconds}s',
    );
  }
  if (clock.elapsed > const Duration(seconds: 10)) {
    stderr.writeln(
      'real_apps: $command answered after ${clock.elapsed.inSeconds}s',
    );
  }
  if (r.code != 0) {
    throw RealAppException('$command failed (exit ${r.code}): ${r.err.trim()}');
  }
  return utf8.decode(r.out, allowMalformed: true);
}

/// A simulator of its own on the newest iOS runtime, created for the launch
/// and deleted after it.
class _Simulator implements LaunchDevice {
  _Simulator({
    required this.name,
    required this.xcrun,
    required this.answersIn,
    required this.scratch,
    required this.logs,
  });

  final String name;
  final String xcrun;
  final Duration answersIn;
  final String scratch;
  final String logs;
  String? _udid;
  Process? _logStream;
  SimulatorLog? _log;

  String get _id => _udid!;

  @override
  String? startNote;

  @override
  bool get spoke => _log?.vmService != null;

  Future<String> _simctl(List<String> args, {Duration? timeout}) =>
      simctl(args, xcrun: xcrun, timeout: timeout ?? answersIn);

  @override
  Future<void> boot() async {
    final SimulatorChoice choice = pickSimulator(
      jsonDecode(await _simctl(['list', '-j', 'runtimes'])),
    );
    _udid = (await _simctl([
      'create',
      name,
      choice.deviceType,
      choice.runtime,
    ])).trim();
    stderr.writeln('real_apps: simulator $name ($_udid): $choice');
    await _simctl(['boot', _id]);
    await _simctl([
      'bootstatus',
      _id,
      '-b',
    ], timeout: const Duration(minutes: 5));
  }

  @override
  Future<void> install(String built) async {
    await _simctl(['install', _id, built], timeout: const Duration(minutes: 5));
  }

  /// Streams the simulator's log from before the start: the app's lines
  /// (its Dart VM service) and RunningBoard's role of each app, which says
  /// which app is in front.
  @override
  Future<int> start(String id) async {
    final Process stream = await Process.start(
      xcrun,
      [
        'simctl',
        'spawn',
        _id,
        'log',
        'stream',
        '--style',
        'compact',
        '--predicate',
        _logPredicate,
      ],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    _logStream = stream;
    final log = SimulatorLog(stream.stdout, stream.stderr, '$logs.log.txt');
    _log = log;
    // `log stream` prints its filter first: from then on it sees every line.
    await log.started.timeout(
      answersIn,
      onTimeout: () => throw DeviceSilentException(
        'the log stream of the simulator did not start in '
        '${answersIn.inSeconds}s',
      ),
    );
    final ({int pid, String? note}) app = await startSimulatorApp(
      id,
      launch: () => _simctl(['launch', _id, id]),
      pid: () => pid(id),
      ran: () => spoke,
      missing: () => missing(this, id, patience: answersIn),
    );
    startNote = app.note;
    return app.pid;
  }

  @override
  Future<int?> pid(String id) async {
    final String list = await _simctl(['spawn', _id, 'launchctl', 'list']);
    // `PID Status Label`; the app's label is UIKitApplication:<id>[...].
    for (final String l in const LineSplitter().convert(list)) {
      final List<String> f = l.trim().split(RegExp(r'\s+'));
      if (f.length >= 3 && f[2].startsWith('UIKitApplication:$id[')) {
        return int.tryParse(f[0]);
      }
    }
    return null;
  }

  @override
  Future<String?> foreground(String id) async {
    final String? role = _log?.roles[id];
    final String? front = _log?.front;
    if (role == focalRole && front == id) return null;
    return 'RunningBoard gives it the role ${role ?? 'none yet'}'
        '${front != null && front != id ? '; in front: $front' : ''}';
  }

  /// A debug Flutter app serves its Dart VM service; the Flutter binding's
  /// service extension `didSendFirstFrameRasterizedEvent` says whether the
  /// first frame was drawn.
  @override
  Future<String?> firstFrame(String id) async {
    final Uri? service = _log?.vmService;
    if (service == null) {
      return 'the app has not said where its Dart VM service is';
    }
    try {
      final Object? vm = await _vmGet(service, 'getVM', const {});
      final List<String> isolates = [
        for (final Object? i
            in (vm is Map ? vm['isolates'] : null) as List? ?? const [])
          if (i is Map && i['id'] is String) i['id']! as String,
      ];
      for (final isolate in isolates) {
        final Object? r = await _vmGet(
          service,
          'ext.flutter.didSendFirstFrameRasterizedEvent',
          {'isolateId': isolate},
        );
        if (r is Map && r['enabled'] == 'true') return null;
      }
      return 'the app has not drawn its first frame (Dart VM service)';
    } on Object catch (error) {
      return 'the Dart VM service did not answer: $error';
    }
  }

  /// Calls [method] of the VM service at [service] over HTTP and returns its
  /// result, or null after an error.
  static Future<Object?> _vmGet(
    Uri service,
    String method,
    Map<String, String> params,
  ) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final Uri uri = service
          .resolve(method)
          .replace(queryParameters: params.isEmpty ? null : params);
      final HttpClientRequest request = await client.getUrl(uri);
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final String body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      final Object? json = jsonDecode(body);
      return json is Map ? json['result'] : null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<Screen> screen() async {
    final String path = p.join(scratch, 'screen.bmp');
    await _simctl(['io', _id, 'screenshot', '--type=bmp', path]);
    return decodeBmp(File(path).readAsBytesSync());
  }

  @override
  Future<void> picture(String path) async {
    await runCommand(xcrun, [
      'simctl',
      'io',
      _id,
      'screenshot',
      '--type=png',
      path,
    ]);
  }

  @override
  Future<void> collectLogs() async {
    final String state = await machineState();
    File('$logs.machine.txt')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(state);
  }

  @override
  Future<void> dispose() async {
    _logStream?.kill(ProcessSignal.sigkill);
    await _quietly(() async => await _log?.close());
    if (_udid == null) return;
    for (final command in ['shutdown', 'delete']) {
      await _quietly(() => _simctl([command, _id]));
    }
  }
}

/// The load and the memory of the machine and its busiest processes. It only
/// informs: a program that does not start leaves its error here.
Future<String> machineState() async {
  final state = StringBuffer();
  for (final command in const [
    ['uptime'],
    ['sysctl', 'vm.swapusage'],
    ['vm_stat'],
    ['ps', '-Aro', 'pcpu,rss,etime,comm'],
  ]) {
    try {
      final CommandResult r = await runCommand(
        command.first,
        command.sublist(1),
        timeout: const Duration(seconds: 15),
      );
      state.writeAll(
        const LineSplitter()
            .convert(utf8.decode(r.out, allowMalformed: true))
            .take(25),
        '\n',
      );
    } on ProcessException catch (error) {
      state.write(error);
    }
    state.write('\n\n');
  }
  return '$state';
}

/// Unpacks the `.ipa` at [built] into [dir] and returns the `.app` directory
/// inside `Payload/`.
Future<String> unpackIpa(
  String built,
  String dir, {
  String unzip = 'unzip',
  Future<String> Function(
        String executable,
        List<String> args, {
        Duration timeout,
      })
      run =
      _checked,
}) async {
  final target = Directory(dir);
  if (target.existsSync()) target.deleteSync(recursive: true);
  target.createSync(recursive: true);
  await run(
    unzip,
    ['-q', built, '-d', target.path],
    timeout: const Duration(minutes: 5),
  );
  final List<Directory> apps = Directory(p.join(target.path, 'Payload'))
      .listSync()
      .whereType<Directory>()
      .where((d) => d.path.endsWith('.app'))
      .toList();
  if (apps.length != 1) {
    throw RealAppException('$built holds ${apps.length} apps in Payload/');
  }
  return apps.single.path;
}

/// Starts the app [id] in the simulator. [launch] is `simctl launch`: its
/// output. When it does not answer in time, an app that runs ([pid]) is taken
/// as started, with a `note` for the report. One that already [ran] and ended
/// failed: a crash stays a failure, and so does one that [ran] and for which
/// something is [missing]. Else the simulator is at fault.
Future<({int pid, String? note})> startSimulatorApp(
  String id, {
  required Future<String> Function() launch,
  required Future<int?> Function() pid,
  required bool Function() ran,
  required Future<String?> Function() missing,
}) async {
  final String out;
  try {
    out = await launch();
  } on DeviceSilentException catch (silent) {
    final int? running;
    try {
      running = await pid();
    } on DeviceSilentException catch (error) {
      if (!ran()) {
        throw DeviceSilentException('$silent; $error; the app said nothing');
      }
      final String? lacks = await missing();
      if (lacks != null) throw RealAppException('$lacks; $silent; $error');
      throw DeviceSilentException('$silent; $error; the app had drawn');
    }
    if (running != null) {
      return (pid: running, note: '$silent, but the app runs');
    }
    if (!ran()) rethrow;
    throw RealAppException('$silent, and the app ran and ended');
  }
  final RegExpMatch? m = RegExp(
    '^${RegExp.escape(id)}: (\\d+)\$',
    multiLine: true,
  ).firstMatch(out);
  if (m == null) {
    throw RealAppException('simctl launch gave no process: $out');
  }
  return (pid: int.parse(m.group(1)!), note: null);
}

/// The log stream of a simulator: what it says about the app, and the app's
/// lines in a file.
class SimulatorLog {
  /// Reads [stream] into the file at [path], and [errors] into nothing.
  SimulatorLog(
    Stream<List<int>> stream,
    Stream<List<int>> errors,
    String path,
  ) : _file = (File(path)..parent.createSync(recursive: true)).openWrite() {
    _reading = stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_read);
    _errors = errors.listen((_) {});
  }

  final IOSink _file;
  late final StreamSubscription<String> _reading;
  late final StreamSubscription<List<int>> _errors;
  final _started = Completer<void>();

  /// RunningBoard's last role of each app.
  final Map<String, String> roles = {};

  /// The app that was last in front.
  String? front;

  /// The app's Dart VM service.
  Uri? vmService;

  /// Completes with the first line.
  Future<void> get started => _started.future;

  void _read(String line) {
    if (!_started.isCompleted) _started.complete();
    final ({String app, String role})? role = runningBoardRole(line);
    if (role != null) {
      roles[role.app] = role.role;
      if (role.role == focalRole) front = role.app;
      return;
    }
    _file.writeln(line);
    vmService ??= vmServiceUri(line);
  }

  /// Stops to read, then closes the file: a line that came after it was closed
  /// ended the tool with "StreamSink is closed" (#1616). What the stream left
  /// running then holds no pipe that keeps the tool alive.
  Future<void> close() async {
    await _reading.cancel();
    await _errors.cancel();
    await _file.close();
  }
}

/// What the simulator's log stream keeps: the app's lines (its Dart VM
/// service) and RunningBoard's role of each app.
const String _logPredicate =
    'eventMessage contains "Dart VM service" OR '
    'eventMessage contains[c] "flutter" OR '
    '(process == "runningboardd" AND '
    'eventMessage BEGINSWITH "Calculated state for app<")';

/// RunningBoard's role of the app in front, which the user works with.
const String focalRole = 'UserInteractiveFocal';

/// The app and its role in a line of RunningBoard, else null. The line
/// reads, for example,
/// `Calculated state for app<com.example((null))>: running-active`
/// followed by `(role: UserInteractiveFocal)`.
({String app, String role})? runningBoardRole(String line) {
  final RegExpMatch? m = RegExp(
    r'Calculated state for app<([^\s(<>]+)\(.*?\(role: (\w+)\)',
  ).firstMatch(line);
  return m == null ? null : (app: m.group(1)!, role: m.group(2)!);
}

/// The address in `The Dart VM service is listening on http://...`, with a
/// trailing `/`, else null.
Uri? vmServiceUri(String line) {
  final RegExpMatch? m = RegExp(
    r'Dart VM service is listening on (https?://\S+)',
  ).firstMatch(line);
  if (m == null) return null;
  final String url = m.group(1)!;
  return Uri.tryParse(url.endsWith('/') ? url : '$url/');
}

/// Null when the app [id] is in front on Android, else what is: the top
/// resumed activity in [activities] (`dumpsys activity activities`) and the
/// window with the focus in [windows] (`dumpsys window displays`, falling back
/// to `dumpsys window windows`) must both be the app's. A system dialog over
/// the app takes the focus.
String? androidForeground(String activities, String windows, String id) {
  String? find(String text, RegExp line) {
    for (final String l in const LineSplitter().convert(text)) {
      final RegExpMatch? m = line.firstMatch(l);
      if (m != null) return m.group(1)!.trim();
    }
    return null;
  }

  final String? resumed = find(
    activities,
    RegExp(
      r'^\s*(?:topResumedActivity|mResumedActivity|ResumedActivity)[=:]\s*(.*)$',
    ),
  );
  final String? focus = find(windows, RegExp(r'^\s*mCurrentFocus=(.*)$'));
  bool app(String? s) => s != null && s.contains(' $id/');
  if (app(resumed) && app(focus)) return null;
  return 'resumed activity: ${resumed ?? 'none'}; focus: ${focus ?? 'none'}';
}

/// The runtime and the device type of a simulator.
typedef SimulatorChoice = ({
  String runtime,
  String runtimeName,
  String deviceType,
  String deviceName,
});

/// Picks from `xcrun simctl list -j runtimes` the newest available iOS
/// runtime (of two with the same version, the one for more iPhones: a runtime
/// can be for one device only) and on it the iPhone with the highest number
/// and no suffix (`iPhone 17`), else its first iPhone.
SimulatorChoice pickSimulator(Object? listing) {
  List<Map<String, Object?>> phonesOf(Map<String, Object?> runtime) => [
    for (final Object? t in (runtime['supportedDeviceTypes'] as List?) ?? [])
      if (t is Map<String, Object?> && t['productFamily'] == 'iPhone') t,
  ];
  final Object? all = listing is Map ? listing['runtimes'] : null;
  final List<Map<String, Object?>> runtimes = [
    for (final Object? r in all is List ? all : const [])
      if (r is Map<String, Object?> &&
          r['platform'] == 'iOS' &&
          r['isAvailable'] == true &&
          phonesOf(r).isNotEmpty)
        r,
  ];
  if (runtimes.isEmpty) {
    throw const RealAppException(
      'no available iOS simulator runtime has an iPhone',
    );
  }
  runtimes.sort((a, b) {
    final int c = _compareVersions(
      a['version']! as String,
      b['version']! as String,
    );
    return c != 0 ? c : phonesOf(a).length.compareTo(phonesOf(b).length);
  });
  final Map<String, Object?> runtime = runtimes.last;
  final List<Map<String, Object?>> phones = phonesOf(runtime);
  final plain = RegExp(r'^iPhone (\d+)$');
  Map<String, Object?> phone = phones.first;
  var best = -1;
  for (final t in phones) {
    final RegExpMatch? m = plain.firstMatch(t['name']! as String);
    if (m != null && int.parse(m.group(1)!) > best) {
      best = int.parse(m.group(1)!);
      phone = t;
    }
  }
  return (
    runtime: runtime['identifier']! as String,
    runtimeName: (runtime['name'] ?? runtime['identifier'])! as String,
    deviceType: phone['identifier']! as String,
    deviceName: phone['name']! as String,
  );
}

/// Compares versions like `18.2` and `26.10` part by part, as numbers.
int _compareVersions(String a, String b) {
  final List<int> x = a.split('.').map(int.parse).toList();
  final List<int> y = b.split('.').map(int.parse).toList();
  for (var i = 0; i < x.length || i < y.length; i++) {
    final int c = (i < x.length ? x[i] : 0).compareTo(i < y.length ? y[i] : 0);
    if (c != 0) return c;
  }
  return 0;
}

/// Writes the launch report: `[LaunchResult.toJson]` of each launch.
void writeLaunchReport(String path, List<LaunchResult> results) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert([for (final r in results) r.toJson()])}\n',
    );
}

/// Reads the report of a build (`real_apps <app> --report=<path>`).
BuildResult readBuildReport(String path) => BuildResult.fromJson(
  jsonDecode(File(path).readAsStringSync())! as Map<String, Object?>,
);
