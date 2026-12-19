/// Sums [values] using `await for` (which lowers `dart.vm.product` internally).
Future<int> sumValues(Stream<int> values) async {
  var total = 0;
  await for (final v in values) {
    total += v;
  }
  return total;
}
