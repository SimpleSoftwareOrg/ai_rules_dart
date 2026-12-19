import 'package:executable_defines_lists_b/lists_b.dart';

/// Environment key `A`, then `B` through the dependency.
// ignore: do_not_use_environment
const String ab =
    '${String.fromEnvironment('A', defaultValue: 'unset')}/$listedB';
