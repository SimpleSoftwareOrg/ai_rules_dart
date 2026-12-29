@Tags(['beta'])
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('sees clean reset state', (tester) async {
    final TestWidgetsFlutterBinding binding =
        WidgetsBinding.instance as TestWidgetsFlutterBinding;
    expect(
      tester.view.physicalSize / tester.view.devicePixelRatio,
      const Size(800, 600),
    );
    expect(File('pubspec.yaml').existsSync(), isTrue);
    expect(timeDilation, 1.0);
    expect(identical(debugPrint, binding.debugPrintOverride), isTrue);
    expect(debugDisableShadows, binding.disableShadows);
    expect(
      HttpOverrides.current?.runtimeType.toString(),
      isNot('_DirtyHttpOverrides'),
    );
    expect(
      (goldenFileComparator as LocalFileComparator).basedir.path,
      endsWith('/test/'),
    );
    await tester.pumpWidget(
      const Text('clean', textDirection: TextDirection.ltr),
    );
    expect(find.text('clean'), findsOneWidget);

    // Dart 3.7 and later refuse to read `_`: this file keeps the version of the pubspec.
    const _ = 1;
    // ignore: no_wildcard_variable_uses
    expect(_, 1);
  });
}
