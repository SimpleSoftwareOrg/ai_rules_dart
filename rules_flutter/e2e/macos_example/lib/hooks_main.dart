// The app of :app_hooks. It calls into two packages whose native code
// reaches a macOS app through build hooks, and prints what they returned:
// `macos_example_hooks sqlite=HELLO objc=hello`.
//
// * sqlite3: `upper()` over a bound parameter, in the bundled
//   libsqlite3.dylib (rules_dart's replacement of sqlite3's hook on Apple
//   OSes).
// * objective_c: a Dart string through an `NSString` and back, through
//   objective_c.dylib, which objective_c's own build hook compiled on the Mac.
import 'package:flutter/material.dart';
import 'package:objective_c/objective_c.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  final line = summary();
  // verify_macos_hooks_app_test reads this line off the app's stdout.
  debugPrint(line);
  runApp(
    MaterialApp(
      home: Scaffold(body: Center(child: Text(line))),
    ),
  );
}

/// What each package's native code returned, or the error.
String summary() {
  try {
    final db = sqlite3.openInMemory();
    final String echo;
    try {
      echo =
          db.select('select upper(?) as echo', ['hello']).single['echo']
              as String;
    } finally {
      db.dispose();
    }
    final objc = 'hello'.toNSString().toDartString();
    return 'macos_example_hooks sqlite=$echo objc=$objc';
  } on Object catch (e) {
    // A library that fails to load throws an Error; record it for the test.
    return 'macos_example_hooks error $e';
  }
}
