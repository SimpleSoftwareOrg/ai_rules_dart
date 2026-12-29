import 'package:constants_only/sizes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the sizes are what the design says', () {
    expect(CardSize.width / CardSize.height, 1.6);
    expect(Density.comfortable.gap, 2 * Density.compact.gap);
  });
}
