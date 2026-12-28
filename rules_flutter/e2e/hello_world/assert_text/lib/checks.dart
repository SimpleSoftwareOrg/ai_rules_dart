/// A check whose failed `assert` the test reads.
void needDigit(int n) {
  // ignore: prefer_asserts_with_message, the test reads the message without one
  assert(n >= 0 && n < 10);
}
