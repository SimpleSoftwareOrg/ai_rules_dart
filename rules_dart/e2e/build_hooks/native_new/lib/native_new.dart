/// A library built for a newer macOS than the app's.
@DefaultAsset('package:native_new/native_new.dart')
library;

import 'dart:ffi';

/// Always 14.
@Native<Int32 Function()>(symbol: 'needs_macos')
external int needsMacos();
