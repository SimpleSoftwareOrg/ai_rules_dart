import 'package:big/a75.dart';
import 'package:collection/collection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('leaf', () => expect(A75().v(2), isNonNegative));
  test(
    'collection',
    () => expect(const ListEquality<int>().equals([1], [1]), isTrue),
  );
}
