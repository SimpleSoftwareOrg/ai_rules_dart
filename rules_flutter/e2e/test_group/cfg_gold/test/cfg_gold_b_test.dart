import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';

void main() {
  testWidgets('config goldenFileComparator wins in second file', (
    tester,
  ) async {
    expect(goldenFileComparator, isA<ConfigGoldenComparator>());
  });
}
