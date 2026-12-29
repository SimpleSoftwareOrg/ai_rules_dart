import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'async hang times out',
    () async => Completer<void>().future,
    timeout: const Timeout(Duration(seconds: 2)),
  );
}
