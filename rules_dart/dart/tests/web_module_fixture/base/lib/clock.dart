import 'dart:ffi';

/// The size of a pointer, which the web has not.
int get pointerSize => sizeOf<IntPtr>();
