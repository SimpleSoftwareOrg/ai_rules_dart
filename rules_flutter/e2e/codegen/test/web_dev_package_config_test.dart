import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  test('flutter_dev_files exposes pub_packages matching the web bundle', () {
    final runfiles = Runfiles.create();

    // 1. Verify the built web bundle includes CupertinoIcons from pubspec.
    final webAppPath = runfiles.rlocation(Platform.environment['WEB_APP']!);
    final fontManifestFile = File('$webAppPath/assets/FontManifest.json');
    expect(fontManifestFile.existsSync(), isTrue);
    final fontManifest = (jsonDecode(
      fontManifestFile.readAsStringSync(),
    ) as List<Object?>).cast<Map<String, Object?>>();
    final cupertinoFamily = fontManifest.firstWhere(
      (f) => f['family'] == 'packages/cupertino_icons/CupertinoIcons',
    );
    final cupertinoFonts = (cupertinoFamily['fonts']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final cupertinoAsset = cupertinoFonts.first['asset']! as String;
    expect(
      cupertinoAsset,
      'packages/cupertino_icons/assets/CupertinoIcons.ttf',
    );
    expect(File('$webAppPath/assets/$cupertinoAsset').existsSync(), isTrue);

    // 2. Verify both explicit pub_packages (@deps//packages) and default
    // (@deps//packages:main via project_pub_packages) emit pubPackagesFile
    // with cupertino_icons, while the deps-only package_config lacks it —
    // for flutter_application and flutter_web_bundle alike.
    for (final variant
        in <({String envKey, bool expectDevInPubPackages, bool expectWeb})>[
          (
            envKey: 'APP_DEV_FILES',
            expectDevInPubPackages: true,
            expectWeb: false,
          ),
          (
            envKey: 'APP_DEFAULT_PUB_DEV_FILES',
            expectDevInPubPackages: false,
            expectWeb: false,
          ),
          (
            envKey: 'WEB_DEV_FILES',
            expectDevInPubPackages: true,
            expectWeb: true,
          ),
        ]) {
      final aspectFiles = Platform.environment[variant.envKey]!
          .split(' ')
          .map((r) => File(runfiles.rlocation(r)))
          .toList();

      final recordFile = aspectFiles.firstWhere(
        (f) => f.path.endsWith('.flutter_stock_dev.json'),
      );
      final record =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      expect(record['web'], variant.expectWeb);
      if (variant.expectWeb) {
        expect(record['kernel'], isNull);
        expect(record['main'], 'lib/main.dart');
      }
      final pubPkgsRel = record['pubPackagesFile'] as String?;
      expect(pubPkgsRel, isNotNull);

      final pkgCfgFile = aspectFiles.firstWhere(
        (f) => f.path.endsWith('.package_config.json'),
      );
      final depsOnlyConfig =
          jsonDecode(pkgCfgFile.readAsStringSync()) as Map<String, Object?>;
      final depsOnlyByName = <String, Map<String, Object?>>{
        for (final p
            in (depsOnlyConfig['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p,
      };
      expect(depsOnlyByName, isNot(contains('cupertino_icons')));
      expect(depsOnlyByName['codegen_e2e']?['rootUri'], 'org-dartlang-app:///');

      final pubPkgsFile = aspectFiles.firstWhere(
        (f) => f.path.endsWith('.flutter_stock_dev_pub_packages.jsonl'),
      );
      final pubPkgsByName = <String, Map<String, Object?>>{
        for (final line in const LineSplitter().convert(
          pubPkgsFile.readAsStringSync(),
        ))
          if (line.isNotEmpty)
            for (final entry in <Map<String, Object?>>[
              jsonDecode(line) as Map<String, Object?>,
            ])
              entry['name']! as String: entry,
      };
      expect(pubPkgsByName, contains('cupertino_icons'));
      expect(
        pubPkgsByName['cupertino_icons']?['root'],
        startsWith('external/'),
      );
      expect(
        pubPkgsByName['cupertino_icons']?['root'],
        endsWith('__cupertino_icons'),
      );
      expect(
        pubPkgsByName.containsKey('very_good_analysis'),
        variant.expectDevInPubPackages,
      );
    }
  });
}
