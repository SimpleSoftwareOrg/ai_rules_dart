import 'package:big/a20.dart';
import 'package:flutter_test/flutter_test.dart';

/// Compiles only with the dependency that `-c opt` selects.
void main() {
  test('has the dependency of its compilation mode', () {
    expect(version(), isPositive);
  });
}
