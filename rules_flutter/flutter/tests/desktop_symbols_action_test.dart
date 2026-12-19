/// Verifies `<name>_symbols` action execution and missing-symbols diagnostic.

library;

import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main() {
  test('desktop _symbols materializes .symbols and .obfuscation_map.json', () {
    final runfiles = Runfiles.create();
    final String rawPaths = Platform.environment['LINUX_RELEASE_SYMBOLS'] ?? '';
    final List<String> rlocs = rawPaths
        .split(' ')
        .where((String s) => s.isNotEmpty)
        .toList();
    expect(rlocs.length, equals(2));

    String? symPath;
    String? mapPath;
    for (final rloc in rlocs) {
      final String resolved = runfiles.rlocation(rloc);
      expect(resolved, isNotEmpty, reason: 'Could not resolve $rloc');
      if (rloc.endsWith('.symbols')) {
        symPath = resolved;
      } else if (rloc.endsWith('.obfuscation_map.json')) {
        mapPath = resolved;
      }
    }
    expect(symPath, isNotNull);
    expect(mapPath, isNotNull);
    expect(File(symPath!).readAsStringSync(), contains('SYM:linux-x64'));
    expect(File(mapPath!).readAsStringSync(), contains('MyApp'));
  });

  test('missing-symbols helper prints diagnostic and fails non-zero', () {
    final runfiles = Runfiles.create();
    final String toolRloc = Platform.environment['SYMBOLS_TOOL'] ?? '';
    final String toolPath = runfiles.rlocation(toolRloc);
    expect(toolPath, isNotEmpty, reason: 'Missing SYMBOLS_TOOL rlocation');

    final ProcessResult result = Process.runSync(toolPath, <String>[
      'fail',
      '//:app_symbols: no Dart symbols were emitted because split_debug_info is off; set split_debug_info = True on :app.',
    ]);
    expect(result.exitCode, isNonZero);
    expect(
      result.stderr.toString(),
      contains('set split_debug_info = True on :app'),
    );
  });
}
