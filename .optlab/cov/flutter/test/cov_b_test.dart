import 'package:counter/cov/logic.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('other paths', () {
    expect(classify(-1), -1);
    expect(loop(2), 1);
    expect(partFn(0), 0);
  });
}
