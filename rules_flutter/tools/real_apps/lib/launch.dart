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

  /// The report file's JSON.
  Map<String, Object?> toJson() => {
    'device': device,
    'status': status.name,
    'message': message,
    'screenshot': ?screenshot,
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
}

/// Why a launch is skipped: the command that builds its app failed in
/// [build]. Null when it did not, or no command builds it.
String? skipReason(LaunchTarget launch, BuildResult? build) {
  final String? command = launch.builtBy;
  if (command == null || build == null) return null;
  for (final StepFailure failure in build.failures) {
    if (failure.command != command) continue;
    final String? known = failure.knownIssue;
    return known == null
        ? 'not built: "$command" failed (see the build)'
        : 'not built: "$command" failed as known ($known)';
  }
  return null;
}

/// Starts the app on each device of its `launch` entries that runs on the
/// host, one after the other.
Future<List<LaunchResult>> launchRealApp(LaunchOptions options) async {
  Directory(options.shotsDir).createSync(recursive: true);
  final results = <LaunchResult>[];
  final List<LaunchTarget> here = [
    for (final LaunchTarget l in options.app.launch)
      if (l.host == options.host) l,
  ];
  if (here.isEmpty) return results;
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

Future<LaunchResult> _launchOne(
  LaunchTarget launch,
  _Workspace workspace,
  LaunchOptions options,
) async {
  final base = '${options.app.name}-${launch.device}';
  _Device? device;
  try {
    final extension = launch.device == 'android_emulator' ? '.apk' : '.ipa';
    final String built = await workspace.output(launch, extension);
    device = launch.device == 'android_emulator'
        ? _Emulator(
            runtime:
                options.androidRuntime ??
                (throw const RealAppException(
                  'launch on the Android emulator needs --android-runtime',
                )),
            scratch: p.join(options.workDir, 'launch', launch.device),
            logs: p.join(options.shotsDir, base),
          )
        : _Simulator(
            name: 'real-apps-$base',
            scratch: p.join(options.workDir, 'launch', launch.device),
            logs: p.join(options.shotsDir, base),
          );
    await device.boot();
    await device.install(built);
  } on Object catch (error) {
    await device?.dispose();
    return LaunchResult(
      device: launch.device,
      status: LaunchStatus.failed,
      message: 'before the start: $error',
    );
  }
  try {
    return await _watch(launch, device, p.join(options.shotsDir, '$base.png'));
  } on Object catch (error) {
    return LaunchResult(
      device: launch.device,
      status: LaunchStatus.failed,
      message: '$error',
    );
  } finally {
    await device.dispose();
  }
}

/// Starts the app and looks at its screen every few seconds, for at most
/// [budget]: the first screen counts once the app runs, it is not blank, at
/// least [settle] after the start, and the device's own sign of a drawn app
/// is there. The app must still run [after] later.
Future<LaunchResult> _watch(
  LaunchTarget launch,
  _Device device,
  String picture, {
  Duration budget = const Duration(seconds: 150),
  Duration settle = const Duration(seconds: 10),
  Duration after = const Duration(seconds: 5),
}) async {
  final clock = Stopwatch()..start();
  await device.start(launch.id);
  ScreenVerdict? verdict;
  String? waiting;
  var ok = false;
  while (clock.elapsed < budget) {
    await Future<void>.delayed(const Duration(seconds: 3));
    if (!await device.running(launch.id)) {
      waiting = 'the app does not run (it ended, or never started)';
      if (clock.elapsed > const Duration(seconds: 20)) {
        break;
      }
      continue;
    }
    verdict = judgeScreen(await device.screen());
    final String? sign = await device.drawn(launch.id);
    if (verdict.blank) {
      waiting = 'the screen is blank ($verdict)';
    } else if (sign != null) {
      waiting = sign;
    } else if (clock.elapsed < settle) {
      waiting = 'settling';
    } else {
      ok = true;
      break;
    }
  }
  if (ok) {
    await Future<void>.delayed(after);
    if (!await device.running(launch.id)) {
      ok = false;
      waiting = 'the app ended after its first screen';
    }
  }
  await device.picture(picture);
  await device.collectLogs();
  final int seconds = clock.elapsed.inSeconds;
  return LaunchResult(
    device: launch.device,
    status: ok ? LaunchStatus.started : LaunchStatus.failed,
    message: ok
        ? 'first screen after ${seconds}s, $verdict'
        : 'no first screen in ${seconds}s: $waiting',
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
    await Process.run(
      bazel,
      ['--output_base=$outputBase', 'shutdown'],
      workingDirectory: workspace,
      environment: _env,
      includeParentEnvironment: false,
    );
  }
}

/// A device the app starts on.
abstract class _Device {
  Future<void> boot();
  Future<void> install(String built);
  Future<void> start(String id);
  Future<bool> running(String id);

  /// Null when the device sees that the app has drawn, else what it waits
  /// for.
  Future<String?> drawn(String id);
  Future<Screen> screen();
  Future<void> picture(String path);
  Future<void> collectLogs();
  Future<void> dispose();
}

/// What [_run] returns: the exit code (-1 after a timeout), standard output
/// and standard error.
typedef _Ran = ({int code, Uint8List out, String err});

/// Runs [executable] and returns its result; a run that takes longer than
/// [timeout] is killed and fails. Without [environment] it gets this
/// process's.
Future<_Ran> _run(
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
  final Future<Uint8List> out = process.stdout
      .fold<BytesBuilder>(BytesBuilder(copy: false), (b, d) => b..add(d))
      .then((b) => b.takeBytes());
  final Future<String> err = process.stderr.transform(utf8.decoder).join();
  final int code = await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      process.kill(ProcessSignal.sigkill);
      return -1;
    },
  );
  return (code: code, out: await out, err: await err);
}

