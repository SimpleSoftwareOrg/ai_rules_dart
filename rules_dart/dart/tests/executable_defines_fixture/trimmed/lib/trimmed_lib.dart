import 'package:executable_defines_empty/empty_env_lib.dart';

/// Environment key declared in `env_keys`.
// ignore: do_not_use_environment
const String trimmedA = String.fromEnvironment('A', defaultValue: 'UNSET');

/// Computes a sample sum via `empty_env_lib`.
Future<int> compute() => sumValues(Stream.fromIterable([1, 2]));
