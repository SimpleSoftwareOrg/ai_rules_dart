/// Subtracts two integers in C, in a library the package's own build hook
/// builds.
@DefaultAsset('package:native_sub/native_sub.dart')
library;

import 'dart:ffi';

/// `a - b`, computed by the package's native library.
@Native<Int32 Function(Int32, Int32)>()
external int subtract(int a, int b);
