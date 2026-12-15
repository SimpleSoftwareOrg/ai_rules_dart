/// Unit tests for `package:real_apps`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:real_apps/app.dart';
import 'package:real_apps/archives.dart';
import 'package:real_apps/build.dart';
import 'package:real_apps/overlay.dart';
import 'package:real_apps/report.dart';
import 'package:test/test.dart';

/// Entry point.
void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('real_apps_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String path, [String content = 'x']) {
    File(path)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  group('applyOverlay', () {
    test('adds the files of the overlay', () {
      final String overlay = p.join(tmp.path, 'overlay');
      final String app = p.join(tmp.path, 'app');
      write(p.join(overlay, 'MODULE.bazel'), 'module()');
      write(p.join(overlay, 'packages', 'a', 'BUILD.bazel'), 'a');
      write(p.join(app, 'packages', 'a', 'pubspec.yaml'), 'name: a');
      expect(applyOverlay(overlayDir: overlay, appDir: app), [
        'MODULE.bazel',
        'packages/a/BUILD.bazel',
      ]);
      expect(File(p.join(app, 'MODULE.bazel')).readAsStringSync(), 'module()');
      expect(
        File(p.join(app, 'packages', 'a', 'BUILD.bazel')).existsSync(),
        isTrue,
      );
    });

    test(
      'fails, copying nothing, when a file would replace one of the app',
      () {
        final String overlay = p.join(tmp.path, 'overlay');
        final String app = p.join(tmp.path, 'app');
        write(p.join(overlay, 'MODULE.bazel'));
        write(p.join(overlay, 'android', 'BUILD.bazel'));
        write(p.join(app, 'android', 'BUILD.bazel'), "the app's own");
        expect(
          () => applyOverlay(overlayDir: overlay, appDir: app),
          throwsA(
            isA<RealAppException>().having(
              (e) => e.message,
              'message',
              allOf(
                contains('would replace files of the app'),
                contains('android/BUILD.bazel'),
                isNot(contains('MODULE.bazel')),
              ),
            ),
          ),
        );
        expect(File(p.join(app, 'MODULE.bazel')).existsSync(), isFalse);
        expect(
          File(p.join(app, 'android', 'BUILD.bazel')).readAsStringSync(),
          "the app's own",
        );
      },
    );

    test(
      'fails when the app has a file where the overlay needs a directory',
      () {
        final String overlay = p.join(tmp.path, 'overlay');
        final String app = p.join(tmp.path, 'app');
        write(p.join(overlay, 'tool', 'BUILD.bazel'));
        write(p.join(app, 'tool'), 'a file');
        expect(
          () => applyOverlay(overlayDir: overlay, appDir: app),
          throwsA(
            isA<RealAppException>().having(
              (e) => e.message,
              'message',
              contains('tool/BUILD.bazel (the app has tool)'),
            ),
          ),
        );
      },
    );

    test('fails when the overlay replaces a directory with a file', () {
      final String overlay = p.join(tmp.path, 'overlay');
      final String app = p.join(tmp.path, 'app');
      write(p.join(overlay, 'lib'));
      write(p.join(app, 'lib', 'main.dart'));
      expect(
        () => applyOverlay(overlayDir: overlay, appDir: app),
        throwsA(isA<RealAppException>()),
      );
    });
  });

  group('loadRealApp', () {
    String appYaml({
      String issue =
          'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/444',
      String command = 'build',
    }) =>
        '''
schema: real-app/1
repository: https://github.com/example/app
commit: 0123456789abcdef0123456789abcdef01234567
licence: MIT
version: 1.2.3+4
flutter: 3.47.7
hosts: [linux, macos]
pub_get: ["."]
known_failures:
  - command: $command
    output_contains: "ERROR: something"
    issue: $issue
''';

    void makeApp(String yaml) {
      final String dir = p.join(tmp.path, 'apps', 'demo');
      write(p.join(dir, 'app.yaml'), yaml);
      write(p.join(dir, 'overlay', 'MODULE.bazel'));
      write(
        p.join(dir, 'e2e.yaml'),
        'schema: mivr-e2e-spec/1\ncommands:\n  - name: build\n    run: bazel build //...\n',
      );
    }

    test('reads app.yaml', () {
      makeApp(appYaml());
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      expect(app.commit, '0123456789abcdef0123456789abcdef01234567');
      expect(app.hosts, ['linux', 'macos']);
      expect(app.pubGet, ['.']);
      expect(app.knownFailures.single.issueNumber, 444);
      expect(app.knownFailures.single.outputContains, ['ERROR: something']);
      expect(listRealApps(p.join(tmp.path, 'apps')), ['demo']);
    });

    test('refuses a known failure without an issue of this repository', () {
      makeApp(appYaml(issue: 'https://github.com/other/repo/issues/1'));
      expect(
        () => loadRealApp(p.join(tmp.path, 'apps'), 'demo'),
        throwsA(
          isA<RealAppException>().having(
            (e) => e.message,
            'message',
            contains('issue must be a link to an issue'),
          ),
        ),
      );
    });

    test('refuses a known failure of a command e2e.yaml does not have', () {
      makeApp(appYaml(command: 'test'));
      expect(
        () => loadRealApp(p.join(tmp.path, 'apps'), 'demo'),
        throwsA(
          isA<RealAppException>().having(
            (e) => e.message,
            'message',
            contains('"test", which is no command of e2e.yaml'),
          ),
        ),
      );
    });

    test('judges a failure by its command and output', () {
      makeApp(appYaml());
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      BuildResult judge(String command, String output) => judgeFailure(
        app: app,
        host: 'linux',
        command: command,
        message: 'expected exit code 0, got 1',
        output: output,
      );
      final BuildResult known = judge('build', 'x\nERROR: something broke\n');
      expect(known.status, BuildStatus.known);
      expect(known.knownIssue, endsWith('/issues/444'));
      expect(judge('build', 'ERROR: other').status, BuildStatus.failed);
      expect(
        judge('another', 'ERROR: something').status,
        BuildStatus.failed,
      );
    });

    test('a run turns red on a missing host or a closed issue', () {
      makeApp(appYaml());
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      const linuxKnown = BuildResult(
        app: 'demo',
        host: 'linux',
        status: BuildStatus.known,
        command: 'build',
        knownIssue:
            'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/444',
      );
      const macosOk = BuildResult(
        app: 'demo',
        host: 'macos',
        status: BuildStatus.ok,
      );
      expect(judgeApp(app, [linuxKnown, macosOk], (_) => true).red, isFalse);
      final AppVerdict missing = judgeApp(app, [linuxKnown], (_) => true);
      expect(missing.red, isTrue);
      expect(missing.missingHosts, ['macos']);
      expect(missing.body('URL'), contains('**macos**: no report'));
      final AppVerdict closed = judgeApp(
        app,
        [linuxKnown, macosOk],
        (_) => false,
      );
      expect(closed.red, isTrue);
      expect(closed.body('URL'), contains('which is closed'));
      final AppVerdict failed = judgeApp(app, [
        linuxKnown,
        const BuildResult(
          app: 'demo',
          host: 'macos',
          status: BuildStatus.failed,
          command: 'build',
          message: 'ERROR: boom',
        ),
        const BuildResult(app: 'other', host: 'linux', status: BuildStatus.ok),
      ], (_) => true);
      expect(failed.red, isTrue);
      expect(failed.body('URL'), contains('failed in "build"'));
      expect(failed.body('URL'), contains('ERROR: boom'));
      expect(failed.results, hasLength(2));
    });

    test('a report survives its JSON', () {
      const result = BuildResult(
        app: 'demo',
        host: 'linux',
        status: BuildStatus.ok,
        notSeen: [
          'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1',
        ],
      );
      final String path = p.join(tmp.path, 'reports', 'demo-linux.json');
      writeReport(path, result);
      final BuildResult back = readReports(p.join(tmp.path, 'reports')).single;
      expect(back.toJson(), result.toJson());
      expect(
        jsonDecode(File(path).readAsStringSync()),
        containsPair('status', 'ok'),
      );
    });
  });

  group('archives', () {
    test('sha256 gives the FIPS 180-4 test vectors', () {
      String hex(List<int> d) =>
          d.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      expect(
        hex(sha256(const [])),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      expect(
        hex(sha256(utf8.encode('abc'))),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      expect(
        hex(
          sha256(
            utf8.encode(
              'abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq',
            ),
          ),
        ),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      );
    });

    test('finds one archive of each module and writes their overrides', () {
      final String dir = p.join(tmp.path, 'out');
      write(p.join(dir, 'rules_dart-v0.45.1.tar.gz'), 'abc');
      write(p.join(dir, 'rules_dart-v0.45.1.docs.tar.gz'));
      write(p.join(dir, 'rules_dart-v0.45.1-pub_scanner-linux_x64.tar.gz'));
      write(p.join(dir, 'rules_flutter-v0.51.0.tar.gz'), 'abc');
      final List<ReleaseArchive> archives = findArchives(dir);
      expect(archives.map((a) => a.stripPrefix), [
        'rules_dart-0.45.1',
        'rules_flutter-0.51.0',
      ]);
      expect(
        archives.first.integrity,
        'sha256-ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=',
      );
      final String module = p.join(tmp.path, 'MODULE.bazel');
      write(
        module,
        'module(name = "app")\n\n'
        'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")\n'
        'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")\n',
      );
      writeArchiveOverrides(module, archives);
      final String text = File(module).readAsStringSync();
      expect(text, contains('module_name = "ai_rules_dart",'));
      expect(text, contains('strip_prefix = "rules_flutter-0.51.0",'));
      expect(text, contains(Uri.file(archives.last.path).toString()));
    });

    test('refuses a directory with two archives of a module', () {
      final String dir = p.join(tmp.path, 'out');
      write(p.join(dir, 'rules_dart-v0.45.1.tar.gz'));
      write(p.join(dir, 'rules_dart-v0.45.0.tar.gz'));
      write(p.join(dir, 'rules_flutter-v0.51.0.tar.gz'));
      expect(
        () => findArchives(dir),
        throwsA(
          isA<RealAppException>().having(
            (e) => e.message,
            'message',
            contains('2 archives of rules_dart'),
          ),
        ),
      );
    });

    test('refuses an overlay MODULE.bazel that overrides a module itself', () {
      final String module = p.join(tmp.path, 'MODULE.bazel');
      write(
        module,
        'bazel_dep(name = "ai_rules_flutter", version = "0.0.0")\n'
        'bazel_dep(name = "ai_rules_dart", version = "0.0.0")\n'
        'local_path_override(\n    module_name = "ai_rules_dart",\n    path = "..",\n)\n',
      );
      const archive = ReleaseArchive(
        module: 'rules_dart',
        version: '1.0.0',
        path: '/a.tar.gz',
        integrity: 'sha256-x',
      );
      expect(
        () => writeArchiveOverrides(module, [archive]),
        throwsA(isA<RealAppException>()),
      );
    });

    test('takes one release tag of each module', () {
      expect(parseReleaseTags('rules_flutter-v0.51.0, rules_dart-v0.45.1'), [
        'rules_dart-v0.45.1',
        'rules_flutter-v0.51.0',
      ]);
      expect(
        () => parseReleaseTags('rules_dart-v0.45.1'),
        throwsA(isA<RealAppException>()),
      );
      expect(
        () => parseReleaseTags('rules_dart-v0.45.1,rules_dart-v0.45.0'),
        throwsA(isA<RealAppException>()),
      );
    });
  });
}
