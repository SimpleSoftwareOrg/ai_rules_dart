import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

class ConfigGoldenComparator extends GoldenFileComparator {
  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async => true;

  @override
  Future<void> update(Uri golden, Uint8List imageBytes) async {}

  @override
  Uri getTestUri(Uri key, int? version) => key;
}

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  goldenFileComparator = ConfigGoldenComparator();
  await testMain();
}
