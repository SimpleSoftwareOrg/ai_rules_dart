import 'package:big/a0.dart';
import 'package:big/a21.dart';
import 'package:big/a60.dart';

class A20 {
  int v(int n) => n <= 0 ? 20 : A21().v(n - 1);
}

// A function, as the compiler would copy a constant into the test's own kernel.
String flavor() => const String.fromEnvironment('flavor', defaultValue: 'none');

int version() => 1;

int checkCycle() => A0().v(1) + A20().v(1) + A60().v(1);
