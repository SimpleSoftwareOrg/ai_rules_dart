/// Example Dart-side plugin registered before `main()` runs.
class GreetingPlugin {
  static String _greeting = 'Plugin ready';

  /// Called by the generated plugin registrant before `main()`.
  static void registerWith() {
    _greeting = 'Hello from GreetingPlugin!';
  }

  /// Current plugin status text.
  static String get greeting => _greeting;
}
