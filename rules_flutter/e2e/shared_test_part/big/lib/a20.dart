import 'package:big/a0.dart';
import 'package:big/a21.dart';
import 'package:big/a60.dart';
import 'package:big/main_trap.dart';
import 'package:flutter/foundation.dart';
// A target of its own, which the base of flutter_test holds too: `check_part` fails when the part takes it in.
// ignore: implementation_imports
import 'package:flutter/src/services/flavor.dart';

class A20 {
  int v(int n) => n <= 0 ? 20 : A21().v(n - 1);
}

// Functions, as the compiler would copy a constant into the test's own kernel.
String flavor() => const String.fromEnvironment('flavor', defaultValue: 'none');

int version() => 1;

/// What a failed `assert` in the shared cycle says.
String failedAssert(int n) {
  try {
    assert(n == 42);
  } on AssertionError catch (error) {
    return '$error';
  }
  return 'no assert failed';
}

bool flutterDebug() => kDebugMode;

String? flutterFlavor() => appFlavor;

int checkCycle() => A0().v(1) + A20().v(1) + A60().v(1) + trapTag();
