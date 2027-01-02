// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print, unnecessary_type_name_in_constructor
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:test/test.dart';

void show(String label, Object? value) => print('$label: $value');

@JS('JSON.stringify')
external String stringify(JSAny? value);

@JS('eval')
external JSAny? evaluate(String source);

@JS('Promise.resolve')
external JSPromise<JSAny?> resolved(JSAny? value);

extension type Point._(JSObject _) implements JSObject {
  external factory Point({int x, int y});
  external int get x;
  external set x(int v);
}

void main() {
  test('values cross and come back', () {
    show('string', 'a'.toJS.toDart);
    show('int', 7.toJS.toDartInt);
    show('double', 1.5.toJS.toDartDouble);
    show('bool', true.toJS.toDart);
    show('list', <JSAny>[1.toJS, 'b'.toJS].toJS.toDart.length);
    show('bytes', Uint8List.fromList([1, 2, 3]).toJS.toDart);
    expect(stringify(<JSAny>[1.toJS, 2.toJS].toJS), '[1,2]');
  });

  test('a static interop object literal', () {
    final p = Point(x: 1, y: 2)..x = 5;
    show('json', stringify(p));
    show('is JSObject', p.isA<JSObject>());
    expect(p.x, 5);
  });

  test('a Dart function called from JavaScript', () {
    final log = <int>[];
    globalContext['parityCallback'] = ((JSNumber n) {
      log.add(n.toDartInt);
    }).toJS;
    evaluate('[1, 2, 3].forEach((n) => parityCallback(n))');
    show('log', log);
    expect(log, [1, 2, 3]);
  });

  test('a promise', () async {
    final v = await resolved(42.toJS).toDart;
    show('promise', (v! as JSNumber).toDartInt);
    expect((v as JSNumber).toDartInt, 42);
  });

  test('an error thrown by JavaScript', () {
    try {
      evaluate('throw new Error("from js")');
      fail('the script must throw');
    } on Object catch (e) {
      show('caught', e);
    }
  });

  test('typeof and dynamic properties', () {
    final o = JSObject();
    o['k'] = 'v'.toJS;
    show('has k', o.has('k'));
    show('has z', o.has('z'));
    show('typeof', 1.toJS.typeofEquals('number'));
    show('undefined', evaluate('undefined'));
    show('null', evaluate('null'));
    expect((o['k']! as JSString).toDart, 'v');
  });
}
