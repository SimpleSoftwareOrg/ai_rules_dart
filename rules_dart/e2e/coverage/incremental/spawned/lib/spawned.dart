int spawned(int n) {
  if (n < 0) {
    return int.parse('-$n'); // coverage:ignore-line
  }
  if (n > 100) {
    return int.parse('1$n'); // coverage:ignore-none
  }
  return int.parse('2$n');
}
