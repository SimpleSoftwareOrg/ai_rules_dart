import 'dart:convert';
import 'dart:io';

import 'package:dart_server_example/routes.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

Future<String> _getBody(Uri uri) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest req = await client.getUrl(uri);
    final HttpClientResponse res = await req.close();
    expect(res.statusCode, HttpStatus.ok);
    return await utf8.decodeStream(res);
  } finally {
    client.close(force: true);
  }
}

void main() {
  test('responds on /healthz and /hello/<name>', () async {
    final HttpServer server = await shelf_io.serve(
      buildRouter(),
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));

    final Uri base = Uri.http('127.0.0.1:${server.port}', '');
    expect(await _getBody(base.resolve('/healthz')), 'ok\n');
    expect(await _getBody(base.resolve('/hello/Bazel')), 'Hello, Bazel\n');
  });
}
