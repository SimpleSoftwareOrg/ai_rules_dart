import 'package:pkg_a/a_top.dart';

/// Reads a library from the cross-package cycle fixture.
String consumeCycle() => aTopValue();
