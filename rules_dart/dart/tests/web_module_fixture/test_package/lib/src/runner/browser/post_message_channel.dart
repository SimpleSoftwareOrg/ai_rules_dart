/// Stands in for `package:test`'s channel to the page that hosts the suite.
Stream<Object?> postMessageChannel() => const Stream.empty();

extension ChangeStream on Stream<Object?> {
  Stream<Object?> changeStream(
    Stream<Object?> Function(Stream<Object?> stream) change,
  ) => change(this);
}
