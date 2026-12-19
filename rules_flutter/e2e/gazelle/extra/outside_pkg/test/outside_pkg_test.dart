import 'package:outside_pkg/outside_pkg.dart';
import 'package:test/test.dart';

void main() {
  test('outsideGreeting returns expected tag', () {
    expect(outsideGreeting(), 'from-outside-pkg');
  });
}
