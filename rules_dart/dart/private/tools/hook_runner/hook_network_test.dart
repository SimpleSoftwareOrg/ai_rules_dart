import 'dart:io';

import 'package:test/test.dart';

import 'hook_network.dart';

String proxyFor(String url, Map<String, String> environment) =>
    HttpClient.findProxyFromEnvironment(
      Uri.parse(url),
      environment: environment,
    );

void main() {
  final Map<String, String> dead = hookProxyEnvironment(
    windows: true,
    networkAllowed: false,
  );

  test('only an unlisted hook on Windows gets a proxy', () {
    expect(dead.keys, ['http_proxy', 'https_proxy', 'no_proxy']);
    for (final (windows, networkAllowed) in [
      (true, true),
      (false, false),
      (false, true),
    ]) {
      expect(
        hookProxyEnvironment(windows: windows, networkAllowed: networkAllowed),
        isEmpty,
      );
    }
  });

  test('downloads go to the proxy, this machine is reached directly', () {
    expect(proxyFor('https://example.com/a', dead), 'PROXY 127.0.0.1:1');
    expect(proxyFor('http://example.com/a', dead), 'PROXY 127.0.0.1:1');
    expect(proxyFor('http://localhost:8080/', dead), 'DIRECT');
    expect(proxyFor('http://127.0.0.1:8080/', dead), 'DIRECT');
    expect(proxyFor('http://[::1]:8080/', dead), 'DIRECT');
  });

  test('it replaces a proxy that the environment names, in any spelling', () {
    final user = {
      'PATH': 'p',
      'HTTP_PROXY': 'http://proxy.example:3128',
      'https_proxy': 'http://proxy.example:3128',
      'No_Proxy': 'example.com',
    };
    expect(withHookProxies(user, dead), {'PATH': 'p', ...dead});
    expect(withHookProxies(user, const {}), same(user));
  });

  test('a hook gets what is set, and each name once on Windows', () {
    const names = ['http_proxy', 'no_proxy', 'HTTP_PROXY'];
    const user = {'http_proxy': 'a', 'HTTP_PROXY': 'b', 'PATH': 'p'};
    expect(passedEnvironment(names, user, windows: false), {
      'http_proxy': 'a',
      'HTTP_PROXY': 'b',
    });
    expect(passedEnvironment(names, user, windows: true), {'http_proxy': 'a'});
  });

  test('an unlisted hook on Windows fails to download at once', () async {
    final client = HttpClient()
      ..findProxy = (url) =>
          HttpClient.findProxyFromEnvironment(url, environment: dead);
    addTearDown(client.close);
    await expectLater(
      client.getUrl(Uri.parse('http://example.invalid/')),
      throwsA(
        isA<SocketException>().having(
          (e) => e.message,
          'message',
          contains('refused'),
        ),
      ),
    );
  });

  test('a failure names `hook_network` for a hook that is not listed', () {
    expect(
      hookDownloadHint('native_add', networkAllowed: false),
      allOf(contains('list "native_add" in `hook_network`'), endsWith('\n')),
    );
    expect(hookDownloadHint('native_add', networkAllowed: true), isEmpty);
  });
}
