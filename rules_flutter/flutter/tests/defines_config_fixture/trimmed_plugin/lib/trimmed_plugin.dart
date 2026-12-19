/// Sums [values] via `await for` without reading Dart env keys directly.
Future<int> sumValues(Stream<int> values) async {
  var total = 0;
  await for (final v in values) {
    total += v;
  }
  return total;
}
