import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/stock_tool.dart';
import 'package:test/test.dart';

/// [path] as this system writes it: the tool gives `\` on Windows, also where a test joined with `/`.
String _host(String path) =>
    Platform.isWindows ? path.replaceAll('/', r'\') : path;

/// What separates the folders of `PATH` on this system.
final String _separator = Platform.isWindows ? ';' : ':';

void main() {
  late Directory tmp;
  // Resolved, because the PATH lookup resolves symlinks and the system temp directory can be
  // one (macOS's /var/folders is /private/var/folders).
  setUp(
    () => tmp = Directory(
      Directory.systemTemp
          .createTempSync('stock_tool_test')
          .resolveSymbolicLinksSync(),
    ),
  );
  tearDown(() => tmp.deleteSync(recursive: true));

  /// A directory shaped like a Flutter SDK, with [version] in its cache file.
  String sdk(String name, {String? version, bool? windows}) {
    final String root = _host('${tmp.path}/$name');
    final bool bat = windows ?? Platform.isWindows;
    File('$root/bin/${bat ? 'flutter.bat' : 'flutter'}')
        .createSync(recursive: true);
    if (version != null) {
      File('$root/bin/cache/flutter.version.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'flutterVersion': version,
            'frameworkVersion': version,
          }),
        );
    }
    return root;
  }

  test('found from the flag (executable or root), FLUTTER_ROOT, then PATH', () {
    final String a = sdk('a', version: '3.47.7');
    final String b = sdk('b');
    final String c = sdk('c');
    expect(
      StockTool.find(
        flag: '$a/bin/flutter',
        self: '/x',
        environment: const <String, String>{},
      ).root,
      a,
    );
    expect(
      StockTool.find(
        flag: a,
        self: '/x',
        environment: const <String, String>{},
      ).root,
      a,
    );
    expect(
      StockTool.find(
        self: '/x',
        environment: <String, String>{'FLUTTER_ROOT': b, 'PATH': '$c/bin'},
      ).root,
      b,
    );
    expect(
      StockTool.find(
        self: '/x',
        environment: <String, String>{'PATH': '/nowhere$_separator$c/bin'},
      ).root,
      c,
    );
  });

  test('a missing tool is an error that says what to do', () {
    expect(
      () => StockTool.find(
        self: '/x',
        environment: const <String, String>{'PATH': '/nowhere'},
      ),
      throwsA(
        isA<UsageException>().having(
          (UsageException e) => e.message,
          'message',
          contains('--bazel-flutter'),
        ),
      ),
    );
  });

  test('version: equal passes, another fails unless allowed, an unknown wanted version passes', () {
    final tool = StockTool(sdk('a', version: '3.47.7'));
    expect(tool.version, '3.47.7');
    tool.checkVersion('3.47.7', allowMismatch: false);
    tool.checkVersion(null, allowMismatch: false);
    expect(
      () => tool.checkVersion('3.44.0', allowMismatch: false),
      throwsA(
        isA<UsageException>().having(
          (UsageException e) => e.message,
          'message',
          allOf(contains('3.47.7'), contains('3.44.0')),
        ),
      ),
    );
    tool.checkVersion('3.44.0', allowMismatch: true);
    expect(StockTool(sdk('b')).version, isNull);
  });

  test('an IDE shim names the real SDK, and a shim is never taken for one', () {
    final String real = sdk('real', version: '3.47.7');
    final String shim = sdk('shim');
    File('$shim/bin/$shimConfigName')
        .writeAsStringSync(jsonEncode(<String, Object?>{'flutterRoot': real}));
    expect(shimRoot('$shim/bin/flutter'), real);
    expect(shimRoot('$real/bin/flutter'), isNull);
    expect(
      StockTool.find(
        self: '$shim/bin/flutter',
        environment: const <String, String>{},
      ).root,
      real,
    );
    // Another process whose FLUTTER_ROOT or PATH leads to the shim still finds the real SDK.
    expect(
      StockTool.find(
        self: '/x',
        environment: <String, String>{
          'FLUTTER_ROOT': shim,
          'PATH': '$shim/bin$_separator$real/bin',
        },
      ).root,
      real,
    );
  });

  test('on Windows PATH splits on ; and finds flutter.bat', () {
    final String first = sdk('win_first', version: '3.44.0', windows: true);
    final String second = sdk('win_second', version: '3.50.3', windows: true);
    final tool = StockTool.find(
      self: '/x',
      environment: <String, String>{
        'PATH': '$first/bin;$second/bin',
        'XDG_CACHE_HOME': '${tmp.path}/cache',
        'HOME': tmp.path,
      },
      wantedVersion: '3.50.3',
      isWindows: true,
    );
    expect(tool.root, second);
    expect(tool.executable, endsWith('flutter.bat'));
    expect(tool.source, StockFlutterSource.pathEnv);
  });

  test('skips mismatched PATH SDK to find matching unpacked cache SDK', () {
    final String wrong = sdk('wrong', version: '3.44.0', windows: false);
    final cacheHome = '${tmp.path}/xdg_cache';
    final String cached = sdk(
      'xdg_cache/rules_flutter/sdk/3.50.3',
      version: '3.50.3',
      windows: false,
    );
    final tool = StockTool.find(
      self: '/x',
      environment: <String, String>{
        'PATH': '$wrong/bin',
        'XDG_CACHE_HOME': cacheHome,
        'HOME': tmp.path,
      },
      wantedVersion: '3.50.3',
      isWindows: false,
    );
    expect(_host(tool.root), cached);
    expect(tool.source, StockFlutterSource.cache);
  });

  test('missing stock flutter directs user to bazel run @rules_flutter//flutter:flutter -- --version', () {
    expect(
      () => StockTool.find(
        self: '/x',
        environment: <String, String>{
          'PATH': '',
          'XDG_CACHE_HOME': '${tmp.path}/empty',
          'HOME': tmp.path,
        },
        wantedVersion: '3.50.3',
        isWindows: false,
      ),
      throwsA(
        isA<UsageException>().having(
          (UsageException e) => e.message,
          'message',
          contains(fetchFlutterCommand),
        ),
      ),
    );
  });
}
