import 'dart:convert';

import 'package:custom_release/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the bundle has the image', () async {
    final ByteData image = await rootBundle.load('assets/dot.png');
    // The PNG signature.
    expect(image.buffer.asUint8List(0, 4), <int>[0x89, 0x50, 0x4e, 0x47]);
  });

  test('the bundle has the font, in its manifest', () async {
    final List<dynamic> families =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List<dynamic>;
    expect(families, <dynamic>[
      <String, dynamic>{
        'family': 'CustomSans',
        'fonts': <dynamic>[
          <String, dynamic>{'asset': 'fonts/CustomSans-Regular.ttf'},
        ],
      },
    ]);
    final ByteData font = await rootBundle.load('fonts/CustomSans-Regular.ttf');
    expect(font.lengthInBytes, greaterThan(0));
  });

  testWidgets('the app shows the image and the text', (WidgetTester tester) async {
    await tester.pumpWidget(const CustomReleaseApp());
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Built on a custom release'), findsOneWidget);
  });
}
