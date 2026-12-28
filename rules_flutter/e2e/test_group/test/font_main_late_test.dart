import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Timer(const Duration(milliseconds: 300), () {
    (FontLoader('MainLate')..addFont(Future.value(ByteData(0)))).load();
  });

  test('ends before main() loads', () {});
}
