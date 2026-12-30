/// Verifies where the iOS and the macOS bundle of `:plugin_app` carry the
/// plugins' privacy manifests (#564).
///
/// The report Xcode makes of an archive reads the files that are named
/// `PrivacyInfo.xcprivacy`, and no other. Each plugin that has one gets it in a
/// resource bundle of its own, and the app's own manifest stays at the root of
/// the app (iOS) or in `Contents/Resources` (macOS). Of the app's plugins,
/// `package_info_plus` and `url_launcher` have a manifest.
library;

import 'dart:convert';
import 'dart:io';

void main() {
  final tmp = Directory.systemTemp.createTempSync('privacy_test');
  try {
    final ios = _unpack(tmp, 'plugin_ios.ipa');
    _verify('$ios/Payload/plugin_ios.app', '', const [
      'package_info_plus_privacy.bundle',
      'url_launcher_ios_privacy.bundle',
    ]);
    final macos = _unpack(tmp, 'plugin_macos.zip');
    _verify('$macos/plugin_macos.app', 'Contents/Resources/', const [
      'package_info_plus_privacy.bundle',
      'url_launcher_macos_privacy.bundle',
    ]);
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

String _unpack(Directory tmp, String archive) {
  final out = '${tmp.path}/$archive';
  _run('unzip', ['-q', archive, '-d', out]);
  return out;
}

void _verify(String app, String resources, List<String> bundles) {
  // The engine brings a manifest of its own in its framework.
  final manifests = <String>[
    for (final f in Directory(
      app,
    ).listSync(recursive: true, followLinks: false))
      if (f is File && f.path.endsWith('.xcprivacy'))
        f.path.substring(app.length + 1),
  ].where((path) => !path.contains('Frameworks/')).toList()..sort();
  _same('the manifests of $app', manifests, [
    '${resources}PrivacyInfo.xcprivacy',
    for (final b in bundles) '$resources$b/PrivacyInfo.xcprivacy',
  ]);

  // The app's own declares one API, those of the plugins declare none.
  final own = _plist(
    '$app/${resources}PrivacyInfo.xcprivacy',
  )['NSPrivacyAccessedAPITypes'];
  _same("the app's own manifest", (own! as List<Object?>).length, 1);
  for (final b in bundles) {
    final type = _plist('$app/$resources$b/Info.plist')['CFBundlePackageType'];
    _same('the type of $b', type, 'BNDL');
  }
}

Map<String, Object?> _plist(String path) =>
    jsonDecode(_run('plutil', ['-convert', 'json', '-o', '-', path]))
        as Map<String, Object?>;

String _run(String tool, List<String> args) {
  final result = Process.runSync(tool, args);
  if (result.exitCode != 0) {
    throw StateError('$tool ${args.join(' ')} failed: ${result.stderr}');
  }
  return result.stdout as String;
}

void _same(String what, Object? actual, Object? expected) {
  if ('$actual' != '$expected') {
    throw StateError('$what: $actual, not $expected');
  }
}
