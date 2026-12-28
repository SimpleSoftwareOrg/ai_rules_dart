import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('is not the one that loads', () {});

  tearDownAll(() {
    final font = Future<ByteData>(() => ByteData(0));
    unawaited((FontLoader('Unawaited')..addFont(font)).load());
  });
}
