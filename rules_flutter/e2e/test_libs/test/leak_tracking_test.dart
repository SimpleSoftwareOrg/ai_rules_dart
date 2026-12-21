import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:test_libs/main.dart';

void main() {
  testWidgets('leak tracking is on for widget tests', (tester) async {
    expect(LeakTesting.enabled, isTrue);
    await tester.pumpWidget(const CounterApp());
    expect(find.text('Count: 0'), findsOneWidget);
  });
}
