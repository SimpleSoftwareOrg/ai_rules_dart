import 'dart:js_interop';

import 'package:web_app/deferred_greet.dart' deferred as deferred_greet;

@JS('console.log')
external void _log(JSString message);

Future<void> main() async {
  await deferred_greet.loadLibrary();
  _log(deferred_greet.deferredGreeting().toJS);
}
