/// A second integration-test entry in a sibling package importing transitive `leaf`.
library;

import 'package:leaf/leaf.dart';

void main() {
  assert(leaf > 0);
}
