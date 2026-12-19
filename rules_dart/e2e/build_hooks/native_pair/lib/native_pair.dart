/// Doubles a sum in C, through a second library of the same hook.
@DefaultAsset('package:native_pair/native_pair.dart')
library;

import 'dart:ffi';

/// `2 * (a + b)`: libnative_pair calls `pair_add` in libpair_a.
@Native<Int32 Function(Int32, Int32)>(symbol: 'twice_sum')
external int twiceSum(int a, int b);
