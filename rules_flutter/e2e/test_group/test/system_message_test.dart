import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Observer with WidgetsBindingObserver {
  int memoryPressures = 0;

  @override
  void didHaveMemoryPressure() => memoryPressures++;
}

void main() {
  testWidgets('the binding gets the messages of the system', (tester) async {
    final observer = _Observer();
    tester.binding.addObserver(observer);
    addTearDown(() => tester.binding.removeObserver(observer));
    await tester.runAsync(() {
      final answered = Completer<void>();
      ui.channelBuffers.push(
        'flutter/system',
        SystemChannels.system.codec.encodeMessage({'type': 'memoryPressure'}),
        (_) => answered.complete(),
      );
      return answered.future;
    });
    expect(observer.memoryPressures, 1);
  });
}
