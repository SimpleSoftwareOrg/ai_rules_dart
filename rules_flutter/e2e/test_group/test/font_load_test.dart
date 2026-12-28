import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('loads a font', () async {
    final loader = FontLoader('GroupFont')
      ..addFont(Future.value(ByteData(0)));
    await loader.load();
  });
}
