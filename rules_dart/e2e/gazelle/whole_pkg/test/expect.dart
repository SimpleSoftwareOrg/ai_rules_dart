void expectEquals(Object? actual, Object? expected) {
  if (actual != expected) {
    throw StateError('expected $expected, got $actual');
  }
}
