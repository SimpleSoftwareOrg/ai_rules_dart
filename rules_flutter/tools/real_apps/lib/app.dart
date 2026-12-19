/// The description of one real app: `real_apps/<name>/app.yaml`.
library;

import 'dart:io';

import 'package:e2e_runner/spec.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// The schema `app.yaml` declares.
const String appSchema = 'real-app/1';

/// The issues a known failure may link to.
final RegExp issueUrl = RegExp(
  r'^https://github\.com/SimpleSoftwareOrg/ai_rules_dart/issues/(\d+)$',
);

const Set<String> _rootKeys = {
  'schema',
  'repository',
  'commit',
  'licence',
  'version',
  'flutter',
  'hosts',
  'pub_get',
  'known_failures',
  'launch',
};

const Set<String> _launchKeys = {'device', 'target', 'flags', 'id', 'built_by'};

/// The devices an app is started on, and the host each runs on.
const Map<String, String> launchDevices = {
  'android_emulator': 'linux',
  'ios_simulator': 'macos',
};

/// An app the gate starts after its build, on one device, to see its first
/// screen (RELEASING.md, "Release candidate", step 4).
class LaunchTarget {
  /// Creates a [LaunchTarget].
  const LaunchTarget({
    required this.device,
    required this.target,
    required this.flags,
    required this.id,
    this.builtBy,
  });

  /// `android_emulator` or `ios_simulator`: a key of [launchDevices].
  final String device;

  /// The label that builds the app: an APK for the emulator, an `.ipa` of a
  /// simulator build for the simulator.
  final String target;

  /// The Bazel flags of the build (`-c dbg`, `--config=android`, ...).
  final List<String> flags;

  /// The application id or bundle id.
  final String id;

  /// The `e2e.yaml` command that builds [target] already, if one does: when
  /// it failed, as a known failure or not, the app is not started.
  final String? builtBy;

  /// The host the device runs on.
  String get host => launchDevices[device]!;
}

const Set<String> _knownFailureKeys = {'command', 'output_contains', 'issue'};

/// A failure the app is known to have: the build may fail this way and the job
/// stays green, because an open issue tracks it.
class KnownFailure {
  /// Creates a [KnownFailure].
  const KnownFailure({
    required this.command,
    required this.outputContains,
    required this.issue,
  });

  /// The name of the `e2e.yaml` command that fails.
  final String command;

  /// Texts the output of the failing run holds, every one of them.
  final List<String> outputContains;

  /// The issue that tracks it, a URL of this repository's issues.
  final String issue;

  /// The number of [issue].
  int get issueNumber => int.parse(issueUrl.firstMatch(issue)!.group(1)!);

  /// Whether a failure of [failedCommand] with [output] is this one.
  bool matches(String failedCommand, String output) =>
      failedCommand == command && outputContains.every(output.contains);
}

/// One app of `real_apps/`: where its code is, and what the gate builds.
class RealApp {
  /// Creates a [RealApp].
  const RealApp({
    required this.name,
    required this.directory,
    required this.repository,
    required this.commit,
    required this.licence,
    required this.version,
    required this.flutter,
    required this.hosts,
    required this.pubGet,
    required this.knownFailures,
    this.launch = const [],
  });

  /// The directory name under `real_apps/`.
  final String name;

  /// `real_apps/<name>`, absolute.
  final String directory;

  /// The app's git repository (`https://github.com/<owner>/<repo>`, or a
  /// `file://` URL to try the tool).
  final String repository;

  /// The full commit that is built.
  final String commit;

  /// The app's licence (an SPDX name).
  final String licence;

  /// The app's version, as its pubspec has it, for the page that lists it.
  final String version;

  /// The stock Flutter release that runs `flutter pub get` for the pin steps.
  final String flutter;

  /// The hosts the gate builds the app on (`linux`, `macos`).
  final List<String> hosts;

