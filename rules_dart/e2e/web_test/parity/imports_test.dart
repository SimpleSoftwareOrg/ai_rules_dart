// What the tests see is printed, and the errors they provoke are caught.
// ignore_for_file: avoid_print
@TestOn('browser')
library;

import 'package:test/test.dart';

import 'src/deferred_part.dart' deferred as later;
import 'src/platform_other.dart'
    if (dart.library.io) 'src/platform_io.dart'
    if (dart.library.js_interop) 'src/platform_web.dart';

void show(String label, Object? value) => print('$label: $value');

void main() {
  test('a deferred library loads', () async {
    await later.loadLibrary();
    await later.loadLibrary();
    show('greeting', later.deferredGreeting('web'));
    show('list', later.deferredList);
    expect(later.deferredList, [0, 1, 4, 9]);
  });

  test('the conditional import picks the web file', () {
    show('platform', platformName);
    expect(platformName, 'web');
  });

  test('the environment says which libraries there are', () {
    for (final (name, value) in const [
      ('js_interop', bool.fromEnvironment('dart.library.js_interop')),
      ('html', bool.fromEnvironment('dart.library.html')),
      ('io', bool.fromEnvironment('dart.library.io')),
      ('isolate', bool.fromEnvironment('dart.library.isolate')),
      ('ffi', bool.fromEnvironment('dart.library.ffi')),
    ]) {
      show(name, value);
    }
    show('product', const bool.fromEnvironment('dart.vm.product'));
    show('a number that is not set', const int.fromEnvironment('nope'));
    expect(const bool.fromEnvironment('dart.library.io'), isFalse);
  });
}
