/// Fixture library for verifying `// coverage:ignore-*` directives under
/// `bazel coverage` of a `flutter_test`.
library;

/// Exercises normal, unexecuted, and ignored lines. `ignore-none` is no
/// directive; `e2e.yaml` turns it into one of the same length.
int classify(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-none
  }
  if (n == 999) {
    return 999; // coverage:ignore-line
  }
  // coverage:ignore-start
  if (n > 100) {
    return 100;
  }
  // coverage:ignore-end
  return n == 0 ? 0 : 1; // exercised
}

/// Exercised function whose body line carries `// coverage:ignore-line`.
int hitButIgnored(int n) => n + 1; // coverage:ignore-line
