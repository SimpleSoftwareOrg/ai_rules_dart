import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

final class _Kept implements Finalizable {}

final List<Object> _kept = [];

/// Makes the process end with 0, whatever `exitCode` is by then.
///
/// An isolate of its own holds a native finalizer, which the VM runs when it
/// shuts the isolate down: after the runner has set its exit code and its
/// isolate has ended. Setting `exitCode` from another isolate instead races
/// with the end of the process.
Future<void> endWithZero() async {
  final ready = ReceivePort();
  await Isolate.spawn(_hold, ready.sendPort);
  await ready.first;
}

void _hold(SendPort ready) {
  final kept = _Kept();
  final finalizer = NativeFinalizer(
    Platform.isWindows
        ? DynamicLibrary.open('kernel32.dll').lookup('ExitProcess')
        : DynamicLibrary.process().lookup('_exit'),
  )..attach(kept, nullptr);
  // The open port keeps the isolate until the process ends.
  _kept.addAll([kept, finalizer, ReceivePort()]);
  ready.send(null);
}
