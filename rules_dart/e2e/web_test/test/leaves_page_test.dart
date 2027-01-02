@TestOn('browser')
library;

import 'package:test/test.dart';
import 'package:web/web.dart';

/// Takes the page of `package:test` away, and with it the browser of a group.
void main() {
  window.top!.location.href = 'about:blank';
}
