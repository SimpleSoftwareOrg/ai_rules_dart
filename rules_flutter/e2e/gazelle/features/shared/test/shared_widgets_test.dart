import 'package:flutter_test/flutter_test.dart';
import 'package:shared_models/shared_models.dart';
import 'package:shared_widgets/shared_widgets.dart';

void main() {
  testWidgets('SharedTag renders counter', (WidgetTester tester) async {
    await tester.pumpWidget(const SharedTag(counter: SharedCounter(7)));
    expect(find.text('shared:7'), findsOneWidget);
  });
}
