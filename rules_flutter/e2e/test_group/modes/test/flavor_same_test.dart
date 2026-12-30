import 'package:flutter_test/flutter_test.dart';
import 'package:test_group_modes/flavor_same.dart';

void main() {
  test('same library with another flavor setting', () {
    expect(flavorSame(), 'same');
  });
}
