@TestOn('browser')
library;

import 'package:test/test.dart';
import 'package:web_test/late_part.dart' deferred as late_part;

void main() {
  test('refuses a deferred library that is not loaded', () {
    expect(() => late_part.greet(), throwsA(isA<Error>()));
  });

  test('loads a deferred library', () async {
    await late_part.loadLibrary();
    expect(late_part.greet(), 'late');
  });
}
