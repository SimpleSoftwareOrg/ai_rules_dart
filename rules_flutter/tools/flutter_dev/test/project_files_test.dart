import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:flutter_dev/src/options.dart';
import 'package:flutter_dev/src/project_files.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart'
    show BuildOutputs, GeneratedSource, workspacePath;
import 'package:test/test.dart';

/// [path] as this system writes it: the tool gives `\` on Windows, also where a test joined with `/`.
String _host(String path) =>
    Platform.isWindows ? path.replaceAll('/', r'\') : path;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('project_files_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  final bazelConfig = <String, Object?>{
    'configVersion': 2,
    'packages': <Object?>[
      <String, Object?>{
        'name': 'flutter',
        'rootUri': 'org-dartlang-app:///external/hub__flutter',
        'packageUri': 'lib/',
      },
      <String, Object?>{
        'name': 'counter_lib',
        'rootUri': 'org-dartlang-app:///packages/counter_lib',
        'packageUri': 'lib/',
      },
      <String, Object?>{
        'name': 'counter',
        'rootUri': 'org-dartlang-app:///',
        'packageUri': 'lib/',
      },
      <String, Object?>{
        'name': 'other',
        'rootUri': 'file:///elsewhere/',
        'packageUri': 'lib/',
      },
    ],
  };

  test('roots become file: URIs into the workspace and the output base, and sky_engine is added', () {
    final Map<String, Object?> config = idePackageConfig(
      bazelConfig,
      workspace: '/ws',
      outputBase: '/ob',
      flutterRoot: '/sdk',
    );
    final roots = <String, String>{
      for (final p
          in (config['packages']! as List<Object?>)
              .cast<Map<String, Object?>>())
        p['name']! as String: p['rootUri']! as String,
    };
    expect(roots, <String, String>{
      'flutter': 'file:///ob/external/hub__flutter/',
      'counter_lib': 'file:///ws/packages/counter_lib/',
      'counter': 'file:///ws/',
      'other': 'file:///elsewhere/',
      'sky_engine': 'file:///sdk/bin/cache/pkg/sky_engine/',
    });
    expect(config['generator'], 'flutter_dev');
    // The input is left as it was.
    expect(
      ((bazelConfig['packages']! as List<Object?>).first!
          as Map<String, Object?>)['rootUri'],
      startsWith('org-dartlang-app'),
    );
  });

  test(
    'idePackageConfig overrides rootUri for synthesized external packages only',
    () {
      final Map<String, Object?> withExternal = withPackages(
        bazelConfig,
        <Map<String, Object?>>[
          <String, Object?>{
            'name': 'ext_gen',
            'rootUri': 'org-dartlang-app:///external/ext_mod+/sub/pkg',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'ext_plain',
            'rootUri': 'org-dartlang-app:///external/plain_mod+',
            'packageUri': 'lib/',
          },
        ],
      );
      final Map<String, Object?> config = idePackageConfig(
        withExternal,
        workspace: '/ws',
        outputBase: '/ob',
        flutterRoot: '/sdk',
        packageRoots: <String, String>{
          'ext_gen': '/ws/.dart_tool/flutter_dev/packages/ext_gen',
        },
      );
      final roots = <String, String>{
        for (final p
            in (config['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p['rootUri']! as String,
      };
      expect(
        roots['ext_gen'],
        'file:///ws/.dart_tool/flutter_dev/packages/ext_gen/',
      );
      expect(roots['ext_plain'], 'file:///ob/external/plain_mod+/');
    },
  );

  test('the package graph: the root depends on every other package', () {
    final Map<String, Object?> config = idePackageConfig(
      bazelConfig,
      workspace: '/ws',
      outputBase: '/ob',
      flutterRoot: '/sdk',
    );
    final Map<String, Object?> graph = packageGraph(config, 'counter');
    expect(graph['roots'], <String>['counter']);
    final List<Map<String, Object?>> packages =
        (graph['packages']! as List<Object?>).cast<Map<String, Object?>>();
    expect(packages.first['dependencies'], <String>[
      'counter_lib',
      'flutter',
      'other',
    ]);
    expect(packages.map((Map<String, Object?> p) => p['name']), <String>[
      'counter',
      'counter_lib',
      'flutter',
      'other',
    ]);
  });

  group('dev dependencies', () {
    test('are the keys of dev_dependencies in the pubspec', () {
      expect(
        pubspecDevDependencies('''
name: counter
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
  flutter_lints: ^6.0.0
'''),
        <String>['flutter_lints', 'flutter_test'],
      );
      expect(pubspecDevDependencies('name: counter\n'), isEmpty);
    });

    test("come from the hub of the app's flutter", () {
      expect(pubHubOf(bazelConfig), 'hub');
      expect(
        pubHubOf(<String, Object?>{
          'packages': <Object?>[
            <String, Object?>{
              'name': 'flutter',
              'rootUri': 'org-dartlang-app:///external/a++flutter+deps__flutter/packages/flutter/',
            },
          ],
        }),
        'a++flutter+deps',
      );
      expect(
        pubHubOf(<String, Object?>{'packages': <Object?>[]}),
        isNull,
      );
    });

    test('are added as package config entries, each once, and the graph names them', () {
      final dir = Directory('${tmp.path}/bin')..createSync();
      File('${dir.path}/a.flutter_stock_dev_packages.json').writeAsStringSync(
        '{"packages":[{"name":"flutter_test","root":"external/hub__flutter_test",'
        '"languageVersion":"3.8"}]}',
      );
      File('${dir.path}/b.flutter_stock_dev_packages.json').writeAsStringSync(
        '{"packages":[{"name":"flutter","root":"external/hub__flutter","languageVersion":""},'
        '{"name":"flutter_test","root":"external/hub__flutter_test","languageVersion":"3.8"}]}',
      );
      final outputs = BuildOutputs(
        tmp.path,
        <String, Map<String, List<String>>>{
          '@@hub//:flutter_test': <String, List<String>>{
            devPackagesGroup: <String>[
              'bin/a.flutter_stock_dev_packages.json',
              'bin/b.flutter_stock_dev_packages.json',
            ],
          },
        },
      );
      final List<Map<String, Object?>> entries = devPackageEntries(outputs);
      expect(entries, hasLength(2));
      expect(entries.first, <String, Object?>{
        'name': 'flutter_test',
        'rootUri': 'org-dartlang-app:///external/hub__flutter_test/',
        'packageUri': 'lib/',
        'languageVersion': '3.8',
      });
      final Map<String, Object?> merged = withPackages(bazelConfig, entries);
      final names = <Object?>[
        for (final p in (merged['packages']! as List<Object?>))
          (p! as Map<String, Object?>)['name'],
      ];
      expect(names, <Object?>[
        'flutter',
        'counter_lib',
        'counter',
        'other',
        'flutter_test',
      ]);
      final Map<String, Object?> graph = packageGraph(
        merged,
        'counter',
        devDependencies: <String>['flutter_test', 'absent'],
      );
      final root =
          (graph['packages']! as List<Object?>).first! as Map<String, Object?>;
      expect(root['devDependencies'], <String>['flutter_test']);
      expect(root['dependencies'], isNot(contains('flutter_test')));
    });
  });

  group('pub_packages', () {
    test('reads JSON lines, skips blanks, deduplicates, and preserves deps entries', () {
      expect(pubPackageEntries(null), isEmpty);
      final file = File('${tmp.path}/pub.jsonl')
        ..writeAsStringSync(
          '{"name":"cupertino_icons","root":"external/hub__cupertino_icons","languageVersion":"3.1"}\n'
          '\n'
          '{"name":"counter","root":"","languageVersion":"3.13"}\n'
          '{"name":"cupertino_icons","root":"external/dup__cupertino_icons","languageVersion":"3.2"}\n',
        );
      final List<Map<String, Object?>> entries = pubPackageEntries(file.path);
      expect(entries, <Map<String, Object?>>[
        <String, Object?>{
          'name': 'cupertino_icons',
          'rootUri': 'org-dartlang-app:///external/hub__cupertino_icons/',
          'packageUri': 'lib/',
          'languageVersion': '3.1',
        },
        <String, Object?>{
          'name': 'counter',
          'rootUri': 'org-dartlang-app:///',
          'packageUri': 'lib/',
          'languageVersion': '3.13',
        },
      ]);
      // Duplicate entries within extra itself are dropped, and existing bazelConfig entries win.
      final Map<String, Object?> merged = withPackages(
        bazelConfig,
        <Map<String, Object?>>[
          ...entries,
          <String, Object?>{
            'name': 'extra_only',
            'rootUri': 'org-dartlang-app:///external/hub__extra_only/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'extra_only',
            'rootUri': 'org-dartlang-app:///external/hub__extra_only_dup/',
            'packageUri': 'lib/',
          },
        ],
      );
      final List<Map<String, Object?>> packages =
          (merged['packages']! as List<Object?>).cast<Map<String, Object?>>();
      final List<String> names = packages
          .map((Map<String, Object?> p) => p['name']! as String)
          .toList();
      expect(names, <String>[
        'flutter',
        'counter_lib',
        'counter',
        'other',
        'cupertino_icons',
        'extra_only',
      ]);
      expect(
        packages.firstWhere(
          (Map<String, Object?> p) => p['name'] == 'counter',
        )['rootUri'],
        'org-dartlang-app:///',
      );
      expect(
        packages.firstWhere(
          (Map<String, Object?> p) => p['name'] == 'extra_only',
        )['rootUri'],
        'org-dartlang-app:///external/hub__extra_only/',
      );
    });
  });

  test('writeIfChanged leaves an equal file alone', () {
    final path = '${tmp.path}/a/b.json';
    expect(writeIfChanged(path, 'x'), isTrue);
    final DateTime stamp = File(path).lastModifiedSync();
    expect(writeIfChanged(path, 'x'), isFalse);
    expect(File(path).lastModifiedSync(), stamp);
    expect(writeIfChanged(path, 'y'), isTrue);
  });

  group('generated sources', () {
    late String ws;
    late String out;
    setUp(() {
      ws = '${tmp.path}/ws';
      out = '${tmp.path}/out';
      Directory(ws).createSync();
      for (final name in <String>['a.dart', 'b.dart', 'l10n.dart']) {
        File('$out/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync('// $name');
      }
    });
    GeneratedSource source(String path, String generator, String file) =>
        GeneratedSource(path: path, generator: generator, output: '$out/$file');
    String targetOf(GeneratedSource s) => s.output;

    test(
      'are linked at their workspace paths, and links no longer wanted go',
      () {
        final state = State.load(ws);
        linkGeneratedSources(
          workspace: ws,
          sources: <GeneratedSource>[
            source('lib/a.dart', '//:gen', 'a.dart'),
            source('lib/sub/b.dart', '//:gen', 'b.dart'),
          ],
          targetOf: targetOf,
          skip: const <String>{},
          state: state,
        );
        expect(Link('$ws/lib/a.dart').targetSync(), _host('$out/a.dart'));
        expect(File('$ws/lib/sub/b.dart').readAsStringSync(), '// b.dart');
        expect(state.links, <String>['lib/a.dart', 'lib/sub/b.dart']);
        state.save();

        final again = State.load(ws);
        expect(again.links, <String>['lib/a.dart', 'lib/sub/b.dart']);
        linkGeneratedSources(
          workspace: ws,
          sources: <GeneratedSource>[source('lib/a.dart', '//:gen', 'a.dart')],
          targetOf: targetOf,
          skip: const <String>{},
          state: again,
        );
        expect(
          FileSystemEntity.typeSync('$ws/lib/sub/b.dart', followLinks: false),
          FileSystemEntityType.notFound,
        );
        expect(again.links, <String>['lib/a.dart']);
      },
    );

    test("the stock generator's outputs are not linked, and an earlier link of ours is removed", () {
      final state = State.load(ws);
      final GeneratedSource l10n = source(
        'lib/l10n/x.dart',
        '//:l10n',
        'l10n.dart',
      );
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[l10n],
        targetOf: targetOf,
        skip: const <String>{},
        state: state,
      );
      expect(Link('$ws/lib/l10n/x.dart').existsSync(), isTrue);
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[l10n],
        targetOf: targetOf,
        skip: const <String>{'//:l10n'},
        state: state,
      );
      expect(
        FileSystemEntity.typeSync('$ws/lib/l10n/x.dart', followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(state.links, isEmpty);
    });

    test('a file in the way is replaced only when it has the same bytes', () {
      final state = State.load(ws);
      File('$ws/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// a.dart');
      linkGeneratedSources(
        workspace: ws,
        sources: <GeneratedSource>[source('lib/a.dart', '//:gen', 'a.dart')],
        targetOf: targetOf,
        skip: const <String>{},
        state: state,
      );
      expect(FileSystemEntity.isLinkSync('$ws/lib/a.dart'), isTrue);

      File('$ws/lib/b.dart').writeAsStringSync('hand-written');
      expect(
        () => linkGeneratedSources(
          workspace: ws,
          sources: <GeneratedSource>[source('lib/b.dart', '//:gen', 'b.dart')],
          targetOf: targetOf,
          skip: const <String>{},
          state: state,
        ),
        throwsA(
          isA<UsageException>().having(
            (UsageException e) => e.message,
            'message',
            contains('lib/b.dart'),
          ),
        ),
      );
      expect(File('$ws/lib/b.dart').readAsStringSync(), 'hand-written');
    });
  });

  test('workspace paths of outputs', () {
    expect(
      workspacePath('bazel-out/k8-dbg-ST-1/bin/lib/l10n/x.dart'),
      'lib/l10n/x.dart',
    );
    expect(workspacePath('lib/x.dart'), 'lib/x.dart');
  });

  group('external packages with generated sources', () {
    late String projectDir;
    late String outputBase;
    late String execRoot;
    setUp(() {
      projectDir = '${tmp.path}/project';
      outputBase = '${tmp.path}/ob';
      execRoot = '$outputBase/execroot/_main';
      Directory(projectDir).createSync();
      Directory(execRoot).createSync(recursive: true);
    });

    test('synthesizes repo-root and nested-subdir packages without touching external/', () {
      // Checked-in files in external/ (repo root and nested subdir), plus a plain external pkg.
      File('$outputBase/external/ext_root+/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: ext_root\n');
      File('$outputBase/external/ext_root+/lib/ext_root.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("part 'gen.dart';\n");
      File('$outputBase/external/ext_root+/lib/widgets/button.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('class B {}\n');

      File('$outputBase/external/ext_mod+/sub/pkg/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: ext_sub\n');
      File('$outputBase/external/ext_mod+/sub/pkg/lib/ext_sub.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("import 'src/sub_gen.dart';\n");

      File('$outputBase/external/plain_mod+/lib/plain.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const p = 1;\n');

      // Generated outputs under bazel-out/.
      const top = 'bazel-out/k8-dbg/bin';
      File('$execRoot/$top/external/ext_root+/lib/gen.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync("part of 'ext_root.dart';\n");
      File('$execRoot/$top/external/ext_mod+/sub/pkg/lib/src/sub_gen.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('const int subGen = 1;\n');

      final bazelCfg = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'ext_root',
            'rootUri': 'org-dartlang-app:///external/ext_root+',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'ext_sub',
            'rootUri': 'org-dartlang-app:///external/ext_mod+/sub/pkg',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'plain',
            'rootUri': 'org-dartlang-app:///external/plain_mod+',
            'packageUri': 'lib/',
          },
        ],
      };

      final state = State.load(projectDir);
      final sources = <GeneratedSource>[
        GeneratedSource(
          path: 'external/ext_root+/lib/gen.dart',
          generator: '@@ext_root+//:gen',
          output: '$top/external/ext_root+/lib/gen.dart',
          packageName: 'ext_root',
          packageRoot: 'external/ext_root+',
        ),
        GeneratedSource(
          path: 'external/ext_mod+/sub/pkg/lib/src/sub_gen.dart',
          generator: '@@ext_mod+//sub/pkg:gen',
          output: '$top/external/ext_mod+/sub/pkg/lib/src/sub_gen.dart',
          packageName: 'ext_sub',
          packageRoot: 'external/ext_mod+/sub/pkg',
        ),
      ];

      final Map<String, String> overrides = linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: sources,
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: state,
      );

      expect(overrides.keys, unorderedEquals(<String>['ext_root', 'ext_sub']));
      expect(overrides, isNot(contains('plain')));
      expect(state.packages, <String>['ext_root', 'ext_sub']);

      // Repo-root package has links to checked-in files, untouched subdirs, and generated files.
      final rootPkgDir = '$projectDir/.dart_tool/flutter_dev/packages/ext_root';
      expect(
        Link('$rootPkgDir/pubspec.yaml').targetSync(),
        _host('$outputBase/external/ext_root+/pubspec.yaml'),
      );
      expect(
        Link('$rootPkgDir/lib/ext_root.dart').targetSync(),
        _host('$outputBase/external/ext_root+/lib/ext_root.dart'),
      );
      expect(
        Link('$rootPkgDir/lib/widgets').targetSync(),
        _host('$outputBase/external/ext_root+/lib/widgets'),
      );
      expect(
        Link('$rootPkgDir/lib/gen.dart').targetSync(),
        _host('$execRoot/$top/external/ext_root+/lib/gen.dart'),
      );
      expect(
        FileSystemEntity.typeSync(
          '$outputBase/external/ext_root+/lib/gen.dart',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
        reason: 'must never write inside outputBase/external/',
      );

      // Nested-subdir package creates intermediate directories even when absent in sourceDir.
      final subPkgDir = '$projectDir/.dart_tool/flutter_dev/packages/ext_sub';
      expect(
        Link('$subPkgDir/lib/ext_sub.dart').targetSync(),
        _host('$outputBase/external/ext_mod+/sub/pkg/lib/ext_sub.dart'),
      );
      expect(
        Link('$subPkgDir/lib/src/sub_gen.dart').targetSync(),
        _host('$execRoot/$top/external/ext_mod+/sub/pkg/lib/src/sub_gen.dart'),
      );
      expect(
        FileSystemEntity.typeSync(
          '$outputBase/external/ext_mod+/sub/pkg/lib/src',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );

      // linkGeneratedSources ignores external sources so nothing is written under workspace/external.
      linkGeneratedSources(
        workspace: projectDir,
        sources: sources,
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        skip: const <String>{},
        state: state,
      );
      expect(Directory('$projectDir/external').existsSync(), isFalse);
    });

    test('updates links when generated files move into subdirs or disappear, and cleans reverted packages', () {
      const top = 'bazel-out/k8-dbg/bin';
      File('$outputBase/external/ext+/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// a');
      File('$outputBase/external/ext+/lib/sub/b.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// b');
      File('$execRoot/$top/external/ext+/lib/gen1.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// gen1');
      File('$execRoot/$top/external/ext+/lib/sub/gen2.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// gen2');

      final bazelCfg = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'ext',
            'rootUri': 'org-dartlang-app:///external/ext+',
            'packageUri': 'lib/',
          },
        ],
      };

      // Run 1: only lib/gen1.dart is generated, so lib/sub is a directory symlink.
      final state = State.load(projectDir);
      final gen1 = GeneratedSource(
        path: 'external/ext+/lib/gen1.dart',
        generator: '@@ext+//:gen1',
        output: '$top/external/ext+/lib/gen1.dart',
        packageName: 'ext',
        packageRoot: 'external/ext+',
      );
      final gen2 = GeneratedSource(
        path: 'external/ext+/lib/sub/gen2.dart',
        generator: '@@ext+//:gen2',
        output: '$top/external/ext+/lib/sub/gen2.dart',
        packageName: 'ext',
        packageRoot: 'external/ext+',
      );

      linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: <GeneratedSource>[gen1],
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: state,
      );
      final pkgDir = '$projectDir/.dart_tool/flutter_dev/packages/ext';
      expect(
        FileSystemEntity.typeSync('$pkgDir/lib/sub', followLinks: false),
        FileSystemEntityType.link,
      );
      final DateTime gen1Stamp = File('$pkgDir/lib/a.dart').statSync().modified;

      // Run 2: lib/sub/gen2.dart is added; lib/sub symlink is replaced by a real dir without writing into external/.
      linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: <GeneratedSource>[gen1, gen2],
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: state,
      );
      expect(
        FileSystemEntity.typeSync('$pkgDir/lib/sub', followLinks: false),
        FileSystemEntityType.directory,
      );
      expect(
        Link('$pkgDir/lib/sub/b.dart').targetSync(),
        _host('$outputBase/external/ext+/lib/sub/b.dart'),
      );
      expect(
        Link('$pkgDir/lib/sub/gen2.dart').targetSync(),
        _host('$execRoot/$top/external/ext+/lib/sub/gen2.dart'),
      );
      expect(
        File('$pkgDir/lib/a.dart').statSync().modified,
        gen1Stamp,
        reason: 'unchanged links stay untouched',
      );
      expect(
        FileSystemEntity.typeSync(
          '$outputBase/external/ext+/lib/sub/gen2.dart',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );

      // Run 3: gen2 disappears; lib/sub reverts to a directory symlink and checked-in b.dart remains in sourceDir.
      linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: <GeneratedSource>[gen1],
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: state,
      );
      expect(
        FileSystemEntity.typeSync('$pkgDir/lib/sub', followLinks: false),
        FileSystemEntityType.link,
      );
      expect(
        File('$outputBase/external/ext+/lib/sub/b.dart').readAsStringSync(),
        '// b',
      );

      // Run 4: package reverts to non-generated; synthesized dir is deleted.
      state.save();
      final reloaded = State.load(projectDir);
      expect(reloaded.packages, <String>['ext']);
      final Map<String, String> afterRevert = linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: const <GeneratedSource>[],
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: reloaded,
      );
      expect(afterRevert, isEmpty);
      expect(reloaded.packages, isEmpty);
      expect(
        FileSystemEntity.typeSync(pkgDir, followLinks: false),
        FileSystemEntityType.notFound,
      );
    });

    test('handles colliding filenames in sourceDir, stale files in pkgDir, and 100%-generated packages', () {
      const top = 'bazel-out/k8-dbg/bin';
      // Stale file at colliding relative path in external/ (e.g. local_path_override leftover).
      File('$outputBase/external/ext+/lib/gen.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// stale local file');
      File('$execRoot/$top/external/ext+/lib/gen.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// bazel generated');

      // Stale regular file & directory already inside pkgDir from manual tampering.
      final pkgDir = '$projectDir/.dart_tool/flutter_dev/packages/ext';
      File('$pkgDir/lib/gen.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// stale in pkgDir');
      File('$pkgDir/stale_dir/old.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// old');

      // Also a 100%-generated package whose sourceDir does not even exist on disk.
      File('$execRoot/$top/external/gen_only+/lib/only.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// only generated');

      final bazelCfg = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'ext',
            'rootUri': 'org-dartlang-app:///external/ext+',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'gen_only',
            'rootUri': 'org-dartlang-app:///external/gen_only+',
            'packageUri': 'lib/',
          },
        ],
      };

      final state = State.load(projectDir);
      // Omit packageName/packageRoot on gen_only to also exercise bazelConfig fallback resolution.
      final sources = <GeneratedSource>[
        GeneratedSource(
          path: 'external/ext+/lib/gen.dart',
          generator: '@@ext+//:gen',
          output: '$top/external/ext+/lib/gen.dart',
          packageName: 'ext',
          packageRoot: 'external/ext+',
        ),
        GeneratedSource(
          path: 'external/gen_only+/lib/only.dart',
          generator: '@@gen_only+//:gen',
          output: '$top/external/gen_only+/lib/only.dart',
        ),
      ];

      final Map<String, String> overrides = linkExternalPackages(
        projectDir: projectDir,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        sources: sources,
        targetOf: (GeneratedSource s) => '$execRoot/${s.output}',
        state: state,
      );

      expect(overrides.keys, unorderedEquals(<String>['ext', 'gen_only']));
      expect(
        Link('$pkgDir/lib/gen.dart').targetSync(),
        _host('$execRoot/$top/external/ext+/lib/gen.dart'),
      );
      expect(
        File('$pkgDir/lib/gen.dart').readAsStringSync(),
        '// bazel generated',
      );
      expect(
        File('$outputBase/external/ext+/lib/gen.dart').readAsStringSync(),
        '// stale local file',
        reason: 'sourceDir file is untouched',
      );
      expect(
        FileSystemEntity.typeSync('$pkgDir/stale_dir', followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(
        Link(
          '$projectDir/.dart_tool/flutter_dev/packages/gen_only/lib/only.dart',
        ).targetSync(),
        _host('$execRoot/$top/external/gen_only+/lib/only.dart'),
      );
    });
  });

  group('hub path: packages', () {
    late String workspace;
    late String outputBase;
    setUp(() {
      final String realTmp = tmp.resolveSymbolicLinksSync();
      workspace = '$realTmp/ws';
      outputBase = '$realTmp/ob';
      Directory(workspace).createSync();
      Directory(outputBase).createSync();
    });

    void mirrorFile(String spokeDir, String sourceDir, String rel) {
      final src = File('$sourceDir/$rel')
        ..createSync(recursive: true)
        ..writeAsStringSync('// $rel\n');
      Link('$spokeDir/$rel').createSync(src.path, recursive: true);
    }

    test('maps unpatched in-workspace, nested, and SCC path packages to source tree', () {
      final pkgA = '$workspace/packages/pkg_a';
      final pkgNested = '$workspace/packages/group/nested_pkg';
      final pkgCycle = '$workspace/packages/cycle_a';

      final spokeA = '$outputBase/external/deps__pkg_a';
      final spokeNested = '$outputBase/external/deps__nested_pkg';
      final spokeCycle =
          '$outputBase/external/deps__scc__cycle_a__cycle_b/cycle_a';

      for (final (String spoke, String src) in <(String, String)>[
        (spokeA, pkgA),
        (spokeNested, pkgNested),
        (spokeCycle, pkgCycle),
      ]) {
        File('$spoke/BUILD.bazel')
          ..createSync(recursive: true)
          ..writeAsStringSync('# bazel\n');
        mirrorFile(spoke, src, 'pubspec.yaml');
        mirrorFile(spoke, src, 'lib/entry.dart');
      }
      // File added in source tree after Bazel fetched the spoke: still valid.
      File('$pkgA/lib/new_file.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// added\n');
      // Nested BUILD.bazel in source tree (skipped by mirror) does not break match.
      File('$pkgA/BUILD.bazel').writeAsStringSync('# user build\n');

      final bazelCfg = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'pkg_a',
            'rootUri': 'org-dartlang-app:///external/deps__pkg_a/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'nested_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__nested_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'cycle_a',
            'rootUri': 'org-dartlang-app:///external/deps__scc__cycle_a__cycle_b/cycle_a/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'hosted_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__hosted_pkg/',
            'packageUri': 'lib/',
          },
        ],
      };
      File('$outputBase/external/deps__hosted_pkg/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: hosted_pkg\n');

      // Explicit pathPackages map from dev_files aspect.
      final Map<String, String> roots = resolvePathPackageRoots(
        workspace: workspace,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        pathPackages: const <String, String>{
          'pkg_a': 'packages/pkg_a',
          'nested_pkg': 'packages/group/nested_pkg',
          'cycle_a': 'packages/cycle_a',
        },
      );
      expect(roots, <String, String>{
        'pkg_a': _host(pkgA),
        'nested_pkg': _host(pkgNested),
        'cycle_a': _host(pkgCycle),
      });

      // Fallback without pathPackages still resolves hub spokes via pubspec.yaml symlink.
      final Map<String, String> fallbackRoots = resolvePathPackageRoots(
        workspace: workspace,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
      );
      expect(fallbackRoots, roots);

      final Map<String, Object?> stock = idePackageConfig(
        bazelCfg,
        workspace: workspace,
        outputBase: outputBase,
        flutterRoot: '/sdk',
        packageRoots: roots,
      );
      final stockByName = <String, String>{
        for (final p
            in (stock['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p['rootUri']! as String,
      };
      expect(stockByName['pkg_a'], Uri.directory(pkgA).toString());
      expect(stockByName['nested_pkg'], Uri.directory(pkgNested).toString());
      expect(stockByName['cycle_a'], Uri.directory(pkgCycle).toString());
      expect(
        stockByName['hosted_pkg'],
        Uri.directory('$outputBase/external/deps__hosted_pkg').toString(),
      );
    });

    test('keeps spoke root for out-of-workspace, patched, generated, and excluded spokes', () {
      final outside = '${Directory(workspace).parent.path}/outside_pkg';
      final spokeOutside = '$outputBase/external/deps__outside_pkg';
      File('$spokeOutside/BUILD.bazel')
        ..createSync(recursive: true)
        ..writeAsStringSync('# bazel\n');
      mirrorFile(spokeOutside, outside, 'pubspec.yaml');
      mirrorFile(spokeOutside, outside, 'lib/outside.dart');

      // Symlink under workspace pointing outside workspace must also keep spoke root.
      Directory('$workspace/packages').createSync(recursive: true);
      Link('$workspace/packages/escaped_pkg').createSync(outside);
      final spokeEscaped = '$outputBase/external/deps__escaped_pkg';
      File('$spokeEscaped/BUILD.bazel')
        ..createSync(recursive: true)
        ..writeAsStringSync('# bazel\n');
      mirrorFile(spokeEscaped, outside, 'pubspec.yaml');

      // Spoke holding a patched/extra non-Bazel regular file keeps spoke root.
      final patchedSrc = '$workspace/packages/patched_pkg';
      final spokePatched = '$outputBase/external/deps__patched_pkg';
      File('$spokePatched/BUILD.bazel')
        ..createSync(recursive: true)
        ..writeAsStringSync('# bazel\n');
      mirrorFile(spokePatched, patchedSrc, 'pubspec.yaml');
      File('$spokePatched/lib/patched.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// patched in spoke\n');

      // Spoke whose symlink points elsewhere than the source tree keeps spoke root.
      final overlaidSrc = '$workspace/packages/overlaid_pkg';
      final spokeOverlaid = '$outputBase/external/deps__overlaid_pkg';
      File('$spokeOverlaid/BUILD.bazel')
        ..createSync(recursive: true)
        ..writeAsStringSync('# bazel\n');
      mirrorFile(spokeOverlaid, overlaidSrc, 'pubspec.yaml');
      final altTarget = File('${Directory(workspace).parent.path}/alt.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// alt\n');
      File('$overlaidSrc/lib/a.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// orig\n');
      Link('$spokeOverlaid/lib/a.dart')
          .createSync(altTarget.path, recursive: true);

      // Excluded (e.g. #950 generated Dart sources) keeps synthesized root.
      final genSrc = '$workspace/packages/gen_pkg';
      final spokeGen = '$outputBase/external/deps__gen_pkg';
      File('$spokeGen/BUILD.bazel')
        ..createSync(recursive: true)
        ..writeAsStringSync('# bazel\n');
      mirrorFile(spokeGen, genSrc, 'pubspec.yaml');

      // Non-hub Bazel module inside workspace is never remapped.
      final extModDir = '$workspace/.ext_gen_pkg';
      File('$extModDir/pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('name: ext_mod\n');
      Link('$outputBase/external/ext_mod+').createSync(extModDir);

      final bazelCfg = <String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'outside_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__outside_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'escaped_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__escaped_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'patched_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__patched_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'overlaid_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__overlaid_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'gen_pkg',
            'rootUri': 'org-dartlang-app:///external/deps__gen_pkg/',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'ext_mod',
            'rootUri': 'org-dartlang-app:///external/ext_mod+/',
            'packageUri': 'lib/',
          },
        ],
      };

      final Map<String, String> roots = resolvePathPackageRoots(
        workspace: workspace,
        outputBase: outputBase,
        bazelConfig: bazelCfg,
        pathPackages: const <String, String>{
          'outside_pkg': '../outside_pkg',
          'escaped_pkg': 'packages/escaped_pkg',
          'patched_pkg': 'packages/patched_pkg',
          'overlaid_pkg': 'packages/overlaid_pkg',
          'gen_pkg': 'packages/gen_pkg',
        },
        excluded: const <String>{'gen_pkg'},
      );
      expect(roots, isEmpty);
    });
  });
}
