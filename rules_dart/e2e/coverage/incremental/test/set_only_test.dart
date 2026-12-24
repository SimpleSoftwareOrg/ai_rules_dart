import 'package:incremental_set/set_a.dart';

void main() {
  if (setA(5) <= 0) {
    throw StateError('unexpected setA(5)');
  }
}
