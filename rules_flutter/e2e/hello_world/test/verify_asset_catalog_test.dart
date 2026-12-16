/// Verifies that the iOS simulator bundle of `:hello_world_ios` and the macOS
/// bundle of `:hello_world_macos` carry the whole Runner asset catalog, as
/// Xcode compiles it (#423).
///
/// Nothing in the BUILD file lists the catalog: both macros glob
/// `<platform>/Runner/Assets.xcassets`, give `AppIcon.appiconset` to
/// rules_apple's `app_icons` and the other sets to its `resources`, and
/// rules_apple compiles both with one actool call into one `Assets.car`.
/// `assetutil --info` lists what that file holds:
///
/// - `BrandColor` (a colour set) and `BrandBadge` (an image set), which the
///   runner's `AppDelegate` loads by name;
/// - on iOS, `LaunchImage`, which `LaunchScreen.storyboard` shows;
/// - `AppIcon`, and not `AppIcon-dev`: another icon set would become an
///   alternate icon of the store app, so the macros leave it out.
///
/// The Info.plist carries actool's partial plist (the icon's name) and
/// `NSAccentColorName`, which `accent_color = "BrandColor"` adds.
library;

// This script's diagnostics are its product: it reports what it found in the
// built artifacts to the bazel test log, so `print` is its output channel.
// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';

var _failed = false;

void _check(bool ok, String what) {
  if (ok) {
    print('OK: $what');
  } else {
    stderr.writeln('FAIL: $what');
    _failed = true;
  }
}

/// The names and asset types `assetutil --info` lists for [car].
Map<String, Set<String>> _catalog(String car) {
  final result = Process.runSync('/usr/bin/assetutil', [
    '--info',
    car,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    stderr.writeln('FAIL: assetutil --info $car: ${result.stderr}');
    exit(1);
  }
  final names = <String, Set<String>>{};
  for (final entry in json.decode(result.stdout as String) as List<dynamic>) {
    final map = entry as Map<String, dynamic>;
    final name = map['Name'];
    if (name is String) {
      names.putIfAbsent(name, () => <String>{}).add('${map['AssetType']}');
    }
  }
  return names;
}

Map<String, dynamic> _plist(String path) {
  final result = Process.runSync('plutil', [
    '-convert',
    'json',
    '-o',
    '-',
    path,
  ], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    stderr.writeln('FAIL: could not read $path: ${result.stderr}');
    exit(1);
  }
  return json.decode(result.stdout as String) as Map<String, dynamic>;
}

void _checkBundle(
  String label,
  String resources,
  String infoPlist, {
  required bool ios,
}) {
  final names = _catalog('$resources/Assets.car');
  print('$label Assets.car: ${(names.keys.toList()..sort()).join(', ')}');
  _check(
    names['BrandColor']?.contains('Color') ?? false,
    '$label: BrandColor is a colour in Assets.car',
  );
  _check(
    names['BrandBadge']?.contains('Image') ?? false,
    '$label: BrandBadge is an image in Assets.car',
  );
  _check(names.containsKey('AppIcon'), '$label: AppIcon is in Assets.car');
  _check(!names.containsKey('AppIcon-dev'), '$label: AppIcon-dev is left out');
  if (ios) {
    _check(
      names.containsKey('LaunchImage'),
      '$label: LaunchImage is in Assets.car',
    );
  }

  final info = _plist(infoPlist);
  _check(
    info['NSAccentColorName'] == 'BrandColor',
    '$label: NSAccentColorName is BrandColor',
  );
  if (ios) {
    // iPhone and iPad, as flutter create's TARGETED_DEVICE_FAMILY = "1,2"
    // (#408), with the template's icon set: its 76x76@1x iPad icon is left
    // out of a copy, the @2x one stays.
    final families = jsonEncode(info['UIDeviceFamily']);
    _check(families == '[1,2]', '$label: UIDeviceFamily is [1,2] ($families)');
    _check(
      File('$resources/AppIcon76x76@2x~ipad.png').existsSync(),
      '$label: the iPad icon AppIcon76x76@2x~ipad.png is in the app',
    );
    _check(
      !File('$resources/AppIcon76x76~ipad.png').existsSync(),
      '$label: the 76x76@1x iPad icon is left out',
    );
    final ipadIcons = info['CFBundleIcons~ipad'] as Map<String, dynamic>?;
    final ipadPrimary =
        ipadIcons?['CFBundlePrimaryIcon'] as Map<String, dynamic>?;
    _check(
      ipadPrimary?['CFBundleIconName'] == 'AppIcon',
      '$label: CFBundleIcons~ipad names AppIcon',
    );
    _check(
      info['UISupportedInterfaceOrientations~ipad'] is List,
      "$label: the template's UISupportedInterfaceOrientations~ipad stays",
    );
    final icons = info['CFBundleIcons'] as Map<String, dynamic>?;
    final primary = icons?['CFBundlePrimaryIcon'] as Map<String, dynamic>?;
    _check(
      primary?['CFBundleIconName'] == 'AppIcon',
      '$label: actool named AppIcon in the Info.plist',
    );
    _check(
      icons?['CFBundleAlternateIcons'] == null,
      '$label: no alternate icons',
    );
  } else {
    _check(
      info['CFBundleIconName'] == 'AppIcon',
      '$label: actool named AppIcon in the Info.plist',
    );
  }
}

void main() {
  final testSrcDir = Platform.environment['TEST_SRCDIR'];
  final testWorkspace = Platform.environment['TEST_WORKSPACE'];
  if (testSrcDir == null || testWorkspace == null) {
    stderr.writeln('Missing TEST_SRCDIR or TEST_WORKSPACE env vars');
    exit(1);
  }
  final tmp = Directory.systemTemp.createTempSync('hello_world_asset_catalog_');
  try {
    for (final (label, zip) in [
      ('iOS', '$testSrcDir/$testWorkspace/hello_world_ios.ipa'),
      ('macOS', '$testSrcDir/$testWorkspace/hello_world_macos.zip'),
    ]) {
      final out = '${tmp.path}/$label';
      final unzip = Process.runSync('unzip', ['-q', zip, '-d', out]);
      if (unzip.exitCode != 0) {
        stderr.writeln('FAIL: unzip $zip: ${unzip.stderr}');
        exit(1);
      }
      if (label == 'iOS') {
        final app = '$out/Payload/Hello World.app';
        _checkBundle(label, app, '$app/Info.plist', ios: true);
      } else {
        final contents = '$out/Hello World.app/Contents';
        _checkBundle(
          label,
          '$contents/Resources',
          '$contents/Info.plist',
          ios: false,
        );
      }
    }
  } finally {
    tmp.deleteSync(recursive: true);
  }
  if (_failed) exit(1);
  print('PASS: both bundles carry the whole Runner asset catalog');
}
