import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_ide/rules_dart_ide.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(
    () => tmp = Directory.systemTemp.createTempSync('rules_dart_ide_test_'),
  );
  tearDown(() => tmp.deleteSync(recursive: true));

  group('IdeOptions', () {
    test('defaults targets to //... and parses repeatable flags', () {
      final opts = IdeOptions.parse(<String>[]);
      expect(opts.targets, <String>['//...']);
      expect(opts.check, isFalse);
      expect(opts.help, isFalse);

      final custom = IdeOptions.parse(<String>[
        '--target=//a/...',
        '--target',
        '//b:test',
        '--check',
        '--bazel=/usr/bin/bazel',
        '--bazel-arg=-c',
        '--bazel-arg=opt',
      ]);
      expect(custom.targets, <String>['//a/...', '//b:test']);
      expect(custom.check, isTrue);
      expect(custom.bazel, '/usr/bin/bazel');
      expect(custom.bazelArgs, <String>['-c', 'opt']);
    });

    test('rejects unknown flags and missing flag values', () {
      expect(
        () => IdeOptions.parse(<String>['--bogus']),
        throwsA(isA<IdeUsageException>()),
      );
      expect(
        () => IdeOptions.parse(<String>['--target=']),
        throwsA(isA<IdeUsageException>()),
      );
      expect(
        () => IdeOptions.parse(<String>['--bazel']),
        throwsA(isA<IdeUsageException>()),
      );
    });
  });

  group('idePackageConfig & packageGraph', () {
    test('rewrites roots with parameterized scheme, SDK packages, and extra fields', () {
      final bazelConfig = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'flutter',
            'rootUri': 'org-dartlang-app:///external/hub__flutter/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'app',
            'rootUri': 'org-dartlang-app:///',
            'packageUri': 'lib/',
            'languageVersion': '3.11',
          },
        ],
      };

      expect(pubHubOf(bazelConfig, scheme: 'org-dartlang-app:///'), 'hub');

      final Map<String, Object?> config = idePackageConfig(
        bazelConfig,
        workspace: '/ws',
        outputBase: '/ob',
        scheme: 'org-dartlang-app:///',
        generator: 'flutter_dev',
        sdkPackages: <Map<String, Object?>>[
          <String, Object?>{
            'name': 'sky_engine',
            'rootUri': Uri.directory('/sdk/bin/cache/pkg/sky_engine')
                .toString(),
            'packageUri': 'lib/',
          },
        ],
        extraFields: <String, Object?>{
          'flutterRoot': Uri.file('/sdk').toString(),
        },
        sortPackages: true,
      );

      expect(config['generator'], 'flutter_dev');
      expect(config['flutterRoot'], Uri.file('/sdk').toString());
      final List<Map<String, Object?>> packages =
          (config['packages']! as List<Object?>).cast<Map<String, Object?>>();
      expect(
        packages.map((Map<String, Object?> p) => p['name']).toList(),
        <String>['app', 'flutter', 'sky_engine'],
      );
      expect(packages[0]['rootUri'], Uri.directory('/ws').toString());
      expect(
        packages[1]['rootUri'],
        Uri.directory('/ob/external/hub__flutter').toString(),
      );

      final Map<String, Object?> graph = packageGraph(
        config,
        <String>['app'],
        devDependenciesByRoot: const <String, List<String>>{
          'app': <String>['flutter_test'],
        },
      );
      expect(graph['roots'], <String>['app']);
      final List<Map<String, Object?>> graphPkgs =
          (graph['packages']! as List<Object?>).cast<Map<String, Object?>>();
      expect(
        graphPkgs.map((Map<String, Object?> p) => p['name']).toList(),
        <String>['app', 'flutter'],
      );
    });

    test('supports pub workspace multi-root package_graph.json', () {
      final config = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{'name': 'pkg_a', 'rootUri': 'file:///ws/a/'},
          <String, Object?>{'name': 'pkg_b', 'rootUri': 'file:///ws/b/'},
          <String, Object?>{
            'name': 'path',
            'rootUri': 'file:///ob/external/h__path/',
          },
          <String, Object?>{
            'name': 'test',
            'rootUri': 'file:///ob/external/h__test/',
          },
        ],
      };
      final Map<String, Object?> graph = packageGraph(
        config,
        <String>['pkg_b', 'pkg_a'],
        devDependenciesByRoot: const <String, List<String>>{
          'pkg_a': <String>['test'],
          'pkg_b': <String>[],
        },
        versions: const <String, String>{'path': '1.9.1', 'test': '1.33.0'},
      );
      expect(graph['roots'], <String>['pkg_a', 'pkg_b']);
      final List<Map<String, Object?>> graphPkgs =
          (graph['packages']! as List<Object?>).cast<Map<String, Object?>>();
      expect(graphPkgs[0]['name'], 'pkg_a');
      expect(graphPkgs[0]['dependencies'], <String>['path', 'pkg_b']);
      expect(graphPkgs[0]['devDependencies'], <String>['test']);
      expect(graphPkgs[1]['name'], 'pkg_b');
      expect(graphPkgs[1]['dependencies'], <String>['path', 'pkg_a', 'test']);
      expect(graphPkgs[2]['version'], '1.9.1');
    });
  });

  group('mergePackageRecords & hub conflicts', () {
    test('warns naming both hubs when two hubs supply different versions', () {
      final ({List<PackageRecord> packages, List<PackageConflict> conflicts})
      merged = mergePackageRecords(const <PackageRecord>[
        PackageRecord(
          name: 'json_annotation',
          root: 'external/ai_rules_dart++pub+hub_a__json_annotation',
          languageVersion: '3.6',
          version: '4.9.0',
        ),
        PackageRecord(
          name: 'json_annotation',
          root: 'external/ai_rules_dart++pub+hub_b__json_annotation',
          languageVersion: '3.6',
          version: '4.10.0',
        ),
      ]);
      expect(merged.packages, hasLength(1));
      expect(merged.packages.first.version, '4.9.0');
      expect(merged.conflicts, hasLength(1));
      final String msg = merged.conflicts.first.formatWarning();
      expect(msg, contains('json_annotation'));
      expect(msg, contains('hub_a'));
      expect(msg, contains('hub_b'));
      expect(msg, contains('4.9.0'));
      expect(msg, contains('4.10.0'));
    });

    test('warns when two records state different language versions', () {
      final ({List<PackageRecord> packages, List<PackageConflict> conflicts})
      merged = mergePackageRecords(const <PackageRecord>[
        PackageRecord(name: 'my_pkg', root: 'pkg', languageVersion: '3.6'),
        PackageRecord(name: 'my_pkg', root: 'pkg', languageVersion: '3.11'),
      ]);
      expect(merged.conflicts, hasLength(1));
      expect(merged.conflicts.first.formatWarning(), contains('3.6'));
      expect(merged.conflicts.first.formatWarning(), contains('3.11'));
    });
  });

  group('pubspec & WorkspaceLayout', () {
    test('derives language version and resolves pub workspace roots', () {
      expect(deriveLanguageVersion('^3.11.0'), '3.11');
      expect(deriveLanguageVersion('>=3.6.0 <4.0.0'), '3.6');
      expect(deriveLanguageVersion('any'), '');

      final ws = '${tmp.path}/ws';
      File('$ws/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: root_ws
publish_to: none
environment:
  sdk: ^3.11.0
workspace:
  - pkgs/*
''');
      File('$ws/pkgs/a/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: pkg_a
resolution: workspace
environment:
  sdk: ^3.12.0
dev_dependencies:
  test: ^1.33.0
''');
      File('$ws/standalone/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: standalone
environment:
  sdk: ^3.10.0
''');

      final layout = WorkspaceLayout(ws);
      expect(layout.configRootForPackageDir('pkgs/a'), '');
      expect(layout.configRootForPackageDir('pkgs/a/test'), '');
      expect(layout.configRootForPackageDir('standalone'), 'standalone');

      final emptyWs = '${tmp.path}/empty_ws';
      Directory('$emptyWs/no_pubspec/sub').createSync(recursive: true);
      expect(
        WorkspaceLayout(emptyWs).configRootForPackageDir('no_pubspec/sub'),
        isNull,
      );

      final List<PubspecInfo> members = layout.membersOfConfigRoot('');
      expect(members.map((PubspecInfo m) => m.name).toList(), <String>[
        'root_ws',
        'pkg_a',
      ]);
      expect(members[1].languageVersion, '3.12');
      expect(members[1].devDependencies, <String>['test']);
    });
  });

  group('linkGeneratedSources & Windows copy fallback & --check', () {
    late String ws;
    late String out;
    setUp(() {
      ws = '${tmp.path}/ws';
      out = '${tmp.path}/out';
      Directory(ws).createSync();
      File('$out/a.g.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// gen a v1\n');
      File('$out/b.g.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// gen b\n');
    });

    GeneratedSource gen(String rel, String outFile) => GeneratedSource(
      path: rel,
      generator: '//pkg:gen',
      output: '$out/$outFile',
    );

    test(
      'links, checks staleness, removes stale links, and refuses regular files',
      () {
        final state = IdeState.load(ws);
        final sources = <GeneratedSource>[
          gen('pkg/lib/a.g.dart', 'a.g.dart'),
          gen('pkg/lib/b.g.dart', 'b.g.dart'),
        ];

        expect(
          linkGeneratedSources(
            workspace: ws,
            sources: sources,
            targetOf: (GeneratedSource s) => s.output,
            state: state,
            checkOnly: true,
          ),
          hasLength(2),
        );

        expect(
          linkGeneratedSources(
            workspace: ws,
            sources: sources,
            targetOf: (GeneratedSource s) => s.output,
            state: state,
          ),
          isEmpty,
        );
        state.save();
        expect(
          _slashes(Link('$ws/pkg/lib/a.g.dart').targetSync()),
          _slashes('$out/a.g.dart'),
        );
        expect(
          linkGeneratedSources(
            workspace: ws,
            sources: sources,
            targetOf: (GeneratedSource s) => s.output,
            state: state,
            checkOnly: true,
          ),
          isEmpty,
        );

        // Simulate bazel clean deleting the target in bazel-out.
        File('$out/b.g.dart').deleteSync();
        final List<String> broken = linkGeneratedSources(
          workspace: ws,
          sources: sources,
          targetOf: (GeneratedSource s) => s.output,
          state: state,
          checkOnly: true,
        );
        expect(broken, hasLength(1));
        expect(broken.first, contains('broken symlink'));

        // Remove b.g.dart from the build; --check detects the stale link, apply removes it.
        final reloaded = IdeState.load(ws);
        final List<String> staleCheck = linkGeneratedSources(
          workspace: ws,
          sources: <GeneratedSource>[sources.first],
          targetOf: (GeneratedSource s) => s.output,
          state: reloaded,
          checkOnly: true,
        );
        expect(staleCheck.single, contains('stale generated link'));

        linkGeneratedSources(
          workspace: ws,
          sources: <GeneratedSource>[sources.first],
          targetOf: (GeneratedSource s) => s.output,
          state: reloaded,
        );
        expect(
          FileSystemEntity.typeSync('$ws/pkg/lib/b.g.dart', followLinks: false),
          FileSystemEntityType.notFound,
        );

        // Regular non-symlink user file with different bytes is refused.
        File('$ws/pkg/lib/user.g.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('// hand-written');
        expect(
          () => linkGeneratedSources(
            workspace: ws,
            sources: <GeneratedSource>[gen('pkg/lib/user.g.dart', 'a.g.dart')],
            targetOf: (GeneratedSource s) => s.output,
            state: reloaded,
          ),
          throwsA(isA<IdeUsageException>()),
        );
        expect(
          File('$ws/pkg/lib/user.g.dart').readAsStringSync(),
          '// hand-written',
        );
      },
    );

    test('falls back to copying when symlink creation throws FileSystemException', () {
      void failSymlink(Link link, String target) {
        throw const FileSystemException('privilege not held');
      }

      final state = IdeState.load(ws);
      final sources = <GeneratedSource>[
        gen('pkg/lib/a.g.dart', 'a.g.dart'),
        gen('pkg/lib/b.g.dart', 'b.g.dart'),
      ];
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: failSymlink,
      );
      state.save();

      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/a.g.dart', followLinks: false),
        FileSystemEntityType.file,
      );
      expect(File('$ws/pkg/lib/a.g.dart').readAsStringSync(), '// gen a v1\n');
      expect(state.copies, <String>['pkg/lib/a.g.dart', 'pkg/lib/b.g.dart']);
      expect(state.links, isEmpty);

      // Up to date under --check.
      final reloaded = IdeState.load(ws);
      expect(
        linkGeneratedSources(
          workspace: ws,
          sources: sources,
          targetOf: (GeneratedSource s) => s.output,
          state: reloaded,
          checkOnly: true,
          createLink: failSymlink,
        ),
        isEmpty,
      );

      // Output changes -> --check detects out-of-date copy; apply refreshes it.
      File('$out/a.g.dart').writeAsStringSync('// gen a v2\n');
      final List<String> outdated = linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: reloaded,
        checkOnly: true,
        createLink: failSymlink,
      );
      expect(outdated.single, contains('out of date'));

      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[sources.first],
        targetOf: (GeneratedSource s) => s.output,
        state: reloaded,
        createLink: failSymlink,
      );
      expect(File('$ws/pkg/lib/a.g.dart').readAsStringSync(), '// gen a v2\n');
      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/b.g.dart', followLinks: false),
        FileSystemEntityType.notFound,
      );
    });

    test('keeps a hand-edited copy and refuses to overwrite it', () {
      void failSymlink(Link link, String target) {
        throw const FileSystemException('privilege not held');
      }

      final state = IdeState.load(ws);
      final sources = <GeneratedSource>[
        gen('pkg/lib/a.g.dart', 'a.g.dart'),
        gen('pkg/lib/b.g.dart', 'b.g.dart'),
      ];
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: failSymlink,
      );
      state.save();
      expect(state.copyHashes.keys, <String>[
        'pkg/lib/a.g.dart',
        'pkg/lib/b.g.dart',
      ]);

      // A wanted copy edited by hand, while the output changed too: refused.
      File('$ws/pkg/lib/a.g.dart').writeAsStringSync('// my edit\n');
      File('$out/a.g.dart').writeAsStringSync('// gen a v2\n');
      final reloaded = IdeState.load(ws);
      expect(
        () => linkGeneratedSources(
          workspace: ws,
          sources: sources,
          targetOf: (GeneratedSource s) => s.output,
          state: reloaded,
          createLink: failSymlink,
          err: StringBuffer(),
        ),
        throwsA(isA<IdeUsageException>()),
      );
      expect(File('$ws/pkg/lib/a.g.dart').readAsStringSync(), '// my edit\n');

      // A stale copy edited by hand: kept, said on stderr, no longer tracked.
      File('$ws/pkg/lib/a.g.dart').writeAsStringSync('// gen a v2\n');
      File('$ws/pkg/lib/b.g.dart').writeAsStringSync('// hand-written b\n');
      final err = StringBuffer();
      final again = IdeState.load(ws);
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[sources.first],
        targetOf: (GeneratedSource s) => s.output,
        state: again,
        createLink: failSymlink,
        err: err,
      );
      again.save();
      expect(
        File('$ws/pkg/lib/b.g.dart').readAsStringSync(),
        '// hand-written b\n',
      );
      expect(err.toString(), contains('kept pkg/lib/b.g.dart'));
      expect(again.copies, <String>['pkg/lib/a.g.dart']);
      expect(again.copyHashes.keys, <String>['pkg/lib/a.g.dart']);

      // A copy with no recorded hash (older state) is never deleted.
      final legacy = IdeState(
        File('$ws/legacy_state.json'),
        copies: <String>['pkg/lib/b.g.dart'],
      );
      linkGeneratedSources(
        workspace: ws,
        sources: const <GeneratedSource>[],
        targetOf: (GeneratedSource s) => s.output,
        state: legacy,
        err: StringBuffer(),
      );
      expect(File('$ws/pkg/lib/b.g.dart').existsSync(), isTrue);
    });

    test('prune: false keeps stale links and copies for the next run', () {
      void failSymlink(Link link, String target) {
        throw const FileSystemException('privilege not held');
      }

      final state = IdeState.load(ws);
      final sources = <GeneratedSource>[
        gen('pkg/lib/a.g.dart', 'a.g.dart'),
        gen('pkg/lib/b.g.dart', 'b.g.dart'),
      ];
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[sources.first],
        targetOf: (GeneratedSource s) => s.output,
        state: state,
      );
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: (Link link, String target) {
          if (link.path.endsWith('b.g.dart')) failSymlink(link, target);
          link.createSync(target, recursive: true);
        },
      );
      expect(state.links, <String>['pkg/lib/a.g.dart']);
      expect(state.copies, <String>['pkg/lib/b.g.dart']);

      // A failed build lists neither: both stay, and stay recorded.
      linkGeneratedSources(
        workspace: ws,
        sources: const <GeneratedSource>[],
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        prune: false,
      );
      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/a.g.dart', followLinks: false),
        FileSystemEntityType.link,
      );
      expect(File('$ws/pkg/lib/b.g.dart').existsSync(), isTrue);
      expect(state.links, <String>['pkg/lib/a.g.dart']);
      expect(state.copies, <String>['pkg/lib/b.g.dart']);
      expect(state.copyHashes.keys, <String>['pkg/lib/b.g.dart']);

      // The next successful build prunes them.
      linkGeneratedSources(
        workspace: ws,
        sources: const <GeneratedSource>[],
        targetOf: (GeneratedSource s) => s.output,
        state: state,
      );
      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/a.g.dart', followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(File('$ws/pkg/lib/b.g.dart').existsSync(), isFalse);
      expect(state.links, isEmpty);
      expect(state.copies, isEmpty);
    });

    test('an edited wanted copy fails the run after the other copies and their state are written', () {
      void failSymlink(Link link, String target) {
        throw const FileSystemException('privilege not held');
      }

      final sources = <GeneratedSource>[
        gen('pkg/lib/a.g.dart', 'a.g.dart'),
        gen('pkg/lib/b.g.dart', 'b.g.dart'),
      ];
      final state = IdeState.load(ws);
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: failSymlink,
      );
      state.save();

      // a is edited by hand; b's output changes in the same run, and b comes
      // after a, so a throw before the end would leave b's old hash behind.
      File('$ws/pkg/lib/a.g.dart').writeAsStringSync('// my edit\n');
      File('$out/b.g.dart').writeAsStringSync('// gen b v2\n');
      expect(
        () => linkGeneratedSources(
          workspace: ws,
          sources: sources,
          targetOf: (GeneratedSource s) => s.output,
          state: IdeState.load(ws),
          createLink: failSymlink,
          err: StringBuffer(),
        ),
        throwsA(
          isA<IdeUsageException>().having(
            (IdeUsageException e) => e.message,
            'message',
            contains('pkg/lib/a.g.dart was copied there by dart:ide'),
          ),
        ),
      );
      expect(File('$ws/pkg/lib/a.g.dart').readAsStringSync(), '// my edit\n');
      expect(File('$ws/pkg/lib/b.g.dart').readAsStringSync(), '// gen b v2\n');
      final saved = IdeState.load(ws);
      expect(saved.copies, <String>['pkg/lib/a.g.dart', 'pkg/lib/b.g.dart']);

      // Once the user deletes a, the next run passes and b is not "edited".
      File('$ws/pkg/lib/a.g.dart').deleteSync();
      final err = StringBuffer();
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: saved,
        createLink: failSymlink,
        err: err,
      );
      expect(err.toString(), isEmpty);
      expect(saved.copyHashes.keys, <String>[
        'pkg/lib/a.g.dart',
        'pkg/lib/b.g.dart',
      ]);
    });

    test('a damaged state.json loads as far as it can, and never crashes', () {
      final file = File('$ws/.dart_tool/rules_dart/state.json')
        ..createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'links': <Object?>['pkg/lib/a.g.dart', 3, null],
          'copies': 'pkg/lib/b.g.dart',
          'copyHashes': <String, Object?>{
            'pkg/lib/b.g.dart': 42,
            'pkg/lib/c.g.dart': 'abc',
          },
        }),
      );
      final state = IdeState.load(ws);
      expect(state.links, <String>['pkg/lib/a.g.dart']);
      expect(state.copies, isEmpty);
      expect(state.copyHashes, <String, String>{'pkg/lib/c.g.dart': 'abc'});

      file.writeAsStringSync('[1, 2]');
      expect(IdeState.load(ws).links, isEmpty);

      // A copy whose hash is not a string counts as edited: it is kept.
      File('$ws/pkg/lib/b.g.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// b\n');
      file.writeAsStringSync(
        jsonEncode(<String, Object?>{
          'links': <Object?>[],
          'copies': <Object?>['pkg/lib/b.g.dart'],
          'copyHashes': <String, Object?>{'pkg/lib/b.g.dart': 42},
        }),
      );
      final err = StringBuffer();
      linkGeneratedSources(
        workspace: ws,
        sources: const <GeneratedSource>[],
        targetOf: (GeneratedSource s) => s.output,
        state: IdeState.load(ws),
        err: err,
      );
      expect(File('$ws/pkg/lib/b.g.dart').existsSync(), isTrue);
      expect(err.toString(), contains('kept pkg/lib/b.g.dart'));
    });

    test('an edited copy of a stock generator is kept and reported once', () {
      final state = IdeState.load(ws);
      final sources = <GeneratedSource>[gen('pkg/lib/a.g.dart', 'a.g.dart')];
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: (Link link, String target) =>
            throw const FileSystemException('privilege not held'),
      );
      expect(state.copies, <String>['pkg/lib/a.g.dart']);
      File('$ws/pkg/lib/a.g.dart').writeAsStringSync('// my edit\n');

      final List<String> problems = linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        skip: <String>{'//pkg:gen'},
        checkOnly: true,
      );
      expect(problems, <String>[
        'pkg/lib/a.g.dart: stale copy for stock generator',
      ]);

      final err = StringBuffer();
      linkGeneratedSources(
        workspace: ws,
        sources: sources,
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        skip: <String>{'//pkg:gen'},
        err: err,
      );
      expect(File('$ws/pkg/lib/a.g.dart').readAsStringSync(), '// my edit\n');
      expect('kept pkg/lib/a.g.dart'.allMatches(err.toString()), hasLength(1));
      expect(state.copies, isEmpty);
      expect(state.copyHashes, isEmpty);
    });

    test('a stale entry that is the same file as a wanted one (case-only rename) is not deleted', () {
      // A case-insensitive file system finds `Foo.g.dart` at `foo.g.dart`. A
      // hard link to the new symlink stands in for that on Linux.
      File('$out/foo.g.dart').writeAsStringSync('// gen foo\n');
      Directory('$ws/pkg/lib').createSync(recursive: true);
      Link('$ws/pkg/lib/Foo.g.dart').createSync('$out/old.g.dart');
      final state = IdeState(
        File('$ws/.dart_tool/rules_dart/state.json'),
        links: <String>['pkg/lib/Foo.g.dart'],
      );
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[gen('pkg/lib/foo.g.dart', 'foo.g.dart')],
        targetOf: (GeneratedSource s) => s.output,
        state: state,
        createLink: (Link link, String target) {
          link.createSync(target, recursive: true);
          Link('$ws/pkg/lib/Foo.g.dart').deleteSync();
          final ProcessResult ln = Process.runSync('ln', <String>[
            '-P',
            link.path,
            '$ws/pkg/lib/Foo.g.dart',
          ]);
          expect(ln.exitCode, 0, reason: '${ln.stderr}');
        },
      );
      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/foo.g.dart', followLinks: false),
        FileSystemEntityType.link,
      );
      expect(
        FileSystemEntity.typeSync('$ws/pkg/lib/Foo.g.dart', followLinks: false),
        FileSystemEntityType.link,
      );
      expect(state.links, <String>['pkg/lib/foo.g.dart']);
    }, skip: Platform.isWindows ? 'uses ln -P' : false);
  });

  group('applyIdeOutputs & dartIde', () {
    test('writes per-package configs, handles --check, and cleans removed links', () {
      final ws = '${tmp.path}/ws';
      final execRoot = '${tmp.path}/ob/execroot/_main';
      Directory('$ws/pkg_a/lib').createSync(recursive: true);
      File('$ws/pkg_a/pubspec.yaml').writeAsStringSync('''
name: pkg_a
environment:
  sdk: ^3.11.0
dev_dependencies:
  test: ^1.33.0
''');
      Directory('$ws/pkg_b/lib').createSync(recursive: true);
      File('$ws/pkg_b/pubspec.yaml').writeAsStringSync('''
name: pkg_b
environment:
  sdk: ^3.12.0
''');

      const bin = 'bazel-out/k8-fastbuild/bin';
      File('$execRoot/$bin/pkg_a/pkg_a.dart_ide_packages.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'name': 'pkg_a', 'root': 'pkg_a', 'languageVersion': '3.11', 'version': ''})}\n'
          '${jsonEncode(<String, Object?>{'name': 'test', 'root': 'external/hub__test', 'languageVersion': '3.11', 'version': '1.33.0'})}\n',
        );
      File('$execRoot/$bin/pkg_a/pkg_a.dart_ide_target.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'label': '//pkg_a:pkg_a',
          'bazelPackage': 'pkg_a',
          'kind': 'dart_library',
          'owned': <Object?>[
            <String, Object?>{
              'name': 'pkg_a',
              'root': 'pkg_a',
              'languageVersion': '3.11',
              'version': '',
            },
          ],
          'packagesFile': '$bin/pkg_a/pkg_a.dart_ide_packages.jsonl',
        }),
      );
      File('$execRoot/$bin/pkg_b/pkg_b.dart_ide_packages.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'name': 'pkg_b', 'root': 'pkg_b', 'languageVersion': '3.12', 'version': ''})}\n',
        );
      File('$execRoot/$bin/pkg_b/pkg_b.dart_ide_target.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'label': '//pkg_b:pkg_b',
          'bazelPackage': 'pkg_b',
          'kind': 'dart_library',
          'owned': <Object?>[
            <String, Object?>{
              'name': 'pkg_b',
              'root': 'pkg_b',
              'languageVersion': '3.12',
              'version': '',
            },
          ],
          'packagesFile': '$bin/pkg_b/pkg_b.dart_ide_packages.jsonl',
        }),
      );
      File('$execRoot/$bin/pkg_b/lib/b.g.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// generated\n');
      File('$execRoot/$bin/pkg_b/pkg_b.dart_ide_generated.json')
          .writeAsStringSync(
            jsonEncode(<String, Object?>{
              'sources': <String, Object?>{'pkg_b/lib/b.g.dart': '//pkg_b:gen'},
            }),
          );

      final outputs = BuildOutputs(
        execRoot,
        <String, Map<String, List<String>>>{
          '//pkg_a:pkg_a': <String, List<String>>{
            idePackagesGroup: <String>[
              '$bin/pkg_a/pkg_a.dart_ide_target.json',
              '$bin/pkg_a/pkg_a.dart_ide_packages.jsonl',
            ],
          },
          '//pkg_b:pkg_b': <String, List<String>>{
            idePackagesGroup: <String>[
              '$bin/pkg_b/pkg_b.dart_ide_target.json',
              '$bin/pkg_b/pkg_b.dart_ide_packages.jsonl',
            ],
            ideGeneratedGroup: <String>[
              '$bin/pkg_b/lib/b.g.dart',
              '$bin/pkg_b/pkg_b.dart_ide_generated.json',
            ],
          },
        },
      );

      final err = StringBuffer();
      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          checkOnly: true,
          cleanAllRoots: true,
          err: err,
        ),
        1,
      );

      expect(
        applyIdeOutputs(workspace: ws, outputs: outputs, cleanAllRoots: true),
        0,
      );
      expect(
        File('$ws/pkg_a/.dart_tool/package_config.json').existsSync(),
        isTrue,
      );
      expect(
        File('$ws/pkg_b/.dart_tool/package_config.json').existsSync(),
        isTrue,
      );
      expect(
        _slashes(Link('$ws/pkg_b/lib/b.g.dart').targetSync()),
        _slashes('$execRoot/$bin/pkg_b/lib/b.g.dart'),
      );
      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          checkOnly: true,
          cleanAllRoots: true,
        ),
        0,
      );
    });

    test('preserves generated links and state for root-level package under cleanAllRoots', () {
      final ws = '${tmp.path}/root_ws';
      final execRoot = '${tmp.path}/root_ob/execroot/_main';
      Directory('$ws/lib').createSync(recursive: true);
      File('$ws/pubspec.yaml').writeAsStringSync('''
name: root_app
environment:
  sdk: ^3.12.0
''');

      const bin = 'bazel-out/k8-fastbuild/bin';
      File('$execRoot/$bin/root_app.dart_ide_packages.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'name': 'root_app', 'root': '', 'languageVersion': '3.12', 'version': ''})}\n',
        );
      File('$execRoot/$bin/root_app.dart_ide_target.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'label': '//:root_app',
          'bazelPackage': '',
          'kind': 'dart_library',
          'owned': <Object?>[
            <String, Object?>{
              'name': 'root_app',
              'root': '',
              'languageVersion': '3.12',
              'version': '',
            },
          ],
          'packagesFile': '$bin/root_app.dart_ide_packages.jsonl',
        }),
      );
      File('$execRoot/$bin/lib/app.g.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// generated root\n');
      File('$execRoot/$bin/root_app.dart_ide_generated.json').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'sources': <String, Object?>{'lib/app.g.dart': '//:gen'},
        }),
      );

      final outputs = BuildOutputs(
        execRoot,
        <String, Map<String, List<String>>>{
          '//:root_app': <String, List<String>>{
            idePackagesGroup: <String>[
              '$bin/root_app.dart_ide_target.json',
              '$bin/root_app.dart_ide_packages.jsonl',
            ],
            ideGeneratedGroup: <String>[
              '$bin/lib/app.g.dart',
              '$bin/root_app.dart_ide_generated.json',
            ],
          },
        },
      );

      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          checkOnly: true,
          cleanAllRoots: true,
          err: StringBuffer(),
        ),
        1,
      );

      expect(
        applyIdeOutputs(workspace: ws, outputs: outputs, cleanAllRoots: true),
        0,
      );
      expect(File('$ws/.dart_tool/package_config.json').existsSync(), isTrue);
      expect(File('$ws/.dart_tool/package_graph.json').existsSync(), isTrue);
      final stateFile = File('$ws/.dart_tool/rules_dart/state.json');
      expect(stateFile.existsSync(), isTrue);
      expect(
        (jsonDecode(stateFile.readAsStringSync())
            as Map<String, Object?>)['links'],
        contains('lib/app.g.dart'),
      );
      expect(
        _slashes(Link('$ws/lib/app.g.dart').targetSync()),
        _slashes('$execRoot/$bin/lib/app.g.dart'),
      );

      final checkErr = StringBuffer();
      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          checkOnly: true,
          cleanAllRoots: true,
          err: checkErr,
        ),
        0,
      );
      expect(checkErr.toString(), isEmpty);
    });

    test(
      'a failed build leaves the //... sweep of roots it did not reach alone',
      () {
        final ws = '${tmp.path}/sweep_ws';
        final execRoot = '${tmp.path}/sweep_ob/execroot/_main';
        Directory(execRoot).createSync(recursive: true);
        File('${tmp.path}/old.g.dart').writeAsStringSync('// old\n');
        Link('$ws/old_pkg/lib/old.g.dart')
            .createSync('${tmp.path}/old.g.dart', recursive: true);
        IdeState(
          File('$ws/old_pkg/.dart_tool/rules_dart/state.json'),
          links: <String>['old_pkg/lib/old.g.dart'],
        ).save();
        final outputs = BuildOutputs(
          execRoot,
          <String, Map<String, List<String>>>{},
        );

        final err = StringBuffer();
        expect(
          applyIdeOutputs(
            workspace: ws,
            outputs: outputs,
            cleanAllRoots: true,
            prune: false,
            err: err,
          ),
          0,
        );
        expect(
          FileSystemEntity.typeSync(
            '$ws/old_pkg/lib/old.g.dart',
            followLinks: false,
          ),
          FileSystemEntityType.link,
        );
        expect(IdeState.load('$ws/old_pkg').links, <String>[
          'old_pkg/lib/old.g.dart',
        ]);
        expect(err.toString(), contains('kept until a build succeeds'));

        // A successful build sweeps it.
        expect(
          applyIdeOutputs(
            workspace: ws,
            outputs: outputs,
            cleanAllRoots: true,
            err: StringBuffer(),
          ),
          0,
        );
        expect(
          FileSystemEntity.typeSync(
            '$ws/old_pkg/lib/old.g.dart',
            followLinks: false,
          ),
          FileSystemEntityType.notFound,
        );
      },
    );

    test('applyIdeOutputs fallback cleanup respects custom toolDir', () {
      const customToolDir = '.dart_tool/rules_flutter';
      final ws = '${tmp.path}/tooldir_fallback_ws';
      final execRoot = '${tmp.path}/tooldir_fallback_ob/execroot/_main';
      Directory(execRoot).createSync(recursive: true);
      final target = File('${tmp.path}/old_unowned.g.dart')
        ..writeAsStringSync('// old\n');
      final linkPath = '$ws/gen/unowned.g.dart';
      Link(linkPath).createSync(target.path, recursive: true);
      IdeState(
        File('$ws/$customToolDir/state.json'),
        links: <String>['gen/unowned.g.dart'],
      ).save();
      final outputs = BuildOutputs(
        execRoot,
        <String, Map<String, List<String>>>{},
      );

      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          toolDir: customToolDir,
          cleanAllRoots: true,
          err: StringBuffer(),
        ),
        0,
      );
      expect(
        FileSystemEntity.typeSync(linkPath, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(IdeState.load(ws, toolDir: customToolDir).links, isEmpty);
    });

    test('applyIdeOutputs non-root cleanup respects custom toolDir', () {
      const customToolDir = '.dart_tool/rules_flutter';
      final ws = '${tmp.path}/tooldir_sub_ws';
      final execRoot = '${tmp.path}/tooldir_sub_ob/execroot/_main';
      Directory(execRoot).createSync(recursive: true);
      final target = File('${tmp.path}/old_sub.g.dart')
        ..writeAsStringSync('// old\n');
      final subLink = '$ws/sub_pkg/lib/old.g.dart';
      Link(subLink).createSync(target.path, recursive: true);
      IdeState(
        File('$ws/sub_pkg/$customToolDir/state.json'),
        links: <String>['sub_pkg/lib/old.g.dart'],
      ).save();

      final otherLink = '$ws/dart_pkg/lib/keep.g.dart';
      Link(otherLink).createSync(target.path, recursive: true);
      IdeState(
        File('$ws/dart_pkg/.dart_tool/rules_dart/state.json'),
        links: <String>['dart_pkg/lib/keep.g.dart'],
      ).save();

      final outputs = BuildOutputs(
        execRoot,
        <String, Map<String, List<String>>>{},
      );

      expect(
        applyIdeOutputs(
          workspace: ws,
          outputs: outputs,
          toolDir: customToolDir,
          cleanAllRoots: true,
          err: StringBuffer(),
        ),
        0,
      );
      expect(
        FileSystemEntity.typeSync(subLink, followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(
        IdeState.load('$ws/sub_pkg', toolDir: customToolDir).links,
        isEmpty,
      );
      expect(
        FileSystemEntity.typeSync(otherLink, followLinks: false),
        FileSystemEntityType.link,
      );
      expect(
        File('$ws/dart_pkg/$customToolDir/state.json').existsSync(),
        isFalse,
      );
    });

    test('BuildOutputs counts an aborted top-level target as failed', () {
      final events = File('${tmp.path}/aborted_events.json')
        ..writeAsStringSync(
          <Map<String, Object?>>[
            <String, Object?>{
              'id': <String, Object?>{'workspace': <String, Object?>{}},
              'workspaceInfo': <String, Object?>{
                'localExecRoot': '${tmp.path}/execroot',
              },
            },
            <String, Object?>{
              'id': <String, Object?>{
                'targetCompleted': <String, Object?>{
                  'label': '//ok:ok',
                  'aspect': '//dart:ide.bzl%dart_ide_files',
                },
              },
              'completed': <String, Object?>{'success': true},
            },
            <String, Object?>{
              'id': <String, Object?>{
                'targetCompleted': <String, Object?>{
                  'label': '//skipped:skipped',
                  'aspect': '//dart:ide.bzl%dart_ide_files',
                },
              },
              'aborted': <String, Object?>{
                'reason': 'SKIPPED',
                'description': 'a dependency failed',
              },
            },
          ].map(jsonEncode).join('\n'),
        );
      expect(BuildOutputs.read(events).failedTargets, <String>[
        '//skipped:skipped',
      ]);
    });

    test('dartIde prints help without invoking Bazel', () async {
      final out = StringBuffer();
      final err = StringBuffer();
      final int code = await dartIde(
        <String>['--help'],
        aspectLabel: '//dart:ide.bzl%dart_ide_files',
        out: out,
        err: err,
      );
      expect(code, 0);
      expect(out.toString(), contains('--target='));
      expect(out.toString(), contains('--bazel-startup-arg='));
      expect(err.toString(), isEmpty);
    });

    test('IdeOptions parses --bazel-startup-arg', () {
      final options = IdeOptions.parse(<String>[
        '--bazel-startup-arg=--output_base=/tmp/ob',
        '--bazel-startup-arg',
        '--max_idle_secs=60',
        '--target=//pkgs/...',
      ]);
      expect(options.bazelStartupArgs, <String>[
        '--output_base=/tmp/ob',
        '--max_idle_secs=60',
      ]);
      expect(options.targets, <String>['//pkgs/...']);
    });

    test('inferOutputBase extracts output base from Bazel execroot paths', () {
      expect(
        inferOutputBase(
          '/data/bazel/ob123/execroot/_main/bazel-out/k8-fastbuild/bin/dart/private/ide/ide_bin',
        ),
        '/data/bazel/ob123',
      );
      expect(
        inferOutputBase(
          r'C:\b\ob456\execroot\_main\bazel-out\x64_windows-fastbuild\bin\ide_bin.exe',
        ),
        r'C:\b\ob456',
      );
      expect(
        inferOutputBase(
          '/data/bazel/ob123/external/rules_dart~~dart~dart_sdk/bin/dart',
        ),
        isNull,
      );
      expect(
        inferOutputBaseFromPaths(<String?>[
          null,
          '/data/bazel/ob123/external/sdk/bin/dart',
          '/data/bazel/ob123/execroot/_main/bazel-out/k8-fastbuild/bin/ide.runfiles',
        ]),
        '/data/bazel/ob123',
      );
    });

    test('dartIde forwards startup args, inferred output_base, and keeps healthy packages on partial failure', () async {
      final ws = '${tmp.path}/proc_ws';
      final execRoot = '${tmp.path}/proc_execroot';
      const bin = 'bazel-out/k8-fastbuild/bin';

      File('$ws/MODULE.bazel').createSync(recursive: true);
      File('$ws/healthy/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: healthy
environment:
  sdk: ^3.5.0
''');
      File('$ws/broken/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: broken
environment:
  sdk: ^3.5.0
''');

      File('$execRoot/$bin/healthy/healthy.dart_ide_packages.jsonl')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${jsonEncode(<String, Object?>{'name': 'healthy', 'root': 'healthy', 'languageVersion': '3.5', 'version': ''})}\n',
        );
      File('$execRoot/$bin/healthy/healthy.dart_ide_target.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode(<String, Object?>{
            'label': '//healthy:healthy',
            'bazelPackage': 'healthy',
            'kind': 'dart_library',
            'packagesFile': '$bin/healthy/healthy.dart_ide_packages.jsonl',
            'owned': <Object?>[
              <String, Object?>{
                'name': 'healthy',
                'root': 'healthy',
                'languageVersion': '3.5',
                'version': '',
              },
            ],
          }),
        );

      final argsLog = File('${tmp.path}/bazel_args.txt');
      final eventsPayload = <Map<String, Object?>>[
        <String, Object?>{
          'id': <String, Object?>{'workspace': <String, Object?>{}},
          'workspaceInfo': <String, Object?>{'localExecRoot': execRoot},
        },
        <String, Object?>{
          'id': <String, Object?>{
            'namedSet': <String, Object?>{'id': 'set_healthy'},
          },
          'namedSetOfFiles': <String, Object?>{
            'files': <Map<String, Object?>>[
              <String, Object?>{
                'uri': Uri.file(
                  '$execRoot/$bin/healthy/healthy.dart_ide_target.json',
                ).toString(),
                'pathPrefix': <String>[bin, 'healthy'],
                'name': 'healthy.dart_ide_target.json',
              },
              <String, Object?>{
                'uri': Uri.file(
                  '$execRoot/$bin/healthy/healthy.dart_ide_packages.jsonl',
                ).toString(),
                'pathPrefix': <String>[bin, 'healthy'],
                'name': 'healthy.dart_ide_packages.jsonl',
              },
            ],
          },
        },
        <String, Object?>{
          'id': <String, Object?>{
            'targetCompleted': <String, Object?>{
              'label': '//healthy:healthy',
              'aspect': '//dart:ide.bzl%dart_ide_files',
            },
          },
          'completed': <String, Object?>{
            'success': true,
            'outputGroup': <Map<String, Object?>>[
              <String, Object?>{
                'name': idePackagesGroup,
                'fileSets': <Map<String, Object?>>[
                  <String, Object?>{'id': 'set_healthy'},
                ],
              },
            ],
          },
        },
        <String, Object?>{
          'id': <String, Object?>{
            'targetCompleted': <String, Object?>{
              'label': '//broken:broken',
              'aspect': '//dart:ide.bzl%dart_ide_files',
            },
          },
          // As Bazel writes a failed target: proto3 leaves `success` out.
          'completed': <String, Object?>{},
        },
      ];
      final eventsSource = File('${tmp.path}/events_source.json')
        ..writeAsStringSync(eventsPayload.map(jsonEncode).join('\n'));

      final fakeBazel = File('${tmp.path}/fake_bazel.sh')
        ..writeAsStringSync('''
#!/usr/bin/env sh
set -eu
: > "${argsLog.path}"
events=""
for a in "\$@"; do
  printf '%s\\n' "\$a" >> "${argsLog.path}"
  case "\$a" in
    --build_event_json_file=*) events="\${a#--build_event_json_file=}" ;;
  esac
done
cp "${eventsSource.path}" "\$events"
exit 1
''');
      Process.runSync('chmod', <String>[
        '+x',
        fakeBazel.path,
      ], environment: const <String, String>{});

      final err = StringBuffer();
      final int code = await dartIde(
        <String>[
          '--bazel=${fakeBazel.path}',
          '--bazel-startup-arg=--max_idle_secs=60',
          '--target=//...',
        ],
        aspectLabel: '//dart:ide.bzl%dart_ide_files',
        environment: <String, String>{'BUILD_WORKSPACE_DIRECTORY': ws},
        executablePath: '/tmp/fake_ob/execroot/_main/bazel-out/k8-fastbuild/bin/dart/private/ide/ide_bin',
        err: err,
      );
      expect(code, 1);
      final List<String> recorded = argsLog.readAsLinesSync();
      expect(recorded.sublist(0, 3), <String>[
        '--output_base=/tmp/fake_ob',
        '--max_idle_secs=60',
        'build',
      ]);
      expect(
        File('$ws/healthy/.dart_tool/package_config.json').existsSync(),
        isTrue,
      );
      expect(err.toString(), contains('//broken:broken'));
      expect(err.toString(), contains('kept until a build succeeds'));

      final argsLogOverride = File('${tmp.path}/bazel_args.txt');
      final int overrideCode = await dartIde(
        <String>[
          '--bazel=${fakeBazel.path}',
          '--bazel-startup-arg=--output_base=/custom/ob',
          '--check',
          '--target=//healthy:healthy',
        ],
        aspectLabel: '//dart:ide.bzl%dart_ide_files',
        environment: <String, String>{'BUILD_WORKSPACE_DIRECTORY': ws},
        executablePath: '/tmp/fake_ob/execroot/_main/bazel-out/k8-fastbuild/bin/dart/private/ide/ide_bin',
        err: StringBuffer(),
      );
      expect(overrideCode, 1);
      expect(argsLogOverride.readAsLinesSync().sublist(0, 2), <String>[
        '--output_base=/custom/ob',
        'build',
      ]);
    }, skip: Platform.isWindows ? 'POSIX shell script test' : false);
  });
}

/// [path] with `/` for every separator: Windows stores a link target with `\`.
String _slashes(String path) => path.replaceAll(r'\', '/');
