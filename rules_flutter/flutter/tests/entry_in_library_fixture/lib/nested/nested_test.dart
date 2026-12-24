import 'package:entry_in_library_fixture/words.dart';

void main() {
  if (words() != 'words') {
    throw StateError(
      'Expected the library in the enclosing lib/, got ${words()}',
    );
  }
}
