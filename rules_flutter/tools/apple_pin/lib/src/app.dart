/// The app's files the pin reads, and the stock steps it takes before CocoaPods runs.
library;

import 'dart:convert';
import 'dart:io';

import 'package:apple_pin/src/check.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// A refusal: what is missing and how to fix it. The tool prints the message and exits 1.
class PinException implements Exception {
  /// A refusal that says [message].
  PinException(this.message);

  /// What to tell the user.
  final String message;

  @override
  String toString() => message;
}

/// A Flutter app with an iOS side: the directory of its `pubspec.yaml`.
class App {
  /// The app at [dir].
  App(this.dir);

  /// The directory of `pubspec.yaml`.
  final String dir;

  /// The Xcode side of the app, as `flutter create --platforms=ios` writes it.
  String get ios => p.join(dir, 'ios');

  /// The Podfile CocoaPods installs.
  String get podfile => p.join(ios, 'Podfile');

  /// The lock CocoaPods writes beside it.
  String get podfileLock => p.join(ios, 'Podfile.lock');

  /// `flutter pub get`'s list of the plugins and their platforms.
  String get pluginsFile => p.join(dir, '.flutter-plugins-dependencies');

  /// What `flutter pub get` writes for Xcode, the Flutter SDK's path among it.
  String get generatedXcconfig => p.join(ios, 'Flutter', 'Generated.xcconfig');

  /// Refuses an app the pin cannot run on, naming the step that is missing.
  void requirePinnable() {
    if (!Directory(p.join(ios, 'Runner.xcodeproj')).existsSync()) {
      throw PinException(
        "$ios has no Runner.xcodeproj. The pin installs the app's stock iOS project: create it with "
        '`flutter create --platforms=ios .` in $dir',
      );
    }
    requirePubGet();
  }

  /// Refuses an app on which `flutter pub get` has not run.
  void requirePubGet() {
    for (final String file in [pluginsFile, generatedXcconfig]) {
      if (!File(file).existsSync()) {
        throw PinException(
          'run `flutter pub get` in $dir first: CocoaPods reads the plugin list and the path of the '
          'Flutter SDK it writes ($file does not exist)',
        );
      }
    }
  }

  /// The Flutter SDK `flutter pub get` ran with: `FLUTTER_ROOT` of `Generated.xcconfig`, which the
  /// Podfile reads to find Flutter's `podhelper.rb`.
  String flutterRoot() {
    for (final String line in File(generatedXcconfig).readAsLinesSync()) {
      if (line.startsWith('FLUTTER_ROOT=')) {
        return line.substring('FLUTTER_ROOT='.length).trim();
      }
    }
    throw PinException(
      '$generatedXcconfig names no FLUTTER_ROOT; run `flutter pub get` in $dir again',
    );
  }

  /// The plugins with an iOS side, from `.flutter-plugins-dependencies`: name and directory.
  List<({String name, String path})> iosPlugins() {
    final Object? decoded = tryJson(File(pluginsFile).readAsStringSync());
    final Object? plugins = decoded is Map ? decoded['plugins'] : null;
    final Object? ios = plugins is Map ? plugins['ios'] : null;
    if (ios is! List) return const [];
    return [
      for (final Object? plugin in ios)
        if (plugin case {'name': final String name, 'path': final String path})
          (name: name, path: path),
    ];
  }

  Map<Object?, Object?>? _tryLockedPackages() {
    final file = File(p.join(dir, 'pubspec.lock'));
    if (!file.existsSync()) return null;
    final Object? lock = loadYaml(file.readAsStringSync());
    final Object? packages = lock is Map ? lock['packages'] : null;
    return packages is Map<Object?, Object?> ? packages : null;
  }

  Map<Object?, Object?> _lockedPackages() {
    final Object? lock = loadYaml(
      File(p.join(dir, 'pubspec.lock')).readAsStringSync(),
    );
    final Object? packages = lock is Map ? lock['packages'] : null;
    return packages is Map<Object?, Object?> ? packages : const {};
  }

