import 'package:app/app.dart';
import 'package:models/models.dart';

void main() {
  final user = User(id: 1, name: 'Ada');
  print(greetUser(user));
}
