import 'package:coverage_fixture/coverage_fixture.dart';
import 'package:coverage_fixture/ignored_file.dart';
import 'package:coverage_fixture/ignored_generated.dart';

/// Exercises only the positive path of `sign`, so its `n < 0` arm and
/// `neverCalledFixtureFunction` stay uncovered in the report, while exercising
/// code alongside `// coverage:ignore-*` directives.
void main() {
  _expect(sign(5), 1, 'sign(5)');
  _expect(sign(0), 0, 'sign(0)');
  _expect(ignoredBranchOrLine(5), 6, 'ignoredBranchOrLine(5)');
  _expect(ignoredFileFixture(3), 6, 'ignoredFileFixture(3)');
  _expect(ignoredGeneratedFixture(), 99, 'ignoredGeneratedFixture()');
}

void _expect(int actual, int expected, String what) {
  if (actual != expected) {
    throw StateError('$what: expected $expected, got $actual');
  }
}
