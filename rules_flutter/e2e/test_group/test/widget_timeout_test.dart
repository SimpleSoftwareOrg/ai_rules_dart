import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('has a timeout of its own', (tester) async {
    await tester.pumpWidget(
      const Text('timeout', textDirection: TextDirection.ltr),
    );
    expect(find.text('timeout'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
