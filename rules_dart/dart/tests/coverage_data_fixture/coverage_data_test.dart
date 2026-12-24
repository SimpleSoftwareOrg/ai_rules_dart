import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const _package = 'dart/tests/coverage_data_fixture';
const _source = '$_package/lib/ignored.dart';

Map<String, dynamic> _ignores(String subject) {
  final String workspace = Platform.environment['TEST_WORKSPACE'] ?? '_main';
  final String path = Runfiles.create().rlocation(
    '$workspace/$_package/${subject}_subject.coverage_ignores.json',
  );
  return jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final List<String> subjects = Platform.environment['SUBJECTS']!.split(',');

  for (final String subject in subjects.where((name) => name != 'checked_in')) {
    test('every source is read with a possible program: $subject', () {
      final Map<String, dynamic> ignores = _ignores(subject);
      expect(ignores[_source], {
        '2': 'int ignored() => 1; // coverage:ignore-line',
      });
      expect(ignores.values, isNot(contains(null)));
    });
  }

  test(
    'with other checked-in data only the sources of the kernel are read',
    () {
      expect(subjects, contains('checked_in'));
      final Map<String, dynamic> ignores = _ignores('checked_in');
      expect(ignores, containsPair(_source, null));
    },
  );
}
