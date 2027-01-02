/// Loaded only after `loadLibrary`.
String deferredGreeting(String who) => 'hello $who';

/// A top-level value initialised on first use.
final List<int> deferredList = List<int>.generate(4, (i) => i * i);
