@Tags(['web'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../flutter_web_test.dart';

void main() {
  group('the platform of a file', () {
    test('a selector holds as test_api evaluates it for Chrome', () {
      for (final (String? selector, bool runs) in [
        (null, true),
        ('browser', true),
        ('chrome && js && blink && dart2js', true),
        ('browser && !wasm', true),
        ('vm', false),
        ('!browser', false),
        ('linux || mac-os || windows || posix', false),
        ('firefox', false),
      ]) {
        expect(runsInChrome(selector), runs, reason: '$selector');
      }
    });

    test('a broken selector is a FormatException', () {
      expect(() => runsInChrome('browser &&'), throwsFormatException);
    });

    test('reads what extract_library_tags wrote', () {
      expect(
        parsePlatformAnnotations('{"tags":[],"testOn":"vm","skip":"why"}'),
        (testOn: 'vm', skip: true, skipReason: 'why'),
      );
      expect(
        parsePlatformAnnotations('{"tags":[],"skip":true}'),
        (testOn: null, skip: true, skipReason: null),
      );
      expect(
        parsePlatformAnnotations('{"tags":["a"]}'),
        (testOn: null, skip: false, skipReason: null),
      );
    });
  });

  test('a path cannot end the script it is written in', () {
    const path = 'test/</script>_test.dart';
    expect(webTestPage(path), isNot(contains(path)));
    expect(webTestHostPage(path), isNot(contains(path)));
  });

  group('WebTestSite', () {
    late Directory dir;
    late HttpServer server;
    final client = HttpClient();

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('web_test_site');
      for (final name in [
        'page.js',
        'sdk/flutter_js/flutter.js',
        'sdk/canvaskit/canvaskit.wasm',
        'loader.js',
        'modules/_main/a.jsmod/0.js.map',
      ]) {
        File('${dir.path}/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync(name);
      }
      final site = WebTestSite(
        testPath: 'test/a_test.dart',
        pageScript: '${dir.path}/page.js',
        webSdkDir: '${dir.path}/sdk',
        sdkScripts: {'loader.js': '${dir.path}/loader.js'},
        moduleFile: (path) => '${dir.path}/modules/$path',
      );
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
        ..listen(site.serve);
    });

    tearDown(() async {
      await server.close(force: true);
      dir.deleteSync(recursive: true);
    });

    Future<(int, String)> get(String path, {String method = 'GET'}) async {
      final HttpClientRequest request = await client.open(
        method,
        InternetAddress.loopbackIPv4.address,
        server.port,
        path,
      );
      final HttpClientResponse response = await request.close();
      return (
        response.statusCode,
        await response.transform(utf8.decoder).join(),
      );
    }

    test('serves the two pages', () async {
      expect(await get('/'), (200, webTestHostPage('/test/a_test.html')));
      expect(
        await get('/test/a_test.html'),
        (200, webTestPage('test/a_test.dart')),
      );
    });

    test('serves the script, the SDK files and the modules', () async {
      expect(await get('/test.dart.js'), (200, 'page.js'));
      expect(await get('/flutter.js'), (200, 'sdk/flutter_js/flutter.js'));
      expect(
        await get('/canvaskit/canvaskit.wasm'),
        (200, 'sdk/canvaskit/canvaskit.wasm'),
      );
      expect(await get('/modules/sdk/loader.js'), (200, 'loader.js'));
      expect(
        await get('/modules/_main/a.jsmod/0.js.map'),
        (200, 'modules/_main/a.jsmod/0.js.map'),
      );
    });

    test('refuses a golden comparison with the reason', () async {
      expect(
        await get('/test/flutter_goldens', method: 'POST'),
        (200, goldenRefusal),
      );
    });

    test('refuses an address that is no text, and serves on', () async {
      expect((await get('/%ff')).$1, 400);
      expect((await get('/%zz')).$1, 404);
      expect(await get('/test.dart.js'), (200, 'page.js'));
    });

    test('has nothing else', () async {
      for (final path in [
        '/test/assets/FontManifest.json',
        '/modules/sdk/other.js',
        '/modules/%2e%2e/page.js',
        '/page.js',
      ]) {
        expect((await get(path)).$1, 404, reason: path);
      }
    });
  });
}
