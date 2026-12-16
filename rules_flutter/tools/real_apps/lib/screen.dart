/// The first screen of a started app: decoding the pictures of a device's
/// screen and telling a drawn screen from a blank one.
library;

import 'dart:typed_data';

/// A picture of a screen: [width] x [height] pixels, 4 bytes each (RGBA).
class Screen {
  /// Creates a [Screen].
  Screen(this.width, this.height, this.rgba) {
    if (width <= 0 || height <= 0 || rgba.length < width * height * 4) {
      throw FormatException(
        'a screen of ${width}x$height needs ${width * height * 4} bytes, '
        'not ${rgba.length}',
      );
    }
  }

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// The pixels, row by row from the top, 4 bytes each: red, green, blue,
  /// alpha.
  final Uint8List rgba;

  /// The pixel at ([x], [y]) as 0xRRGGBB.
  int rgb(int x, int y) {
    final int i = (y * width + x) * 4;
    return rgba[i] << 16 | rgba[i + 1] << 8 | rgba[i + 2];
  }
}

/// Decodes what `adb exec-out screencap` (without `-p`) writes: width, height
/// and pixel format as little-endian 32-bit words, on Android 9 and later a
/// fourth word for the color space, then the pixels in RGBA_8888 (format 1)
/// or RGBX_8888 (format 2).
Screen decodeAndroidScreencap(Uint8List bytes) {
  if (bytes.length < 12) {
    throw const FormatException('screencap: shorter than its header');
  }
  final data = ByteData.sublistView(bytes);
  final int width = data.getUint32(0, Endian.little);
  final int height = data.getUint32(4, Endian.little);
  final int format = data.getUint32(8, Endian.little);
  if (format != 1 && format != 2) {
    throw FormatException('screencap: pixel format $format, not RGBA_8888');
  }
  final int pixels = width * height * 4;
  // The header is 16 bytes when the color space follows, else 12.
  final int header = bytes.length - pixels;
  if (header != 12 && header != 16) {
    throw FormatException(
      'screencap: ${bytes.length} bytes for ${width}x$height pixels',
    );
  }
  return Screen(width, height, Uint8List.sublistView(bytes, header));
}

/// Decodes a BMP of 24 or 32 bits per pixel without compression (or with
/// BI_BITFIELDS in the usual BGRA order), as `xcrun simctl io screenshot
/// --type=bmp` writes it.
Screen decodeBmp(Uint8List bytes) {
  if (bytes.length < 54 || bytes[0] != 0x42 || bytes[1] != 0x4d) {
    throw const FormatException('bmp: not a BMP file');
  }
  final data = ByteData.sublistView(bytes);
  final int offset = data.getUint32(10, Endian.little);
  final int width = data.getInt32(18, Endian.little);
  final int rawHeight = data.getInt32(22, Endian.little);
  final int bits = data.getUint16(28, Endian.little);
  final int compression = data.getUint32(30, Endian.little);
  if (bits != 24 && bits != 32) {
    throw FormatException('bmp: $bits bits per pixel, not 24 or 32');
  }
  if (compression != 0 && compression != 3) {
    throw FormatException('bmp: compression $compression');
  }
  // A positive height stores the rows from the bottom up.
  final bool bottomUp = rawHeight > 0;
  final int height = rawHeight.abs();
  final int stride = ((width * bits + 31) ~/ 32) * 4;
  if (offset + stride * height > bytes.length) {
    throw const FormatException('bmp: shorter than its pixels');
  }
  final rgba = Uint8List(width * height * 4);
  final int step = bits ~/ 8;
  for (var y = 0; y < height; y++) {
    final int row = offset + stride * (bottomUp ? height - 1 - y : y);
    for (var x = 0; x < width; x++) {
      final int s = row + x * step;
      final int d = (y * width + x) * 4;
      rgba[d] = bytes[s + 2];
      rgba[d + 1] = bytes[s + 1];
      rgba[d + 2] = bytes[s];
      rgba[d + 3] = 255;
    }
  }
  return Screen(width, height, rgba);
}

/// What [judgeScreen] found.
class ScreenVerdict {
  /// Creates a [ScreenVerdict].
  const ScreenVerdict({
    required this.blank,
    required this.dominantShare,
    required this.colors,
  });

  /// Whether the screen shows (next to) nothing: one color, or almost.
  final bool blank;

  /// The share of the most common color among the pixels looked at, 0 to 1.
  final double dominantShare;

  /// How many colors the pixels looked at have (each channel cut to its top 5
  /// bits, so that the noise of scaling counts once).
  final int colors;

  @override
  String toString() =>
      '${blank ? 'blank' : 'drawn'}: the most common color covers '
      '${(dominantShare * 100).toStringAsFixed(1)}%, $colors colors';
}

/// Tells a drawn screen from a blank one. The top and bottom [edge] of the
/// screen (the system's status and navigation bars) are left out. A screen is
/// blank when one color covers at least [maxDominantShare] of the rest, or it
/// has fewer than [minColors] colors.
ScreenVerdict judgeScreen(
  Screen screen, {
  double edge = 0.08,
  double maxDominantShare = 0.97,
  int minColors = 8,
}) {
  final int top = (screen.height * edge).floor();
  final int bottom = screen.height - top;
  // About 40,000 pixels are enough to tell; look at every n-th of each row and
  // column.
  final int n = ((screen.width * (bottom - top)) / 40000).ceil().clamp(1, 64);
  final counts = <int, int>{};
  var total = 0;
  for (var y = top; y < bottom; y += n) {
    for (var x = 0; x < screen.width; x += n) {
      final int c = screen.rgb(x, y) & 0xf8f8f8;
      counts[c] = (counts[c] ?? 0) + 1;
      total++;
    }
  }
  if (total == 0) {
    return const ScreenVerdict(blank: true, dominantShare: 1, colors: 0);
  }
  final int dominant = counts.values.reduce((a, b) => a > b ? a : b);
  final double share = dominant / total;
  return ScreenVerdict(
    blank: share >= maxDominantShare || counts.length < minColors,
    dominantShare: share,
    colors: counts.length,
  );
}

/// The share of [a] that differs in [b], from 0 (the same) to 1: of about
/// 40,000 pixels without the top and bottom [edge] (the system's bars, whose
/// clock changes), those whose color differs by more than a few steps.
/// Screens of different sizes differ completely.
double screenChange(Screen a, Screen b, {double edge = 0.08}) {
  if (a.width != b.width || a.height != b.height) return 1;
  final int top = (a.height * edge).floor();
  final int bottom = a.height - top;
  final int n = ((a.width * (bottom - top)) / 40000).ceil().clamp(1, 64);
  var total = 0;
  var changed = 0;
  for (var y = top; y < bottom; y += n) {
    for (var x = 0; x < a.width; x += n) {
      total++;
      if (a.rgb(x, y) & 0xf8f8f8 != b.rgb(x, y) & 0xf8f8f8) changed++;
    }
  }
  return total == 0 ? 0 : changed / total;
}
