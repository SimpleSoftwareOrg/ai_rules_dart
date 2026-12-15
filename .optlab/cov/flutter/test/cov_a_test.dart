import 'package:counter/cov/gen.g.dart';
import 'package:counter/cov/ignored_file.dart';
import 'package:counter/cov/logic.dart';
import 'package:counter/cov/widget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the label shows the class', (WidgetTester tester) async {
    await tester.pumpWidget(const CovLabel(5));
    expect(find.text('value 1'), findsOneWidget);
  });
  test('logic', () {
    expect(classify(5), 1);
    expect(classify(0), 0);
    expect(loop(3), 3);
    expect(partFn(2), 2);
    expect(ignoredFile(1), 2);
    expect(genFn(4), 4);
  });
}
