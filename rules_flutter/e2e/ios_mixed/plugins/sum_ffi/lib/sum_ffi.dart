import 'dart:ffi';

// How the template opens the plugin's code: the pod has to be a framework of the app, in release too.
final DynamicLibrary _library = DynamicLibrary.open(
  'sum_ffi.framework/sum_ffi',
);

final int Function(int, int) _sum = _library
    .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
      'sum_ffi_sum',
    );

/// The sum of [a] and [b], from C.
int sum(int a, int b) => _sum(a, b);
