// coverage:ignore-file

/// Excluded wholesale from the LCOV report by `// coverage:ignore-file`.
int ignoredFileFixture(int n) {
  if (n < 0) {
    return -1;
  }
  return n * 2;
}
