@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:test/test.dart';
import 'package:web/web.dart';

/// Leaves something in each place where a page can keep it, for
/// `looks_for_state_test.dart`, which runs after it in a group.
void main() {
  test('leaves state behind', () async {
    window.localStorage.setItem('left', 'yes');
    window.sessionStorage.setItem('left', 'yes');
    document.cookie = 'left=here';
    document.cookie = 'left=above; path=/';
    globalContext['left'] = 'yes'.toJS;
    (window.top! as JSObject)['left'] = 'yes'.toJS;
    await window.caches.open('left').toDart;
    await const EventStreamProvider<Event>('success')
        .forTarget(window.indexedDB.open('left'))
        .first;
    expect(document.cookie, contains('left=here'));
  });
}
