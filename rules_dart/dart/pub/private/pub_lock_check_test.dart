/// Unit and integration tests for `pub_semver_constraint.dart` and
/// `pub_lock_check.dart`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'pub_lock_check.dart';
import 'pub_lock_runner.dart';
import 'pub_semver_constraint.dart';

PubLockCheckInput _input({
  String sdkVersion = '3.14.2',
  String lockLabel = '//:pubspec.lock',
  String lockDir = '',
  Map<String, Object?> lockData = const {'packages': <String, Object?>{}},
  String rootLabel = '//:pubspec.yaml',
  String rootDir = '',
  Map<String, Object?> rootData = const {'name': 'app'},
  List<PubspecInput> workspaceMembers = const [],
  Map<String, Object?>? rootOverrides,
  Map<String, Map<String, Object?>> memberOverrides = const {},
}) => (
  sdkVersion: sdkVersion,
  lockLabel: lockLabel,
  lockDir: lockDir,
  lockData: lockData,
  rootPubspec: (label: rootLabel, dir: rootDir, data: rootData),
  workspaceMembers: workspaceMembers,
  rootOverrides: rootOverrides,
  memberOverrides: memberOverrides,
);

Map<String, Object?> _hostedEntry({
  String version = '1.0.0',
  String dependency = 'direct main',
  String url = 'https://pub.dev',
  String? name,
}) => {
  'dependency': dependency,
  'source': 'hosted',
  'version': version,
  'description': {'name': ?name, 'sha256': '0' * 64, 'url': url},
};

