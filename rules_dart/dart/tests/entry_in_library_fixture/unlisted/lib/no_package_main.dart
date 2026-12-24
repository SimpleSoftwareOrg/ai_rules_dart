import 'src/words.dart';

void main() {
  if (words() != 'from words') throw StateError(words());
}
