/// Fixture library for verifying function and branch coverage records from
/// `bazel coverage` of a `flutter_test`.
library;

/// Returns [n] + 1 for positive [n], and [n] - 1 otherwise. The test passes
/// only a positive value, so the `else` branch is never taken.
int branchValue(int n) {
  if (n > 0) {
    return n + 1;
  } else {
    return n - 1;
  }
}

/// Never called by the test, so the report holds its `FNDA:0` record.
int neverCalledFunction() => 42;
