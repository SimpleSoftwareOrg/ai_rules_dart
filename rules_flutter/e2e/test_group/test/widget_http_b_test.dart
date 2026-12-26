import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Future<int> _requestLocalStatus() async {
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
    final int code = resp.statusCode;
    await resp.drain<void>();
    client.close(force: true);
    return code;
  } finally {
    await server.close(force: true);
  }
}

void main() {
  testWidgets('second widget test gets 400 from mock http overrides', (
    tester,
  ) async {
    expect(
      HttpOverrides.current?.runtimeType.toString(),
      '_MockHttpOverrides',
    );
    final int? status = await tester.runAsync(_requestLocalStatus);
    expect(status, HttpStatus.badRequest);
  });
}
