import 'package:shared_models/shared_models.dart';
import 'package:test/test.dart';

void main() {
  test('SharedCounter holds value', () {
    const counter = SharedCounter(42);
    expect(counter.value, 42);
  });
}
