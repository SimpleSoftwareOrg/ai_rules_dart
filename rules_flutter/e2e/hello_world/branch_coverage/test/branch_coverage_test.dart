import 'package:branch_coverage/branch_logic.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('calls branchValue with a positive value', () {
    expect(branchValue(1), 2);
  });
}
