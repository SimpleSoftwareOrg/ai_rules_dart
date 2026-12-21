/// Reads `pubspec.yaml` metadata shared by the Dart and Flutter initializers.
library;

import 'dart:io';

import 'package:rules_dart_init/src/workspace.dart';
import 'package:yaml/yaml.dart';

/// Platforms a `flutter.plugin.platforms` entry can name.
const List<String> knownFlutterPluginPlatforms = <String>[
  'android',
  'ios',
  'linux',
  'macos',
  'web',
  'windows',
];

/// One dependency declared in a pubspec.
class PubspecDependency {
  /// Creates a [PubspecDependency].
  const PubspecDependency({required this.name, this.sdk, this.path});

  /// Package name.
  final String name;

  /// SDK name when declared as `sdk: <name>`.
  final String? sdk;

  /// Path when declared as `path: <path>`.
  final String? path;

  /// Whether this is the Flutter SDK.
  bool get isFlutterSdk => sdk == 'flutter';
}

/// Parsed `flutter: plugin:` metadata from a pubspec.
class FlutterPluginInfo {
  /// Creates a [FlutterPluginInfo].
  const FlutterPluginInfo({
    required this.present,
    required this.ffiPlugin,
    required this.platforms,
    required this.implementsPackage,
  });

  /// A pubspec without a `flutter: plugin:` block.
  static const FlutterPluginInfo absent = FlutterPluginInfo(
    present: false,
    ffiPlugin: false,
    platforms: <String, Map<String, Object?>>{},
    implementsPackage: '',
  );

  /// Whether a `flutter: plugin:` block exists.
  final bool present;

  /// Whether the plugin declares `ffiPlugin: true`.
  final bool ffiPlugin;

  /// Platform metadata keyed by known platform name.
  final Map<String, Map<String, Object?>> platforms;

  /// The package this plugin implements, or `''`.
  final String implementsPackage;

  /// Whether this is an FFI plugin, declared globally or per platform.
  bool get hasFfiPlugin =>
      ffiPlugin ||
      platforms.values.any((Map<String, Object?> p) => p['ffiPlugin'] == true);

  /// Sorted known platform names.
  List<String> get platformNames => <String>[
    for (final String platform in knownFlutterPluginPlatforms)
      if (platforms.containsKey(platform)) platform,
  ];

  /// Returns the `plugin_platforms_json` object for `flutter_plugin`.
  Map<String, Object?> toPluginPlatformsJson() => <String, Object?>{
    ...platforms,
    if (implementsPackage.isNotEmpty) '__implements__': implementsPackage,
  };
}

/// Parsed `pubspec.yaml` data used by the initializers.
class PubspecInfo {
  /// Creates a [PubspecInfo].
  const PubspecInfo({
    required this.name,
    required this.workspaceMembers,
    required this.dependencies,
    required this.devDependencies,
    required this.hasFlutterDependency,
    required this.hasFlutterLints,
    required this.flutterPlugin,
    required this.isFlutterModule,
  });

  /// An empty pubspec, for default constructor values in tests.
  static const PubspecInfo empty = PubspecInfo(
    name: '',
    workspaceMembers: <String>[],
    dependencies: <String, PubspecDependency>{},
    devDependencies: <String, PubspecDependency>{},
    hasFlutterDependency: false,
    hasFlutterLints: false,
    flutterPlugin: FlutterPluginInfo.absent,
    isFlutterModule: false,
  );

  /// Package `name:`.
  final String name;

  /// Relative paths declared under `workspace:`.
  final List<String> workspaceMembers;

  /// Regular dependencies.
  final Map<String, PubspecDependency> dependencies;

  /// Dev dependencies.
  final Map<String, PubspecDependency> devDependencies;

  /// Whether `dependencies` or `dev_dependencies` references `sdk: flutter`.
  final bool hasFlutterDependency;

  /// Whether `dev_dependencies` declares `flutter_lints`.
  final bool hasFlutterLints;

  /// `flutter: plugin:` metadata.
  final FlutterPluginInfo flutterPlugin;

  /// Whether `flutter: module:` is present.
  final bool isFlutterModule;
}

/// Parses a pubspec file at [path].
PubspecInfo parsePubspecFile(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw InitProjectException('No pubspec.yaml found at $path.');
  }
  return parsePubspecContent(file.readAsStringSync(), path);
}

