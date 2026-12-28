import 'package:test/test.dart';

void main() {
  test('passes with an analysis finding and a format finding', () {
    final unused = 1;
    expect(1+1, equals(2));
  });
}
