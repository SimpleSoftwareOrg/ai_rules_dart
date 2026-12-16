import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  test('flutter_dev_files exposes external module generated Dart sources '
      'and package metadata', () {
    final runfiles = Runfiles.create();

    for (final variant in <({String envKey, String target, bool isWeb})>[
      (envKey: 'APP_DEV_FILES', target: '//:ext_gen_app', isWeb: false),
      (envKey: 'WEB_DEV_FILES', target: '//:ext_gen_web_app', isWeb: true),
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
      expect(record['web'], variant.isWeb);

      final pkgCfgFile = aspectFiles.firstWhere(
        (f) => f.path.endsWith('.package_config.json'),
      );
      final bazelConfig =
          jsonDecode(pkgCfgFile.readAsStringSync()) as Map<String, Object?>;
      final bazelByName = <String, Map<String, Object?>>{
        for (final p
            in (bazelConfig['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p,
      };
      final rootUri = bazelByName['ext_gen_root']!['rootUri']! as String;
      final subUri = bazelByName['ext_gen_sub']!['rootUri']! as String;
      final repoName = RegExp('^org-dartlang-app:///external/([^/]+)')
          .firstMatch(rootUri)!
          .group(1)!;
      expect(rootUri, 'org-dartlang-app:///external/$repoName');
      expect(subUri, 'org-dartlang-app:///external/$repoName/sub_pkg');

      final genJsonFiles = aspectFiles
          .where((f) => f.path.endsWith('.flutter_stock_dev_generated.json'))
          .toList();
      final allSources = <String, String>{};
      final allPackages = <String, Map<String, Object?>>{};
      for (final f in genJsonFiles) {
        final json = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
        final srcs = json['sources'] as Map<String, Object?>?;
        if (srcs != null) {
          srcs.forEach((k, v) => allSources[k] = v! as String);
        }
        final pkgs = json['packages'] as Map<String, Object?>?;
        if (pkgs != null) {
          pkgs.forEach((k, v) => allPackages[k] = v! as Map<String, Object?>);
        }
      }
      final rootGenRel = 'external/$repoName/lib/gen.dart';
      final subGenRel = 'external/$repoName/sub_pkg/lib/sub_gen.dart';
      expect(allSources, contains(rootGenRel));
      expect(allSources, contains(subGenRel));
      expect(allPackages[rootGenRel], <String, Object?>{
        'name': 'ext_gen_root',
        'root': 'external/$repoName',
      });
      expect(allPackages[subGenRel], <String, Object?>{
        'name': 'ext_gen_sub',
        'root': 'external/$repoName/sub_pkg',
      });

      final genDartRoot = aspectFiles.firstWhere(
        (f) => f.path.endsWith('/lib/gen.dart'),
      );
      final genDartSub = aspectFiles.firstWhere(
        (f) => f.path.endsWith('/sub_pkg/lib/sub_gen.dart'),
      );
      expect(genDartRoot.readAsStringSync(), contains('rootGreeting'));
      expect(genDartSub.readAsStringSync(), contains('subGeneratedValue'));
    }
  });
}
