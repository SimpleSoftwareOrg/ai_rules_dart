@Tags(['alpha'])
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _DirtyHttpOverrides extends HttpOverrides {}

void main() {
  testWidgets('mutates surface size', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 800));
  });

  // Mutate globals outside testWidgets so testWidgets' own teardown invariants
  // do not mask whether flutter_test_group resets them between files.
  test('mutates global state', () {
    Directory.current = Directory.systemTemp;
    timeDilation = 5.0;
    debugPrint = (String? message, {int? wrapWidth}) {};
    debugDisableShadows = true;
    FlutterError.onError = (_) {};
    ErrorWidget.builder = (_) => const SizedBox.shrink();
    HttpOverrides.global = _DirtyHttpOverrides();
    expect(Directory.current.path, isNotEmpty);
  });
}
