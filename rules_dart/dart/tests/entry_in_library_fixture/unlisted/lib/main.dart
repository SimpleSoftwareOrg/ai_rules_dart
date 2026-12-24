import 'dart:io';

// The relative import is what this fixture is about.
// ignore: always_use_package_imports
import 'src/words.dart';

void main() {
  // The front end names a file of a package's `lib/` by its `package:` URI.
  // An executable has no such frame to show.
  final frame = StackTrace.current.toString();
  if (frame.contains('org-dartlang')) {
    throw StateError('`main` runs under another URI:\n$frame');
  }
  stdout.writeln(words());
}
