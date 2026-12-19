import 'dart:async';
import 'dart:io';

import 'package:dart_server_example/routes.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> main() async {
  final int port = int.parse(Platform.environment['PORT'] ?? '8080');
  final Handler handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(buildRouter());
  final HttpServer server = await shelf_io.serve(
    handler,
    InternetAddress.anyIPv4,
    port,
  );
  stdout.writeln('Listening on port ${server.port}');

  Future<void> shutdown(ProcessSignal _) async {
    await server.close();
    exit(0);
  }

  ProcessSignal.sigterm.watch().listen(shutdown);
  if (!Platform.isWindows) {
    ProcessSignal.sigint.watch().listen(shutdown);
  }
}
