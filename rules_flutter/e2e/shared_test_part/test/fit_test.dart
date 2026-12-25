import 'dart:io';

import 'package:big/a0.dart';
import 'package:big/a20.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'flavor',
    () => expect(
      flavor(),
      const String.fromEnvironment('flavor', defaultValue: 'none'),
    ),
  );
  test(
    'version',
    () => expect('${version()}', File('version.txt').readAsStringSync().trim()),
  );
  test('reach', () {
    expect(A0().v(2), isNonNegative);
    expect(checkCycle(), isPositive);
    expect(flutterDebug(), isA<bool>());
  });
  testWidgets('widget uses part', (WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Text('v=${version()} f=${flavor()}'),
      ),
    );
    expect(find.textContaining('v='), findsOneWidget);
  });
}
