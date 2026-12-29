import 'package:flutter_test/flutter_test.dart';

import 'helper.dart';

void main() {
  test('helped b', () {
    visitors.add('b');
    expect(answer(), 1);
    expect(visitors.toSet(), hasLength(visitors.length));
  });
}
