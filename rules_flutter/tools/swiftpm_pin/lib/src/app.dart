/// The app's files the pin reads: the plugins with a `Package.swift` and `Package.resolved`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:swiftpm_pin/src/util.dart';
import 'package:yaml/yaml.dart';

/// The prefix of the root a pub package's directory is named by.
const String pubRootPrefix = 'flutter_pub:';

/// The root name of the app's own directory (for `host_inputs` files).
const String appRoot = 'app';

/// A Flutter app with an Apple side (`ios` or `macos`): the directory of its `pubspec.yaml`.
class App {
  /// The app at [dir] for [platform] (`'ios'` or `'macos'`); [resolvedOverride] names its
  /// `Package.resolved` (relative to [dir]).
  App(this.dir, {this.platform = 'ios', this.resolvedOverride});

  /// The directory of `pubspec.yaml`.
  final String dir;

  /// Apple platform: `'ios'` or `'macos'`.
  final String platform;

  /// `--resolved`, or `null` for the places Xcode writes it.
  final String? resolvedOverride;

  /// `flutter pub get`'s list of the plugins and their platforms.
  String get pluginsFile => p.join(dir, '.flutter-plugins-dependencies');

  /// `Package.resolved` of the app: [resolvedOverride], else the workspace's, else the project's.
  String get resolved {
    if (resolvedOverride != null) return p.join(dir, resolvedOverride);
    final List<String> places = _resolvedPlacesFor(platform);
    for (final candidate in places) {
      final String path = p.join(dir, candidate);
      if (File(path).existsSync()) return path;
    }
    return p.join(dir, places.first);
  }

  static List<String> _resolvedPlacesFor(String platform) => [
    '$platform/Runner.xcworkspace/xcshareddata/swiftpm/Package.resolved',
    '$platform/Runner.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved',
  ];

  /// The aggregate package Flutter generates for the plugins that have a `Package.swift`.
  String get generatedPackage => p.join(
    dir,
    '$platform/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage',
  );

  /// Refuses an app on which `flutter pub get` has not run.
  void requirePubGet() {
    if (!File(pluginsFile).existsSync()) {
      throw PinException(
        '$pluginsFile does not exist: run `flutter pub get` in $dir first',
      );
    }
  }

  /// `pubspec.lock` of the app.
  String get lockFile => p.join(dir, 'pubspec.lock');

  /// Whether the pubspec turns Flutter's Swift Package Manager off
  /// (`flutter: config: enable-swift-package-manager: false`): every plugin is a pod then.
  bool swiftPackageManagerOff() {
    final file = File(p.join(dir, 'pubspec.yaml'));
    if (!file.existsSync()) return false;
    final Object? doc;
    try {
      doc = loadYaml(file.readAsStringSync());
    } on YamlException {
      return false;
    }
    final Object? flutter = doc is Map ? doc['flutter'] : null;
    final Object? config = flutter is Map ? flutter['config'] : null;
    return config is Map && config['enable-swift-package-manager'] == false;
  }

  /// The version each package of `pubspec.lock` has, for the packages the build can compare: the locked
  /// `version` of a `hosted` package and the `resolved-ref` of a `git` one. A `path` or `sdk` package
  /// has none (`--check` hashes its manifest instead).
  Map<String, String> lockedVersions() {
    final file = File(lockFile);
    if (!file.existsSync()) {
      throw PinException(
        '$lockFile does not exist: run `flutter pub get` in $dir first',
      );
    }
    final Object? doc;
    try {
      doc = loadYaml(file.readAsStringSync());
    } on YamlException catch (e) {
      throw PinException('$lockFile is not YAML (${e.message})');
    }
    final Object? packages = doc is Map ? doc['packages'] : null;
    final result = <String, String>{};
    if (packages is Map) {
      for (final MapEntry<Object?, Object?> e in packages.entries) {
        final Object? entry = e.value;
        if (e.key is! String || entry is! Map) continue;
        final Object? description = entry['description'];
        if (entry['source'] == 'hosted' && entry['version'] is String) {
          result[e.key! as String] = entry['version'] as String;
        } else if (entry['source'] == 'git' &&
            description is Map &&
            description['resolved-ref'] is String) {
          result[e.key! as String] = description['resolved-ref'] as String;
        }
      }
    }
    return result;
  }

  /// The plugins with native builds for [platform] by name with their directory (the pub package's
  /// root), from `pluginsFile`. Entries with `native_build: false` (e.g. FFI/Dart-only plugins) are
  /// skipped.
  Map<String, String> platformPlugins() {
    requirePubGet();
    final Object? decoded;
    try {
      decoded = jsonDecode(File(pluginsFile).readAsStringSync());
    } on FormatException catch (e) {
      throw PinException('$pluginsFile is not JSON (${e.message})');
    }
    final Object? plugins = decoded is Map ? decoded['plugins'] : null;
    final Object? entries = plugins is Map ? plugins[platform] : null;
    final result = <String, String>{};
    if (entries is List) {
      for (final Object? plugin in entries) {
        if (plugin is Map &&
            plugin['native_build'] != false &&
            plugin['name'] is String &&
            plugin['path'] is String) {
          result[plugin['name'] as String] = p.normalize(
            p.absolute(p.join(dir, plugin['path'] as String)),
          );
        }
      }
    }
    return result;
  }

  /// Alias of [platformPlugins] kept for callers targeting iOS.
  Map<String, String> iosPlugins() => platformPlugins();

  /// The directory of the plugin's Swift package (`<platform>/<name>` or `darwin/<name>` of the
  /// plugin), or `null` when the plugin has no `Package.swift` for [platform].
  static String? packageDirOf(
    String pluginDir,
    String name, {
    String platform = 'ios',
  }) {
    for (final folder in [platform, 'darwin']) {
      final String dir = p.join(pluginDir, folder, name);
      if (File(p.join(dir, 'Package.swift')).existsSync()) return dir;
    }
    return null;
  }

  /// The real directory a root name stands for: `flutter_pub:<name>` is that plugin's directory,
  /// `app` the app's.
  String rootDir(String root, Map<String, String> plugins) {
    if (root == appRoot) return dir;
    if (root.startsWith(pubRootPrefix)) {
      final String? plugin = plugins[root.substring(pubRootPrefix.length)];
      if (plugin != null) return plugin;
      throw PinException(
        'root $root is not a plugin of $pluginsFile any more',
      );
    }
    throw PinException(
      'unknown root $root (`$appRoot` or `$pubRootPrefix<name>`)',
    );
  }

  /// The file a `host_inputs` entry `<root>:<path>` names, or a refusal that says what is wrong.
  String hostFile(String entry, Map<String, String> plugins) {
    final int colon = entry.startsWith(pubRootPrefix)
        ? entry.indexOf(':', pubRootPrefix.length)
        : entry.indexOf(':');
    if (colon < 0) {
      throw PinException(
        'host input `$entry` is not `<root>:<path>` (`$appRoot:$platform/Runner.xcodeproj/project.pbxproj`)',
      );
    }
    final String path = entry.substring(colon + 1);
    if (p.isAbsolute(path) || p.split(p.normalize(path)).contains('..')) {
      throw PinException(
        'host input `$entry`: the path must stay inside its root, not start with `/` or `..`',
      );
    }
    return p.join(rootDir(entry.substring(0, colon), plugins), path);
  }
}
