import 'dart:async';
import 'dart:convert';

import 'package:alchemist/alchemist.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:test_libs/test_support.dart';

/// Loads the fonts in the test's asset bundle, turns leak tracking on, and
/// installs the default Alchemist config before the first test.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  LeakTesting.enable();
  await _loadBundledFonts();
  fontsLoadedByTestConfig = true;
  await AlchemistConfig.runWithConfig(
    config: const AlchemistConfig(),
    run: testMain,
  );
}

Future<void> _loadBundledFonts() async {
  final manifest = jsonDecode(
    await rootBundle.loadString('FontManifest.json'),
  ) as List<dynamic>;
  for (final dynamic entry in manifest) {
    final family = entry as Map<String, dynamic>;
    final loader = FontLoader(family['family']! as String);
    for (final dynamic font in family['fonts']! as List<dynamic>) {
      loader.addFont(
        rootBundle.load((font as Map<String, dynamic>)['asset']! as String),
      );
    }
    await loader.load();
  }
}
