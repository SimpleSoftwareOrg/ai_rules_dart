import 'package:core/core.dart';
import 'package:test/test.dart';

void main() {
  test('formatCounterLabel formats path-joined counter', () {
    expect(formatCounterLabel(3), 'counter/3');
  });
}
