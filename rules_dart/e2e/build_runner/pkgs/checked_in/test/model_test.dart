import 'package:checked_in_pkg/model.dart';
import 'package:test/test.dart';

void main() {
  test('CheckedInModel builds from committed generated file', () {
    final model = CheckedInModel(id: 42, name: 'checked_in');
    final decoded = CheckedInModel.fromJson(model.toJson());
    expect(decoded.id, 42);
    expect(decoded.name, 'checked_in');
  });
}
