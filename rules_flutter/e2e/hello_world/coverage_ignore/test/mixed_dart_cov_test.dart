import 'package:mixed_dart/mixed_dart.dart';
import 'package:test/test.dart';

void main() {
  test('computePure returns Pure(3)', () async {
    expect((await computePure()).value, 3);
  });
}
