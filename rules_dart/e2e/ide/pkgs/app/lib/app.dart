import 'package:core/core.dart';
import 'package:models/models.dart';

String greetUser(User user) => '${formatGreeting(user.name)} (#${user.id})';
