@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/test.dart';
import 'package:web/web.dart';

/// Looks for what `leaves_state_test.dart` left in the same browser.
void main() {
  test('finds no storage, no cookie and no variable of another file', () {
    expect(window.localStorage.length, 0);
    expect(window.sessionStorage.length, 0);
    expect(document.cookie, isEmpty);
    expect(globalContext['left'], isNull);
  });

  test('says what is shared', () async {
    final databases = (await window.indexedDB.databases().toDart).toDart;
    final caches = (await window.caches.keys().toDart).toDart;
    final shared = [
      for (final database in databases) 'database ${database.name}',
      for (final cache in caches) 'cache ${cache.toDart}',
      if ((window.top! as JSObject)['left'] != null) 'variable of the top page',
    ];
    // The specification reads it: nothing is shared when the file runs alone.
    // ignore: avoid_print
    print('shared: ${shared.isEmpty ? 'nothing' : shared.join(', ')}');
  });
}