  /// The versions of [names] in `pubspec.lock`; `null` for a name the lock does not have.
  Map<String, String?> lockedVersions(Iterable<String> names) {
    final Map<Object?, Object?> packages = _lockedPackages();
    return {
      for (final name in names)
        name: switch (packages[name]) {
          {'version': final String version} => version,
          _ => null,
        },
    };
  }

  /// The locked `resolved-ref` commits of git plugins among [names] in `pubspec.lock`.
  Map<String, String> lockedGitRefs(Iterable<String> names) {
    final Map<Object?, Object?> packages = _lockedPackages();
    return {
      for (final name in names)
        if (packages[name] case {
          'source': 'git',
          'description': {'resolved-ref': final String ref},
        })
          name: ref,
    };
  }

  /// The pub cache the plugins were fetched into: the directory above `hosted/` of a hosted
  /// plugin's path or `git/` of a git plugin's path. `null` when no plugin comes from the cache.
  String? pubCache() {
    final Map<Object?, Object?>? packages = _tryLockedPackages();
    for (final ({String name, String path}) plugin in iosPlugins()) {
      final List<String> parts = p.split(p.normalize(plugin.path));
      final Object? locked = packages?[plugin.name];
      if (locked is Map && locked['source'] == 'git') {
        final Object? desc = locked['description'];
        final String? rawPath = desc is Map && desc['path'] is String
            ? desc['path'] as String
            : null;
        final List<String> subParts = _gitSubpathSegments(rawPath);
        final int checkoutEnd = parts.length - subParts.length;
        if (checkoutEnd >= 3 &&
            _endsWithSegments(parts, subParts) &&
            parts[checkoutEnd - 2] == 'git') {
          return p.joinAll(parts.take(checkoutEnd - 2));
        }
        continue;
      }
      if (locked is Map && locked['source'] != 'hosted') {
        continue;
      }
      final int hosted = parts.indexOf('hosted');
      if (hosted > 0) return p.joinAll(parts.take(hosted));
    }
    return null;
  }

  /// Whether `pubspec.yaml` turns Swift Package Manager off for the app's plugins
  /// (`flutter: config: enable-swift-package-manager: false`). With it on, a Mac builds the
  /// plugins that ship a `Package.swift` through SwiftPM, not as the pods of this model.
  bool swiftPackageManagerOff() {
    final Object? pubspec = loadYaml(
      File(p.join(dir, 'pubspec.yaml')).readAsStringSync(),
    );
    return switch (pubspec) {
      {'flutter': {'config': {'enable-swift-package-manager': false}}} => true,
      _ => false,
    };
  }

  /// The plugins the app builds from `swiftpm_model.json`, the file `bazel run //:swiftpm_pin` writes
  /// beside [appleModel] or in the app's directory: an app in the middle of the move from CocoaPods
  /// has both files. Empty without the file, and for an app that turns Swift Package Manager off.
  Set<String> swiftpmPlugins(String appleModel) {
    if (swiftPackageManagerOff()) return const {};
    for (final String place in [p.dirname(appleModel), dir]) {
      final file = File(p.join(place, 'swiftpm_model.json'));
      if (!file.existsSync()) continue;
      final Object? model = tryJson(file.readAsStringSync());
      final Object? plugins = model is Map ? model['plugins'] : null;
      return plugins is Map ? {...plugins.keys.whereType<String>()} : const {};
    }
    return const {};
  }

  /// The iOS plugins that have a `Package.swift`: with Swift Package Manager on, Flutter's
  /// `podhelper.rb` installs no pod for them.
  List<String> pluginsWithPackageSwift() => [
    for (final ({String name, String path}) plugin in iosPlugins())
      if (['ios', 'darwin'].any(
        (folder) => File(
          p.join(plugin.path, folder, plugin.name, 'Package.swift'),
        ).existsSync(),
      ))
        plugin.name,
  ];

