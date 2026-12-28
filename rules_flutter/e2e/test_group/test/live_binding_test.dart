import 'package:flutter_test/flutter_test.dart';

void main() {
  LiveTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('runs with the live binding', (tester) async {
    expect(tester.binding, isA<LiveTestWidgetsFlutterBinding>());
  });
}
