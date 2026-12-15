import 'package:build_runner_e2e/root_model.dart';
import 'package:test/test.dart';

void main() {
  test('RootModel round-trips through JSON', () {
    final model = RootModel(id: 7, label: 'root');
    final decoded = RootModel.fromJson(model.toJson());
    expect(decoded.id, 7);
    expect(decoded.label, 'root');
  });
}
