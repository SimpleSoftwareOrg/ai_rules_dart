import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:path/path.dart' as p;
import 'package:release/floor.dart';
import 'package:release/git.dart';
import 'package:release/macho.dart';
import 'package:release/modules.dart';
import 'package:release/pack.dart';
import 'package:release/release.dart';
import 'package:release/tools.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const dartSha = 'e7163aab8f9171f54693cd1b99feb7d3cee9602d';
const flutterSha = '876e263d65ca3eb33e4b05f9b0dc55affc5b3887';

const releaseJson =
    '''
{
  "rules_dart": {
    "tag_prefix": "rules_dart-v",
    "baseline": {"tag": "v0.28.3", "commit": "$dartSha"}
  },
  "rules_flutter": {
    "tag_prefix": "rules_flutter-v",
    "baseline": {"tag": "v0.30.2", "commit": "$flutterSha"}
  }
}
''';

Commit c(String subject, [List<String> entries = const []]) =>
    (subject: subject, entries: entries);

void main(List<String> args) {
  final Map<String, ReleaseModule> modules = parseModules(releaseJson);
  final ReleaseModule dart = modules['rules_dart']!;
  final ReleaseModule flutter = modules['rules_flutter']!;

  group('modules', () {
    test('read the prefix and the baseline of each module', () {
      expect(dart.tagPrefix, 'rules_dart-v');
      expect(showVersion(flutter.baseline), 'v0.30.2');
      expect(flutter.baselineCommit, flutterSha);
    });
    test('a tag belongs to the module whose prefix it has', () {
      expect(dart.versionOfTag('rules_dart-v0.29.0'), isNotNull);
      expect(flutter.versionOfTag('rules_dart-v0.29.0'), isNull);
      // The old single-line tags are nobody's here: the baseline stands for them.
      expect(dart.versionOfTag('v0.28.3'), isNull);
      expect(dart.versionOfTag('rules_dart-v0.29.0-rc1'), isNull);
      expect(dart.tagOf((major: 0, minor: 29, patch: 0)), 'rules_dart-v0.29.0');
    });
    test('a malformed file is refused', () {
      expect(() => parseModules('[]'), throwsFormatException);
      expect(
        () => parseModules(
          '{"m": {"tag_prefix": "m-v", "baseline": {"tag": "0.1", "commit": "x"}}}',
        ),
        throwsFormatException,
      );
    });
  });

  group('latestVersion', () {
    test('is the baseline while the module has no tag of its own', () {
      // rules_dart's v0.28.3 tag and rules_flutter's tags are not rules_dart's.
      expect(
        showVersion(latestVersion(dart, ['v0.28.3', 'rules_flutter-v0.40.0'])),
        'v0.28.3',
      );
      expect(showVersion(latestVersion(flutter, [])), 'v0.30.2');
    });
    test('takes the newest of the module, comparing numbers', () {
      expect(
        showVersion(
          latestVersion(dart, [
            'rules_dart-v0.9.0',
            'rules_dart-v0.30.1',
            'rules_dart-v0.30.10',
            'rules_dart-v0.30.2',
            'rules_flutter-v1.0.0',
          ]),
        ),
        'v0.30.10',
      );
    });
    test('does not go below the baseline', () {
      expect(
        showVersion(latestVersion(flutter, ['rules_flutter-v0.1.0'])),
        'v0.30.2',
      );
    });
  });

  group('tagProblem', () {
    test('accepts a newer version', () {
      expect(tagProblem(dart, 'v0.29.0', ['v0.28.3']), isNull);
      expect(
        tagProblem(flutter, 'v0.30.3', ['rules_dart-v0.29.0']),
        isNull,
        reason: 'the other module\'s tag does not count',
      );
    });
    test('refuses the first tag of a module at or below its baseline', () {
      expect(tagProblem(flutter, 'v0.30.2', []), contains('not newer'));
      expect(tagProblem(flutter, 'v0.29.9', []), contains('not newer'));
    });
    test('refuses an existing tag and an older one', () {
      final tags = ['rules_dart-v0.29.0'];
      expect(tagProblem(dart, 'v0.29.0', tags), contains('exists'));
      expect(tagProblem(dart, 'v0.28.9', tags), contains('not newer'));
    });
    test('refuses what is not vMAJOR.MINOR.PATCH', () {
      expect(tagProblem(dart, '0.29.0', []), contains('must look like'));
      expect(tagProblem(dart, 'v0.29', []), contains('must look like'));
      expect(tagProblem(dart, 'v0.29.0-rc1', []), contains('must look like'));
    });
  });

  group('nextVersion', () {
    Version v(String s) => parseVersion(s)!;
    String? next(String latest, List<Commit> commits) {
      final Version? n = nextVersion(v(latest), commits);
      return n == null ? null : showVersion(n);
    }

    test('a fix with an entry bumps the patch', () {
      expect(
        next('v0.30.0', [
          c('fix(kernel): x', ['Fixed thing']),
        ]),
        'v0.30.1',
      );
    });
    test('a feat bumps the minor and resets the patch', () {
      expect(
        next('v0.29.4', [
          c('fix: a', ['A']),
          c('feat(web): b', ['B']),
        ]),
        'v0.30.0',
      );
    });
    test('a breaking commit bumps the minor while the major is 0', () {
      expect(
        next('v0.28.3', [
          c('fix(herm)!: require x', ['Requires x']),
        ]),
        'v0.29.0',
      );
    });
    test('a breaking commit bumps the major from 1.0 on', () {
      expect(
        next('v1.4.2', [
          c('feat!: drop y', ['Removed y']),
        ]),
        'v2.0.0',
      );
      expect(
        next('v1.4.2', [
          c('feat: z', ['Z']),
        ]),
        'v1.5.0',
      );
    });
    test('only skip entries, or none, release nothing', () {
      expect(
        next('v0.30.0', [
          c('ci: a', ['skip']),
          c('docs: b'),
        ]),
        isNull,
      );
      expect(next('v0.30.0', []), isNull);
    });
    test('a feat without an entry still decides the bump of a release', () {
      expect(
        next('v0.30.0', [
          c('feat: hidden', ['skip']),
          c('fix: shown', ['Shown']),
        ]),
        'v0.31.0',
      );
    });
  });

  group('floor lines', () {
    const floor131 = '- Requires `ai_rules_dart` 1.3.1 or newer';
    const floor140 = '- Requires `ai_rules_dart` 1.4.0 or newer';

    test('rules_dart notes name no floor', () {
      expect(
        tidyNotes(
          dart,
          '## 1.4.1\n\n### Changed\n\n$floor140\n- Faster builds\n\n\nFooter\n',
        ),
        '## 1.4.1\n\n### Changed\n\n- Faster builds\n\n\nFooter\n',
      );
    });
    test('a heading with nothing but the floor goes with it', () {
      expect(
        tidyNotes(
          dart,
          '## 1.4.1\n\n### Changed\n\n$floor140\n\n### Fixed\n\n- A fix\n',
        ),
        '## 1.4.1\n\n### Fixed\n\n- A fix\n',
      );
      expect(
        tidyNotes(dart, '## 1.4.1\n\n### Changed\n\n$floor140\n\n\nFooter\n'),
        '## 1.4.1\n\nNo user-facing changes.\n\n\nFooter\n',
      );
    });
    test('rules_flutter notes keep the newest floor only', () {
      // By version, not by place: 1.10.0 is newer than 1.4.0.
      const floor1100 = '- Requires `ai_rules_dart` 1.10.0 or newer';
      expect(
        tidyNotes(
          flutter,
          '## 1.4.0\n\n### Changed\n\n$floor131\n- A guide\n$floor140\n',
        ),
        '## 1.4.0\n\n### Changed\n\n- A guide\n$floor140\n',
      );
      expect(
        tidyNotes(flutter, '### Changed\n\n$floor1100\n$floor140\n'),
        '### Changed\n\n$floor1100\n',
      );
    });
    test('notes without a floor line are left as they are', () {
      const notes = '## 1.4.0\n\n### Added\n\n- A rule\n\n\nFooter\n';
      expect(tidyNotes(dart, notes), notes);
      expect(tidyNotes(flutter, notes), notes);
    });
    test('a floor commit releases rules_flutter, never rules_dart', () {
      final List<Commit> commits = [
        c('chore(flutter): require ai_rules_dart 1.4.0', [
          floor140.substring(2),
        ]),
      ];
      expect(nextVersion(dart.baseline, moduleEntries(dart, commits)), isNull);
      expect(
        nextVersion(flutter.baseline, moduleEntries(flutter, commits)),
        isNotNull,
      );
    });
  });

  group('notesBase', () {
    test('starts at the baseline commit before the module has a release', () {
      expect(notesBase(dart, ['v0.28.3', 'rules_flutter-v0.30.3']), dartSha);
      expect(
        notesBase(flutter, const [], before: (major: 0, minor: 30, patch: 3)),
        flutterSha,
      );
    });
    test('starts at the newest published release older than the target', () {
      final published = [
        'rules_dart-v0.29.0',
        'rules_dart-v0.30.0',
        'rules_dart-v0.31.0',
        'rules_flutter-v0.30.9',
      ];
      expect(
        notesBase(dart, published, before: (major: 0, minor: 31, patch: 0)),
        'rules_dart-v0.30.0',
      );
      expect(notesBase(dart, published), 'rules_dart-v0.31.0');
    });
    test('skips a tag that has no published release', () {
      // v0.30.0 was refused by the gate: it is a tag, not a published release.
      expect(
        notesBase(
          dart,
          ['rules_dart-v0.29.0'],
          before: (major: 0, minor: 31, patch: 0),
        ),
        'rules_dart-v0.29.0',
      );
    });
  });

  const String floorIntegrity = 'sha256-abc123=';
  group('floor', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('release_floor_test');
      File(p.join(root.path, 'rules_flutter/MODULE.bazel'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'bazel_dep(name = "ai_rules_dart", version = "0.28.3", '
          'repo_name = "rules_dart")\n',
        );
      File(p.join(root.path, 'rules_flutter/e2e/hello/MODULE.bazel'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'bazel_dep(name = "ai_rules_dart", version = "0.28.3", '
          'repo_name = "rules_dart")\n',
        );
      File(p.join(root.path, 'rules_flutter/e2e/other/MODULE.bazel'))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          'bazel_dep(name = "bazel_skylib", version = "1")\n',
        );
      File(p.join(root.path, 'examples/dart_server/MODULE.bazel'))
        ..createSync(recursive: true)
        ..writeAsStringSync(_exampleDart);
      File(p.join(root.path, 'examples/flutter_app/MODULE.bazel'))
        ..createSync(recursive: true)
        ..writeAsStringSync(_exampleFlutter);
      for (final s in floorSites) {
        final File f = File(p.join(root.path, s.path))
          ..createSync(recursive: true);
        final String old = f.existsSync() ? f.readAsStringSync() : '';
        f.writeAsStringSync('$old${_sample[s.what]}\n');
      }
    });
    tearDown(() => root.deleteSync(recursive: true));

    test('a tree where every place agrees passes', () {
      expect(declaredFloor(root.path), '0.28.3');
      expect(checkFloor(root.path), isEmpty);
    });
    test('names the places that disagree', () {
      File(p.join(root.path, 'rules_flutter/e2e/hello/MODULE.bazel'))
          .writeAsStringSync(
            'bazel_dep(name = "ai_rules_dart", version = "0.27.0")\n',
          );
      final List<String> problems = checkFloor(root.path);
      expect(problems, hasLength(1));
      expect(problems.single, contains('e2e/hello/MODULE.bazel'));
      expect(problems.single, contains('0.27.0, not 0.28.3'));
    });
    test('names a place whose text is gone', () {
      File(p.join(root.path, 'rules_flutter/docs/dependencies.md'))
          .writeAsStringSync('nothing here\n');
      expect(
        checkFloor(root.path).single,
        allOf(contains('dependencies.md'), contains('is gone')),
      );
    });
    test('names a stale initializer default', () {
      final File defaults = File(
        p.join(root.path, 'rules_flutter/tools/init/lib/src/defaults.dart'),
      );
      defaults.writeAsStringSync(
        defaults.readAsStringSync().replaceAll('0.28.3', '0.27.0'),
      );
      final List<String> problems = checkFloor(root.path);
      expect(problems, hasLength(1));
      expect(
        problems.single,
        allOf(
          contains('rules_flutter/tools/init/lib/src/defaults.dart'),
          contains('0.27.0, not 0.28.3'),
        ),
      );
    });
    test('set writes one version at every place and check then passes', () {
      final List<String> changed = setFloor(
        root.path,
        '0.29.0',
        integrity: floorIntegrity,
      );
      expect(
        changed,
        containsAll([
          'rules_flutter/MODULE.bazel',
          'rules_flutter/e2e/hello/MODULE.bazel',
          'rules_flutter/flutter/tests/dependency_floors.json',
          'rules_flutter/docs/dependencies.md',
          'rules_flutter/README.md',
          'rules_dart/dart/private/init/lib/src/defaults.dart',
          'rules_flutter/tools/init/lib/src/defaults.dart',
          'examples/dart_server/MODULE.bazel',
          'examples/flutter_app/MODULE.bazel',
        ]),
      );
      expect(declaredFloor(root.path), '0.29.0');
      expect(checkFloor(root.path), isEmpty);
      for (final String path in const [
        'rules_dart/dart/private/init/lib/src/defaults.dart',
        'rules_flutter/tools/init/lib/src/defaults.dart',
      ]) {
        expect(
          File(p.join(root.path, path)).readAsStringSync(),
          contains("const String defaultRulesDartVersion = '0.29.0';"),
        );
      }
      final String table = File(
        p.join(root.path, 'rules_flutter/flutter/tests/dependency_floors.json'),
      ).readAsStringSync();
      expect(RegExp('0\\.29\\.0').allMatches(table), hasLength(3));
      expect(table, isNot(contains('0.28.3')));
      final String readme = File(p.join(root.path, 'rules_flutter/README.md'))
          .readAsStringSync();
      expect(readme, contains('strip_prefix = "rules_dart-0.29.0"'));
      expect(readme, contains('integrity = "$floorIntegrity"'));
      expect(readme, contains('rules_dart-v0.29.0/rules_dart-v0.29.0.tar.gz'));
      expect(readme, isNot(contains('0.28.3')));
      // The other dependency of the unrelated module file is untouched.
      expect(
        File(p.join(root.path, 'rules_flutter/e2e/other/MODULE.bazel'))
            .readAsStringSync(),
        contains('bazel_skylib'),
      );
      final String dartExample = File(
        p.join(root.path, 'examples/dart_server/MODULE.bazel'),
      ).readAsStringSync();
      expect(dartExample, contains('version = "0.29.0"'));
      expect(dartExample, contains('strip_prefix = "rules_dart-0.29.0"'));
      expect(dartExample, contains('integrity = "$floorIntegrity"'));
      expect(dartExample, isNot(contains('0.28.3')));
      final String flutterExample = File(
        p.join(root.path, 'examples/flutter_app/MODULE.bazel'),
      ).readAsStringSync();
      expect(
        flutterExample,
        contains('bazel_dep(name = "ai_rules_flutter", version = "1.0.0"'),
      );
      expect(flutterExample, contains('rules_flutter-v1.0.0'));
      expect(flutterExample, contains('version = "0.29.0"'));
    });
    test('examples set and check cover another module', () {
      final List<String> changed = setExamples(
        root.path,
        'ai_rules_flutter',
        '1.1.0',
        integrity: floorIntegrity,
      );
      expect(changed, ['examples/flutter_app/MODULE.bazel']);
      expect(
        checkExamples(
          root.path,
          'ai_rules_flutter',
          '1.1.0',
          integrity: floorIntegrity,
        ),
        isEmpty,
      );
      expect(exampleVersion(root.path, 'ai_rules_flutter'), '1.1.0');
      expect(exampleVersion(root.path, 'ai_rules_dart'), '0.28.3');
      final String flutterExample = File(
        p.join(root.path, 'examples/flutter_app/MODULE.bazel'),
      ).readAsStringSync();
      expect(
        flutterExample,
        contains('bazel_dep(name = "ai_rules_flutter", version = "1.1.0"'),
      );
      expect(flutterExample, contains('strip_prefix = "rules_flutter-1.1.0"'));
      expect(flutterExample, contains('integrity = "$floorIntegrity"'));
      expect(flutterExample, contains('rules_flutter-v1.1.0'));
      expect(flutterExample, contains('strip_prefix = "rules_dart-0.28.3"'));
      // The examples that do not depend on the module are untouched.
      expect(
        File(p.join(root.path, 'examples/dart_server/MODULE.bazel'))
            .readAsStringSync(),
        _exampleDart,
      );
    });
    test('examples check names a stale or missing override', () {
      File(p.join(root.path, 'examples/dart_server/MODULE.bazel'))
          .writeAsStringSync(
            _exampleDart
                .replaceAll('rules_dart-0.28.3', 'rules_dart-0.27.0')
                .replaceAll('rules_dart-v0.28.3', 'rules_dart-v0.27.0'),
          );
      final List<String> problems = checkExamples(
        root.path,
        'ai_rules_dart',
        '0.28.3',
      );
      expect(problems, hasLength(2));
      expect(problems, everyElement(contains('examples/dart_server')));
    });
    test('refuses a floor that is not a bare version', () {
      expect(
        () => setFloor(root.path, 'v0.29.0', integrity: floorIntegrity),
        throwsFormatException,
      );
    });
    test('refuses to rewrite the README override without an integrity', () {
      expect(
        () => setFloor(root.path, '0.29.0'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('integrity'), contains('0.29.0')),
          ),
        ),
      );
    });
    test('names the README archive_override version when it disagrees', () {
      final File readme = File(p.join(root.path, 'rules_flutter/README.md'));
      readme.writeAsStringSync(
        readme.readAsStringSync().replaceAll(
          'rules_dart-0.28.3',
          'rules_dart-0.27.0',
        ),
      );
      final List<String> problems = checkFloor(root.path);
      expect(problems, hasLength(1));
      expect(
        problems.single,
        allOf(contains('README.md'), contains('0.27.0'), contains('0.28.3')),
      );
    });
    test('treats a README template archive_override as a template', () {
      final File readme = File(p.join(root.path, 'rules_flutter/README.md'));
      const String template = '''
archive_override(
    module_name = "ai_rules_dart",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v<dart-version>/rules_dart-v<dart-version>.tar.gz"],
    integrity = "<sha256-... from the release notes>",
    strip_prefix = "rules_dart-<dart-version>",
)''';
      readme.writeAsStringSync('${readme.readAsStringSync()}\n$template\n');
      expect(checkFloor(root.path), isEmpty);
      final List<String> changed = setFloor(
        root.path,
        '0.29.0',
        integrity: floorIntegrity,
      );
      expect(changed, contains('rules_flutter/README.md'));
      final String after = readme.readAsStringSync();
      expect(after, contains('strip_prefix = "rules_dart-0.29.0"'));
      expect(after, contains('integrity = "$floorIntegrity"'));
      expect(after, contains('rules_dart-v0.29.0/rules_dart-v0.29.0.tar.gz'));
      expect(after, contains(template));
      expect(checkFloor(root.path, integrity: floorIntegrity), isEmpty);
    });
    test('names the README archive_override integrity when it disagrees', () {
      expect(checkFloor(root.path, integrity: 'sha256-old'), isEmpty);
      final List<String> problems = checkFloor(
        root.path,
        integrity: 'sha256-new=',
      );
      expect(problems, hasLength(3));
      final String readme = problems.firstWhere((p) => p.contains('README.md'));
      expect(
        readme,
        allOf(
          contains('integrity'),
          contains('sha256-new='),
          contains('sha256-old'),
        ),
      );
      expect(problems.where((p) => p.contains('examples/')), hasLength(2));
    });
    test('names the README archive_override without integrity', () {
      final File readme = File(p.join(root.path, 'rules_flutter/README.md'));
      readme.writeAsStringSync(
        readme.readAsStringSync().replaceAll(
          '    integrity = "sha256-old",\n',
          '',
        ),
      );
      expect(
        checkFloor(root.path).single,
        allOf(
          contains('README.md'),
          contains('integrity'),
          contains('no integrity'),
        ),
      );
    });
    test('names the README archive_override when it is gone', () {
      final File readme = File(p.join(root.path, 'rules_flutter/README.md'));
      readme.writeAsStringSync(
        readme.readAsStringSync().replaceAll(
          RegExp(r'archive_override\([^)]*\)', dotAll: true),
          '',
        ),
      );
      expect(
        checkFloor(root.path).single,
        allOf(
          contains('README.md'),
          contains('archive_override'),
          contains('gone'),
        ),
      );
      expect(
        () => setFloor(root.path, '0.29.0', integrity: floorIntegrity),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('archive_override'), contains('gone')),
          ),
        ),
      );
    });

    group('verify', () {
      late String base;
      Future<String> commitAll(String message) async {
        await git(root.path, ['add', '-A']);
        await git(root.path, ['commit', '-q', '-m', message]);
        return git(root.path, ['rev-parse', 'HEAD']);
      }

      Future<List<String>> verify(String head, [String version = '0.29.0']) =>
          verifyFloorDiff(
            root.path,
            base: base,
            head: head,
            version: version,
            integrity: floorIntegrity,
          );

      setUp(() async {
        await git(root.path, ['init', '-q']);
        await git(root.path, ['config', 'user.email', 'a@b.c']);
        await git(root.path, ['config', 'user.name', 'a']);
        await git(root.path, ['config', 'commit.gpgsign', 'false']);
        // The e2e workspaces are export-ignore in the repository; verify must still see them.
        File(p.join(root.path, '.gitattributes'))
            .writeAsStringSync('rules_flutter/e2e export-ignore\n');
        base = await commitAll('base');
      });

      test('accepts exactly what floor set writes', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        expect(await verify(await commitAll('floor')), isEmpty);
      });
      test('refuses an empty diff', () async {
        expect(await verify(base), ['no file differs between $base and $base']);
      });
      test('refuses a line that rides along in a floor file', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        final File readme = File(p.join(root.path, 'rules_flutter/README.md'));
        readme.writeAsStringSync('${readme.readAsStringSync()}\nsneaky\n');
        final List<String> problems = await verify(await commitAll('floor'));
        expect(problems, hasLength(1));
        expect(problems.single, contains('rules_flutter/README.md: differs'));
      });
      test('refuses a line that rides along in an init default', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        final File defaults = File(
          p.join(
            root.path,
            'rules_dart/dart/private/init/lib/src/defaults.dart',
          ),
        );
        defaults.writeAsStringSync('${defaults.readAsStringSync()}// sneaky\n');
        final List<String> problems = await verify(await commitAll('floor'));
        expect(problems, hasLength(1));
        expect(
          problems.single,
          contains(
            'rules_dart/dart/private/init/lib/src/defaults.dart: differs',
          ),
        );
      });
      test('refuses a file the floor does not write', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        File(p.join(root.path, 'rules_flutter/e2e/other/MODULE.bazel'))
            .writeAsStringSync(
              'bazel_dep(name = "bazel_skylib", version = "2")\n',
            );
        final List<String> problems = await verify(await commitAll('floor'));
        expect(problems.single, contains('does not write it'));
      });
      test('refuses a new file', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        File(p.join(root.path, 'rules_flutter/extra.txt'))
            .writeAsStringSync('x\n');
        final List<String> added = await verify(await commitAll('floor'));
        expect(added, contains(contains('extra.txt: not a plain')));
      });
      test('refuses a floor site the diff leaves out', () async {
        setFloor(root.path, '0.29.0', integrity: floorIntegrity);
        await git(root.path, [
          'checkout',
          '-q',
          base,
          '--',
          'rules_flutter/e2e/hello/MODULE.bazel',
        ]);
        final List<String> problems = await verify(await commitAll('floor'));
        expect(problems, contains(contains('e2e/hello/MODULE.bazel')));
        expect(problems, contains(contains('the diff does not')));
      });
      test(
        'refuses another version than the one named, and a downgrade',
        () async {
          setFloor(root.path, '0.29.1', integrity: floorIntegrity);
          final String head = await commitAll('floor');
          expect(await verify(head), isNotEmpty);
          expect(await verify(head, '0.29.1'), isEmpty);
          expect(await verify(head, '0.28.3'), contains(contains('not newer')));
        },
      );
      test(
        'accepts exactly what examples set writes for another module',
        () async {
          setExamples(
            root.path,
            'ai_rules_flutter',
            '1.1.0',
            integrity: floorIntegrity,
          );
          final String head = await commitAll('examples');
          final List<String> problems = await verifyExamplesDiff(
            root.path,
            base: base,
            head: head,
            module: 'ai_rules_flutter',
            version: '1.1.0',
            integrity: floorIntegrity,
          );
          expect(problems, isEmpty);
        },
      );
      test('refuses an extra file in an examples change', () async {
        setExamples(
          root.path,
          'ai_rules_flutter',
          '1.1.0',
          integrity: floorIntegrity,
        );
        File(p.join(root.path, 'examples/flutter_app/extra.txt'))
            .writeAsStringSync('x\n');
        final String head = await commitAll('examples');
        final List<String> problems = await verifyExamplesDiff(
          root.path,
          base: base,
          head: head,
          module: 'ai_rules_flutter',
          version: '1.1.0',
          integrity: floorIntegrity,
        );
        expect(problems, contains(contains('extra.txt: not a plain')));
      });
    });
  });

  group('init defaults', () {
    test('the initializers agree with the real tree', () {
      final String root = _repoRoot(args);
      final String floor = declaredFloor(root);
      final String bazel = File(p.join(root, 'rules_dart/.bazelversion'))
          .readAsStringSync()
          .trim();
      final String dartPin = _pin(
        root,
        'rules_dart/MODULE.bazel',
        r'dart\.toolchain\(dart_version = "([^"]+)"\)',
        'the default Dart SDK pin',
      );
      final String flutterPin = _pin(
        root,
        'rules_flutter/MODULE.bazel',
        r'flutter\.toolchain\(flutter_version = "([^"]+)"\)',
        'the default Flutter SDK pin',
      );
      final String gazellePin = _pin(
        root,
        'rules_dart/MODULE.bazel',
        r'bazel_dep\(name = "gazelle", version = "([^"]+)"',
        'the gazelle pin',
      );
      const dartInit = 'rules_dart/dart/private/init/lib/src/defaults.dart';
      const flutterInit = 'rules_flutter/tools/init/lib/src/defaults.dart';
      expect(_constant(root, dartInit, 'defaultRulesDartVersion'), floor);
      expect(_constant(root, flutterInit, 'defaultRulesDartVersion'), floor);
      expect(_constant(root, dartInit, 'defaultBazelVersion'), bazel);
      expect(_constant(root, flutterInit, 'defaultBazelVersion'), bazel);
      expect(_constant(root, dartInit, 'defaultDartVersion'), dartPin);
      expect(_constant(root, dartInit, 'defaultFlutterVersion'), flutterPin);
      expect(_constant(root, flutterInit, 'defaultFlutterVersion'), flutterPin);
      expect(_constant(root, dartInit, 'defaultGazelleVersion'), gazellePin);
      expect(_constant(root, flutterInit, 'defaultGazelleVersion'), gazellePin);
    });
  });

  group('commitsTouching', () {
    late Directory repo;
    final bool hasGit = Process.runSync('git', ['--version']).exitCode == 0;

    Future<void> commit(String path, String message) async {
      File(p.join(repo.path, path))
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '$message\n${DateTime.now().microsecondsSinceEpoch}',
        );
      await git(repo.path, ['add', '-A']);
      await git(repo.path, ['commit', '-q', '-m', message]);
    }

    setUp(() async {
      if (!hasGit) return;
      repo = Directory.systemTemp.createTempSync('release_git_test');
      await git(repo.path, ['init', '-q']);
      await git(repo.path, ['config', 'user.email', 'a@b.c']);
      await git(repo.path, ['config', 'user.name', 'a']);
      await git(repo.path, ['config', 'commit.gpgsign', 'false']);
    });
    tearDown(() {
      if (hasGit) repo.deleteSync(recursive: true);
    });

    test('attributes a commit to each module it touches', () async {
      await commit('start.txt', 'chore: start\n\nChangelog: skip');
      final String since = await git(repo.path, ['rev-parse', 'HEAD']);
      await commit('rules_dart/a.txt', 'fix: dart only\n\nChangelog: Dart fix');
      await commit(
        'rules_flutter/b.txt',
        'fix: flutter only\n\nChangelog: Flutter fix',
      );
      File(p.join(repo.path, 'rules_dart/c.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('c');
      File(p.join(repo.path, 'rules_flutter/c.txt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('c');
      await git(repo.path, ['add', '-A']);
      await git(repo.path, [
        'commit',
        '-q',
        '-m',
        'feat: both\n\nChangelog: Both modules',
      ]);
      await commit('README.md', 'docs: root only\n\nChangelog: skip');

      Future<List<String>> subjects(String module) async => [
        for (final c in await commitsTouching(repo.path, since, 'HEAD', module))
          c.subject,
      ];
      expect(await subjects('rules_dart'), ['feat: both', 'fix: dart only']);
      expect(await subjects('rules_flutter'), [
        'feat: both',
        'fix: flutter only',
      ]);
      final List<Commit> both = await commitsTouching(
        repo.path,
        since,
        'HEAD',
        'rules_dart',
      );
      expect(both.first.entries, ['Both modules']);
    }, skip: hasGit ? false : 'git is not on PATH');
  });

  group('tools', () {
    final ToolSet set = toolSets['rules_dart']!;
    final SetFiles files = {
      'tools.json': utf8.encode('{"dart_version": "3.13.5"}'),
      'files/module_compiler.aot': [1, 2, 3],
      'files/test_runner': List<int>.generate(700, (i) => i % 251),
    };

    test('a consumer workspace takes the modules from the checkout', () {
      final String module = consumerModule(toolSets['rules_flutter']!, '/r');
      expect(module, contains('repo_name = "rules_dart"'));
      expect(
        module,
        contains('module_name = "ai_rules_flutter", path = "/r/rules_flutter"'),
      );
      // The default version is the one a consumer gets who names none.
      expect(module, isNot(contains('flutter.toolchain')));
      expect(
        consumerModule(toolSets['rules_flutter']!, '/r', '3.50.4'),
        endsWith('flutter.toolchain(flutter_version = "3.50.4")\n'),
      );
    });

    test('each consumer workspace has an output base of its own', () {
      final List<String> one = consumerBazelArgs('/w', 1, ['build', '//x']);
      final List<String> two = consumerBazelArgs('/w', 2, ['build', '//x']);
      expect(one, ['--output_base=/w/output_base-1', 'build', '//x']);
      expect(two, ['--output_base=/w/output_base-2', 'build', '//x']);
      // A Windows work directory is written with forward slashes.
      expect(consumerBazelArgs(r'D:\a\_temp/work', 1, ['shutdown']), [
        r'--output_base=D:/a/_temp/work/output_base-1',
        'shutdown',
      ]);
    });

    test('two builds that agree have no differences', () {
      expect(differences(files, Map.of(files)), isEmpty);
      final other = Map.of(files)..['files/module_compiler.aot'] = [1, 2, 4];
      other.remove('files/test_runner');
      expect(differences(files, other), [
        startsWith('files/module_compiler.aot: '),
        'files/test_runner: only in build 1',
      ]);
    });

    test('the archive is the same bytes for the same files', () async {
      final List<int> a = tarGz(files);
      expect(tarGz(Map.fromEntries(files.entries.toList().reversed)), a);
      final Directory dir = Directory.systemTemp.createTempSync('tools_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final archive = File(p.join(dir.path, 'a.tar.gz'))..writeAsBytesSync(a);
      final ProcessResult r = await Process.run('tar', [
        '-xzf',
        archive.path,
        '-C',
        dir.path,
      ]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      for (final MapEntry<String, List<int>> e in files.entries) {
        expect(File(p.join(dir.path, e.key)).readAsBytesSync(), e.value);
      }
      if (!Platform.isWindows) {
        final FileStat runner = File(p.join(dir.path, 'files/test_runner'))
            .statSync();
        expect(runner.mode & 0x49, 0x49, reason: 'executable');
      }
    });

    Sidecar sidecar(String platform, String? digest) => Sidecar(
      module: 'rules_dart',
      platform: platform,
      version: '3.13.5',
      sha256: digest,
      problems: digest == null ? ['files/x: a != b'] : [],
    );

    test('the table lists what shipped, and says what did not', () {
      final List<int> archive = tarGz(files);
      final String digest = sha256.convert(archive).toString();
      final result = toolsTable(
        set: set,
        tag: 'rules_dart-v0.30.0',
        download: 'https://example.test/d',
        archives: {
          sidecar('linux-x64', digest): archive,
          sidecar('windows-x64', null): null,
        },
      );
      expect(result.table, {
        'release': 'rules_dart-v0.30.0',
        'tools': {
          '3.13.5': {
            'linux-x64': {
              'url':
                  'https://example.test/d/rules_dart-v0.30.0/'
                  'rules_dart-v0.30.0-tools-3.13.5-linux-x64.tar.gz',
              'sha256': digest,
            },
          },
        },
      });
      expect(result.absent, ['windows-x64: files/x: a != b']);
      expect(result.differed, ['windows-x64']);
      expect(result.missing, ['linux-arm64', 'macos-arm64', 'macos-x64']);
      // The notes: no hashes, the platforms by why they build from source.
      expect(
        toolsNote(
          table: result.table,
          differed: result.differed,
          missing: result.missing,
        ),
        'Prebuilt tools: linux-x64 (3.13.5). Built from source: '
        'windows-x64 (two builds of the tools differed there); '
        'linux-arm64, macos-arm64, macos-x64 '
        '(no tools were uploaded there).',
      );
      expect(
        Sidecar.parse(sidecar('linux-x64', digest).encode()).sha256,
        digest,
      );
    });

    test('the second version ships what arrived, and is named', () {
      final ToolSet flutter = toolSets['rules_flutter']!;
      final String also = flutter.alsoVersion!;
      final List<int> archive = tarGz(files);
      Sidecar of(String platform, String version, {bool differs = false}) =>
          Sidecar(
            module: 'rules_flutter',
            platform: platform,
            version: version,
            sha256: differs ? null : sha256.convert(archive).toString(),
            problems: [if (differs) 'files/x: a != b'],
          );
      ({
        Map<String, Object?> table,
        List<String> absent,
        List<String> differed,
        List<String> missing,
        Map<OwnPack, List<String>> packless,
      })
      table(List<Sidecar> sidecars) => toolsTable(
        set: flutter,
        tag: 't',
        download: 'd',
        archives: {
          for (final s in sidecars) s: s.sha256 == null ? null : archive,
        },
      );
      final result = table([
        of('linux-x64', also),
        for (final p in platforms) of(p, '3.47.9'),
        of('macos-x64', also, differs: true),
      ]);
      final tools = result.table['tools']! as Map<String, Object?>;
      expect((tools['3.47.9']! as Map<String, Object?>).keys, platforms);
      expect(tools[also], {
        'linux-x64': containsPair('url', 'd/t/t-tools-$also-linux-x64.tar.gz'),
      });
      expect(result.differed, ['macos-x64 ($also)']);
      expect(result.missing, [
        'linux-arm64 ($also)',
        'macos-arm64 ($also)',
        'windows-x64 ($also)',
      ]);
      // Without any of its jobs the default version is still complete.
      final alone = table([for (final p in platforms) of(p, '3.47.9')]);
      expect((alone.table['tools']! as Map<String, Object?>).keys, ['3.47.9']);
      expect(alone.missing, [for (final p in platforms) '$p ($also)']);
      // A platform the default version lacks is named by its name alone.
      expect(table([of('linux-x64', also)]).missing, containsAll(platforms));
      for (final v in ['3.47.9', also]) {
        expect(
          () => table([of('linux-x64', v), of('linux-x64', v, differs: true)]),
          throwsFormatException,
        );
      }
    });

    test('a wrong archive, a twice-listed or unknown platform is refused', () {
      final List<int> archive = tarGz(files);
      final String digest = sha256.convert(archive).toString();
      Map<String, Object?> table(Map<Sidecar, List<int>?> archives) =>
          toolsTable(
            set: set,
            tag: 't',
            download: 'd',
            archives: archives,
          ).table;
      expect(
        () => table({
          sidecar('linux-x64', digest): [0],
        }),
        throwsFormatException,
      );
      expect(
        () => table({sidecar('linux-x64', digest): null}),
        throwsFormatException,
      );
      expect(
        () => table({
          sidecar('linux-x64', digest): archive,
          sidecar('linux-x64', null): null,
        }),
        throwsFormatException,
      );
      expect(
        () => table({sidecar('plan9-x64', digest): archive}),
        throwsFormatException,
      );
    });

    test('the pub scanner ships as its own archive and table entry', () {
      final split = splitSet({
        ...files,
        'pub_scanner/scanner': [7],
        'pub_scanner/dartaotruntime': [8],
      });
      expect(split.tools.keys, unorderedEquals(files.keys));
      expect(split.scanner, {
        'scanner': [7],
        'dartaotruntime': [8],
      });
      expect(splitSet(files).scanner, isEmpty);
      final List<int> archive = tarGz(split.tools);
      final List<int> scanner = tarGz(split.scanner);
      final String digest = sha256.convert(archive).toString();
      final String scannerDigest = sha256.convert(scanner).toString();
      final s = Sidecar(
        module: 'rules_dart',
        platform: 'linux-x64',
        version: '3.13.5',
        sha256: digest,
        problems: const [],
        pubScannerSha256: scannerDigest,
      );
      expect(Sidecar.parse(s.encode()).pubScannerSha256, scannerDigest);
      expect(
        Sidecar.parse(sidecar('linux-x64', digest).encode()).pubScannerSha256,
        isNull,
      );
      final result = toolsTable(
        set: set,
        tag: 'rules_dart-v0.30.0',
        download: 'https://example.test/d',
        archives: {s: archive},
        scanners: {s: scanner},
      );
      expect(result.table['pub_scanner'], {
        'linux-x64': {
          'url':
              'https://example.test/d/rules_dart-v0.30.0/'
              'rules_dart-v0.30.0-pub_scanner-linux-x64.tar.gz',
          'sha256': scannerDigest,
        },
      });
      expect(
        () => toolsTable(
          set: set,
          tag: 't',
          download: 'd',
          archives: {s: archive},
          scanners: {
            s: [0],
          },
        ),
        throwsFormatException,
      );
      expect(
        toolsTable(
          set: set,
          tag: 't',
          download: 'd',
          archives: {sidecar('linux-x64', digest): archive},
        ).table.containsKey('pub_scanner'),
        isFalse,
      );
    });

    for (final (OwnPack own, OwnPack other, String note) in [
      (
        OwnPack.untracked,
        OwnPack.web,
        'With `test_track_widget_creation` off, `package:flutter` is compiled '
            'in the project on: macos-arm64 (3.47.9) '
            '(two builds of it differed there).',
      ),
      (
        OwnPack.web,
        OwnPack.untracked,
        'With `web_debug_compiler=dartdevc`, `package:flutter` is compiled in '
            'the project on: macos-arm64 (3.47.9) (no archive of it was '
            'built, checked and uploaded there).',
      ),
    ]) {
      test('the ${own.id} ships as its own archive, or not at all', () {
        final split = splitSet({
          ...files,
          '${own.dir}flutter.pack': [7],
          '${own.dir}pack.json': [8],
          '${other.dir}flutter.pack': [9],
        });
        expect(split.tools.keys, unorderedEquals(files.keys));
        expect(split.packs, {
          own: {
            'flutter.pack': [7],
            'pack.json': [8],
          },
          other: {
            'flutter.pack': [9],
          },
        });
        expect(splitSet(files).packs, isEmpty);
        final List<int> archive = tarGz(split.tools);
        final List<int> pack = tarGz(split.packs[own]!);
        final List<int> otherPack = tarGz(split.packs[other]!);
        final String packDigest = sha256.convert(pack).toString();
        final String otherDigest = sha256.convert(otherPack).toString();
        Sidecar of(
          String platform, {
          required Map<OwnPack, String> digests,
          Map<OwnPack, List<String>> problems = const {},
        }) => Sidecar(
          module: 'rules_flutter',
          platform: platform,
          version: '3.47.9',
          sha256: sha256.convert(archive).toString(),
          problems: const [],
          packSha256: digests,
          packProblems: problems,
        );
        final Sidecar ships = of(
          'linux-x64',
          digests: {own: packDigest, other: otherDigest},
        );
        final Sidecar differs = of(
          'macos-arm64',
          digests: {other: otherDigest},
          problems: {
            own: ['${own.dir}flutter.pack: a != b'],
          },
        );
        expect(Sidecar.parse(ships.encode()).packSha256, ships.packSha256);
        expect(Sidecar.parse(ships.encode()).packProblems, isEmpty);
        expect(
          Sidecar.parse(differs.encode()).packProblems,
          differs.packProblems,
        );
        final ToolSet flutter = toolSets['rules_flutter']!;
        final result = toolsTable(
          set: flutter,
          tag: 't',
          download: 'd',
          archives: {ships: archive, differs: archive},
          packs: {
            ships: {own: pack, other: otherPack},
            differs: {other: otherPack},
          },
        );
        final tools = result.table['tools']! as Map<String, Object?>;
        final platforms = tools['3.47.9']! as Map<String, Object?>;
        expect(
          platforms['linux-x64'],
          allOf(
            containsPair(own.id, {
              'url': 'd/t/t-${own.id}-3.47.9-linux-x64.tar.gz',
              'sha256': packDigest,
            }),
            containsPair(other.id, {
              'url': 'd/t/t-${other.id}-3.47.9-linux-x64.tar.gz',
              'sha256': otherDigest,
            }),
          ),
        );
        // The tools and the other pack of a platform ship also when this one
        // does not, and the notes say so.
        expect((platforms['macos-arm64']! as Map<String, Object?>).keys, [
          'url',
          'sha256',
          other.id,
        ]);
        expect(result.packless, {
          own: ['macos-arm64 (3.47.9)'],
        });
        expect(
          toolsNote(
            table: result.table,
            differed: const [],
            missing: const [],
            packless: result.packless,
          ),
          'Prebuilt tools: linux-x64 (3.47.9), macos-arm64 (3.47.9). $note',
        );
        // Another archive than the sidecar's never ships.
        Map<String, Object?> wrong() => toolsTable(
          set: flutter,
          tag: 't',
          download: 'd',
          archives: {ships: archive},
          packs: {
            ships: {
              own: [0],
              other: otherPack,
            },
          },
        ).table;
        if (own.strict) {
          expect(wrong, throwsFormatException);
        } else {
          expect(jsonEncode(wrong()), isNot(contains(own.id)));
        }
      });
    }

    group('a release without one web pack', () {
      late _Consumer consumer;
      setUp(() {
        final Directory dir = Directory.systemTemp.createTempSync('packless_');
        addTearDown(() => dir.deleteSync(recursive: true));
        consumer = _Consumer(dir);
      });

      /// What `tools build` leaves for [platform], in the two uploads of the job.
      Directory job(
        String platform,
        SetFiles set, [
        _Failed failed = const {},
      ]) {
        final dir = Directory(
          p.join(consumer.root.path, 'artifacts', 'prebuilt-tools-$platform'),
        )..createSync(recursive: true);
        final split = splitSet(set);
        final List<int> tools = tarGz(split.tools);
        final packs = {
          for (final MapEntry(:key, :value) in split.packs.entries)
            if (!failed.containsKey(key)) key: tarGz(value),
        };
        final String base = p.join(dir.path, Sidecar.baseName(platform));
        File('$base.tar.gz').writeAsBytesSync(tools);
        packs.forEach(
          (pack, bytes) =>
              File(p.join(dir.path, pack.fileName(platform)))
                  .writeAsBytesSync(bytes),
        );
        File('$base.json').writeAsStringSync(
          Sidecar(
            module: 'rules_flutter',
            platform: platform,
            version: _Consumer.version,
            sha256: sha256.convert(tools).toString(),
            problems: const [],
            packSha256: {
              for (final MapEntry(:key, :value) in packs.entries)
                key: sha256.convert(value).toString(),
            },
            packProblems: failed,
          ).encode(),
        );
        return dir;
      }

      /// As the workflow does: the web pack goes up apart.
      File upload(Directory dir, String platform) {
        final String name = OwnPack.web.fileName(platform);
        final to = Directory('${dir.path}-web_pack')..createSync();
        return File(p.join(dir.path, name)).renameSync(p.join(to.path, name));
      }

      /// The release of what the jobs left: all of both platforms, except the
      /// web pack of macos-arm64, which the notes name.
      void expectComplete() {
        const tag = 'rules_flutter-v1.0.0';
        final out = Directory(p.join(consumer.root.path, 'out'))..createSync();
        final result = shipTools(
          set: toolSets['rules_flutter']!,
          tag: tag,
          download: 'd',
          artifacts: Directory(p.join(consumer.root.path, 'artifacts')),
          out: out,
        );
        final tools = result.table['tools']! as Map<String, Object?>;
        final table = tools[_Consumer.version]! as Map<String, Object?>;
        expect((table['linux-x64']! as Map<String, Object?>).keys, [
          'url',
          'sha256',
          'untracked_pack',
          'web_pack',
        ]);
        expect((table['macos-arm64']! as Map<String, Object?>).keys, [
          'url',
          'sha256',
          'untracked_pack',
        ]);
        expect(
          out.listSync().map((e) => p.basename(e.path)),
          unorderedEquals([
            for (final platform in ['linux-x64', 'macos-arm64']) ...[
              assetName(tag, _Consumer.version, platform),
              OwnPack.untracked.assetName(tag, _Consumer.version, platform),
            ],
            OwnPack.web.assetName(tag, _Consumer.version, 'linux-x64'),
          ]),
        );
        expect(
          result.note,
          contains(
            'With `web_debug_compiler=dartdevc`, `package:flutter` is compiled '
            'in the project on: macos-arm64 (3.47.9) (',
          ),
        );
        expect(result.note, isNot(contains('test_track_widget_creation')));
      }

      test('that cannot be built', () async {
        final good = await addPack(consumer.job('linux-x64'), consumer.tools);
        expect(good.failures, isEmpty);
        upload(job('linux-x64', good.files), 'linux-x64');
        consumer
          ..reset()
          ..fails = (kind, _) => kind == PackKind.web;
        final bad = await addPack(consumer.job('macos-arm64'), consumer.tools);
        expect(bad.failures.keys, [OwnPack.web]);
        expect(splitSet(bad.files).packs.keys, [OwnPack.untracked]);
        // Also when only one of the two builds fails.
        final sorted = sortDifferences(
          differences(good.files, bad.files),
          bad.failures,
        );
        expect(sorted.problems, isEmpty);
        expect(sorted.packProblems.keys, [OwnPack.web]);
        job('macos-arm64', good.files, sorted.packProblems);
        expectComplete();
        consumer
          ..reset()
          ..fails = (kind, _) => kind == PackKind.untracked;
        await expectLater(
          addPack(consumer.job('macos-arm64'), consumer.tools),
          throwsStateError,
        );
      });

      for (final (String what, void Function(_Consumer) spoil) in [
        ('whose compile fails', (c) => c.fails = (k, _) => k == PackKind.web),
        ('that is not taken', (c) => c.misses = PackKind.web),
        ('with other bytes', (c) => c.otherBytes = PackKind.web),
        ('that every build fetches', (c) => c.fetchesWeb = true),
      ]) {
        test('$what in the check', () async {
          final set = await addPack(consumer.job('linux-x64'), consumer.tools);
          for (final platform in ['linux-x64', 'macos-arm64']) {
            final Directory dir = job(platform, set.files);
            Future<_Failed> check() async => checkPack(
              consumer.job(platform),
              File(p.join(dir.path, '${Sidecar.baseName(platform)}.tar.gz'))
                  .readAsBytesSync(),
              packsBeside(dir.path, platform),
            );
            consumer.reset();
            expect(await check(), isEmpty);
            // The host that checks everything takes the other path.
            consumer.reset();
            spoil(consumer);
            final _Failed failures = await check();
            expect(failures.keys, [OwnPack.web]);
            if (platform == 'linux-x64') {
              upload(dir, platform);
              continue;
            }
            dropPacks(dir, platform, failures);
            expect(packsBeside(dir.path, platform).keys, [OwnPack.untracked]);
            // The job's warning reads it there.
            final left = Sidecar.parse(
              File(p.join(dir.path, '${Sidecar.baseName(platform)}.json'))
                  .readAsStringSync(),
            );
            expect(left.packSha256.keys, [OwnPack.untracked]);
            expect(left.packProblems, failures);
          }
          expectComplete();
        });
      }

      test('fails no check of another pack, which stays strict', () async {
        final set = await addPack(consumer.job('linux-x64'), consumer.tools);
        for (final platform in ['linux-x64', 'macos-arm64']) {
          final Directory dir = job(platform, set.files);
          for (final kind in [PackKind.tracked, PackKind.untracked]) {
            consumer
              ..reset()
              ..otherBytes = kind;
            await expectLater(
              checkPack(
                consumer.job(platform),
                File(p.join(dir.path, '${Sidecar.baseName(platform)}.tar.gz'))
                    .readAsBytesSync(),
                packsBeside(dir.path, platform),
              ),
              throwsStateError,
            );
          }
        }
      });

      for (final (String what, void Function(File) spoil) in [
        ('not uploaded', (f) => f.parent.deleteSync(recursive: true)),
        ('uploaded in part', (f) => f.writeAsBytesSync([0])),
      ]) {
        test('$what', () async {
          final set = await addPack(consumer.job('linux-x64'), consumer.tools);
          upload(job('linux-x64', set.files), 'linux-x64');
          spoil(upload(job('macos-arm64', set.files), 'macos-arm64'));
          expectComplete();
        });
      }
    });

    test('untarGz reads back what tarGz wrote', () {
      final Map<String, List<int>> read = untarGz(tarGz(files));
      expect(read.keys, unorderedEquals(files.keys));
      for (final MapEntry<String, List<int>> e in files.entries) {
        expect(read[e.key], e.value);
      }
      expect(untarGz(scannerSmokePackage()).keys, [
        'lib/smoke.dart',
        'pubspec.yaml',
      ]);
      expect(
        untarGzEntries(tarGz(files)).map((e) => (e.name, e.mode)).toList(),
        [
          ('files/module_compiler.aot', 493),
          ('files/test_runner', 493),
          ('tools.json', 420),
        ],
      );
      expect(
        () => untarGz(GZipCodec().encode(List<int>.filled(512, 1))),
        throwsFormatException,
      );
    });

    test('an ELF image in a macOS set is refused (#909)', () {
      final elf = [0x7f, 0x45, 0x4c, 0x46, 2, 1];
      final macho = [0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0];
      final set = {
        ...files,
        'pub_scanner/scanner': elf,
        'pub_scanner/dartaotruntime': macho,
      };
      expect(elfOnMacos('macos-arm64', set), [
        'pub_scanner/scanner: an ELF image; macOS needs Mach-O',
      ]);
      expect(elfOnMacos('macos-x64', set), hasLength(1));
      expect(elfOnMacos('linux-x64', set), isEmpty);
      expect(
        elfOnMacos('macos-arm64', {...set, 'pub_scanner/scanner': macho}),
        isEmpty,
      );
    });

    test('the scanner smoke test needs exit 0 and {"ok":true} (#909)', () {
      expect(scannerSmokeProblem(0, '{"ok":true}\n', ''), isNull);
      // What the 0.44.0 macOS arm64 scanner did: SIGKILL, nothing printed.
      expect(
        scannerSmokeProblem(-9, '', ''),
        'the scanner was killed by signal 9 over a clean package; '
        'a pub fetch needs {"ok":true}',
      );
      expect(scannerSmokeProblem(137, '', ''), contains('exited 137'));
      expect(
        scannerSmokeProblem(0, '{"unscannable":"x"}', ''),
        contains('stdout: {"unscannable":"x"}'),
      );
      expect(scannerSmokeProblem(255, '', 'boom'), contains('stderr: boom'));
      expect(scannerFiles('windows-x64'), (
        runtime: 'dartaotruntime.exe',
        snapshot: 'scanner.exe',
      ));
      expect(scannerFiles('macos-arm64'), (
        runtime: 'dartaotruntime',
        snapshot: 'scanner',
      ));
    });
  });

  group('prebuiltFacts', () {
    Map<String, Uint8List> log(String text) => {
      'multiplex-worker-1-DartKernel.log': utf8.encode(text),
    };
    const miss = 'timing //:a total=9000ms prebuilt=miss rss=700MB\n';
    const hit = 'timing //:a total=351ms prebuilt=hit rss=98MB\n';

    test('counts only what was added to a log', () {
      expect(prebuiltFacts(log(miss), log('$miss$hit')), {'hit'});
      expect(prebuiltFacts(log(miss), log(miss)), isEmpty);
      expect(prebuiltFacts(const {}, log('$miss$hit')), {'miss', 'hit'});
    });

    test('reads a log of a restarted server from its start', () {
      for (final rest in ['', 'x' * miss.length]) {
        expect(prebuiltFacts(log(miss), log('$hit$rest')), {'hit'});
      }
    });
  });

  group('normalizeScratchPath', () {
    // An outer image (header, `__TEXT` of 8192 bytes, `__LINKEDIT` after
    // the snapshot image) and at 8192 a signed image: one 4096-byte segment,
    // a signature of 1024 bytes at offset 4196, so two 4096-byte pages cover
    // 4196 bytes. The scratch path sits in the second page.
    Uint8List exe(String a, String b, {bool signed = true}) {
      final bytes = Uint8List(8192 + 4196 + 1024 + 100);
      void header(int at, int fileoff, int size) {
        ByteData.sublistView(bytes, at)
          ..setUint32(0, 0xfeedfacf, Endian.little)
          ..setUint32(4, 0x0100000c, Endian.little)
          ..setUint32(12, 6, Endian.little)
          ..setUint32(16, 2, Endian.little)
          ..setUint32(20, 88, Endian.little)
          ..setUint32(32, 0x19, Endian.little)
          ..setUint32(36, 72, Endian.little)
          ..setUint64(64, size, Endian.little)
          ..setUint64(72, fileoff, Endian.little)
          ..setUint64(80, size, Endian.little);
        bytes.setRange(at + 40, at + 46, '__TEXT'.codeUnits);
      }

      header(0, 0, 8192);
      ByteData.sublistView(bytes)
        ..setUint32(104, 0x19, Endian.little)
        ..setUint32(108, 72, Endian.little)
        ..setUint64(144, 8192 + 4196 + 1024, Endian.little)
        ..setUint64(152, 100, Endian.little);
      bytes.setRange(112, 122, '__LINKEDIT'.codeUnits);
      header(8192, 0, 4096);
      final image = ByteData.sublistView(bytes, 8192)
        ..setUint32(104, 0x1d, Endian.little)
        ..setUint32(108, 16, Endian.little)
        ..setUint32(112, 4196, Endian.little)
        ..setUint32(116, 1024, Endian.little);
      if (signed) {
        const sig = 4196;
        image
          ..setUint32(sig, 0xfade0cc0)
          ..setUint32(sig + 4, 1024)
          ..setUint32(sig + 8, 1)
          ..setUint32(sig + 12, 0)
          ..setUint32(sig + 16, 20)
          ..setUint32(sig + 20, 0xfade0c02)
          ..setUint32(sig + 36, 88)
          ..setUint32(sig + 48, 2)
          ..setUint32(sig + 52, 4196)
          ..setUint8(sig + 56, 32)
          ..setUint8(sig + 57, 2)
          ..setUint8(sig + 59, 12);
      }
      final List<int> path =
          'rules_dart_compile_home.$a/$b/snapshot.aot'.codeUnits;
      bytes.setRange(8192 + 4100, 8192 + 4100 + path.length, path);
      return bytes;
    }

    test('two builds that differ in the scratch names become equal', () {
      final Uint8List one = normalizeScratchPath(
        exe('ggYoxX', 'ii04hq'),
        'files/tool',
      )!;
      final Uint8List two = normalizeScratchPath(
        exe('4uVRRS', 'dbDu7R'),
        'files/tool',
      )!;
      expect(one, two);
      expect(
        latin1.decode(one),
        contains('rules_dart_compile_home.xxxxxx/xxxxxx/snapshot.aot'),
      );
      // The hash of each page of the image is that page's SHA-256.
      const hashes = 8192 + 4196 + 20 + 88;
      expect(
        one.sublist(hashes, hashes + 32),
        sha256.convert(one.sublist(8192, 8192 + 4096)).bytes,
      );
      expect(
        one.sublist(hashes + 32, hashes + 64),
        sha256.convert(one.sublist(8192 + 4096, 8192 + 4196)).bytes,
      );
    });

    // The shapes of the executables `dart compile exe` 3.14.2 wrote on hosted
    // macOS (run 47616181884: `kernel_launcher` and `test_runner`, arm64 and
    // x64; 6 to 8 MB each, so recorded here, not kept): the Mach-O header of
    // the snapshot image 4096-aligned (nothing else before it has the magic),
    // the scratch path inside the image's code, an embedded signature after the
    // code with no special slots, SHA-256 (type 2) over 4096-byte pages.
    for (final shape in const [
      (
        name: 'arm64 kernel_launcher',
        image: 4734976,
        path: 5907103,
        code: 1172224,
        sig: 9312,
      ),
      (
        name: 'arm64 test_runner',
        image: 4734976,
        path: 7417896,
        code: 2683024,
        sig: 21120,
      ),
      (
        name: 'x64 kernel_launcher',
        image: 5046272,
        path: 6181548,
        code: 1135376,
        sig: 9024,
      ),
      (
        name: 'x64 test_runner',
        image: 5046272,
        path: 7737490,
        code: 2691312,
        sig: 21184,
      ),
    ]) {
      test('the recorded 3.14.2 shape of ${shape.name} normalizes', () {
        Uint8List build(String a, String b) {
          final bytes = Uint8List(shape.image + shape.code + shape.sig);
          final image = ByteData.sublistView(bytes, shape.image)
            ..setUint32(0, 0xfeedfacf, Endian.little)
            ..setUint32(16, 1, Endian.little)
            ..setUint32(32, 0x1d, Endian.little)
            ..setUint32(36, 16, Endian.little)
            ..setUint32(40, shape.code, Endian.little)
            ..setUint32(44, shape.sig, Endian.little);
          final int sig = shape.code;
          image
            ..setUint32(sig, 0xfade0cc0)
            ..setUint32(sig + 4, shape.sig)
            ..setUint32(sig + 8, 1)
            ..setUint32(sig + 16, 20)
            ..setUint32(sig + 20, 0xfade0c02)
            ..setUint32(sig + 36, 88)
            ..setUint32(sig + 48, (shape.code + 4095) ~/ 4096)
            ..setUint32(sig + 52, shape.code)
            ..setUint8(sig + 56, 32)
            ..setUint8(sig + 57, 2)
            ..setUint8(sig + 59, 12);
          for (var i = 100; i < shape.code; i += 997) {
            bytes[shape.image + i] = i & 0xff;
          }
          final List<int> text =
              'rules_dart_compile_home.$a/$b/snapshot.aot'.codeUnits;
          bytes.setRange(shape.path, shape.path + text.length, text);
          return bytes;
        }

        final Uint8List one = normalizeScratchPath(
          build('ggYoxX', 'ii04hq'),
          shape.name,
        )!;
        final Uint8List two = normalizeScratchPath(
          build('4uVRRS', 'dbDu7R'),
          shape.name,
        )!;
        expect(one, two);
        // The last page holds the path: its recorded hash is its SHA-256.
        final int hashes = shape.image + shape.code + 20 + 88;
        final int last = (shape.code + 4095) ~/ 4096 - 1;
        expect(
          one.sublist(hashes + last * 32, hashes + last * 32 + 32),
          sha256
              .convert(
                one.sublist(
                  shape.image + last * 4096,
                  shape.image + shape.code,
                ),
              )
              .bytes,
        );
      });
    }

    test('a file without a scratch path is left alone', () {
      expect(normalizeScratchPath(Uint8List(64), 'files/tool'), isNull);
    });

    test('a scratch path with no signed snapshot image names the file', () {
      expect(
        () => normalizeScratchPath(
          exe('ggYoxX', 'ii04hq', signed: false),
          'files/kernel_launcher',
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            allOf(contains('files/kernel_launcher'), contains('offset')),
          ),
        ),
      );
      final plain = Uint8List.fromList(
        'xx rules_dart_compile_home.ggYoxX/ii04hq/ yy'.codeUnits,
      );
      expect(
        () => normalizeScratchPath(plain, 'files/test_runner'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('files/test_runner'),
          ),
        ),
      );
    });
  });
}

String _constant(String root, String path, String name) {
  final RegExpMatch? match = RegExp("const String $name = '([^']+)';")
      .firstMatch(File(p.join(root, path)).readAsStringSync());
  if (match == null) fail('$path has no $name');
  return match[1]!;
}

String _pin(String root, String path, String pattern, String what) {
  final String source = File(p.join(root, path))
      .readAsStringSync()
      .split('\n')
      .where((String line) => !RegExp(r'^\s*#').hasMatch(line))
      .join('\n');
  final RegExpMatch? match = RegExp(pattern).firstMatch(source);
  if (match == null) fail('$path has no $what');
  return match[1]!;
}

String _repoRoot(List<String> args) {
  if (args.isEmpty) {
    throw StateError('expected the release test source rlocationpath');
  }
  final String mapped = Runfiles.create().rlocation(args.first);
  final String resolved = File(mapped).resolveSymbolicLinksSync();
  var dir = File(resolved).parent;
  while (true) {
    if (File(p.join(dir.path, 'MODULE.bazel')).existsSync() &&
        Directory(p.join(dir.path, 'dart')).existsSync()) {
      return dir.parent.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  throw StateError('cannot locate the repository root');
}

/// A file's text with the place of each floor site, at 0.28.3.
const _sample = <String, String>{
  'floor table':
      '{\n  "ai_rules_dart": {\n    "floor": "0.28.3",\n    "current": "0.28.3",\n'
      '    "resolved": "0.28.3",\n    "lifted_by": []\n  }\n}',
  'dependency table':
      '| `ai_rules_dart` (repo `rules_dart`) | 0.28.3 | symbols |',
  'architecture note': 'The Dart side comes from `ai_rules_dart` 0.28.3, which',
  'README floor sentence': 'Its floor is `ai_rules_dart` 0.28.3, released on',
  'README module table':
      '| Every app | `ai_rules_dart` 0.28.3 (repo_name `rules_dart`) | x |',
  'README override snippet':
      'bazel_dep(name = "ai_rules_dart", version = "0.28.3", repo_name = "r")\n'
      'archive_override(module_name = "ai_rules_dart", '
      'strip_prefix = "rules_dart-0.28.3",\n'
      '    integrity = "sha256-old",\n'
      '    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/'
      'rules_dart-v0.28.3/rules_dart-v0.28.3.tar.gz"])',
  'Dart initializer default':
      "const String defaultRulesDartVersion = '0.28.3';",
  'Flutter initializer default':
      "const String defaultRulesDartVersion = '0.28.3';",
};

const _exampleDart = '''
module(name = "dart_server_example")

bazel_dep(name = "ai_rules_dart", version = "0.28.3", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_dart",
    integrity = "sha256-old",
    strip_prefix = "rules_dart-0.28.3",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v0.28.3/rules_dart-v0.28.3.tar.gz"],
)
''';

const _exampleFlutter = '''
module(name = "flutter_app_example")

bazel_dep(name = "ai_rules_flutter", version = "1.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.28.3", repo_name = "rules_dart")

archive_override(
    module_name = "ai_rules_flutter",
    integrity = "sha256-old",
    strip_prefix = "rules_flutter-1.0.0",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_flutter-v1.0.0/rules_flutter-v1.0.0.tar.gz"],
)

archive_override(
    module_name = "ai_rules_dart",
    integrity = "sha256-old",
    strip_prefix = "rules_dart-0.28.3",
    urls = ["https://github.com/SimpleSoftwareOrg/ai_rules_dart/releases/download/rules_dart-v0.28.3/rules_dart-v0.28.3.tar.gz"],
)
''';

typedef _Failed = Map<OwnPack, List<String>>;

/// The consumer builds of `addPack` and `checkPack` without a Bazel: [_run]
/// leaves the files that those functions read.
class _Consumer {
  _Consumer(this.root) {
    void write(String path, String content) =>
        File(p.join(root.path, 'repo', 'rules_flutter', path))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
    write(
      'MODULE.bazel',
      'bazel_dep(name = "ai_rules_dart", version = "1.0.0")',
    );
    write('.bazelversion', '9.0.0');
    write('flutter/private/prebuilt_tools.json', '{}');
    write('tools/module_pack/$version/a.lock', 'a');
    write('tools/module_pack/$version/b.lock', 'b');
    write('tools/module_pack/$version/check/c.lock', 'c');
  }

  static const version = '3.47.9';

  final Directory root;

  /// Which builds fail.
  bool Function(PackKind kind, List<String> args) fails = (_, _) => false;

  /// The kind whose pack is not taken, and the one whose pack has other bytes
  /// than a compile.
  PackKind? misses, otherBytes;

  /// Whether each build fetches the web pack.
  bool fetchesWeb = false;

  final SetFiles tools = {
    'tools.json': utf8.encode('{"flutter_version": "$version"}'),
    'files/module_compiler.aot': [1, 2, 3],
  };

  Directory get _base => Directory(p.join(root.path, 'base'));

  void reset() {
    fails = (_, _) => false;
    misses = otherBytes = null;
    fetchesWeb = false;
    if (_base.existsSync()) _base.deleteSync(recursive: true);
  }

  PackJob job(String platform) => (
    root: p.join(root.path, 'repo'),
    work: p.join(root.path, 'work'),
    n: 1,
    platform: platform,
    bazel: 'bazel',
    run: _run,
  );

  Future<String> _run(
    String exe,
    List<String> args,
    String dir, {
    bool capture = false,
  }) async {
    final out = Directory(p.join(_base.path, 'execroot', 'bazel-out'));
    if (args.contains('output_base')) return '${_base.path}\n';
    if (args.contains('execution_root')) return '${out.parent.path}\n';
    if (args.contains('clean')) {
      if (out.existsSync()) out.deleteSync(recursive: true);
      out.createSync(recursive: true);
    } else if (args.contains('run')) {
      File(args[args.indexOf('--') + 1]).writeAsBytesSync([7]);
    } else if (args.contains('build') || args.contains('test')) {
      _build(args, out);
    }
    return '';
  }

  void _build(List<String> args, Directory out) {
    final bool wasm = args.contains('--nobuild');
    final PackKind kind = wasm
        ? PackKind.untracked
        : PackKind.values.lastWhere((k) => k.build.every(args.contains));
    if (!wasm && fails(kind, args)) throw StateError('the build failed');
    Directory(p.join(_base.path, 'external')).createSync(recursive: true);
    for (final other in PackKind.values) {
      final OwnPack? pack = other.own;
      if (pack == null) continue;
      if (other.index > kind.index && !(fetchesWeb && !pack.strict)) continue;
      Directory(p.join(_base.path, 'external', 'rules_flutter_${pack.id}_x'))
          .createSync(recursive: true);
    }
    if (wasm) return;
    final bool hit = !args.any((a) => a.endsWith('empty.pack'));
    final String module = p.join(
      out.path,
      'k8-fastbuild/bin/external/deps__flutter/${kind.module}',
    );
    File('${module}jsmod')
      ..createSync(recursive: true)
      ..writeAsStringSync(hit && otherBytes == kind ? 'other' : 'compiled');
    File('${module}module_pack').writeAsStringSync('pack');
    File(p.join(_base.path, 'bazel-workers', 'worker.log'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'prebuilt=${hit && misses != kind ? 'hit' : 'miss'}\n',
        mode: FileMode.append,
      );
  }
}