  /// The directories of the app, relative to its root, where stock
  /// `flutter pub get` runs before the build (the pin steps read what it
  /// writes).
  final List<String> pubGet;

  /// The failures the app is known to have.
  final List<KnownFailure> knownFailures;

  /// The apps the gate starts after the build.
  final List<LaunchTarget> launch;

  /// The overlay, the files the gate adds to the app.
  String get overlay => p.join(directory, 'overlay');

  /// The commands of the build, `e2e.yaml`.
  String get spec => p.join(directory, 'e2e.yaml');
}

/// Reads and checks `<appsDir>/<name>/app.yaml`, the overlay and `e2e.yaml`
/// beside it.
RealApp loadRealApp(String appsDir, String name) {
  final String directory = p.normalize(p.absolute(p.join(appsDir, name)));
  final String path = p.join(directory, 'app.yaml');
  final file = File(path);
  if (!file.existsSync()) {
    throw RealAppException('$path: no such app (no app.yaml)');
  }
  final Object? doc;
  try {
    doc = loadYaml(file.readAsStringSync(), sourceUrl: Uri.file(path));
  } on YamlException catch (error) {
    throw RealAppException('$path: ${error.message}');
  }
  if (doc is! YamlMap) throw RealAppException('$path: not a YAML map');
  for (final Object? key in doc.keys) {
    if (!_rootKeys.contains(key)) {
      throw RealAppException('$path: unknown key "$key"');
    }
  }
  if (doc['schema'] != appSchema) {
    throw RealAppException('$path: schema must be $appSchema');
  }
  final String commit = _string(doc, 'commit', path);
  if (!RegExp(r'^[0-9a-f]{40}$').hasMatch(commit)) {
    throw RealAppException('$path: commit must be a full 40-hex commit');
  }
  final String repository = _string(doc, 'repository', path);
  // A `file://` repository is for trying the tool with a repository of this
  // machine.
  if (!RegExp(
    r'^(https://github\.com/[\w.-]+/[\w.-]+|file:///\S+)$',
  ).hasMatch(repository)) {
    throw RealAppException(
      '$path: repository must be https://github.com/<owner>/<repo> (or a '
      'file:// URL, to try the tool)',
    );
  }
  final List<String> hosts = _strings(doc, 'hosts', path);
  for (final host in hosts) {
    if (!commandOperatingSystems.contains(host)) {
      throw RealAppException('$path: unknown host "$host"');
    }
  }
  final app = RealApp(
    name: name,
    directory: directory,
    repository: repository,
    commit: commit,
    licence: _string(doc, 'licence', path),
    version: _string(doc, 'version', path),
    flutter: _string(doc, 'flutter', path),
    hosts: hosts,
    pubGet: doc['pub_get'] == null ? const [] : _strings(doc, 'pub_get', path),
    knownFailures: _knownFailures(doc['known_failures'], path),
    launch: _launch(doc['launch'], path),
  );
  if (!Directory(app.overlay).existsSync()) {
    throw RealAppException('$path: no overlay/ beside it');
  }
  final Set<String> commands = loadE2eSpec(
    app.spec,
  ).commands.map((c) => c.name).toSet();
  for (final LaunchTarget launch in app.launch) {
    if (!hosts.contains(launch.host)) {
      throw RealAppException(
        '$path: launch on ${launch.device} needs the host ${launch.host} in '
        'hosts',
      );
    }
    final String? builtBy = launch.builtBy;
    if (builtBy != null && !commands.contains(builtBy)) {
      throw RealAppException(
        '$path: launch: built_by "$builtBy" is no command of e2e.yaml',
      );
    }
  }
  for (final KnownFailure known in app.knownFailures) {
    if (!commands.contains(known.command)) {
      throw RealAppException(
        '$path: known failure of "${known.command}", which is no command '
        'of e2e.yaml',
      );
    }
  }
  for (final String dir in app.pubGet) {
    if (p.isAbsolute(dir) || p.split(p.normalize(dir)).contains('..')) {
      throw RealAppException('$path: pub_get "$dir" is not inside the app');
    }
  }
  return app;
}

