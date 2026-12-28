import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const configChannel = MethodChannel('config');
const configSetUpChannel = MethodChannel('config/setUpAll');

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
  final messenger = TestWidgetsFlutterBinding.ensureInitialized()
      .defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(configChannel, (_) async => 'config');
  setUpAll(() async {
    messenger.setMockMethodCallHandler(
      configSetUpChannel,
      (_) async => 'setUpAll',
    );
    await (FontLoader('InSetUpAll')..addFont(Future.value(ByteData(0)))).load();
  });
  await (FontLoader('InConfig')..addFont(Future.value(ByteData(0)))).load();
  await testMain();
}
