/// Semantic version and version-constraint parsing matching Dart `pub_semver`.
library;

import 'dart:math' as math;

/// A parsed semantic version (`MAJOR.MINOR.PATCH[-pre][+build]`).
final class Semver implements Comparable<Semver>, SemverConstraint {
  /// Creates a semantic version from its components.
  Semver(this.major, this.minor, this.patch, {String? pre, String? build})
    : preRelease = pre == null || pre.isEmpty ? const [] : _splitParts(pre),
      build = build == null || build.isEmpty ? const [] : _splitParts(build),
      text = _format(major, minor, patch, pre, build) {
    if (major < 0 || minor < 0 || patch < 0) {
      throw ArgumentError('Version components must be non-negative.');
    }
  }

  const Semver._(
    this.major,
    this.minor,
    this.patch,
    this.preRelease,
    this.build,
    this.text,
  );

  /// Parses [input] as a semantic version, throwing [FormatException] on error.
  factory Semver.parse(String input) {
    final Semver? parsed = tryParse(input);
    if (parsed == null) {
      throw FormatException('Invalid semantic version: "$input".');
    }
    return parsed;
  }

  /// Parses [input] as a semantic version, or returns `null` if invalid.
  static Semver? tryParse(String input) {
    final RegExpMatch? match = _completeVersion.firstMatch(input);
    if (match == null) return null;
    final int? major = int.tryParse(match.group(1)!);
    final int? minor = int.tryParse(match.group(2)!);
    final int? patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    final String? pre = match.group(4);
    final String? build = match.group(5);
    return Semver._(
      major,
      minor,
      patch,
      pre == null || pre.isEmpty ? const [] : _splitParts(pre),
      build == null || build.isEmpty ? const [] : _splitParts(build),
      input,
    );
  }

  /// Major version component.
  final int major;

  /// Minor version component.
  final int minor;

  /// Patch version component.
  final int patch;

  /// Parsed pre-release segments (`int` for numeric, `String` otherwise).
  final List<Object> preRelease;

  /// Parsed build-metadata segments (`int` for numeric, `String` otherwise).
  final List<Object> build;

  /// Original unparsed text of this version.
  final String text;

  /// Whether this version has a pre-release suffix.
  bool get isPreRelease => preRelease.isNotEmpty;

  /// First possible pre-release of `major.minor.patch` (`X.Y.Z-0`).
  Semver get firstPreRelease => Semver(major, minor, patch, pre: '0');

  /// Next breaking version per Dart `pub_semver`: `0.(minor+1).0` if `major == 0`,
  /// otherwise `(major+1).0.0`. Throws [FormatException] on 64-bit overflow.
  Semver get nextBreaking {
    if (major == 0) {
      if (minor == _maxInt64) {
        throw FormatException('Version "$text" nextBreaking overflows int64.');
      }
      return Semver(0, minor + 1, 0);
    }
    if (major == _maxInt64) {
      throw FormatException('Version "$text" nextBreaking overflows int64.');
    }
    return Semver(major + 1, 0, 0);
  }

  /// Whether [other] has the same `major`, `minor`, and `patch`.
  bool equalsWithoutPreRelease(Semver other) =>
      major == other.major && minor == other.minor && patch == other.patch;

  @override
  bool allows(Semver version) => sameVersion(version);

  /// Whether [other] has identical version, pre-release, and build metadata.
  bool sameVersion(Semver other) =>
      major == other.major &&
      minor == other.minor &&
      patch == other.patch &&
      _partsEqual(preRelease, other.preRelease) &&
      _partsEqual(build, other.build);

  /// Whether this version is strictly less than [other].
  bool operator <(Semver other) => compareTo(other) < 0;

  /// Whether this version is less than or equal to [other].
  bool operator <=(Semver other) => compareTo(other) <= 0;

  /// Whether this version is strictly greater than [other].
  bool operator >(Semver other) => compareTo(other) > 0;

  /// Whether this version is greater than or equal to [other].
  bool operator >=(Semver other) => compareTo(other) >= 0;

  @override
  int compareTo(Semver other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);

    if (!isPreRelease && other.isPreRelease) return 1;
    if (!other.isPreRelease && isPreRelease) return -1;

    final int preCmp = _compareParts(preRelease, other.preRelease);
    if (preCmp != 0) return preCmp;

    if (build.isEmpty && other.build.isNotEmpty) return -1;
    if (other.build.isEmpty && build.isNotEmpty) return 1;
    return _compareParts(build, other.build);
  }

  @override
  String toString() => text;

  static const int _maxInt64 = 9223372036854775807;

  static final RegExp _completeVersion = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?$',
  );

  static final RegExp _digitsOnly = RegExp(r'^\d+$');

  static String _format(
    int major,
    int minor,
    int patch,
    String? pre,
    String? build,
  ) {
    final buffer = StringBuffer('$major.$minor.$patch');
    if (pre != null && pre.isNotEmpty) buffer.write('-$pre');
    if (build != null && build.isNotEmpty) buffer.write('+$build');
    return buffer.toString();
  }

  static List<Object> _splitParts(String text) => [
    for (final String part in text.split('.'))
      if (_digitsOnly.hasMatch(part)) int.tryParse(part) ?? part else part,
  ];

  static bool _partsEqual(List<Object> a, List<Object> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static int _compareParts(List<Object> a, List<Object> b) {
    final int len = math.max(a.length, b.length);
    for (var i = 0; i < len; i++) {
      final Object? aPart = i < a.length ? a[i] : null;
      final Object? bPart = i < b.length ? b[i] : null;
      if (aPart == bPart) continue;
      if (aPart == null) return -1;
      if (bPart == null) return 1;
      if (aPart is int) {
        return bPart is int ? aPart.compareTo(bPart) : -1;
      }
      if (bPart is int) return 1;
      return (aPart as String).compareTo(bPart as String);
    }
    return 0;
  }
}

