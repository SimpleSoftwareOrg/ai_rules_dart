/// External repository nested-subdir package importing a generated library.
library;

import 'package:ext_gen_sub/sub_gen.dart';

/// Returns the generated value from `sub_gen.dart`.
String readSubGenerated() => subGeneratedValue;
