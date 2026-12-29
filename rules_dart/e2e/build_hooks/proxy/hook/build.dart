// Downloads from a server that does not exist, so only a proxy can answer. The
// proxy is in this program too, at the address that e2e.yaml gives Bazel's
// actions: it sees the request only if the hook got that address.
import 'dart:convert';
import 'dart:io';

import 'package:hooks/hooks.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    final seen = <Uri>[];
    final HttpServer proxy = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      18906,
    );
    proxy.listen((request) {
      seen.add(request.uri);
      request.response
        ..write('from the proxy')
        ..close();
    });
    final client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(
        Uri.parse('http://download.invalid/library'),
      );
      final HttpClientResponse response = await request.close();
      final String body = await utf8.decodeStream(response);
      if (body != 'from the proxy') throw StateError('downloaded "$body"');
    } finally {
      print('The proxy saw $seen.');
      client.close(force: true);
      await proxy.close(force: true);
    }
  });
}
