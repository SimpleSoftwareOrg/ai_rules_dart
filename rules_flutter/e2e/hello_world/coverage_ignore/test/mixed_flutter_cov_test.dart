import 'package:coverage_ignore/cov_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mixed_flutter/mixed_flutter.dart';

import 'test_cov_helper.g.dart';

void main() {
  test(
    'exercises mixed_flutter, cov_logic, and generated test helper',
    () async {
      expect(await flutterValue(), 3);
      expect(classify(5), 1);
      expect(generatedTestHelper(2), 12);
    },
  );
}
