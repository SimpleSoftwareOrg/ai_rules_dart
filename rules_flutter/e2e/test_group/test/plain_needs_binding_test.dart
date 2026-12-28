import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('needs a binding and creates none', () {
    expect(ServicesBinding.instance.channelBuffers, isNotNull);
  });
}
