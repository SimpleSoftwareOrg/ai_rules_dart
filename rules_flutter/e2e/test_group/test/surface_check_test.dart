import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('surface check a', (tester) async {
    expect(tester.binding.renderViews.first.size, const Size(800, 600));
  });
  testWidgets('surface check b', (tester) async {
    expect(tester.binding.renderViews.first.size, const Size(800, 600));
  });
  testWidgets('surface check c', (tester) async {
    expect(tester.binding.renderViews.first.size, const Size(800, 600));
  });
}
