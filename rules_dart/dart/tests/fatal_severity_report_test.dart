import 'dart:convert';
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

  for (final mode in ['summary', 'fallback']) {
    group(mode, () {
      test('clean target writes clean stamp', () {
        expect(reports['${mode}_clean'], 'analyzed\n');
      });

      test('fatal_infos = False writes non-failing info to report', () {
        final String content = reports['${mode}_info_only']!;
        expect(content, startsWith('analyzed\n'));
        expect(content, contains('info - '));
        expect(content, contains('avoid_print'));
        expect(
          content,
          contains('dart/tests/fatal_severity_fixture/lib/info_only.dart'),
        );
      });

      test('severity demoted to info passes under fatal_infos = False', () {
        final String content = reports['${mode}_override_info']!;
        expect(content, startsWith('analyzed\n'));
        expect(content, contains('info - '));
        expect(content, contains('dead_code'));
      });

      test('fatal_warnings = False writes warnings and infos to report', () {
        final String content = reports['${mode}_warn_and_info']!;
        expect(content, startsWith('analyzed\n'));
        expect(content, contains('warning - '));
        expect(content, contains('dead_code'));
        expect(content, contains('info - '));
        expect(content, contains('avoid_print'));
      });

      test(
        'severity promoted to warning passes under fatal_warnings = False',
        () {
          final String content = reports['${mode}_override_warn']!;
          expect(content, startsWith('analyzed\n'));
          expect(content, contains('warning - '));
          expect(content, contains('avoid_print'));
        },
      );

      test('baseline still tracks diagnostics when fatal_infos/fatal_warnings are False', () {
        final String content = reports['${mode}_baselined']!;
        expect(content, startsWith('analyzed\n'));
        expect(content, contains('avoid_print - baselined (1/1)'));
        expect(content, contains('dead_code - baselined (1/1)'));
      });
    });
  }

  test(
    'dart_fix still fixes infos when fatal_infos and fatal_warnings are False',
    () {
      final decoded =
          jsonDecode(reports['fix_manifest']!) as Map<String, Object?>;
      expect(decoded['dropped'], isEmpty);
      expect(decoded['fixed'], [
        {
          'staged': 'src/dart/tests/fatal_severity_fixture/lib/fixable.dart',
          'workspace': 'dart/tests/fatal_severity_fixture/lib/fixable.dart',
        },
      ]);
    },
  );
}
