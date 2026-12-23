import 'package:test/test.dart';

// The opposite of `matcher_version_test.dart`: passes only with a
// `package:matcher` before 0.12.19.
void main() {
  test('an element of another type is an error', () {
    expect(
      () => expect([
        'one',
      ], isNot(pairwiseCompare<int, int>([1], (a, b) => a == b, 'equal to'))),
      throwsA(isA<TestFailure>()),
    );
  });
}
