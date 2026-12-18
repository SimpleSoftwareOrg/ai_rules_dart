import 'package:android_kotlin_plugins/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Kotlin serialization, parcelize, and background_downloader work',
    (tester) async {
      await tester.pumpWidget(const MyApp());
      await tester.pumpAndSettle();

      const channel = MethodChannel('dev.rdf.android_kotlin_plugins/check');
      final result = await channel.invokeMapMethod<String, dynamic>(
        'verifyKotlinPlugins',
      );
      expect(result, isNotNull);
      expect(result!['serializationOk'], isTrue);
      expect(result['parcelizeOk'], isTrue);
      expect(result['bdSerializationOk'], isTrue);
      expect(result['id'], 42);
      expect(result['label'], 'kotlin-plugins');
      expect(result['tags'], ['serializable', 'parcelize']);
      expect(result['parcelTitle'], 'parcel-check');
      expect(result['parcelCount'], 7);
      expect(result['parcelActive'], isTrue);
    },
  );
}
