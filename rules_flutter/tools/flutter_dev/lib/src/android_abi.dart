/// Discovers the connected Android device's primary ABI via `adb` for debug builds.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Android ABIs supported by `flutter_android_bundle` and `--@rules_flutter//flutter:android_abis`.
const Set<String> knownAndroidAbis = <String>{
  'arm64-v8a',
  'armeabi-v7a',
  'x86_64',
};

const Set<String> _nonAndroidDevices = <String>{
  'all',
  'chrome',
  'edge',
  'linux',
  'macos',
  'web-server',
  'windows',
};

/// Normalizes and validates [raw] (typically `ro.product.cpu.abi` output).
///
/// Returns one of [knownAndroidAbis], or null when [raw] is empty or unknown.
String? normalizeAndroidAbi(String raw) {
  final String trimmed = raw.trim();
  return knownAndroidAbis.contains(trimmed) ? trimmed : null;
}

/// Whether [bazelArgs] already passes `--@rules_flutter//flutter:android_abis`
/// (in any repository spelling).
bool hasAndroidAbisBazelArg(List<String> bazelArgs) {
  for (final arg in bazelArgs) {
    if (arg.startsWith('--') &&
        (arg.endsWith('//flutter:android_abis') ||
            arg.contains('//flutter:android_abis='))) {
      return true;
    }
  }
  return false;
}

/// Locates `adb` from `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or `PATH` in [environment].
///
/// Returns null when no executable `adb` is found.
String? findAdb(Map<String, String> environment) {
  final exe = Platform.isWindows ? 'adb.exe' : 'adb';
  final sep = Platform.isWindows ? ';' : ':';
  for (final key in const <String>['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
    final String? sdk = environment[key];
    if (sdk != null && sdk.isNotEmpty) {
      final candidate =
          '$sdk${Platform.pathSeparator}platform-tools${Platform.pathSeparator}$exe';
      if (File(candidate).existsSync()) return candidate;
    }
  }
  for (final String dir in (environment['PATH'] ?? '').split(sep)) {
    if (dir.isEmpty) continue;
    final candidate = '$dir${Platform.pathSeparator}$exe';
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

/// Queries `ro.product.cpu.abi` for [deviceId] (or the single connected device / `ANDROID_SERIAL`
/// when [deviceId] is null) via `adb`.
///
/// Returns a normalized ABI from [knownAndroidAbis], or null if [deviceId] is a non-Android
/// device, `adb` is unavailable, the query fails or times out, or the ABI is unknown.
Future<String?> detectAndroidDeviceAbi({
  required String? deviceId,
  required Map<String, String> environment,
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (deviceId != null && _nonAndroidDevices.contains(deviceId)) {
    return null;
  }
  final String? adb = findAdb(environment);
  if (adb == null) return null;
  final args = <String>[
    if (deviceId != null) ...<String>['-s', deviceId],
    'shell',
    'getprop',
    'ro.product.cpu.abi',
  ];
  Process? process;
  try {
    process = await Process.start(
      adb,
      args,
      environment: environment,
      includeParentEnvironment: false,
    );
    final Future<String> stdoutFuture = process.stdout
        .transform(utf8.decoder)
        .join();
    final Future<void> stderrDrain = process.stderr.drain<void>();
    final int code = await process.exitCode.timeout(timeout);
    final String out = await stdoutFuture;
    await stderrDrain;
    if (code != 0) return null;
    return normalizeAndroidAbi(out);
  } on TimeoutException {
    process?.kill();
    return null;
  } on ProcessException {
    return null;
  }
}
