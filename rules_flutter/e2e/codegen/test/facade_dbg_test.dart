import 'package:flutter_test/flutter_test.dart';
import 'package:unused_g/super_const.dart';

void main() {
  test('facade-only dbg tracked test resolves fastbuild outlines', () {
    // A fresh instance runs the constructor at run time, not at compile time.
    // ignore: prefer_const_constructors
    expect((superConst as Sub).value, Sub().value);
  });
}