Future<String> _checked(
  String executable,
  List<String> args, {
  Map<String, String>? environment,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final _Ran r = await _run(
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
class _Emulator implements _Device {
  _Emulator({required this.runtime, required this.scratch, required this.logs});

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
      final _Ran r = await _run(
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
  Future<void> start(String id) async {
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
    await _shell(['shell', 'am', 'start', '-W', '-n', component]);
  }

  @override
  Future<bool> running(String id) async {
    final _Ran r = await _run(
      _adb,
      ['-s', _serial, 'shell', 'pidof', id],
      environment: _env,
    );
    return r.code == 0 && utf8.decode(r.out).trim().isNotEmpty;
  }

  /// A Flutter app on Android draws into a SurfaceView of its activity.
  @override
  Future<String?> drawn(String id) async {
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
        : 'the app has no SurfaceView yet (Flutter has not attached)';
  }

  @override
  Future<Screen> screen() async {
    final _Ran r = await _run(
      _adb,
      ['-s', _serial, 'exec-out', 'screencap'],
      environment: _env,
    );
    if (r.code != 0) throw RealAppException('screencap failed: ${r.err}');
    return decodeAndroidScreencap(r.out);
  }

  @override
  Future<void> picture(String path) async {
    final _Ran r = await _run(
      _adb,
      ['-s', _serial, 'exec-out', 'screencap', '-p'],
      environment: _env,
    );
    if (r.code == 0) File(path).writeAsBytesSync(r.out);
  }

  @override
  Future<void> collectLogs() async {
    final _Ran r = await _run(
      _adb,
      ['-s', _serial, 'logcat', '-d', '-t', '5000'],
      environment: _env,
    );
    File('$logs.logcat.txt').writeAsBytesSync(r.out);
  }

  @override
  Future<void> dispose() async {
    await _run(_adb, ['-s', _serial, 'emu', 'kill'], environment: _env);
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
    await _run(_adb, ['kill-server'], environment: _env);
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

/// A simulator of its own on the newest iOS runtime, created for the launch
/// and deleted after it.
class _Simulator implements _Device {
  _Simulator({required this.name, required this.scratch, required this.logs});

  final String name;
  final String scratch;
  final String logs;
  String? _udid;
  Process? _logStream;
  IOSink? _log;
  var _vmService = false;

  String get _id => _udid!;

  @override
  Future<void> boot() async {
    final SimulatorChoice choice = pickSimulator(
      jsonDecode(await _checked('xcrun', ['simctl', 'list', '-j', 'runtimes'])),
    );
    _udid = (await _checked('xcrun', [
      'simctl',
      'create',
      name,
      choice.deviceType,
      choice.runtime,
    ])).trim();
    stderr.writeln('real_apps: simulator $name ($_udid): $choice');
    await _checked('xcrun', ['simctl', 'boot', _id]);
    await _checked(
      'xcrun',
      ['simctl', 'bootstatus', _id, '-b'],
      timeout: const Duration(minutes: 10),
    );
  }

  @override
  Future<void> install(String built) async {
    final dir = Directory(p.join(scratch, 'ipa'));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    await _checked('unzip', ['-q', built, '-d', dir.path]);
    final List<Directory> apps = Directory(p.join(dir.path, 'Payload'))
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.endsWith('.app'))
        .toList();
    if (apps.length != 1) {
      throw RealAppException('$built holds ${apps.length} apps in Payload/');
    }
    await _checked(
      'xcrun',
      ['simctl', 'install', _id, apps.single.path],
      timeout: const Duration(minutes: 5),
    );
  }

  /// A debug Flutter app says where its Dart VM service listens once Dart
  /// runs: the device's sign of a started app.
  @override
  Future<void> start(String id) async {
    Directory(p.dirname(logs)).createSync(recursive: true);
    _log = File('$logs.log.txt').openWrite();
    final Process stream = await Process.start(
      'xcrun',
      [
        'simctl',
        'spawn',
        _id,
        'log',
        'stream',
        '--style',
        'compact',
        '--predicate',
        'eventMessage contains "Dart VM service" OR eventMessage contains[c] "flutter"',
      ],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    _logStream = stream;
    stream.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
          (line) {
            _log?.writeln(line);
            if (line.contains('Dart VM service')) _vmService = true;
          },
        );
    unawaited(stream.stderr.drain<void>());
    await _checked('xcrun', ['simctl', 'launch', _id, id]);
  }

  @override
  Future<bool> running(String id) async {
    final String list = await _checked('xcrun', [
      'simctl',
      'spawn',
      _id,
      'launchctl',
      'list',
    ]);
    // `PID Status Label`; the app's label is UIKitApplication:<id>[...].
    return const LineSplitter().convert(list).any((l) {
      final List<String> f = l.trim().split(RegExp(r'\s+'));
      return f.length >= 3 &&
          f[2].startsWith('UIKitApplication:$id[') &&
          int.tryParse(f[0]) != null;
    });
  }

  @override
  Future<String?> drawn(String id) async =>
      _vmService ? null : 'the app has not said where its Dart VM service is';

  @override
  Future<Screen> screen() async {
    final String path = p.join(scratch, 'screen.bmp');
    await _checked('xcrun', [
      'simctl',
      'io',
      _id,
      'screenshot',
      '--type=bmp',
      path,
    ]);
    return decodeBmp(File(path).readAsBytesSync());
  }

  @override
  Future<void> picture(String path) async {
    await _run('xcrun', [
      'simctl',
      'io',
      _id,
      'screenshot',
      '--type=png',
      path,
    ]);
  }

  @override
  Future<void> collectLogs() async {}

  @override
  Future<void> dispose() async {
    _logStream?.kill();
    await _log?.close();
    if (_udid == null) return;
    await _run('xcrun', ['simctl', 'shutdown', _id]);
    await _run('xcrun', ['simctl', 'delete', _id]);
  }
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
