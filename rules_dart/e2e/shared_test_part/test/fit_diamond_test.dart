import 'dart:io';

import 'package:test/test.dart';
import 'package:wrapper/wrapper.dart';
import 'package:wrapper2/wrapper2.dart';

void main() {
  test('flavor', () {
    const expected = String.fromEnvironment('flavor', defaultValue: 'none');
    expect(wrapperFlavor(), expected);
    expect(wrapper2Flavor(), expected);
  });
  test('version', () {
    final expected = File('version.txt').readAsStringSync().trim();
    expect('${wrapperVersion()}', expected);
    expect('${wrapper2Version()}', expected);
  });
  test('reach', () {
    expect(wrapperReach(), isNonNegative);
    expect(wrapper2Reach(), isNonNegative);
  });
}
