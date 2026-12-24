import 'dart:io';
import 'dart:isolate';

import 'package:runfiles/runfiles.dart';

Future<void> main() async {
  final String program = Runfiles.create().rlocation(
    '_main/incremental/${Platform.environment['PROGRAM']}',
  );
  final port = ReceivePort();
  await Isolate.spawnUri(Uri.file(program), const [], port.sendPort);
  final Object? value = await port.first;
  if (value != 25) throw StateError('unexpected spawned(5): $value');
}
