/// Verifies that a debug bundle compiled as modules starts in a browser.
///
/// Chrome opens the served bundle. The test passes when the engine reports the
/// first frame of the app, and fails when the page throws or asks for a file
/// that the bundle does not have.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  final String srcdir = Platform.environment['TEST_SRCDIR']!;
  final bundle =
      '$srcdir/${Platform.environment['TEST_WORKSPACE']}/app_modules_web';
  final bootstrap = File('$bundle/flutter_bootstrap.js').readAsStringSync();
  if (!bootstrap.contains('"compileTarget":"dartdevc"')) {
    throw StateError('the page does not say that it loads modules');
  }

  final shown = Completer<void>();
  void fail(String why) {
    if (!shown.isCompleted) shown.completeError(StateError(why));
  }

  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((request) => _serve(request, bundle, fail));

  final Directory profile = Directory(Platform.environment['TEST_TMPDIR']!)
      .createTempSync('chrome');
  final Process chrome = await Process.start(
    '$srcdir/${Platform.environment['CHROME']}',
    [
      '--no-sandbox',
      '--disable-gpu',
      '--remote-debugging-port=0',
      '--user-data-dir=${profile.path}',
      // The bundle has what it needs: nothing comes from outside.
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE 127.0.0.1',
    ],
  );
  unawaited(chrome.stdout.drain<void>());
  unawaited(chrome.exitCode.then((code) => fail('Chrome ended with $code')));
  final address = Completer<String>();
  chrome.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((
    line,
  ) {
    final int at = line.indexOf('ws://');
    if (at >= 0 && !address.isCompleted) {
      address.complete(line.substring(at).trim());
    }
  });

  try {
    await Future.any([shown.future, address.future]);
    final WebSocket socket = await WebSocket.connect(await address.future);
    await _open(socket, 'http://127.0.0.1:${server.port}/', shown, fail);
    await shown.future;
    await socket.close();
  } finally {
    chrome.kill(ProcessSignal.sigkill);
    await chrome.exitCode;
    await server.close(force: true);
  }
}

/// Opens [page] and completes [shown] when its first frame is there.
Future<void> _open(
  WebSocket socket,
  String page,
  Completer<void> shown,
  void Function(String) fail,
) async {
  final answers = <int, Completer<Map<String, Object?>>>{};
  socket.listen((data) {
    final message = jsonDecode(data as String) as Map<String, Object?>;
    final params = message['params'] as Map<String, Object?>?;
    switch (message['method']) {
      case 'Runtime.bindingCalled':
        if (!shown.isCompleted) shown.complete();
      case 'Runtime.exceptionThrown':
        fail('the page threw: ${jsonEncode(params!['exceptionDetails'])}');
    }
    answers.remove(message['id'])?.complete(message);
  });
  var sent = 0;
  String? session;
  Future<Map<String, Object?>> send(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final int id = ++sent;
    final answer = answers[id] = Completer<Map<String, Object?>>();
    socket.add(
      jsonEncode({
        'id': id,
        'method': method,
        'params': params,
        'sessionId': ?session,
      }),
    );
    final Map<String, Object?> message = await answer.future;
    if (message['error'] != null) {
      throw StateError('$method: ${message['error']}');
    }
    return message['result']! as Map<String, Object?>;
  }

  final target = await send('Target.createTarget', {'url': 'about:blank'});
  final attached = await send('Target.attachToTarget', {
    'targetId': target['targetId'],
    'flatten': true,
  });
  session = attached['sessionId']! as String;
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Runtime.addBinding', {'name': 'firstFrame'});
  await send('Page.addScriptToEvaluateOnNewDocument', {
    'source': "addEventListener('flutter-first-frame', () => firstFrame(''));",
  });
  await send('Page.navigate', {'url': page});
}

const _types = {
  'html': 'text/html',
  'js': 'text/javascript',
  'mjs': 'text/javascript',
  'json': 'application/json',
  'wasm': 'application/wasm',
};

Future<void> _serve(
  HttpRequest request,
  String bundle,
  void Function(String) fail,
) async {
  final String path = request.uri.path;
  final file = File('$bundle${path == '/' ? '/index.html' : path}');
  if (file.existsSync()) {
    final String type = file.path.split('.').last;
    request.response.headers.set(
      HttpHeaders.contentTypeHeader,
      _types[type] ?? 'application/octet-stream',
    );
    await request.response.addStream(file.openRead());
  } else {
    request.response.statusCode = HttpStatus.notFound;
    if (path.endsWith('.js')) fail('the bundle has no $path');
  }
  await request.response.close();
}
