import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('next file still gets Bazel LocalFileComparator', (
    tester,
  ) async {
    expect(goldenFileComparator, isA<LocalFileComparator>());
    expect(
      (goldenFileComparator as LocalFileComparator).basedir.path,
      endsWith('/test/'),
    );
  });
}
