import 'package:incremental_plain/plain_a.dart';
import 'package:incremental_set/set_a.dart';

void main() {
  if (plainA(5) <= 0) {
    throw StateError('unexpected plainA(5)');
  }
  if (setA(5) <= 0) {
    throw StateError('unexpected setA(5)');
  }
}
