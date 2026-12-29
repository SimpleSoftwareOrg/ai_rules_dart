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

    test('judges a failure by its command and its own output', () {
      makeApp(appYaml());
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      StepFailure judge(String command, String output) => judgeFailure(
        app: app,
        command: command,
        message: 'expected exit code 0, got 1',
        output: output,
      );
      final StepFailure known = judge('build', 'x\nERROR: something broke\n');
      expect(known.knownIssue, endsWith('/issues/444'));
      expect(judge('build', 'ERROR: other').knownIssue, isNull);
      expect(judge('another', 'ERROR: something').knownIssue, isNull);
    });

    test('a build is known only when every failure is', () {
      const known = StepFailure(
        command: 'build',
        knownIssue:
            'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/444',
      );
      const other = StepFailure(command: 'build', message: 'ERROR: new');
      expect(
        const BuildResult(app: 'demo', host: 'linux').status,
        BuildStatus.ok,
      );
      expect(
        const BuildResult(app: 'demo', host: 'linux', failures: [known]).status,
        BuildStatus.known,
      );
      expect(
        const BuildResult(
          app: 'demo',
          host: 'linux',
          failures: [known, other],
        ).status,
        BuildStatus.failed,
      );
    });

    const issue444 =
        'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/444';
    const linuxKnown = BuildResult(
      app: 'demo',
      host: 'linux',
      failures: [StepFailure(command: 'build', knownIssue: issue444)],
    );
    const macosOk = BuildResult(app: 'demo', host: 'macos');
    Reports reports(List<BuildResult> results, [Map<String, String>? bad]) =>
        (results: results, bad: bad ?? {});

    test('a run turns red on a missing host or a closed issue', () {
      makeApp(appYaml());
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      expect(
        judgeApp(app, reports([linuxKnown, macosOk]), (_) => true).red,
        isFalse,
      );
      final AppVerdict missing = judgeApp(
        app,
        reports([linuxKnown]),
        (_) => true,
      );
      expect(missing.red, isTrue);
      expect(missing.missingHosts, ['macos']);
      expect(missing.body('URL'), contains('**macos**: no report'));
      final AppVerdict closed = judgeApp(
        app,
        reports([linuxKnown, macosOk]),
        (_) => false,
      );
      expect(closed.red, isTrue);
      expect(closed.body('URL'), contains('which is closed'));
      final AppVerdict failed = judgeApp(
        app,
        reports([
          linuxKnown,
          const BuildResult(
            app: 'demo',
            host: 'macos',
            failures: [StepFailure(command: 'build', message: 'ERROR: boom')],
          ),
          const BuildResult(app: 'other', host: 'linux'),
        ]),
        (_) => true,
      );
      expect(failed.red, isTrue);
      expect(failed.body('URL'), contains('failed in "build"'));
      expect(failed.body('URL'), contains('ERROR: boom'));
      expect(failed.results, hasLength(2));
    });

    test('a bad report makes its app red and leaves the others be', () {
      makeApp(appYaml());
      final String dir = p.join(tmp.path, 'reports');
      writeReport(p.join(dir, 'demo-linux.json'), linuxKnown);
      write(p.join(dir, 'demo-macos.json'), '{"app": "demo", "host": ');
      write(p.join(dir, 'other-linux.json'), '{"app": "other"}');
      final Reports read = readReports(dir);
      expect(read.results, hasLength(1));
      expect(read.bad.keys, ['demo-macos.json', 'other-linux.json']);
      final RealApp app = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
      final AppVerdict verdict = judgeApp(app, read, (_) => true);
      expect(verdict.red, isTrue);
      expect(verdict.badReports.single, startsWith('`demo-macos.json`'));
      expect(verdict.results.single.host, 'linux');
      final AppVerdict lying = judgeApp(
        app,
        reports([
          linuxKnown,
          const BuildResult(
            app: 'demo',
            host: 'macos',
            failures: [StepFailure(command: 'rm -rf', message: 'x')],
          ),
        ]),
        (_) => true,
      );
      expect(lying.red, isTrue);
      expect(lying.badReports.single, contains('"rm -rf" is no command'));
    });

    test('a report survives its JSON', () {
      const result = BuildResult(
        app: 'demo',
        host: 'linux',
        failures: [
          StepFailure(command: 'build', message: 'm', knownIssue: issue444),
          StepFailure(message: 'before'),
        ],
        notSeen: [
          'https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1',
        ],
      );
      final String path = p.join(tmp.path, 'reports', 'demo-linux.json');
      writeReport(path, result);
      final BuildResult back = readReports(
        p.join(tmp.path, 'reports'),
      ).results.single;
      expect(back.toJson(), result.toJson());
      expect(
        jsonDecode(File(path).readAsStringSync()),
        containsPair('status', 'failed'),
      );
    });
  });

  group('stockFlutterSteps', () {
    RealApp app() {
      final String dir = p.join(tmp.path, 'apps', 'demo');
      write(
        p.join(dir, 'app.yaml'),
        '''
schema: real-app/1
repository: https://github.com/example/app
commit: 0123456789abcdef0123456789abcdef01234567
licence: MIT
version: 1.2.3+4
flutter: 3.47.7
hosts: [linux, macos]
pub_get: ["."]
known_failures: []
''',
      );
      write(p.join(dir, 'overlay', 'MODULE.bazel'));
      write(
        p.join(dir, 'e2e.yaml'),
        'schema: mivr-e2e-spec/1\ncommands:\n  - name: build\n    run: bazel build //...\n',
      );
      return loadRealApp(p.join(tmp.path, 'apps'), 'demo');
    }

    test('precaches the iOS artifacts before the pin on macOS', () {
      final List<List<String>> steps = [
        for (final s in stockFlutterSteps(app(), 'macos')) s.arguments,
      ];
      expect(steps.first, containsAll(['precache', '--ios']));
      expect(steps.last, containsAll(['pub', 'get']));
    });

    test('does not precache on Linux', () {
      final List<List<String>> steps = [
        for (final s in stockFlutterSteps(app(), 'linux')) s.arguments,
      ];
      expect(steps.expand((a) => a), isNot(contains('precache')));
      expect(steps, hasLength(1));
    });

    test(
      'runs pub get inside the staged workspace rather than appDir',
      () async {
        final String remote = p.join(tmp.path, 'remote');
        write(p.join(remote, 'pubspec.yaml'), 'name: demo\n');
        void git(List<String> args) {
          final ProcessResult res = Process.runSync('git', [
            '-C',
            remote,
            ...args,
          ]);
          expect(res.exitCode, 0, reason: '${res.stderr}');
        }

        git(['init', '--quiet']);
        git(['config', 'user.name', 'test']);
        git(['config', 'user.email', 'test@invalid']);
        git(['add', 'pubspec.yaml']);
        git(['commit', '--quiet', '-m', 'init']);
        final String commit =
            (Process.runSync('git', [
                      '-C',
                      remote,
                      'rev-parse',
                      'HEAD',
                    ]).stdout
                    as String)
                .trim();

        final String appDir = p.join(tmp.path, 'apps', 'demo');
        write(
          p.join(appDir, 'app.yaml'),
          '''
schema: real-app/1
repository: ${Uri.directory(remote)}
commit: $commit
licence: MIT
version: 1.2.3+4
flutter: 3.47.7
hosts: [linux]
pub_get: ["."]
known_failures: []
''',
        );
        write(
          p.join(appDir, 'overlay', 'MODULE.bazel'),
          'module(name = "demo")\n'
          'bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")\n'
          'bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")\n',
        );
        write(
          p.join(appDir, 'e2e.yaml'),
          'schema: mivr-e2e-spec/1\n'
          'commands:\n'
          '  - name: build\n'
          '    run: bazel build //...\n',
        );
        final String archives = p.join(tmp.path, 'archives');
        write(p.join(archives, 'rules_dart-v1.0.0.tar.gz'), 'd');
        write(p.join(archives, 'rules_flutter-v1.0.0.tar.gz'), 'f');

        final String flutterRoot = p.join(tmp.path, 'flutter');
        final String pubGetLog = p.join(tmp.path, 'pub_get_cwd.txt');
        write(p.join(flutterRoot, 'bin', 'flutter'), '''
#!/bin/sh
set -eu
echo "\$PWD" > "$pubGetLog"
''');
        Process.runSync('chmod', [
          '+x',
          p.join(flutterRoot, 'bin', 'flutter'),
        ]);

        final String bazel = p.join(tmp.path, 'fake_bazel');
        final String bazelLog = p.join(tmp.path, 'bazel_cwd.txt');
        write(bazel, '''
#!/bin/sh
set -eu
case "\$*" in *" shutdown") exit 0 ;; esac
echo "\$PWD" > "$bazelLog"
''');
        Process.runSync('chmod', ['+x', bazel]);

        final RealApp loaded = loadRealApp(p.join(tmp.path, 'apps'), 'demo');
        final BuildResult res = await buildRealApp(
          BuildOptions(
            app: loaded,
            source: (archives: archives, commit: null, release: null),
            repoRoot: tmp.path,
            workDir: p.join(tmp.path, 'work'),
            bazel: bazel,
            host: 'linux',
            flutterRoot: flutterRoot,
          ),
        );
        expect(res.status, BuildStatus.ok);
        final String pubGetCwd = File(pubGetLog).readAsStringSync().trim();
        final String bazelCwd = File(bazelLog).readAsStringSync().trim();
        expect(pubGetCwd, equals(bazelCwd));
        expect(
          p.equals(pubGetCwd, p.join(tmp.path, 'work', 'app')),
          isFalse,
        );
      },
      skip: Platform.isWindows ? 'POSIX /bin/sh fake script' : false,
    );
  });

  group('quoteOutput', () {
    test('no fence, mention or link of the output gets out', () {
      const evil =
          'ERROR: x\n```\n@someone see https://evil.example/x www.evil.example'
          '\n````\n<img src=x>';
      final String quoted = quoteOutput(evil, indent: '  ');
      final List<String> lines = quoted.split('\n');
      expect(lines.first, '  `````');
      expect(lines.last, '  `````');
      final String inner = lines.sublist(1, lines.length - 1).join('\n');
      expect(inner, isNot(contains('`````')));
      expect(inner, isNot(contains('@s')));
      expect(inner, isNot(contains('://')));
      expect(inner, isNot(contains('www.')));
      expect(inner, contains('ERROR: x'));
    });

    test('keeps the end of a long output only', () {
      final String quoted = quoteOutput('${'a' * 10000}THE END');
      expect(quoted.length, lessThan(maxQuotedOutput + 20));
      expect(quoted, contains('THE END'));
      expect(quoteOutput('x\u0007\u202Ey'), contains('x??y'));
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

    test(
      'a download is tried again, without what the failed try left',
      () async {
        final clone = Directory(p.join(tmp.path, 'clone'));
        var tries = 0;
        Future<void> download({required int failures}) => retried(
          () async {
            clone.createSync();
            write(p.join(clone.path, '${tries++}'));
            if (tries <= failures) throw const RealAppException('no answer');
          },
          undo: () => clone.deleteSync(recursive: true),
          pause: Duration.zero,
        );
        await download(failures: 2);
        expect(tries, 3);
        expect(clone.listSync().map((f) => p.basename(f.path)), ['2']);
        tries = 0;
        await expectLater(
          download(failures: 9),
          throwsA(isA<RealAppException>()),
        );
        expect(tries, 4);
      },
    );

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
