import 'package:test/test.dart';

// `pairwiseCompare` throws on an element of another type before
// `package:matcher` 0.12.19, where it is a mismatch.
void main() {
  test('an element of another type is a mismatch', () {
    expect([
      'one',
    ], isNot(pairwiseCompare<int, int>([1], (a, b) => a == b, 'equal to')));
  });
}
