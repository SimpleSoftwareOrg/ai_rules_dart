import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:test_libs/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('increments the counter in headless Chrome', (tester) async {
    await tester.pumpWidget(const CounterApp());
    expect(find.text('Count: 0'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('increment_button')));
    await tester.pump();
    expect(find.text('Count: 1'), findsOneWidget);
  });
}
