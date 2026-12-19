import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:runfiles/runfiles.dart';

void main() {
  test(
    'flutter_dev_files exposes hub path packages and spoke roots for flutter_dev',
    () {
      final runfiles = Runfiles.create();
      final recordFile = File(
        runfiles.rlocation('_main/hub_path_app.flutter_stock_dev.json'),
      );
      final pkgCfgFile = File(
        runfiles.rlocation('_main/hub_path_app.package_config.json'),
      );
      final pubPkgsFile = File(
        runfiles.rlocation(
          '_main/hub_path_app.flutter_stock_dev_pub_packages.jsonl',
        ),
      );
      final dillFile = File(runfiles.rlocation('_main/hub_path_app.dill'));

      final record =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      expect(record['pathPackages'], <String, Object?>{
        'counter_lib': 'packages/counter_lib',
        'counter_plugin': 'packages/counter_plugin',
      });

      final bazelConfig =
          jsonDecode(pkgCfgFile.readAsStringSync()) as Map<String, Object?>;
      final bazelByName = <String, Map<String, Object?>>{
        for (final Map<String, Object?> p
            in (bazelConfig['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p,
      };
      final counterLibRoot = bazelByName['counter_lib']!['rootUri']! as String;
      final counterPluginRoot =
          bazelByName['counter_plugin']!['rootUri']! as String;
      expect(counterLibRoot, startsWith('org-dartlang-app:///external/'));
      expect(counterLibRoot, endsWith('__counter_lib'));
      expect(counterPluginRoot, startsWith('org-dartlang-app:///external/'));
      expect(counterPluginRoot, endsWith('__counter_plugin'));

      final pubEntries = <String, Map<String, Object?>>{
        for (final String line in const LineSplitter().convert(
          pubPkgsFile.readAsStringSync(),
        ))
          if (line.isNotEmpty)
            for (final Map<String, Object?> e in <Map<String, Object?>>[
              jsonDecode(line) as Map<String, Object?>,
            ])
              e['name']! as String: e,
      };
      expect(
        pubEntries['counter_lib']?['root'],
        endsWith('__counter_lib'),
      );
      expect(
        pubEntries['counter_plugin']?['root'],
        endsWith('__counter_plugin'),
      );
      expect(dillFile.existsSync(), isTrue);
    },
  );
}
