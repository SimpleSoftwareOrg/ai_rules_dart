@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:test/test.dart';
import 'package:web/web.dart';
import 'package:web_test/dom_helpers.dart';

void main() {
  test('uses package:web in the browser', () {
    expect(documentElementTag(), 'HTML');
    expect(document.documentElement?.tagName, 'HTML');
  });

  test('passes values through dart:js_interop', () {
    final value = 'browser'.toJS;
    expect(value.toDart, 'browser');
  });
}
