import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('plain unit before widget test sees binding and HTTP 400', () async {
    expect(WidgetsBinding.instance, isA<AutomatedTestWidgetsFlutterBinding>());
    expect(
      HttpOverrides.current?.runtimeType.toString(),
      '_MockHttpOverrides',
    );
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
      expect(resp.statusCode, HttpStatus.badRequest);
      await resp.drain<void>();
      client.close(force: true);
    } finally {
      await server.close(force: true);
    }
  });
}
