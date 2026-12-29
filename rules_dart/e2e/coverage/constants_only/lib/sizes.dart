/// Sizes that a test may read, with nothing for coverage to count.
library;

/// The smallest gap.
const double smallGap = 4;

/// The sizes of a card.
abstract final class CardSize {
  /// Its width.
  static const double width = 320;

  /// Its height.
  static const double height = 200;
}

/// How closely a list is set, with the gap of each.
enum Density {
  /// Set close.
  compact(smallGap),

  /// Set wide.
  comfortable(smallGap * 2);

  const Density(this.gap);

  /// The gap between two items.
  final double gap;
}
