import 'package:locked/plain.dart';

/// Uses the library of `locked` that does not read the flavor.
int lockedUser() => lockedPlain() + 1;
