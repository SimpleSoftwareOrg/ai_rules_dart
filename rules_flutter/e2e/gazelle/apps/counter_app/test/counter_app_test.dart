import 'package:counter_app/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('CounterScreen renders monorepo packages and plugin state', (
    WidgetTester tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{'count': 9});
    final saved = await loadSavedCount();
    await tester.pumpWidget(CounterScreen(count: saved));
    expect(find.text('counter/9'), findsNWidgets(2));
    expect(find.text('shared:9'), findsOneWidget);
    expect(find.text('from-outside-pkg'), findsOneWidget);
    expect(find.text('badge-plugin'), findsOneWidget);
  });
}
