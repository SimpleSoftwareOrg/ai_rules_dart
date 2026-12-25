import 'package:test/test.dart';
import 'package:wrapper/leaf.dart';

void main() {
  test('leaf', () => expect(wrapperLeaf(), isNonNegative));
}