/// Parses [content] as a pubspec located at [path].
PubspecInfo parsePubspecContent(String content, String path) {
  final Object? doc;
  try {
    doc = loadYaml(content);
  } on YamlException catch (e) {
    throw InitProjectException('Failed to parse $path: ${e.message}');
  }
  if (doc is! YamlMap) {
    throw InitProjectException('Expected a YAML mapping in $path.');
  }

  final Object? rawName = doc['name'];
  if (rawName is! String || rawName.trim().isEmpty) {
    throw InitProjectException('Missing `name:` in $path.');
  }

  final workspaceMembers = <String>[];
  final Object? rawWorkspace = doc['workspace'];
  if (rawWorkspace is YamlList) {
    for (final Object? entry in rawWorkspace) {
      if (entry is String && entry.trim().isNotEmpty) {
        workspaceMembers.add(entry.trim());
      }
    }
  }

  final Map<String, PubspecDependency> dependencies = _parseDependencies(
    doc['dependencies'],
  );
  final Map<String, PubspecDependency> devDependencies = _parseDependencies(
    doc['dev_dependencies'],
  );
  final bool hasFlutter =
      dependencies.values.any((PubspecDependency d) => d.isFlutterSdk) ||
      devDependencies.values.any((PubspecDependency d) => d.isFlutterSdk);

  final Object? flutterSection = doc['flutter'];
  final bool hasFlutterModule =
      flutterSection is YamlMap && flutterSection.containsKey('module');

  return PubspecInfo(
    name: rawName.trim(),
    workspaceMembers: workspaceMembers,
    dependencies: dependencies,
    devDependencies: devDependencies,
    hasFlutterDependency: hasFlutter,
    hasFlutterLints: devDependencies.containsKey('flutter_lints'),
    flutterPlugin: _parseFlutterPlugin(flutterSection),
    isFlutterModule: hasFlutterModule,
  );
}

Map<String, PubspecDependency> _parseDependencies(Object? raw) {
  if (raw is! YamlMap) return const <String, PubspecDependency>{};
  final result = <String, PubspecDependency>{};
  for (final MapEntry<Object?, Object?> entry in raw.entries) {
    final name = entry.key.toString();
    final Object? value = entry.value;
    String? sdk;
    String? path;
    if (value is YamlMap) {
      final Object? rawSdk = value['sdk'];
      if (rawSdk is String) sdk = rawSdk;
      final Object? rawPath = value['path'];
      if (rawPath is String) path = rawPath;
    }
    result[name] = PubspecDependency(name: name, sdk: sdk, path: path);
  }
  return result;
}

FlutterPluginInfo _parseFlutterPlugin(Object? flutterSection) {
  if (flutterSection is! YamlMap) return FlutterPluginInfo.absent;
  final Object? rawPlugin = flutterSection['plugin'];
  if (rawPlugin is! YamlMap) return FlutterPluginInfo.absent;

  final Object? rawPlatforms = rawPlugin['platforms'];
  final platforms = <String, Map<String, Object?>>{};
  if (rawPlatforms is YamlMap) {
    for (final String platform in knownFlutterPluginPlatforms) {
      final Object? info = rawPlatforms[platform];
      if (info is YamlMap) {
        final Object? plain = _yamlToPlain(info);
        if (plain is Map<String, Object?>) {
          platforms[platform] = plain;
        }
      }
    }
  }

  final Object? rawImplements = rawPlugin['implements'];
  final String implementsPackage = rawImplements is String ? rawImplements : '';

  return FlutterPluginInfo(
    present: true,
    ffiPlugin: rawPlugin['ffiPlugin'] == true,
    platforms: platforms,
    implementsPackage: implementsPackage,
  );
}

Object? _yamlToPlain(Object? value) {
  if (value is YamlMap) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        entry.key.toString(): _yamlToPlain(entry.value),
    };
  }
  if (value is YamlList) {
    return <Object?>[for (final Object? item in value) _yamlToPlain(item)];
  }
  return value;
}

/// Reads the package names in a `pubspec.lock` at [path], or an empty set.
Set<String> readLockPackageNames(String? path) {
  if (path == null) return const <String>{};
  final file = File(path);
  if (!file.existsSync()) return const <String>{};
  final Object? doc;
  try {
    doc = loadYaml(file.readAsStringSync());
  } on YamlException {
    return const <String>{};
  }
  if (doc is! YamlMap) return const <String>{};
  final Object? packages = doc['packages'];
  if (packages is! YamlMap) return const <String>{};
  return <String>{for (final Object? key in packages.keys) key.toString()};
}

/// Reads `project_type:` from a Flutter `.metadata` file at [path].
String? readFlutterMetadataProjectType(String? path) {
  if (path == null) return null;
  final String? content = readIfExists(path);
  if (content == null) return null;
  final Match? match = RegExp(
    r'^project_type:\s*(\S+)\s*$',
    multiLine: true,
  ).firstMatch(content);
  return match?.group(1);
}
