import 'package:path/path.dart' as p;
import 'package:shared_models/shared_models.dart';

String formatCounterLabel(int count) {
  final counter = SharedCounter(count);
  return p.posix.join('counter', '${counter.value}');
}
