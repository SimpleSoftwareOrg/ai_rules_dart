import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wrapper/wrapper.dart';

void main() {
  test(
    'flavor',
    () => expect(
      wrapperFlavor(),
      const String.fromEnvironment('flavor', defaultValue: 'none'),
    ),
  );
  test(
    'version',
    () => expect(
      '${wrapperVersion()}',
      File('version.txt').readAsStringSync().trim(),
    ),
  );
  test('reach', () {
    expect(wrapperReach(), isNonNegative);
    expect(wrapperCheckCycle(), isPositive);
    expect(wrapperFlutterDebug(), isA<bool>());
  });
  testWidgets('widget uses inherited part', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Text('v=${wrapperVersion()} f=${wrapperFlavor()}'),
      ),
    );
    expect(find.textContaining('v='), findsOneWidget);
  });
}
