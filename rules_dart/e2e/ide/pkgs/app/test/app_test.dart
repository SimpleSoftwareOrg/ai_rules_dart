import 'package:app/app.dart';
import 'package:models/models.dart';
import 'package:test/test.dart';

void main() {
  test('round-trips generated User JSON and greets via core', () {
    final user = User.fromJson(<String, Object?>{'id': 42, 'name': 'Ada'});
    expect(user.toJson(), <String, Object?>{'id': 42, 'name': 'Ada'});
    expect(greetUser(user), 'Hello, Ada! (#42)');
  });
}
