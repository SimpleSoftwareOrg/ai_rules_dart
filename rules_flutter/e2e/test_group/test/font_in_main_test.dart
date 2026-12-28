import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  unawaited((FontLoader('Main')..addFont(Future.value(ByteData(0)))).load());

  test('is not the one that loads', () {});
}
