import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mutates surface size', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 800));
  });
}
