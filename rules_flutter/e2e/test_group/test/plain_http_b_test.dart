import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('no widget binding and no http overrides installed', () async {
    expect(() => WidgetsBinding.instance, throwsA(isA<FlutterError>()));
    expect(HttpOverrides.current, isNull);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response
        ..statusCode = HttpStatus.ok
        ..write('ok')
        ..close();
    });
    try {
      final client = HttpClient();
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.port}/'),
      );
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.ok);
      await resp.drain<void>();
      client.close(force: true);
    } finally {
      await server.close(force: true);
    }
  });
}
