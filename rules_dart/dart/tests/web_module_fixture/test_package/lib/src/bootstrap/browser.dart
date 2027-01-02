/// Stands in for `package:test`'s browser bootstrap.
void internalBootstrapBrowserTest(
  Function Function() getMain, {
  Stream<Object?>? testChannel,
}) => getMain();
