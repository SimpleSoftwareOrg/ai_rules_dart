import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

String _readRunfile(Runfiles runfiles, String envKey) {
  final String? rloc = Platform.environment[envKey];
  expect(rloc, isNotNull, reason: 'Missing env $envKey');
  final String resolved = runfiles.rlocation(rloc!);
  return File(resolved).readAsStringSync();
}

void main() {
  test('renders Info.plist and entitlements with substituted values', () {
    final runfiles = Runfiles.create();

    final String iosDiscovered = _readRunfile(runfiles, 'IOS_DISCOVERED_PLIST');
    expect(iosDiscovered, contains('<string>fr</string>'));
    expect(iosDiscovered, contains('<string>Maps &amp; Go</string>'));
    expect(iosDiscovered, contains('<string>AIzaSy-test-&amp;-key</string>'));
    expect(iosDiscovered, contains('<string>dev-default</string>'));
    expect(
      iosDiscovered,
      contains('<string>ios_discoveredRunner.SceneDelegate</string>'),
    );
    expect(iosDiscovered, contains(r'<string>$(EXECUTABLE_NAME)</string>'));
    expect(iosDiscovered, contains(r'<string>$(FLUTTER_BUILD_NAME)</string>'));

    final String iosEntitlements = _readRunfile(
      runfiles,
      'IOS_DISCOVERED_ENTITLEMENTS',
    );
    expect(iosEntitlements, contains('<string>group.example.shared</string>'));
    expect(
      iosEntitlements,
      contains(r'<string>$(AppIdentifierPrefix)$(CFBundleIdentifier)</string>'),
    );
    expect(
      iosEntitlements,
      contains('<string>applinks:app.example.com</string>'),
    );

    final String iosCustom = _readRunfile(runfiles, 'IOS_CUSTOM_PLIST');
    expect(iosCustom, contains('<string>en</string>'));
    expect(iosCustom, contains('<string>custom-ios</string>'));
    expect(iosCustom, contains('<string>AIzaSy-test-&amp;-key</string>'));

    final String macosDiscovered = _readRunfile(
      runfiles,
      'MACOS_DISCOVERED_PLIST',
    );
    expect(macosDiscovered, contains('<string>de</string>'));
    expect(macosDiscovered, contains('<string>Mac &amp; Cheese</string>'));
    expect(macosDiscovered, contains('<string>AIzaSy-test-&amp;-key</string>'));
    expect(macosDiscovered, contains('<string>12.0</string>'));
    expect(macosDiscovered, contains('<string></string>'));
    expect(macosDiscovered, contains(r'<string>$(PRODUCT_NAME)</string>'));

    final String macosEntitlements = _readRunfile(
      runfiles,
      'MACOS_DISCOVERED_ENTITLEMENTS',
    );
    expect(
      macosEntitlements,
      contains('<string>group.example.shared</string>'),
    );
    expect(
      macosEntitlements,
      contains('<string>applinks:mac.example.com</string>'),
    );

    final String macosCustom = _readRunfile(runfiles, 'MACOS_CUSTOM_PLIST');
    expect(macosCustom, contains('<string>en</string>'));
    expect(macosCustom, contains('<string>custom-macos</string>'));

    final String standalone = _readRunfile(runfiles, 'STANDALONE_PLIST');
    expect(
      standalone,
      contains(r'<string>$(DEVELOPMENT_LANGUAGE)</string>'),
    );
    expect(standalone, contains('<string>widget &lt;1&gt;</string>'));
    expect(standalone, contains('<string>AIzaSy-test-&amp;-key</string>'));
  });
}
