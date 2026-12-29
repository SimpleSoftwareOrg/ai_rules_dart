import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('passes then throws late', () {
    Timer(const Duration(milliseconds: 120), () {
      throw StateError('late boom from A');
    });
    expect(1, 1);
  });
}
