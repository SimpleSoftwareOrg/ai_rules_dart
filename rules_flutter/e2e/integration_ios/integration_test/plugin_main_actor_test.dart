import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ios_greeting_plugin/ios_greeting_plugin.dart';
import 'package:main_actor_plugin/main_actor_plugin.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a plugin that registers on the main actor answers', (_) async {
    expect(
      await const MainActorPlugin().answer(),
      'registered on the main actor',
    );
  });

  testWidgets('so does the plugin of no actor beside it', (_) async {
    expect(await const IosGreetingPlugin().getAppBundleId(), isNotEmpty);
  });
}
