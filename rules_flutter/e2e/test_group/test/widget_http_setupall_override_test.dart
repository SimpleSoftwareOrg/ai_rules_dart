import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

class _AllowLocalHttpOverrides extends HttpOverrides {}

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
  setUpAll(() {
    HttpOverrides.global = _AllowLocalHttpOverrides();
  });

  testWidgets('setUpAll HttpOverrides applies to this file only', (
    tester,
  ) async {
    expect(
      HttpOverrides.current?.runtimeType.toString(),
      '_AllowLocalHttpOverrides',
    );
    final int? status = await tester.runAsync(_requestLocalStatus);
    expect(status, HttpStatus.ok);
  });
}