void main(List<String> args) {
  final Runfiles? runfiles = args.length >= 2 ? Runfiles.create() : null;
  final String? yaml2jsonPath = runfiles == null
      ? null
      : File(runfiles.rlocation(args[0])).absolute.path;
  final String? checkBinPath = runfiles == null
      ? null
      : File(runfiles.rlocation(args[1])).absolute.path;

  group('Semver and SemverConstraint', () {
    test('any allows every version including pre-release and build', () {
      final SemverConstraint c = SemverConstraint.parse('any');
      expect(c.allows(Semver.parse('0.0.0')), isTrue);
      expect(c.allows(Semver.parse('1.0.0-alpha.1')), isTrue);
      expect(c.allows(Semver.parse('2.3.4+build.5')), isTrue);
    });

    test('exact versions match strictly including build metadata', () {
      final SemverConstraint exact = SemverConstraint.parse('1.2.3');
      expect(exact.allows(Semver.parse('1.2.3')), isTrue);
      expect(exact.allows(Semver.parse('1.2.4')), isFalse);
      expect(exact.allows(Semver.parse('1.2.3-alpha')), isFalse);
      expect(exact.allows(Semver.parse('1.2.3+1')), isFalse);

      final SemverConstraint withBuild = SemverConstraint.parse('1.2.3+1');
      expect(withBuild.allows(Semver.parse('1.2.3+1')), isTrue);
      expect(withBuild.allows(Semver.parse('1.2.3')), isFalse);
    });

    test('caret major (^1.2.3) bounds to <2.0.0-0', () {
      final SemverConstraint c = SemverConstraint.parse('^1.2.3');
      expect(c.allows(Semver.parse('1.2.3')), isTrue);
      expect(c.allows(Semver.parse('1.2.3+1')), isTrue);
      expect(c.allows(Semver.parse('1.9.0')), isTrue);
      expect(c.allows(Semver.parse('1.5.0-rc.1')), isTrue);
      expect(c.allows(Semver.parse('1.2.2')), isFalse);
      expect(c.allows(Semver.parse('1.2.3-alpha')), isFalse);
      expect(c.allows(Semver.parse('2.0.0')), isFalse);
      expect(c.allows(Semver.parse('2.0.0-alpha')), isFalse);
    });

    test('caret 0.minor (^0.2.3) bounds to <0.3.0-0', () {
      final SemverConstraint c = SemverConstraint.parse('^0.2.3');
      expect(c.allows(Semver.parse('0.2.3')), isTrue);
      expect(c.allows(Semver.parse('0.2.9')), isTrue);
      expect(c.allows(Semver.parse('0.2.5-dev.1')), isTrue);
      expect(c.allows(Semver.parse('0.2.2')), isFalse);
      expect(c.allows(Semver.parse('0.3.0')), isFalse);
      expect(c.allows(Semver.parse('0.3.0-alpha')), isFalse);
    });

    test('caret 0.0.patch (^0.0.3 and ^0.0.0) follows Dart pub_semver', () {
      final SemverConstraint c3 = SemverConstraint.parse('^0.0.3');
      expect(c3.allows(Semver.parse('0.0.3')), isTrue);
      expect(c3.allows(Semver.parse('0.0.4')), isTrue);
      expect(c3.allows(Semver.parse('0.0.5')), isTrue);
      expect(c3.allows(Semver.parse('0.0.2')), isFalse);
      expect(c3.allows(Semver.parse('0.1.0')), isFalse);
      expect(c3.allows(Semver.parse('0.1.0-alpha')), isFalse);

      final SemverConstraint c0 = SemverConstraint.parse('^0.0.0');
      expect(c0.allows(Semver.parse('0.0.0')), isTrue);
      expect(c0.allows(Semver.parse('0.0.1')), isTrue);
      expect(c0.allows(Semver.parse('0.0.0-alpha')), isFalse);
      expect(c0.allows(Semver.parse('0.1.0')), isFalse);
    });

    test(
      'range intersections handle spaces, glued bounds, and inclusivity',
      () {
        final SemverConstraint r1 = SemverConstraint.parse('>=1.0.0 <2.0.0');
        expect(r1.allows(Semver.parse('1.0.0')), isTrue);
        expect(r1.allows(Semver.parse('1.9.9+4')), isTrue);
        expect(r1.allows(Semver.parse('2.0.0')), isFalse);
        expect(r1.allows(Semver.parse('2.0.0-alpha')), isFalse);

        final SemverConstraint r2 = SemverConstraint.parse('> 1.0.0<=2.0.0');
        expect(r2.allows(Semver.parse('1.0.0')), isFalse);
        expect(r2.allows(Semver.parse('1.0.0+1')), isTrue);
        expect(r2.allows(Semver.parse('2.0.0')), isTrue);
        expect(r2.allows(Semver.parse('2.0.0+1')), isFalse);

        final SemverConstraint tight = SemverConstraint.parse(
          '>=1.2.3 <=1.2.3',
        );
        expect(tight.allows(Semver.parse('1.2.3')), isTrue);
        expect(tight.allows(Semver.parse('1.2.3+1')), isFalse);

        final SemverConstraint empty = SemverConstraint.parse('>=2.0.0 <1.0.0');
        expect(empty.allows(Semver.parse('1.5.0')), isFalse);
      },
    );

    test('pre-release ordering and bound matching', () {
      expect(
        Semver.parse('1.0.0-1').compareTo(Semver.parse('1.0.0-alpha')),
        lessThan(0),
      );
      expect(
        Semver.parse('1.0.0-alpha').compareTo(Semver.parse('1.0.0-alpha.1')),
        lessThan(0),
      );
      expect(
        Semver.parse('1.0.0-alpha.1').compareTo(Semver.parse('1.0.0-beta')),
        lessThan(0),
      );
      expect(
        Semver.parse('1.0.0-beta').compareTo(Semver.parse('1.0.0')),
        lessThan(0),
      );

      final SemverConstraint lt = SemverConstraint.parse('<2.0.0');
      expect(lt.allows(Semver.parse('2.0.0-alpha')), isFalse);

      final SemverConstraint preBound = SemverConstraint.parse(
        '>=2.0.0-dev <2.0.0',
      );
      expect(preBound.allows(Semver.parse('2.0.0-dev')), isTrue);
      expect(preBound.allows(Semver.parse('2.0.0-rc.1')), isTrue);
      expect(preBound.allows(Semver.parse('2.0.0')), isFalse);

      final SemverConstraint caretPre = SemverConstraint.parse(
        '^1.0.0-alpha.1',
      );
      expect(caretPre.allows(Semver.parse('1.0.0-alpha.1')), isTrue);
      expect(caretPre.allows(Semver.parse('1.0.0-alpha.2')), isTrue);
      expect(caretPre.allows(Semver.parse('1.0.0')), isTrue);
      expect(caretPre.allows(Semver.parse('1.0.0-alpha.0')), isFalse);
    });
  });

  group('checkPubLock', () {
    test('missing package names the missing package', () {
      final List<String> diffs = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'foo': '^1.0.0'},
          },
        ),
      );
      expect(diffs, hasLength(1));
      expect(diffs.single, contains('foo'));
    });

    test('version constraint mismatch names constraint and locked version', () {
      final List<String> diffs = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'path': '^2.0.0'},
          },
          lockData: {
            'packages': {'path': _hostedEntry(version: '1.9.0', name: 'path')},
            'sdks': {'dart': '>=3.0.0 <4.0.0'},
          },
        ),
      );
      expect(diffs, hasLength(1));
      expect(diffs.single, contains('^2.0.0'));
      expect(diffs.single, contains('1.9.0'));
    });

    test('sdks.dart mismatch fails naming both constraint and toolchain', () {
      final List<String> diffs = checkPubLock(
        _input(
          lockData: {
            'packages': <String, Object?>{},
            'sdks': {'dart': '>=3.0.0 <3.5.0'},
          },
        ),
      );
      expect(diffs, hasLength(1));
      expect(diffs.single, contains('>=3.0.0 <3.5.0'));
      expect(diffs.single, contains('3.14.2'));
    });

    test(
      'hosted URL normalization matches trailing slashes and custom URLs',
      () {
        final List<String> diffs = checkPubLock(
          _input(
            rootData: {
              'name': 'app',
              'dependencies': {
                'a': {'hosted': 'https://pub.dev/', 'version': '^1.0.0'},
                'b': {
                  'hosted': {
                    'name': 'real_b',
                    'url': 'https://pub.example.com/dart/',
                  },
                  'version': '^2.0.0',
                },
              },
            },
            lockData: {
              'packages': {
                'a': _hostedEntry(version: '1.2.0', name: 'a'),
                'b': _hostedEntry(
                  version: '2.1.0',
                  url: 'https://pub.example.com/dart',
                  name: 'real_b',
                ),
              },
            },
          ),
        );
        expect(diffs, isEmpty);

        final List<String> mismatch = checkPubLock(
          _input(
            rootData: {
              'name': 'app',
              'dependencies': {
                'a': {
                  'hosted': 'https://custom.example.com',
                  'version': '^1.0.0',
                },
              },
            },
            lockData: {
              'packages': {'a': _hostedEntry(version: '1.2.0', name: 'a')},
            },
          ),
        );
        expect(mismatch, hasLength(1));
        expect(mismatch.single, contains('https://custom.example.com'));
        expect(mismatch.single, contains('https://pub.dev'));
      },
    );

    test('git source checks url, ref, and normalized path', () {
      final List<String> ok = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {
              'characters': {
                'git': {
                  'url': 'https://github.com/dart-lang/core.git',
                  'ref': 'main',
                  'path': './pkgs/characters/',
                },
              },
              'bare_git': {'git': 'https://example.com/repo.git'},
            },
          },
          lockData: {
            'packages': {
              'characters': {
                'dependency': 'direct main',
                'source': 'git',
                'version': '1.4.2-wip',
                'description': {
                  'url': 'https://github.com/dart-lang/core.git',
                  'ref': 'main',
                  'resolved-ref': '4d80610a878cdb3f9f10e6a16a2af6631251a3c6',
                  'path': 'pkgs/characters',
                },
              },
              'bare_git': {
                'dependency': 'direct main',
                'source': 'git',
                'version': '1.0.0',
                'description': {
                  'url': 'https://example.com/repo.git',
                  'ref': 'HEAD',
                  'resolved-ref': 'a' * 40,
                  'path': '.',
                },
              },
            },
          },
        ),
      );
      expect(ok, isEmpty);

      final List<String> badGit = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {
              'characters': {
                'git': {
                  'url': 'https://github.com/dart-lang/core.git',
                  'ref': 'v2',
                  'path': 'pkgs/other',
                },
              },
            },
          },
          lockData: {
            'packages': {
              'characters': {
                'dependency': 'direct main',
                'source': 'git',
                'version': '1.4.2-wip',
                'description': {
                  'url': 'https://github.com/dart-lang/core.git',
                  'ref': 'main',
                  'resolved-ref': '4d80610a878cdb3f9f10e6a16a2af6631251a3c6',
                  'path': 'pkgs/characters',
                },
              },
            },
          },
        ),
      );
      expect(badGit, hasLength(2));
      expect(badGit[0], contains('ref'));
      expect(badGit[1], contains('path'));
    });

    test('path source normalizes across root and workspace members', () {
      final List<String> ok = checkPubLock(
        _input(
          lockDir: 'app',
          rootDir: 'app',
          rootLabel: '//app:pubspec.yaml',
          lockLabel: '//app:pubspec.lock',
          rootData: {
            'name': 'app',
            'workspace': ['a'],
            'dependencies': {
              'local': {'path': './pkgs/local/'},
            },
          },
          workspaceMembers: [
            (
              label: '//app/a:pubspec.yaml',
              dir: 'app/a',
              data: {
                'name': 'a',
                'resolution': 'workspace',
                'dependencies': {
                  'local': {'path': '../pkgs/local'},
                  'shared': {'path': '../../shared'},
                },
              },
            ),
          ],
          lockData: {
            'packages': {
              'local': {
                'dependency': 'direct main',
                'source': 'path',
                'version': '0.1.0',
                'description': {'path': 'pkgs/local', 'relative': true},
              },
              'shared': {
                'dependency': 'transitive',
                'source': 'path',
                'version': '0.1.0',
                'description': {'path': '../shared', 'relative': true},
              },
            },
          },
        ),
      );
      expect(ok, isEmpty);
    });

    test('sdk: flutter matches scalar or map description', () {
      final List<String> okScalar = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {
              'flutter': {'sdk': 'flutter'},
            },
          },
          lockData: {
            'packages': {
              'flutter': {
                'dependency': 'direct main',
                'source': 'sdk',
                'version': '0.0.0',
                'description': 'flutter',
              },
            },
          },
        ),
      );
      expect(okScalar, isEmpty);

      final List<String> badSdk = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {
              'flutter': {'sdk': 'flutter'},
            },
          },
          lockData: {
            'packages': {
              'flutter': {
                'dependency': 'direct main',
                'source': 'sdk',
                'version': '0.0.0',
                'description': 'fuchsia',
              },
            },
          },
        ),
      );
      expect(badSdk, hasLength(1));
      expect(badSdk.single, contains('flutter'));
      expect(badSdk.single, contains('fuchsia'));
    });

    test('dependency role checks direct main, dev, overridden, and stale', () {
      final List<String> ok = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'main_pkg': '^1.0.0', 'ovr_pkg': '^2.0.0'},
            'dev_dependencies': {'dev_pkg': '^1.0.0'},
            'dependency_overrides': {
              'ovr_pkg': {'path': 'third_party/ovr_pkg'},
            },
          },
          lockData: {
            'packages': {
              'main_pkg': _hostedEntry(name: 'main_pkg'),
              'dev_pkg': _hostedEntry(
                dependency: 'direct dev',
                name: 'dev_pkg',
              ),
              'ovr_pkg': {
                'dependency': 'direct overridden',
                'source': 'path',
                'version': '0.0.1',
                'description': {
                  'path': 'third_party/ovr_pkg',
                  'relative': true,
                },
              },
            },
          },
        ),
      );
      expect(ok, isEmpty);

      final List<String> wrongRoleAndStale = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'main_pkg': '^1.0.0'},
          },
          lockData: {
            'packages': {
              'main_pkg': _hostedEntry(
                dependency: 'direct dev',
                name: 'main_pkg',
              ),
              'removed_pkg': _hostedEntry(name: 'removed_pkg'),
            },
          },
        ),
      );
      expect(wrongRoleAndStale, hasLength(2));
      expect(wrongRoleAndStale[0], contains('direct main'));
      expect(wrongRoleAndStale[1], contains('removed_pkg'));
    });

    test('pubspec_overrides.yaml merges over pubspec before checking', () {
      final List<String> diffs = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'foo': '^2.0.0'},
          },
          rootOverrides: {
            'dependency_overrides': {
              'foo': {'path': 'forks/foo'},
            },
          },
          lockData: {
            'packages': {
              'foo': {
                'dependency': 'direct overridden',
                'source': 'path',
                'version': '1.0.0',
                'description': {'path': 'forks/foo', 'relative': true},
              },
            },
          },
        ),
      );
      expect(diffs, isEmpty);
    });

    test(
      'workspace members require resolution: workspace and pass inter-deps',
      () {
        final List<String> ok = checkPubLock(
          _input(
            rootData: {
              'name': 'ws_root',
              'workspace': ['a', 'b'],
              'dependencies': {'b': 'any'},
            },
            workspaceMembers: [
              (
                label: '//a:pubspec.yaml',
                dir: 'a',
                data: {'name': 'a', 'resolution': 'workspace'},
              ),
              (
                label: '//b:pubspec.yaml',
                dir: 'b',
                data: {
                  'name': 'b',
                  'resolution': 'workspace',
                  'dependencies': {'a': 'any', 'path': '^1.9.1'},
                },
              ),
            ],
            lockData: {
              'packages': {
                'path': _hostedEntry(
                  version: '1.9.1',
                  dependency: 'transitive',
                  name: 'path',
                ),
              },
            },
          ),
        );
        expect(ok, isEmpty);

        final List<String> missingRes = checkPubLock(
          _input(
            rootData: {'name': 'ws_root'},
            workspaceMembers: [
              (label: '//a:pubspec.yaml', dir: 'a', data: {'name': 'a'}),
            ],
          ),
        );
        expect(missingRes, hasLength(1));
        expect(missingRes.single, contains('resolution: workspace'));
      },
    );

    test('multi-error formatting lists all errors and ends with pub get', () {
      final List<String> diffs = checkPubLock(
        _input(
          rootData: {
            'name': 'app',
            'dependencies': {'foo': '^1.0.0', 'bar': '^2.0.0'},
          },
          lockData: {
            'packages': {'bar': _hostedEntry(version: '1.9.0', name: 'bar')},
            'sdks': {'dart': '>=3.0.0 <3.5.0'},
          },
        ),
      );
      expect(diffs, hasLength(3));
      final String formatted = formatPubLockFailure(diffs);
      expect(formatted, contains('foo'));
      expect(formatted, contains('bar'));
      expect(formatted, contains('3.14.2'));
      expect(formatted, endsWith('bazel run @rules_dart//dart -- pub get'));
    });
  });

  if (yaml2jsonPath != null && checkBinPath != null) {
    group('yaml2json and pub_lock_check integration', () {
      late Directory tmp;

      setUp(() => tmp = Directory.systemTemp.createTempSync('pub_lock_check_'));
      tearDown(() => tmp.deleteSync(recursive: true));

      test('decodeYamlBatch parses YAML and rejects duplicate keys', () {
        final okPath = '${tmp.path}/ok.yaml';
        File(okPath).writeAsStringSync('version: 1.10\nrelative: true\n');
        final Map<String, Map<String, Object?>> decoded = decodeYamlBatch(
          yaml2jsonPath,
          [(path: okPath, label: '//:ok.yaml')],
        );
        expect(decoded[okPath], {'version': '1.10', 'relative': true});

        final dupPath = '${tmp.path}/dup.yaml';
        File(dupPath).writeAsStringSync('a: 1\na: 2\n');
        expect(
          () => decodeYamlBatch(yaml2jsonPath, [
            (path: dupPath, label: '//:dup.yaml'),
          ]),
          throwsA(
            isA<YamlDecodeException>().having(
              (e) => e.message,
              'message',
              contains('repeats a key'),
            ),
          ),
        );
      });

      test('pub_lock_check binary exits 0 on agreement and 1 on mismatch', () {
        final lockPath = '${tmp.path}/pubspec.lock';
        final pubspecPath = '${tmp.path}/pubspec.yaml';
        final configPath = '${tmp.path}/config.json';

        File(lockPath).writeAsStringSync('''
packages:
  path:
    dependency: "direct main"
    description:
      name: path
      sha256: "${'a' * 64}"
      url: "https://pub.dev"
    source: hosted
    version: "1.9.0"
sdks:
  dart: ">=3.0.0 <3.5.0"
''');
        File(pubspecPath).writeAsStringSync('''
name: sample
dependencies:
  path: ^2.0.0
  foo: ^1.0.0
''');
        File(configPath).writeAsStringSync(
          jsonEncode({
            'sdk_version': '3.14.2',
            'yaml2json': yaml2jsonPath,
            'lock': {
              'label': '//:pubspec.lock',
              'dir': '',
              'rlocation': lockPath,
            },
            'pubspec': {
              'label': '//:pubspec.yaml',
              'dir': '',
              'rlocation': pubspecPath,
            },
            'workspace_members': <Object>[],
            'overrides': <Object>[],
          }),
        );

        final ProcessResult failRes = Process.runSync(
          checkBinPath,
          [configPath],
          environment: {
            ...Platform.environment,
            'PUB_LOCK_TEST_CONFIG': configPath,
          },
          includeParentEnvironment: false,
        );
        expect(failRes.exitCode, 1);
        final String errText = (failRes.stderr as String).trimRight();
        expect(errText, contains('foo'));
        expect(errText, contains('^2.0.0'));
        expect(errText, contains('1.9.0'));
        expect(errText, contains('>=3.0.0 <3.5.0'));
        expect(errText, contains('3.14.2'));
        expect(errText, endsWith('bazel run @rules_dart//dart -- pub get'));

        File(lockPath).writeAsStringSync('''
packages:
  path:
    dependency: "direct main"
    description:
      name: path
      sha256: "${'a' * 64}"
      url: "https://pub.dev"
    source: hosted
    version: "2.1.0"
sdks:
  dart: ">=3.12.0 <4.0.0"
''');
        File(pubspecPath).writeAsStringSync('''
name: sample
dependencies:
  path: ^2.0.0
''');
        final ProcessResult okRes = Process.runSync(
          checkBinPath,
          [configPath],
          environment: {
            ...Platform.environment,
            'PUB_LOCK_TEST_CONFIG': configPath,
          },
          includeParentEnvironment: false,
        );
        expect(okRes.exitCode, 0);
      });
    });
  }
}
