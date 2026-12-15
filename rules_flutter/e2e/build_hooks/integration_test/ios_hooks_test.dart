// On an iOS simulator, the app calls into every package's library: the
// frameworks of the hook libraries (cupertino_http, native_add, native_link)
// and of the iOS replacements (objective_c, sqlite3), by the paths the
// native-assets manifest gives them.
import 'package:build_hooks/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('every library loads and answers', (tester) async {
    final String line = await summary();
    expect(
      line,
      matches(
        RegExp(
          r'^build_hooks: sqlite=3\.\d+\.\d+ add=5 times=42 .* '
          r'cupertino=60s,cert-refused$',
        ),
      ),
    );
  });
}
