import 'package:covdart/src/logic.dart';
import 'package:test/test.dart';

void main() {
  test('other paths', () {
    expect(classify(-1), -1);
    expect(loop(2), 1);
    expect(partFn(0), 0);
  });
}
