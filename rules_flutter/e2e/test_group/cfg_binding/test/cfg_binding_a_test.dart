import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'flutter_test_config.dart';

void main() {
  testWidgets('finds the binding of the config, file a', (tester) async {
    expect(tester.binding, isA<ConfigBinding>());
    await tester.pumpWidget(const SizedBox());
  });
}
