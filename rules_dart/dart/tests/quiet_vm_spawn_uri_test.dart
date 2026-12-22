// The quiet VM finds the kernel service beside itself, so `Isolate.spawnUri`
// compiles and runs a source file in a `dart_test`.
import 'dart:io';
import 'dart:isolate';

Future<void> main() async {
  final Directory tmp = Directory(
    Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
  ).createTempSync('spawn_uri.');
  final child = File('${tmp.path}/child.dart')
    ..writeAsStringSync('''
import 'dart:isolate';

void main(List<String> args, SendPort port) => port.send('spawned');
''');
  final port = ReceivePort();
  await Isolate.spawnUri(child.uri, const <String>[], port.sendPort);
  final Object? message = await port.first;
  if (message != 'spawned') {
    stderr.writeln('quiet_vm_spawn_uri_test: unexpected message $message');
    exit(1);
  }
  stdout.writeln('quiet_vm_spawn_uri_test: PASS');
}
