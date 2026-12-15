import 'package:covdart/covdart.dart';
import 'package:test/test.dart';

void main() {
  test('logic', () {
    expect(classify(5), 1);
    expect(classify(0), 0);
    expect(loop(3), 3);
    expect(partFn(2), 2);
    expect(ignoredFile(1), 2);
    expect(genFn(4), 4);
  });
}
