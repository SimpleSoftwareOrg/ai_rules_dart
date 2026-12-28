import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('starts to load a font and ends before it', () {
    Timer(const Duration(milliseconds: 100), () {
      (FontLoader('Late')..addFont(Future.value(ByteData(0)))).load();
    });
  });
}
