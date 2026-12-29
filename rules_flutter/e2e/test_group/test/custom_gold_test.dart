import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

class _FileGoldenComparator extends GoldenFileComparator {
  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => true;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {}

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

void main() {
  goldenFileComparator = _FileGoldenComparator();

  testWidgets('file custom goldenFileComparator wins', (tester) async {
    expect(goldenFileComparator, isA<_FileGoldenComparator>());
  });
}
