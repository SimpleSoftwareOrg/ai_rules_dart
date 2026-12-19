// Tagged `runfiles`: the launcher under test imports
// `package:rules_flutter_stock_flutter` and `package:runfiles`, which Bazel
// supplies via the deps its `dart_test` declares. A bare `dart test` resolves
// only this package's pubspec, where those imports do not exist, so the file
// fails to load rather than failing a test.
// Coverage comes from //flutter/private/tools:flutter_cli_test.
@Tags(['runfiles'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:rules_flutter_stock_flutter/stock_flutter.dart';
import 'package:test/test.dart';

import '../flutter_cli.dart';

String _createSdk(
  String parent,
  String name, {
  String version = '3.50.3',
  bool windows = false,
}) {
  final String root = p.join(parent, name);
  final binDir = Directory(p.join(root, 'bin'))..createSync(recursive: true);
  final exeName = windows ? 'flutter.bat' : 'flutter';
  File(p.join(binDir.path, exeName))
    ..writeAsStringSync(windows ? '@echo off\r\n' : '#!/bin/sh\n')
    ..setExecutableIfPosix(posix: !windows);
  File(p.join(root, 'version')).writeAsStringSync('$version\n');
  return root;
}

extension on File {
  void setExecutableIfPosix({required bool posix}) {
    if (posix && !Platform.isWindows) {
      Process.runSync(
        'chmod',
        <String>['+x', path],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
    }
  }
}

CliSdkInfo _sampleInfo({
  String version = '3.50.3',
  String localPath = '',
  bool isCustom = false,
  Map<String, ({String archive, String sha256})>? archives,
}) => CliSdkInfo(
  version: version,
  localPath: localPath,
  isCustom: isCustom,
  archives:
      archives ??
      const <String, ({String archive, String sha256})>{
        'linux-x64': (
          archive: 'stable/linux/flutter_linux_3.50.3-stable.tar.xz',
          sha256: 'deadbeef',
        ),
        'windows-x64': (
          archive: 'stable/windows/flutter_windows_3.50.3-stable.zip',
          sha256: 'deadbeef',
        ),
      },
);

Future<void> _stageUnpack(File archive, Directory unpackDir, String url) async {
  // Simulates extracting an archive containing `flutter/bin/flutter` and `flutter/version`.
  final String bytes = archive.readAsStringSync();
  final String flutterDir = p.join(unpackDir.path, 'flutter');
  Directory(p.join(flutterDir, 'bin')).createSync(recursive: true);
  File(p.join(flutterDir, 'bin', 'flutter')).writeAsStringSync(bytes);
  File(p.join(flutterDir, 'version')).writeAsStringSync('3.50.3\n');
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('flutter_cli_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('formatArchiveSize formats bytes, MB, and GB', () {
    expect(formatArchiveSize(-1), 'unknown size');
    expect(formatArchiveSize(512), '512 B');
    expect(formatArchiveSize(250 * 1000 * 1000), '250.0 MB');
    expect(formatArchiveSize(1250 * 1000 * 1000), '1.25 GB');
  });

  test('detectHostPlatform normalizes OS and arch names', () {
    expect(
      detectHostPlatform(osOverride: 'linux', archOverride: 'x86_64'),
      'linux-x64',
    );
    expect(
      detectHostPlatform(osOverride: 'linux', archOverride: 'aarch64'),
      'linux-arm64',
    );
    expect(
      detectHostPlatform(osOverride: 'macos', archOverride: 'arm64'),
      'darwin-arm64',
    );
    expect(
      detectHostPlatform(osOverride: 'windows', archOverride: 'AMD64'),
      'windows-x64',
    );
    expect(
      detectHostPlatform(osOverride: 'windows', archOverride: 'ARM64'),
      'windows-arm64',
    );
  });

  test('firstCommand, wantsPrintRoot, and withDisabledTelemetryArgs', () {
    expect(firstCommand(<String>['--version']), isNull);
    expect(firstCommand(<String>['-v', 'upgrade']), 'upgrade');
    expect(firstCommand(<String>['--', 'upgrade']), isNull);
    expect(wantsPrintRoot(<String>['--print-root']), isTrue);
    expect(wantsPrintRoot(<String>['--', '--print-root']), isFalse);
    expect(
      withDisabledTelemetryArgs(<String>['pub', 'get']),
      <String>['--suppress-analytics', '--no-version-check', 'pub', 'get'],
    );
    expect(
      withDisabledTelemetryArgs(<String>['--suppress-analytics', '--version']),
      <String>['--no-version-check', '--suppress-analytics', '--version'],
    );
  });

  test(
    'archiveDownloadUri respects FLUTTER_STORAGE_BASE_URL and requires HTTPS',
    () {
      final Uri defaultUri = archiveDownloadUri(
        'stable/linux/a.tar.xz',
        const <String, String>{},
      );
      expect(
        defaultUri.toString(),
        'https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/a.tar.xz',
      );
      final Uri mirrorUri = archiveDownloadUri(
        'stable/linux/a.tar.xz',
        const <String, String>{
          'FLUTTER_STORAGE_BASE_URL': 'https://mirror.example.org/',
        },
      );
      expect(
        mirrorUri.toString(),
        'https://mirror.example.org/flutter_infra_release/releases/stable/linux/a.tar.xz',
      );
      expect(
        () => archiveDownloadUri(
          'stable/linux/a.tar.xz',
          const <String, String>{
            'FLUTTER_STORAGE_BASE_URL': 'http://mirror.example.org',
          },
        ),
        throwsA(isA<StockFlutterException>()),
      );
    },
  );

  test('blocks upgrade, downgrade, and channel naming MODULE.bazel', () async {
    for (final cmd in <String>['upgrade', 'downgrade', 'channel']) {
      final err = StringBuffer();
      final int code = await runFlutterCli(
        <String>[cmd],
        info: _sampleInfo(),
        environment: const <String, String>{},
        err: err,
      );
      expect(code, 1);
      expect(err.toString(), contains('flutter_version'));
      expect(err.toString(), contains('MODULE.bazel'));
    }
  });

  test('linux-arm64 and windows-arm64 give clear error mentioning 404 and workarounds', () async {
    for (final host in <String>['linux-arm64', 'windows-arm64']) {
      final err = StringBuffer();
      final int code = await runFlutterCli(
        <String>['--version'],
        info: _sampleInfo(),
        environment: const <String, String>{},
        hostOverride: host,
        err: err,
        processRunner: (_, _, _, _) async => 0,
      );
      expect(code, 1);
      expect(err.toString(), contains(host));
      expect(err.toString(), contains('404'));
      expect(err.toString(), contains('git'));
      expect(err.toString(), contains('--bazel-flutter'));
      expect(err.toString(), contains('local_path'));
    }
  });

  test('custom flutter.version refuses official download cleanly', () async {
    final err = StringBuffer();
    final int code = await runFlutterCli(
      <String>['--version'],
      info: _sampleInfo(
        version: '3.99.0-custom',
        isCustom: true,
        archives: const {},
      ),
      environment: const <String, String>{},
      hostOverride: 'linux-x64',
      err: err,
      processRunner: (_, _, _, _) async => 0,
    );
    expect(code, 1);
    expect(err.toString(), contains('custom `flutter.version`'));
  });

  test('local_path SDK is used directly and rejects incomplete SDK', () async {
    final String localSdk = _createSdk(
      tmp.path,
      'local_sdk',
    );
    final out = StringBuffer();
    final int ok = await runFlutterCli(
      <String>['--print-root'],
      info: _sampleInfo(version: '', localPath: localSdk, archives: const {}),
      environment: const <String, String>{},
      hostOverride: 'linux-x64',
      isWindows: false,
      out: out,
    );
    expect(ok, 0);
    expect(out.toString().trim(), localSdk);

    final err = StringBuffer();
    final int bad = await runFlutterCli(
      <String>['--print-root'],
      info: _sampleInfo(
        version: '',
        localPath: p.join(tmp.path, 'missing_sdk'),
        archives: const {},
      ),
      environment: const <String, String>{},
      hostOverride: 'linux-x64',
      isWindows: false,
      err: err,
    );
    expect(bad, 1);
    expect(err.toString(), contains('not a complete Flutter SDK'));
  });

  test('downloads, prints size, verifies sha256, unpacks atomically, caches, and runs in working dir', () async {
    final List<int> payload = utf8.encode('#!/bin/sh\necho ok\n');
    final digest = sha256.convert(payload).toString();
    var hits = 0;
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    server.listen((HttpRequest req) async {
      hits += 1;
      req.response.statusCode = 200;
      req.response.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });
    try {
      final String cacheHome = p.join(tmp.path, 'xdg_cache');
      final String workDir = p.join(tmp.path, 'work');
      Directory(workDir).createSync(recursive: true);
      final env = <String, String>{
        'XDG_CACHE_HOME': cacheHome,
        'FLUTTER_STORAGE_BASE_URL': 'http://127.0.0.1:${server.port}',
        'BUILD_WORKING_DIRECTORY': workDir,
        'BUILD_WORKSPACE_DIRECTORY': tmp.path,
      };
      final CliSdkInfo info = _sampleInfo(
        archives: <String, ({String archive, String sha256})>{
          'linux-x64': (
            archive: 'stable/linux/flutter_linux_3.50.3-stable.tar.xz',
            sha256: digest,
          ),
        },
      );

      final out1 = StringBuffer();
      final err1 = StringBuffer();
      final int code1 = await runFlutterCli(
        <String>['--print-root'],
        info: info,
        environment: env,
        hostOverride: 'linux-x64',
        isWindows: false,
        out: out1,
        err: err1,
        unpacker: _stageUnpack,
      );
      expect(code1, 0, reason: err1.toString());
      final String expectedRoot = p.join(
        cacheHome,
        'rules_flutter',
        'sdk',
        '3.50.3',
      );
      expect(out1.toString().trim(), expectedRoot);
      expect(err1.toString(), contains('${payload.length} B'));
      expect(hits, 1);

      // Staging artifacts were cleaned up.
      final List<String> entries = Directory(
        p.join(cacheHome, 'rules_flutter', 'sdk'),
      ).listSync().map((e) => p.basename(e.path)).toList();
      expect(
        entries.where(
          (n) => n.startsWith('.download-') || n.startsWith('.unpack-'),
        ),
        isEmpty,
      );

      // Second invocation reuses cache without touching server and suppresses telemetry.
      String? capturedExe;
      List<String>? capturedArgs;
      String? capturedCwd;
      Map<String, String>? capturedEnv;
      final int code2 = await runFlutterCli(
        <String>['pub', 'get'],
        info: info,
        environment: env,
        hostOverride: 'linux-x64',
        isWindows: false,
        unpacker: _stageUnpack,
        processRunner: (exe, cmdArgs, cwd, childEnv) async {
          capturedExe = exe;
          capturedArgs = cmdArgs;
          capturedCwd = cwd;
          capturedEnv = childEnv;
          return 0;
        },
      );
      expect(code2, 0);
      expect(hits, 1);
      expect(capturedExe, p.join(expectedRoot, 'bin', 'flutter'));
      expect(capturedArgs, <String>[
        '--suppress-analytics',
        '--no-version-check',
        'pub',
        'get',
      ]);
      expect(capturedCwd, workDir);
      expect(capturedEnv?['FLUTTER_SUPPRESS_ANALYTICS'], 'true');
      expect(capturedEnv?['FLUTTER_ROOT'], expectedRoot);
    } finally {
      await server.close(force: true);
    }
  });

  test(
    'wrong sha256 or unpack failure leaves no partial SDK directory',
    () async {
      final List<int> payload = utf8.encode('corrupt');
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      server.listen((HttpRequest req) async {
        req.response.statusCode = 200;
        req.response.contentLength = payload.length;
        req.response.add(payload);
        await req.response.close();
      });
      try {
        final String cacheHome = p.join(tmp.path, 'bad_cache');
        final env = <String, String>{
          'XDG_CACHE_HOME': cacheHome,
          'FLUTTER_STORAGE_BASE_URL': 'http://127.0.0.1:${server.port}',
        };
        final err = StringBuffer();
        final int code = await runFlutterCli(
          <String>['--print-root'],
          info: _sampleInfo(
            archives: const <String, ({String archive, String sha256})>{
              'linux-x64': (
                archive: 'stable/linux/flutter_linux_3.50.3-stable.tar.xz',
                sha256: '0000000000000000000000000000000000000000000000000000000000000000',
              ),
            },
          ),
          environment: env,
          hostOverride: 'linux-x64',
          isWindows: false,
          err: err,
          unpacker: _stageUnpack,
        );
        expect(code, 1);
        expect(err.toString(), contains('checksum mismatch'));
        expect(
          Directory(p.join(cacheHome, 'rules_flutter', 'sdk', '3.50.3'))
              .existsSync(),
          isFalse,
        );
        final List<String> entries = Directory(
          p.join(cacheHome, 'rules_flutter', 'sdk'),
        ).listSync().map((e) => p.basename(e.path)).toList();
        expect(
          entries.where(
            (n) => n.startsWith('.download-') || n.startsWith('.unpack-'),
          ),
          isEmpty,
        );
      } finally {
        await server.close(force: true);
      }
    },
  );

  test('runFlutterPubGet refuses missing SDK with fetch instruction and runs when present', () async {
    final String cacheHome = p.join(tmp.path, 'empty_cache');
    await expectLater(
      () => runFlutterPubGet(
        toolName: 'android_pin',
        appDir: tmp.path,
        self: '/nonexistent/bin/tool',
        environment: <String, String>{
          'HOME': tmp.path,
          'XDG_CACHE_HOME': cacheHome,
          'PATH': '',
        },
        wantedVersion: '3.50.3',
      ),
      throwsA(
        isA<StockFlutterException>().having(
          (e) => e.message,
          'message',
          contains(fetchFlutterCommand),
        ),
      ),
    );

    final String cachedRoot = _createSdk(
      p.join(cacheHome, 'rules_flutter', 'sdk'),
      '3.50.3',
    );
    final log = StringBuffer();
    String? ranExe;
    List<String>? ranArgs;
    await runFlutterPubGet(
      toolName: 'apple_pin',
      appDir: tmp.path,
      self: '/nonexistent/bin/tool',
      environment: <String, String>{
        'HOME': tmp.path,
        'XDG_CACHE_HOME': cacheHome,
        'PATH': '',
      },
      wantedVersion: '3.50.3',
      log: log,
      runner: (exe, args, cwd, childEnv) async {
        ranExe = exe;
        ranArgs = args;
        return ProcessResult(0, 0, '', '');
      },
    );
    expect(ranExe, p.join(cachedRoot, 'bin', 'flutter'));
    expect(ranArgs, <String>[
      '--suppress-analytics',
      '--no-version-check',
      'pub',
      'get',
    ]);
    expect(log.toString(), contains('apple_pin: running `flutter pub get`'));
  });
}
