// Entrypoint for the sandboxed modular `flutter_kernel_target` smoke build.
import 'package:modular_dep/modular_dep.dart';

void main() {
  if (modularDepColor.toARGB32() != 0xFF000000) {
    throw StateError('bad dep');
  }
}