/// A Dart `pub_semver`-compatible version constraint predicate.
sealed class SemverConstraint {
  /// Constraint allowing every version (equivalent to `"any"`).
  static const SemverConstraint any = _RangeSemverConstraint.raw(
    min: null,
    max: null,
    includeMin: false,
    includeMax: false,
  );

  /// Constraint allowing no version.
  static const SemverConstraint empty = _EmptySemverConstraint();

  /// Parses [input] as a version constraint, throwing [FormatException] if
  /// invalid.
  static SemverConstraint parse(String input) {
    final original = input;
    String text = input.trim();
    if (text.isEmpty) {
      throw const FormatException('Cannot parse an empty version constraint.');
    }
    if (text == 'any') return any;

    if (text.startsWith('^')) {
      text = text.substring(1).trim();
      final (Semver? version, String rest) = _consumeVersion(text);
      if (version == null) {
        throw FormatException(
          'Expected version number after "^" in "$original".',
        );
      }
      if (rest.isNotEmpty) {
        throw FormatException(
          'Cannot include other constraints with "^" in "$original".',
        );
      }
      return _RangeSemverConstraint.raw(
        min: version,
        includeMin: true,
        max: version.nextBreaking.firstPreRelease,
        includeMax: false,
      );
    }

    Semver? min;
    var includeMin = false;
    Semver? max;
    var includeMax = false;

    while (true) {
      text = text.trim();
      if (text.isEmpty) break;

      final (Semver? bare, String afterBare) = _consumeVersion(text);
      if (bare != null) {
        text = afterBare;
        if (min == null || bare > min) {
          min = bare;
          includeMin = true;
        }
        if (max == null || bare < max) {
          max = bare;
          includeMax = true;
        }
        continue;
      }

      final RegExpMatch? opMatch = _startComparison.firstMatch(text);
      if (opMatch == null) {
        throw FormatException(
          'Could not parse version constraint "$original": unexpected "$text".',
        );
      }
      final String op = opMatch.group(0)!;
      text = text.substring(opMatch.end).trim();
      final (Semver? bound, String afterBound) = _consumeVersion(text);
      if (bound == null) {
        throw FormatException(
          'Expected version number after "$op" in "$original".',
        );
      }
      text = afterBound;

      switch (op) {
        case '<=':
          if (max == null || bound < max) {
            max = bound;
            includeMax = true;
          }
        case '<':
          if (max == null || bound < max) {
            max = bound;
            includeMax = false;
          } else if (bound.sameVersion(max)) {
            includeMax = false;
          }
        case '>=':
          if (min == null || bound > min) {
            min = bound;
            includeMin = true;
          }
        case '>':
          if (min == null || bound > min) {
            min = bound;
            includeMin = false;
          } else if (bound.sameVersion(min)) {
            includeMin = false;
          }
      }
    }

    if (min == null && max == null) {
      throw FormatException('Could not parse version constraint "$original".');
    }

    if (min != null && max != null) {
      if (min > max) return empty;
      if (min.sameVersion(max)) {
        return (includeMin && includeMax) ? min : empty;
      }
    }

    return _RangeSemverConstraint.adjusted(
      min: min,
      includeMin: includeMin,
      max: max,
      includeMax: includeMax,
    );
  }

  /// Parses [input] as a version constraint, or returns `null` if invalid.
  static SemverConstraint? tryParse(String input) {
    try {
      return parse(input);
    } on FormatException {
      return null;
    }
  }

  /// Returns whether [version] satisfies this constraint.
  bool allows(Semver version);

  static final RegExp _startVersion = RegExp(
    r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?',
  );

  static final RegExp _startComparison = RegExp('^[<>]=?');

  static (Semver?, String) _consumeVersion(String text) {
    final RegExpMatch? match = _startVersion.firstMatch(text);
    if (match == null) return (null, text);
    final Semver? parsed = Semver.tryParse(match.group(0)!);
    if (parsed == null) return (null, text);
    return (parsed, text.substring(match.end));
  }
}

final class _EmptySemverConstraint implements SemverConstraint {
  const _EmptySemverConstraint();

  @override
  bool allows(Semver version) => false;
}

final class _RangeSemverConstraint implements SemverConstraint {
  const _RangeSemverConstraint.raw({
    required this.min,
    required this.max,
    required this.includeMin,
    required this.includeMax,
  });

  factory _RangeSemverConstraint.adjusted({
    required Semver? min,
    required bool includeMin,
    required Semver? max,
    required bool includeMax,
  }) {
    var adjustedMax = max;
    if (!includeMax &&
        adjustedMax != null &&
        !adjustedMax.isPreRelease &&
        adjustedMax.build.isEmpty &&
        (min == null ||
            !min.isPreRelease ||
            !min.equalsWithoutPreRelease(adjustedMax))) {
      adjustedMax = adjustedMax.firstPreRelease;
    }
    return _RangeSemverConstraint.raw(
      min: min,
      max: adjustedMax,
      includeMin: includeMin,
      includeMax: includeMax,
    );
  }

  final Semver? min;
  final Semver? max;
  final bool includeMin;
  final bool includeMax;

  @override
  bool allows(Semver version) {
    final Semver? lower = min;
    if (lower != null) {
      if (version < lower) return false;
      if (!includeMin && version.sameVersion(lower)) return false;
    }
    final Semver? upper = max;
    if (upper != null) {
      if (version > upper) return false;
      if (!includeMax && version.sameVersion(upper)) return false;
    }
    return true;
  }
}
