import 'package:ext_gen_root/ext_gen_root.dart';
import 'package:ext_gen_sub/ext_gen_sub.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'external Bazel module packages with generated Dart sources resolve',
    () {
      expect(rootGreeting(), 'hello from ext_gen_root');
      expect(readSubGenerated(), 'hello from ext_gen_sub');
    },
  );
}
