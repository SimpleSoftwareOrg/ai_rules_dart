import 'package:coverage_ignore/cov_logic.dart';
import 'package:coverage_ignore/ignored_file.dart';
import 'package:coverage_ignore/ignored_generated.freezed.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('exercises logic and ignored files', () {
    expect(classify(0), 0);
    expect(classify(5), 1);
    expect(hitButIgnored(3), 4);
    expect(ignoredFileHelper(2), 4);
    expect(ignoredGeneratedHelper(1), 11);
    expect(1 + 1, 2); // coverage:ignore-line
  });
}
