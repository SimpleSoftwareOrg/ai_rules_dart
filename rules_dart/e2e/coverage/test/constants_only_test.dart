import 'package:constants_only/sizes.dart';

/// Reads the constants; no line of their library can run.
void main() {
  if (CardSize.width / CardSize.height != 1.6 ||
      Density.comfortable.gap != 2 * Density.compact.gap) {
    throw StateError('the sizes are not what the design says');
  }
}
