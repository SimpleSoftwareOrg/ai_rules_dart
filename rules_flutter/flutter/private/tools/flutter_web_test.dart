/// The pages of a `flutter_web_test`, what they load, and what the test file
/// says about the platforms it runs on.
///
/// The runner opens a host page. It holds the test page in a frame, as the
/// page of `flutter test --platform chrome` does, because `package:flutter_test`
/// sends the port of its suite to `window.parent`. The host page passes the
/// messages between that port and the runner's WebSocket.
library;

import 'dart:convert';
import 'dart:io';

import 'package:boolean_selector/boolean_selector.dart';

import 'flutter_integration_test_launcher.dart';
import 'flutter_integration_test_web_serve.dart';

/// The value of `FLUTTER_INTEGRATION_TEST_PLATFORM` of a `flutter_web_test`.
const webTestPlatform = 'flutter_web_test';

/// Where the script is served that loads the modules and starts the program.
const _scriptUrl = '/test.dart.js';

/// What a golden comparison is answered, which the test then fails with.
const goldenRefusal =
    'golden files are not compared here. Compare them in a flutter_test.';

/// What a test's page loads, as paths on this machine.
class WebTestSite {
  const WebTestSite({
    required this.testPath,
    required this.pageScript,
    required this.webSdkDir,
    required this.sdkScripts,
    required this.moduleFile,
  });

  /// The test file, as a path in its workspace.
  final String testPath;

  /// The script that loads the modules and starts the program.
  final String pageScript;

  /// The directory with `flutter_js/` and `canvaskit/`.
  final String webSdkDir;

  /// The Dart SDK's scripts and their source maps, by file name.
  final Map<String, String> sdkScripts;

  /// The file of a module by its path in the runfiles, or null.
  final String? Function(String path) moduleFile;

  /// The page of the test, at the path that stock serves it from.
  String get _pageUrl =>
      '/${testPath.replaceFirst(RegExp(r'\.dart$'), '')}.html';

  /// The file that [path] (without its leading `/`) names, or null.
  File? _fileOf(String path) {
    String? under(String prefix) =>
        path.startsWith(prefix) ? path.substring(prefix.length) : null;
    final String? sdk = under('modules/sdk/');
    final String? module = under('modules/');
    final String? file = switch (path) {
      'test.dart.js' => pageScript,
      'flutter.js' => '$webSdkDir/flutter_js/flutter.js',
      _ when sdk != null => sdkScripts[sdk],
      _ when module != null => moduleFile(module),
      _ when path.startsWith('canvaskit/') => '$webSdkDir/$path',
      _ => null,
    };
    return file == null ? null : File(file);
  }

  /// Answers a request of one of the pages. One that cannot be read or
  /// answered gets an error, and the run goes on.
  Future<void> serve(HttpRequest request) async {
    try {
      await _answer(request, Uri.decodeComponent(request.uri.path));
    } on FormatException {
      // The path's bytes are no UTF-8.
      request.response.statusCode = HttpStatus.badRequest;
      await request.response.close();
    } on FileSystemException {
      await serveInternalError(request.response);
    }
  }

  Future<void> _answer(HttpRequest request, String path) async {
    if (path == '/' || path == _pageUrl) {
      final String page = path == '/'
          ? webTestHostPage(_pageUrl)
          : webTestPage(testPath);
      request.response.headers.contentType = ContentType.html;
      request.response.write(page);
      await request.response.close();
      return;
    }
    // The test asks for it relative to its page.
    if (path.endsWith('/flutter_goldens')) {
      request.response.write(goldenRefusal);
      await request.response.close();
      return;
    }
    final bool escapes = path.split('/').any((s) => s == '..' || s == '.');
    final File? file = escapes ? null : _fileOf(path.substring(1));
    if (file == null || !file.existsSync()) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    await serveBundleFile(request, file, path);
  }
}

/// [value] as JavaScript in a page: no `<` that could end the script.
String _js(Object value) => json.encode(value).replaceAll('<', r'\u003c');

/// The page that holds the test page at [pageUrl] and talks to the runner.
///
/// The runner speaks as soon as the socket is open, and the port of the test
/// comes later, so what arrives before it is kept. A file of the workspace is
/// named by its path in it, without the scheme it was compiled under.
String webTestHostPage(String pageUrl) =>
    '''
<!DOCTYPE html>
<html>
<head><meta charset="UTF-8"><title>flutter_web_test</title></head>
<body>
<script>
const socket = new WebSocket('ws://' + location.host + ${_js(integrationWebSocketPath)} + location.search);
const workspace = new RegExp('org-dartlang-app:/+', 'g');
const send = (message) => socket.send(JSON.stringify(message).replaceAll(workspace, ''));
let kept = [];
let receive = (message) => kept.push(message);
socket.onmessage = (event) => receive(JSON.parse(event.data));
socket.onopen = () => {
  const frame = document.createElement('iframe');
  frame.width = 800;
  frame.height = 600;
  frame.src = ${_js(pageUrl)};
  document.body.append(frame);
};
addEventListener('message', (event) => {
  if (event.data !== 'port') return send(event.data);
  const port = event.ports[0];
  port.onmessage = (message) => send(message.data);
  receive = (message) => port.postMessage(message);
  kept.forEach(receive);
  kept = [];
});
</script>
</body>
</html>
''';

/// The page that runs the test file [testPath], in the shape of stock's.
///
/// An exception that the framework catches is only in the browser's console,
/// so the page sends the errors written there.
String webTestPage(String testPath) =>
    '''
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<script>
window.testSelector = ${_js(testPath)};
const report = (type, message) => parent.postMessage({type, message: String(message)}, location.origin);
const consoleError = console.error;
console.error = (...parts) => {
  report('consoleError', parts.join(' '));
  consoleError.apply(console, parts);
};
addEventListener('dartLoadException', (event) => report('uncaughtError', event.detail));
</script>
<script src="/flutter.js"></script>
<script>
_flutter.buildConfig = {builds: [{compileTarget: 'dartdevc', renderer: 'canvaskit', mainJsPath: '$_scriptUrl'}]};
_flutter.loader.load({config: {canvasKitBaseUrl: '/canvaskit/'}});
</script>
</head>
</html>
''';

/// What a test file says about its platforms, read at build time
/// (`extract_library_tags --platform`).
typedef PlatformAnnotations = ({String? testOn, bool skip, String? skipReason});

/// Reads the annotations from the JSON that also holds the file's tags.
PlatformAnnotations parsePlatformAnnotations(String text) {
  final Object? decoded = json.decode(text);
  final Object? skip = decoded is Map ? decoded['skip'] : null;
  return (
    testOn: decoded is Map ? decoded['testOn'] as String? : null,
    skip: skip != null,
    skipReason: skip is String ? skip : null,
  );
}

/// The variables of a platform selector that hold in Chrome, as `test_api`
/// evaluates them for a suite that stock runs there.
const _chromeVariables = {'chrome', 'browser', 'blink', 'js', 'dart2js'};

/// Whether a file with the `@TestOn` [selector] runs in Chrome.
///
/// Throws a [FormatException] when [selector] is no platform selector.
bool runsInChrome(String? selector) =>
    selector == null ||
    BooleanSelector.parse(selector).evaluate(_chromeVariables.contains);