/// The names of the apps under [appsDir]: each directory with an `app.yaml`.
List<String> listRealApps(String appsDir) =>
    Directory(appsDir)
        .listSync()
        .whereType<Directory>()
        .where((d) => File(p.join(d.path, 'app.yaml')).existsSync())
        .map((d) => p.basename(d.path))
        .toList()
      ..sort();

List<KnownFailure> _knownFailures(Object? raw, String path) {
  if (raw == null) return const [];
  if (raw is! YamlList) {
    throw RealAppException('$path: known_failures must be a list');
  }
  final result = <KnownFailure>[];
  for (final Object? item in raw) {
    if (item is! YamlMap) {
      throw RealAppException('$path: a known failure must be a map');
    }
    for (final Object? key in item.keys) {
      if (!_knownFailureKeys.contains(key)) {
        throw RealAppException('$path: known failure: unknown key "$key"');
      }
    }
    final String issue = _string(item, 'issue', path);
    if (!issueUrl.hasMatch(issue)) {
      throw RealAppException(
        '$path: known failure: issue must be a link to an issue of '
        'SimpleSoftwareOrg/ai_rules_dart, not "$issue"',
      );
    }
    final List<String> texts = _strings(item, 'output_contains', path);
    if (texts.isEmpty || texts.any((t) => t.trim().isEmpty)) {
      throw RealAppException(
        '$path: known failure: output_contains needs a text that is not empty',
      );
    }
    result.add(
      KnownFailure(
        command: _string(item, 'command', path),
        outputContains: texts,
        issue: issue,
      ),
    );
  }
  return result;
}

List<LaunchTarget> _launch(Object? raw, String path) {
  if (raw == null) return const [];
  if (raw is! YamlList) throw RealAppException('$path: launch must be a list');
  final result = <LaunchTarget>[];
  for (final Object? item in raw) {
    if (item is! YamlMap) {
      throw RealAppException('$path: a launch entry must be a map');
    }
    for (final Object? key in item.keys) {
      if (!_launchKeys.contains(key)) {
        throw RealAppException('$path: launch: unknown key "$key"');
      }
    }
    final String device = _string(item, 'device', path);
    if (!launchDevices.containsKey(device)) {
      throw RealAppException(
        '$path: launch: device must be one of '
        '${launchDevices.keys.join(', ')}, not "$device"',
      );
    }
    if (result.any((l) => l.device == device)) {
      throw RealAppException('$path: launch: $device twice');
    }
    final String target = _string(item, 'target', path);
    if (!target.startsWith('//')) {
      throw RealAppException('$path: launch: target "$target" is not //...');
    }
    result.add(
      LaunchTarget(
        device: device,
        target: target,
        flags: item['flags'] == null ? const [] : _strings(item, 'flags', path),
        id: _string(item, 'id', path),
        builtBy: item['built_by'] == null
            ? null
            : _string(item, 'built_by', path),
      ),
    );
  }
  return result;
}

String _string(YamlMap map, String key, String path) {
  final Object? value = map[key];
  if (value is! String || value.trim().isEmpty) {
    throw RealAppException('$path: $key must be a string that is not empty');
  }
  return value;
}

List<String> _strings(YamlMap map, String key, String path) {
  final Object? value = map[key];
  if (value is String && value.trim().isNotEmpty) return [value];
  if (value is YamlList &&
      value.isNotEmpty &&
      value.every((v) => v is String)) {
    return value.cast<String>().toList();
  }
  throw RealAppException('$path: $key must be a string or a list of strings');
}

/// A refusal of the real-app tool, with what to do in [message].
class RealAppException implements Exception {
  /// Creates a [RealAppException].
  const RealAppException(this.message);

  /// What went wrong.
  final String message;

  @override
  String toString() => message;
}
