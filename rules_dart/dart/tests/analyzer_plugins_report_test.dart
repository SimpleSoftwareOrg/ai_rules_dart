import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

void main(List<String> args) {
  final rf = Runfiles.create();
  final reports = <String, String>{};
  for (final arg in args) {
    final int eq = arg.indexOf('=');
    final String key = arg.substring(0, eq);
    final String path = rf.rlocation(arg.substring(eq + 1));
    reports[key] = File(path).readAsStringSync();
  }

  String expectedWarning(String optionsFile, List<String> plugins) =>
      '$optionsFile lists analyzer plugins: ${plugins.join(', ')}.\n'
      'rules_dart does not run analyzer plugins, so their diagnostics are missing here.\n'
      'Set dart_analysis_config(ignore_plugins = True) to hide this.\n';

  for (final mode in ['summary', 'fallback']) {
    group(mode, () {
      test('top-level plugins map writes warning to dart_analyze report', () {
        final String content = reports['${mode}_top']!;
        expect(
          content,
          contains(
            expectedWarning(
              'dart/tests/analyzer_plugins_fixture/top/analysis_options.yaml',
              ['riverpod_lint'],
            ),
          ),
        );
      });

      test('include chain writes warning naming governing options file', () {
        final String content = reports['${mode}_rel_include']!;
        expect(
          content,
          contains(
            expectedWarning(
              'dart/tests/analyzer_plugins_fixture/rel_include/lib/sub/analysis_options.yaml',
              ['riverpod_lint'],
            ),
          ),
        );
      });

      test('ignore_plugins = True keeps dart_analyze report clean', () {
        expect(reports['${mode}_top_ignore'], 'analyzed\n');
      });

      test('empty plugins, legacy analyzer plugins, clean, and pub/unlisted deps produce no warning', () {
        for (final key in [
          'empty_val',
          'empty_map',
          'legacy',
          'clean',
          'uses_unlisted',
        ]) {
          expect(reports['${mode}_$key'], 'analyzed\n', reason: '$mode $key');
        }
      });
    });
  }
}
