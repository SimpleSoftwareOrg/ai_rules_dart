import 'dart:io';

String msg() => 'v1';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: server <port>');
    exit(2);
  }
  final int port = int.parse(args.first);
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    port,
  );
  await for (final HttpRequest request in server) {
    if (request.uri.path == '/pid') {
      request.response.write(pid);
    } else {
      request.response.write(msg());
    }
    await request.response.close();
  }
}
