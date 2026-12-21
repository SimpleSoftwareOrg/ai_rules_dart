import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

abstract class _Greeter {
  String greet(String name);
}

class _MockGreeter extends Mock implements _Greeter;

void main() {
  test('mocktail stubs and verifies a call', () {
    final greeter = _MockGreeter();
    when(() => greeter.greet(any())).thenReturn('Hello');

    expect(greeter.greet('Bazel'), 'Hello');
    verify(() => greeter.greet('Bazel')).called(1);
    verifyNever(() => greeter.greet('World'));
  });
}
