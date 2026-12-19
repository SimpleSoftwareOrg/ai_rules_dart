import 'package:test/test.dart';
import 'package:unused_pkg/unused_pkg.dart';

void main() {
  test('unusedGreeting still builds and passes test', () {
    expect(unusedGreeting(), 'unused');
  });
}
