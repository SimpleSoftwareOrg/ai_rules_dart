/// The production code `//:coverage_test` runs under `bazel coverage`.
///
/// Its line numbers are what `//:lcov_check` expects in the BUILD file: the
/// `exercised` line, the `unexercised` line, and the branch with one untaken
/// arm. Do not move them without changing the `args` there.
library;

/// Returns `-1`, `0` or `1` for the sign of [n]. The test only passes
/// positive numbers, so the `n < 0` arm is never taken.
int sign(int n) {
  if (n < 0) {
    return -1; // unexercised
  }
  return n == 0 ? 0 : 1; // exercised
}

/// Never called by any target, so the report holds `FNDA:0,neverCalledFixtureFunction`.
int neverCalledFixtureFunction() => 42;

/// Exercises only the default path; the `ignore-line` and `ignore-start`/`end`
/// lines below must not appear in the LCOV report.
int ignoredBranchOrLine(int n) {
  if (n < 0) {
    return -1; // coverage:ignore-line
  }
  // coverage:ignore-start
  if (n > 100) {
    return 100;
  }
  // coverage:ignore-end
  return n + 1;
}

/// Never called, and excluded by `// coverage:ignore-line`.
int ignoredLineFunction() => 7; // coverage:ignore-line

// coverage:ignore-start
int ignoredRangeFunction() => 8;
// coverage:ignore-end
