import 'package:flutter_test/flutter_test.dart';
import 'package:split/both.dart';
import 'package:split/uses_nothing.dart';

void main() {
  test('the source two libraries list is linked once', () {
    expect(usesNothing() + both(), 3);
  });
}
