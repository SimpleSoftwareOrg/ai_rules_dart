import 'package:flutter_test/flutter_test.dart';
import 'package:wrapper/leaf.dart';

void main() {
  test('leaf', () => expect(wrapperLeaf(), isNonNegative));
}