  /// Makes the plugin list say that Swift Package Manager is on for iOS, which `podhelper.rb` reads:
  /// `flutter pub get` writes that it is off on every host without Xcode, and a pin on Linux would
  /// install a pod for each plugin SwiftPM builds. Returns the file's text to put back, or `null`
  /// when the list said so already.
  String? turnSwiftPackageManagerOn() {
    final file = File(pluginsFile);
    final String text = file.readAsStringSync();
    final Object? list = tryJson(text);
    if (list is! Map<String, Object?>) return null;
    final Object? enabled = list['swift_package_manager_enabled'];
    if (enabled is Map && enabled['ios'] == true) return null;
    list['swift_package_manager_enabled'] = {
      if (enabled is Map) ...enabled,
      'ios': true,
    };
    file.writeAsStringSync(jsonEncode(list));
    return text;
  }

  /// The app's state for the staleness check.
  AppState state() {
    final List<String> names = iosPlugins()
        .map((plugin) => plugin.name)
        .toList();
    final Map<String, String?> plugins = lockedVersions(names);
    final Map<String, String> pluginRefs = lockedGitRefs(names);
    final lock = File(podfileLock);
    return AppState(
      podfile: File(podfile).readAsBytesSync(),
      plugins: plugins,
      pluginRefs: pluginRefs,
      pods: lock.existsSync()
          ? lockedPods(loadYaml(lock.readAsStringSync()))
          : null,
    );
  }

  /// Writes `ios/Podfile` from the Flutter SDK's template when the app has none, and makes the
  /// Flutter xcconfig files include CocoaPods' ones, as the stock `flutter build ios` does before
  /// its first `pod install` (`CocoaPods.setupPodfile` in flutter_tools). Returns what it wrote.
  List<String> setUpPodfile(String flutterRoot) {
    final written = <String>[];
    final podfile = File(this.podfile);
    if (!podfile.existsSync()) {
      final template = File(
        p.join(
          flutterRoot,
          'packages',
          'flutter_tools',
          'templates',
          'cocoapods',
          'Podfile-ios',
        ),
      );
      if (!template.existsSync()) {
        throw PinException(
          '$ios has no Podfile and the Flutter SDK at $flutterRoot has no template for one '
          '(${template.path})',
        );
      }
      template.copySync(podfile.path);
      written.add(podfile.path);
    }
    for (final mode in ['Debug', 'Release']) {
      final xcconfig = File(p.join(ios, 'Flutter', '$mode.xcconfig'));
      if (!xcconfig.existsSync()) continue;
      final String text = xcconfig.readAsStringSync();
      if (text.contains('Pods/Target Support Files/Pods-')) continue;
      xcconfig.writeAsStringSync(
        '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.${mode.toLowerCase()}.xcconfig"\n$text',
      );
      written.add(xcconfig.path);
    }
    return written;
  }
}

/// A one-line summary of [model] for the tool's messages.
String describe(Map<String, Object?> model) {
  int count(Object? value) => value is Map ? value.length : 0;
  return '${count(model['pub_packages'])} plugins, ${count(model['pods'])} pods';
}

/// Canonical JSON of [value], to compare two parts of models.
String canonicalJson(Object? value) => jsonEncode(value);

List<String> _gitSubpathSegments(String? rawPath) {
  if (rawPath == null) return const [];
  return rawPath
      .trim()
      .replaceAll(r'\', '/')
      .split('/')
      .where((s) => s.isNotEmpty && s != '.')
      .toList();
}

bool _endsWithSegments(List<String> parts, List<String> suffix) {
  if (suffix.isEmpty) return true;
  if (parts.length < suffix.length) return false;
  final int offset = parts.length - suffix.length;
  for (var i = 0; i < suffix.length; i++) {
    if (parts[offset + i] != suffix[i]) return false;
  }
  return true;
}
