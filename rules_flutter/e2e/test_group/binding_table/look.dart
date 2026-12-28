import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class CustomBinding extends AutomatedTestWidgetsFlutterBinding {
  static CustomBinding? _made;

  static void ensureInitialized() => _made ??= CustomBinding();
}

class _DirtyHttp extends HttpOverrides {}

const _dirtyLocale = Locale('fr', 'FR');
const _dirtyCacheSize = 7;

void _dirtyPrint(String? message, {int? wrapWidth}) {}

void _dirtyError(FlutterErrorDetails details) {}

bool _hasBinding() => BindingBase.debugBindingType() != null;

bool _answersServices() {
  try {
    ServicesBinding.instance.defaultBinaryMessenger;
    return true;
  } on Object {
    return false;
  }
}

class _MemoryObserver with WidgetsBindingObserver {
  bool wasTold = false;

  @override
  void didHaveMemoryPressure() => wasTold = true;
}

Future<bool> _hearsSystemMessages() async {
  if (!_hasBinding()) return false;
  final observer = _MemoryObserver();
  WidgetsBinding.instance.addObserver(observer);
  final answered = Completer<void>();
  ui.channelBuffers.push(
    'flutter/system',
    const JSONMessageCodec().encodeMessage({'type': 'memoryPressure'}),
    (_) => answered.complete(),
  );
  await answered.future;
  WidgetsBinding.instance.removeObserver(observer);
  return observer.wasTold;
}

/// Two tests, one of which fails: whichever result a group changes, one passes only there.
void _both(String what, FutureOr<bool> Function() isTrue) {
  test('$what: yes', () async => expect(await isTrue(), true));
  test('$what: no', () async => expect(await isTrue(), false));
}

/// Reads what the caller's `main()` finds, and declares tests of it.
void lookInMain() {
  final bool binding = _hasBinding();
  final bool services = _answersServices();
  final bool http = HttpOverrides.current != null;
  _both('main() finds a binding', () => binding);
  _both('main() can use services', () => services);
  _both('main() finds HttpOverrides', () => http);
}

/// Declares tests of what a test finds.
void lookInTests(String when) {
  _both('$when: binding', _hasBinding);
  _both('$when: services', _answersServices);
  _both(
    '$when: automated binding',
    () => BindingBase.debugBindingType() == AutomatedTestWidgetsFlutterBinding,
  );
  _both('$when: system messages', _hearsSystemMessages);
  _both('$when: HttpOverrides', () => HttpOverrides.current != null);
  _both(
    '$when: dirty HttpOverrides',
    () => HttpOverrides.current is _DirtyHttp,
  );
  _both('$when: dirty debugPrint', () => debugPrint == _dirtyPrint);
  _both('$when: no shadows', () => debugDisableShadows);
  _both('$when: dirty onError', () => FlutterError.onError == _dirtyError);
  _both(
    '$when: dirty locale',
    () =>
        _hasBinding() &&
        WidgetsBinding.instance.platformDispatcher.locale == _dirtyLocale,
  );
  _both(
    '$when: dirty image cache',
    () =>
        _hasBinding() &&
        PaintingBinding.instance.imageCache.maximumSize == _dirtyCacheSize,
  );
}

/// Declares the last test, which leaves everything for the next file that a group can reset.
void makeDirty() {
  test('makes everything dirty', () {
    HttpOverrides.global = _DirtyHttp();
    debugPrint = _dirtyPrint;
    debugDisableShadows = !debugDisableShadows;
    FlutterError.onError = _dirtyError;
    if (!_hasBinding()) return;
    PaintingBinding.instance.imageCache.maximumSize = _dirtyCacheSize;
    if (WidgetsBinding.instance case final TestWidgetsFlutterBinding binding) {
      binding.platformDispatcher.localeTestValue = _dirtyLocale;
    }
  });
}
