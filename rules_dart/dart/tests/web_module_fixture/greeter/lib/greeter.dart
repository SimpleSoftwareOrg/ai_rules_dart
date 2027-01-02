import 'package:web_base/base.dart';

/// Greets one name.
class Greeter with Named {
  /// Greets [name].
  const Greeter(this.name);

  @override
  final String name;
}
