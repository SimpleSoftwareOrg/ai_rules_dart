import 'package:test/test.dart';
import 'package:v2_15_1/json_ser.dart';

void main() {
  test('User and Address round-trip with build_runner 2.15.1', () {
    final user = User(
      id: 7,
      displayName: 'Ada',
      createdAt: DateTime.utc(2026, 1, 2),
      addresses: [Address(streetLine: '1 Main', city: 'Sofia')],
      tags: {'dart'},
    );
    final decoded = User.fromJson(user.toJson());
    expect(decoded.id, 7);
    expect(decoded.displayName, 'Ada');
    expect(decoded.addresses.single.city, 'Sofia');
    expect(decoded.score, 0.5);
  });
}
