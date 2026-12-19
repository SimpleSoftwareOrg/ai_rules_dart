import 'package:bad_lib/bad_lib.dart';

void main() {
  if (badLib.isEmpty) {
    throw StateError('empty');
  }
}
