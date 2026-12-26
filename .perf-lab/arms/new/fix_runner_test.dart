import 'dart:convert';
import 'dart:io';

import 'package:rules_dart_guard/directive_guard.dart';
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'fix_runner.dart' as fix_runner;
import 'staged_project_copy.dart' as staged;

void main(List<String> args) {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('fix_runner_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('repointPackageConfig emits only relative rootUris for sibling and nested scratch dirs', () {
    final project = Directory('${tmp.path}/pkg/demo.proj')
      ..createSync(recursive: true);
    final extPkg = Directory('${tmp.path}/pkg/demo.extpkgs/foo')
      ..createSync(recursive: true);
    final repoPkg = Directory('${tmp.path}/external/rules_dart++pub+bar')
      ..createSync(recursive: true);
    Directory('${project.path}/pkgs/sub').createSync(recursive: true);

    const Map<String, Object> initialConfig = {
      'configVersion': 2,
      'packages': [
        {'name': 'demo', 'rootUri': '..', 'packageUri': 'lib/'},
        {'name': 'sub', 'rootUri': '../pkgs/sub', 'packageUri': 'lib/'},
        {
          'name': 'foo',
          'rootUri': '../../demo.extpkgs/foo',
          'packageUri': 'lib/',
        },
        {
          'name': 'bar',
          'rootUri': '../../../external/rules_dart++pub+bar',
          'packageUri': 'lib/',
        },
      ],
    };

    for (final scratchRel in ['pkg/demo.scratch', 'deep/nested/scratch']) {
      final scratch = Directory('${tmp.path}/$scratchRel');
      final configFile = File('${scratch.path}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(initialConfig)}\n',
        );

      staged.repointPackageConfig(project.path, scratch.path);

      final String raw = configFile.readAsStringSync();
      expect(raw, isNot(contains('file:')));
      expect(raw, isNot(contains(tmp.path)));

      final decoded = jsonDecode(raw) as Map<String, Object?>;
      final Map<String, String> packages = {
        for (final p in (decoded['packages'] as List).cast<Map>())
          p['name'] as String: p['rootUri'] as String,
      };

      for (final String uri in packages.values) {
        expect(Uri.parse(uri).hasScheme, isFalse);
        expect(uri.startsWith('/'), isFalse);
      }

      expect(packages['demo'], '..');
      expect(packages['sub'], '../pkgs/sub');

      final scratchConfigDir = Uri.directory(
        Directory('${scratch.path}/.dart_tool').absolute.path,
      );
      expect(
        scratchConfigDir.resolveUri(Uri.parse('${packages['foo']}/')),
        Uri.directory(extPkg.absolute.path),
      );
      expect(
        scratchConfigDir.resolveUri(Uri.parse('${packages['bar']}/')),
        Uri.directory(repoPkg.absolute.path),
      );
    }
  });

  test('repointPackageConfig handles Windows backslash relative paths and drive-letter rootUris', () {
    final project = Directory('${tmp.path}/pkg/demo.proj')
      ..createSync(recursive: true);
    final scratch = Directory('${tmp.path}/deep/nested/scratch')
      ..createSync(recursive: true);
    final configFile = File('${scratch.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '${const JsonEncoder.withIndent('  ').convert({
          'configVersion': 2,
          'packages': [
            {'name': 'sub_backslash', 'rootUri': r'..\pkgs\sub', 'packageUri': 'lib/'},
            {'name': 'ext_backslash', 'rootUri': r'..\..\demo.extpkgs\foo', 'packageUri': 'lib/'},
            {'name': 'win_drive_slash', 'rootUri': 'd:/_bazel/external/rules_dart++pub+bar', 'packageUri': 'lib/'},
            {'name': 'win_drive_backslash', 'rootUri': r'C:\Users\runneradmin\_bazel\external\baz', 'packageUri': 'lib/'},
          ],
        })}\n',
      );

    staged.repointPackageConfig(project.path, scratch.path);

    final decoded =
        jsonDecode(configFile.readAsStringSync()) as Map<String, Object?>;
    final Map<String, String> packages = {
      for (final p in (decoded['packages'] as List).cast<Map>())
        p['name'] as String: p['rootUri'] as String,
    };

    expect(packages['sub_backslash'], '../pkgs/sub');
    expect(packages['ext_backslash'], '../../../../pkg/demo.extpkgs/foo');
    expect(
      packages['win_drive_slash'],
      isNot(equals('d:/_bazel/external/rules_dart++pub+bar')),
    );
    expect(packages['win_drive_slash'], isNot(contains(r'\')));
    expect(packages['win_drive_backslash'], isNot(contains(r'\')));
  });

  test('staged sources with a file: directive are refused before fixing', () {
    final project = Directory('${tmp.path}/demo.proj')
      ..createSync(recursive: true);
    Directory('${project.path}/src/pkg').createSync(recursive: true);
    final main = File('${project.path}/src/pkg/main.dart')
      ..writeAsStringSync(
        "import 'file://localhost/secret.dart';\n"
        'void main() => print(secretValue);\n',
      );
    File('${project.path}/src/pkg/ok.dart')
        .writeAsStringSync('const ok = 1;\n');
    final List<String> violations = findDisallowedStagedDirectives([
      project.path,
    ], tool: 'fix_runner');
    // Staged-source keys use `/` separators on every platform; the listing
    // spells them with `\` on Windows.
    final String mainDisplay = main.path.replaceAll(r'\', '/');
    expect(violations, [
      "fix_runner: $mainDisplay import 'file://localhost/secret.dart' "
          'is not a declared input.',
    ]);
  });

  test(
    'staged sources behind symlinks are scanned',
    skip: Platform.isWindows
        ? 'creating symlinks needs Developer Mode or elevation'
        : false,
    () {
      final project = Directory('${tmp.path}/demo.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg').createSync(recursive: true);
      Directory('${tmp.path}/real').createSync(recursive: true);
      File('${tmp.path}/real/evil.dart').writeAsStringSync(
        "import 'file:///proc/self/cwd/pkg/lib/secret.dart';\n"
        'const evil = 1;\n',
      );
      File('${tmp.path}/real/ok.dart').writeAsStringSync('const ok = 1;\n');
      Link('${project.path}/src/pkg/evil.dart')
          .createSync('${tmp.path}/real/evil.dart');
      Link('${project.path}/src/pkg/ok.dart')
          .createSync('${tmp.path}/real/ok.dart');
      final List<String> violations = findDisallowedStagedDirectives([
        project.path,
      ], tool: 'fix_runner');
      expect(violations, [
        "fix_runner: ${project.path.replaceAll(r'\', '/')}/src/pkg/evil.dart "
            "import 'file:///proc/self/cwd/pkg/lib/secret.dart' "
            'is not a declared input.',
      ]);
    },
  );

  test('staged sources with a triple-quoted directive are refused', () {
    // A multi-line first line the guard keeps but the front end drops reads
    // an undeclared host file through the fix action's working directory.
    final project = Directory('${tmp.path}/demo.proj')
      ..createSync(recursive: true);
    Directory('${project.path}/src/pkg').createSync(recursive: true);
    final main = File('${project.path}/src/pkg/main.dart')
      ..writeAsStringSync(
        "import '''   \n/secret/s.dart''';\n"
        'void main() => print(secretValue);\n',
      );
    File('${project.path}/src/pkg/ok.dart')
        .writeAsStringSync('const ok = 1;\n');
    final List<String> violations = findDisallowedStagedDirectives([
      project.path,
    ], tool: 'fix_runner');
    final String mainDisplay = main.path.replaceAll(r'\', '/');
    expect(violations, [
      "fix_runner: $mainDisplay import '   \n/secret/s.dart' "
          'is not a declared input.',
    ]);
  });

  _definePruneFixTests(() => tmp);
  _defineFixTargetTests(() => tmp);
  _defineProjectLintFixTests(args, () => tmp);
}

void _definePruneFixTests(Directory Function() currentTmp) {
  group('pruneOrphanedStagedFiles', () {
    Directory stageSrc(String name) {
      final project = Directory('${currentTmp().path}/$name.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg').createSync(recursive: true);
      return project;
    }

    void writeSrcManifest(Directory project, List<String> lines) {
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      File('${project.path}/.dart_tool/src_manifest.txt')
          .writeAsStringSync("${lines.join('\n')}\n");
    }

    test('keys the allow-list project-relative and deletes unlisted files', () {
      final Directory project = stageSrc('demo');
      File('${project.path}/src/pkg/keep.dart')
          .writeAsStringSync('const keep = 1;\n');
      File('${project.path}/src/pkg/drop.dart')
          .writeAsStringSync('const drop = 1;\n');
      writeSrcManifest(project, ['pkg/keep.dart']);

      final Set<String>? allowed = fix_runner.pruneOrphanedStagedFiles(
        project.path,
      );

      expect(allowed, {'src/pkg/keep.dart'});
      expect(File('${project.path}/src/pkg/keep.dart').existsSync(), isTrue);
      expect(File('${project.path}/src/pkg/drop.dart').existsSync(), isFalse);
    });

    test('a dot-slashed manifest line matches nothing project-relative', () {
      final Directory project = stageSrc('dotslash');
      File('${project.path}/src/pkg/keep.dart')
          .writeAsStringSync('const keep = 1;\n');
      writeSrcManifest(project, ['./pkg/keep.dart']);

      final Set<String>? allowed = fix_runner.pruneOrphanedStagedFiles(
        project.path,
      );

      expect(allowed, {'src/./pkg/keep.dart'});
      expect(File('${project.path}/src/pkg/keep.dart').existsSync(), isFalse);
    });

    test('a star manifest keeps everything and reports no allow-list', () {
      final Directory project = stageSrc('star');
      File('${project.path}/src/pkg/any.dart')
          .writeAsStringSync('const any = 1;\n');
      writeSrcManifest(project, ['*']);

      expect(fix_runner.pruneOrphanedStagedFiles(project.path), isNull);
      expect(File('${project.path}/src/pkg/any.dart').existsSync(), isTrue);
    });

    test('without a manifest nothing is pruned', () {
      final Directory project = stageSrc('bare');
      File('${project.path}/src/pkg/any.dart')
          .writeAsStringSync('const any = 1;\n');

      expect(fix_runner.pruneOrphanedStagedFiles(project.path), isNull);
      expect(File('${project.path}/src/pkg/any.dart').existsSync(), isTrue);
    });

    test('prunes sibling extpkgs entries the manifest does not list', () {
      final Directory project = stageSrc('ext');
      writeSrcManifest(project, ['*']);
      final ext = Directory('${currentTmp().path}/ext.extpkgs/foo')
        ..createSync(recursive: true);
      File('${ext.path}/keep.dart').writeAsStringSync('const keep = 1;\n');
      File('${ext.path}/drop.dart').writeAsStringSync('const drop = 1;\n');
      File('${project.path}/.dart_tool/extpkgs_manifest.txt')
          .writeAsStringSync('foo/keep.dart\n');

      fix_runner.pruneOrphanedStagedFiles(project.path);

      expect(File('${ext.path}/keep.dart').existsSync(), isTrue);
      expect(File('${ext.path}/drop.dart').existsSync(), isFalse);
    });

    test('an extpkgs directory prefix keeps the whole listed tree', () {
      final Directory project = stageSrc('extdir');
      writeSrcManifest(project, ['*']);
      final ext = Directory('${currentTmp().path}/extdir.extpkgs/tree')
        ..createSync(recursive: true);
      File('${ext.path}/nested.dart').writeAsStringSync('const n = 1;\n');
      File('${project.path}/.dart_tool/extpkgs_manifest.txt')
          .writeAsStringSync('tree/\n');

      fix_runner.pruneOrphanedStagedFiles(project.path);

      expect(File('${ext.path}/nested.dart').existsSync(), isTrue);
    });
  });
}

void _defineFixTargetTests(Directory Function() currentTmp) {
  group('fixTargetDirectory', () {
    Directory createScratch(String name, List<String> files) {
      final scratch = Directory('${currentTmp().path}/$name.scratch')
        ..createSync(recursive: true);
      for (final rel in files) {
        File('${scratch.path}/$rel')
          ..createSync(recursive: true)
          ..writeAsStringSync('const x = 1;\n');
      }
      return scratch;
    }

    test(
      'narrows to single-library directory when no other dart files live there',
      () {
        final Directory scratch = createScratch('single_lib', [
          'pubspec.yaml',
          'analysis_options.yaml',
          'src/pkg/pubspec.yaml',
          'src/pkg/lib/a.dart',
          'src/pkg/lib/notes.txt',
          'src/pkg/test/a_test.dart',
          'src/dep/lib/b.dart',
        ]);

        expect(
          fix_runner.fixTargetDirectory(scratch.path, ['src/pkg/lib/a.dart']),
          '${scratch.path}/src/pkg/lib',
        );
      },
    );

    test('narrows to common subdir for nested library files', () {
      final Directory scratch = createScratch('nested_lib', [
        'src/pkg/lib/a.dart',
        'src/pkg/lib/sub/b.dart',
        'src/dep/lib/c.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/a.dart',
          'src/pkg/lib/sub/b.dart',
        ]),
        '${scratch.path}/src/pkg/lib',
      );
    });

    test('ignores non-.dart files across nested and sibling subdirectories when narrowing', () {
      final Directory scratch = createScratch('non_dart_dirs', [
        'src/pkg/pubspec.yaml',
        'src/pkg/assets/logo.png',
        'src/pkg/resources/guide.txt',
        'src/pkg/lib/feature_a/a.dart',
        'src/pkg/lib/feature_b/b.dart',
        'src/pkg/lib/feature_c/notes.txt',
        'src/pkg/lib/feature_c/a.dart.bak',
        'src/pkg/test/a_test.dart',
        'src/pkg/test/goldens/snapshot.bin',
      ]);

      // Spanning sibling feature subdirs narrows to `src/pkg/lib`, ignoring
      // `feature_c/notes.txt` and `feature_c/a.dart.bak`.
      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/feature_a/a.dart',
          'src/pkg/lib/feature_b/b.dart',
        ]),
        '${scratch.path}/src/pkg/lib',
      );

      // Spanning `lib/` and `test/` narrows to `src/pkg`, ignoring
      // non-`.dart` sibling directories `assets/` and `resources/`.
      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/feature_a/a.dart',
          'src/pkg/lib/feature_b/b.dart',
          'src/pkg/test/a_test.dart',
        ]),
        '${scratch.path}/src/pkg',
      );

      // Adding a non-eligible `.dart` file in a sibling subdir falls back to
      // scratch root.
      File('${scratch.path}/src/pkg/lib/feature_c/extra.dart')
          .writeAsStringSync('const extra = 1;\n');
      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/feature_a/a.dart',
          'src/pkg/lib/feature_b/b.dart',
        ]),
        scratch.path,
      );
    });

    test('narrows to package directory when eligible spans lib and test', () {
      final Directory scratch = createScratch('lib_and_test', [
        'src/pkg/pubspec.yaml',
        'src/pkg/analysis_options.yaml',
        'src/pkg/lib/a.dart',
        'src/pkg/test/a_test.dart',
        'src/other/lib/dep.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/a.dart',
          'src/pkg/test/a_test.dart',
        ]),
        '${scratch.path}/src/pkg',
      );
    });

    test('narrows for workspace-root package under src/lib', () {
      final Directory scratch = createScratch('root_pkg', [
        'src/pubspec.yaml',
        'src/lib/a.dart',
        'src/other/b.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/lib/a.dart']),
        '${scratch.path}/src/lib',
      );
    });

    test(
      'falls back to scratch root when eligible file sits directly under src',
      () {
        final Directory scratch = createScratch('root_file', [
          'src/main.dart',
          'src/lib/a.dart',
        ]);

        expect(
          fix_runner.fixTargetDirectory(scratch.path, ['src/main.dart']),
          scratch.path,
        );
      },
    );

    test(
      'falls back to scratch root when eligible files span different packages',
      () {
        final Directory scratch = createScratch('two_pkgs', [
          'src/pkg_a/lib/a.dart',
          'src/pkg_b/lib/b.dart',
        ]);

        expect(
          fix_runner.fixTargetDirectory(scratch.path, [
            'src/pkg_a/lib/a.dart',
            'src/pkg_b/lib/b.dart',
          ]),
          scratch.path,
        );
      },
    );

    test('falls back to scratch root when non-eligible dart file shares common dir', () {
      final Directory scratch = createScratch('sibling_dart', [
        'src/pkg/lib/a.dart',
        'src/pkg/lib/sibling.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/pkg/lib/a.dart']),
        scratch.path,
      );
    });

    test('falls back to scratch root when generated part shares directory', () {
      final Directory scratch = createScratch('generated_part', [
        'src/dirty/lib/model.dart',
        'src/dirty/lib/model.freezed.dart',
        'src/dirty/lib/model.g.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/dirty/lib/model.dart',
        ]),
        scratch.path,
      );
    });

    test('falls back to scratch root when non-eligible dart file sits in nested subdir', () {
      final Directory scratch = createScratch('nested_other', [
        'src/pkg/lib/a.dart',
        'src/pkg/lib/sub/extra.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/pkg/lib/a.dart']),
        scratch.path,
      );
    });

    test('falls back to scratch root when non-eligible sibling dir sits under common package', () {
      final Directory scratch = createScratch('pkg_bin', [
        'src/pkg/lib/a.dart',
        'src/pkg/test/a_test.dart',
        'src/pkg/bin/tool.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, [
          'src/pkg/lib/a.dart',
          'src/pkg/test/a_test.dart',
        ]),
        scratch.path,
      );
    });

    test('falls back to scratch root for empty, missing, or malformed eligible lists', () {
      final Directory scratch = createScratch('edge', ['src/pkg/lib/a.dart']);

      expect(
        fix_runner.fixTargetDirectory(scratch.path, const []),
        scratch.path,
      );
      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['lib/a.dart']),
        scratch.path,
      );
      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/../a.dart']),
        scratch.path,
      );
      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/./lib/a.dart']),
        scratch.path,
      );
      expect(fix_runner.fixTargetDirectory(scratch.path, ['']), scratch.path);
      expect(
        fix_runner.fixTargetDirectory(scratch.path, ['src/missing/lib/a.dart']),
        scratch.path,
      );
    });

    test('normalizes Windows separators and trailing slashes', () {
      final Directory scratch = createScratch('slashes', [
        'src/pkg/lib/a.dart',
      ]);

      expect(
        fix_runner.fixTargetDirectory('${scratch.path}/', [
          r'src\pkg\lib\a.dart',
        ]),
        '${scratch.path}/src/pkg/lib',
      );
      expect(
        fix_runner.fixTargetDirectory('${scratch.path}\\', [
          r'src\pkg\lib\a.dart',
        ]),
        '${scratch.path}/src/pkg/lib',
      );
    });

    test(
      'falls back to scratch root when symlinks hide non-eligible files or escape',
      skip: Platform.isWindows
          ? 'creating symlinks needs Developer Mode or elevation'
          : false,
      () {
        final Directory base = currentTmp();
        final Directory fileLinkScratch = createScratch('sym_file', [
          'src/pkg/lib/a.dart',
        ]);
        final extraFile = File('${base.path}/outside.dart')
          ..writeAsStringSync('const outside = 1;\n');
        Link('${fileLinkScratch.path}/src/pkg/lib/extra.dart')
            .createSync(extraFile.path);
        expect(
          fix_runner.fixTargetDirectory(fileLinkScratch.path, [
            'src/pkg/lib/a.dart',
          ]),
          fileLinkScratch.path,
        );

        final Directory dirLinkScratch = createScratch('sym_dir', [
          'src/pkg/lib/a.dart',
        ]);
        final extraDir = Directory('${base.path}/outside_dir')
          ..createSync(recursive: true);
        File('${extraDir.path}/hidden.dart')
            .writeAsStringSync('const hidden = 1;\n');
        Link('${dirLinkScratch.path}/src/pkg/lib/sub')
            .createSync(extraDir.path);
        expect(
          fix_runner.fixTargetDirectory(dirLinkScratch.path, [
            'src/pkg/lib/a.dart',
          ]),
          dirLinkScratch.path,
        );

        final Directory candLinkScratch = createScratch('sym_cand', []);
        final realLib = Directory('${base.path}/real_lib')
          ..createSync(recursive: true);
        File('${realLib.path}/a.dart').writeAsStringSync('const a = 1;\n');
        Directory('${candLinkScratch.path}/src/pkg')
            .createSync(recursive: true);
        Link('${candLinkScratch.path}/src/pkg/lib').createSync(realLib.path);
        expect(
          fix_runner.fixTargetDirectory(candLinkScratch.path, [
            'src/pkg/lib/a.dart',
          ]),
          candLinkScratch.path,
        );
      },
    );

    test('runFix passes narrowed target or skips dart fix on empty eligible', () {
      final Directory base = currentTmp();
      final project = Directory('${base.path}/spy.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg/lib').createSync(recursive: true);
      Directory('${project.path}/src/other/lib').createSync(recursive: true);
      File('${project.path}/src/pkg/lib/a.dart')
          .writeAsStringSync('const a = 1;\n');
      File('${project.path}/src/other/lib/b.dart')
          .writeAsStringSync('const b = 1;\n');

      final eligible = File('${base.path}/spy.eligible')
        ..writeAsStringSync('src/pkg/lib/a.dart\tpkg/lib/a.dart\n');
      final scratch = Directory('${base.path}/spy.scratch');
      final fixes = Directory('${base.path}/spy.fixes');
      final manifest = File('${base.path}/spy.manifest.json');
      final calls = <({String target, List<String> codes})>[];

      fix_runner.runFix(
        [
          '--dart',
          'dart',
          '--project',
          project.path,
          '--scratch',
          scratch.path,
          '--fixes',
          fixes.path,
          '--manifest',
          manifest.path,
          '--eligible',
          eligible.path,
          '--code=prefer_final_locals',
          '--code',
          'annotate_overrides',
        ],
        runDartFix: (_, String target, List<String> codes) {
          calls.add((target: target, codes: codes));
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(calls.map((call) => call.target), ['${scratch.path}/src/pkg/lib']);
      expect(calls.map((call) => call.codes), [
        ['prefer_final_locals', 'annotate_overrides'],
      ]);

      // Adding a non-eligible file in `src/pkg/lib` falls back to scratch root.
      File('${project.path}/src/pkg/lib/sibling.dart')
          .writeAsStringSync('const s = 1;\n');
      calls.clear();
      fix_runner.runFix(
        [
          '--dart',
          'dart',
          '--project',
          project.path,
          '--scratch',
          scratch.path,
          '--fixes',
          fixes.path,
          '--manifest',
          manifest.path,
          '--eligible',
          eligible.path,
        ],
        runDartFix: (_, String target, List<String> codes) {
          calls.add((target: target, codes: codes));
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(calls.map((call) => call.target), [scratch.path]);
      expect(calls.single.codes, isEmpty);

      // Empty eligible skips invoking `dart fix` and emits empty outputs.
      eligible.writeAsStringSync('');
      calls.clear();
      fix_runner.runFix(
        [
          '--dart',
          'dart',
          '--project',
          project.path,
          '--scratch',
          scratch.path,
          '--fixes',
          fixes.path,
          '--manifest',
          manifest.path,
          '--eligible',
          eligible.path,
        ],
        runDartFix: (_, String target, List<String> codes) {
          calls.add((target: target, codes: codes));
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(calls, isEmpty);
      expect(fixes.existsSync(), isTrue);
      expect(fixes.listSync(), isEmpty);
      final decoded =
          jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
      expect(decoded, {'fixed': <Object>[], 'dropped': <Object>[]});
    });
  });
}

void _defineProjectLintFixTests(
  List<String> args,
  Directory Function() currentTmp,
) {
  test(
    'fix_runner strips project lint keys without mutating symlinks or dropping options',
    skip: args.isEmpty ? 'needs dart SDK runfiles path in args[0]' : null,
    () {
      final String dartBin = Runfiles.create().rlocation(args[0]);
      final Directory base = currentTmp();
      final project = Directory('${base.path}/fix_keyed.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/lib').createSync(recursive: true);
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      File('${project.path}/pubspec.yaml')
          .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
      File('${project.path}/.dart_tool/package_config.json').writeAsStringSync(
        '{"configVersion": 2, "packages": '
        '[{"name": "demo", "rootUri": "../src", "packageUri": "lib/", "languageVersion": "3.0"}]}',
      );
      File('${project.path}/src/lib/a.dart').writeAsStringSync(
        'int calc() {\n  var value = 1;\n  return value;\n}\n',
      );
      final optionsTarget = File('${base.path}/real_fix_options.yaml')
        ..writeAsStringSync(
          'linter:\n'
          '  rules:\n'
          '    no_stdout_in_worker: true\n'
          '    prefer_final_locals: true\n',
        );
      Link('${project.path}/src/analysis_options.yaml')
          .createSync(optionsTarget.path);
      final eligible = File('${base.path}/fix_keyed.eligible')
        ..writeAsStringSync('src/lib/a.dart\tlib/a.dart\n');
      final scratch = Directory('${base.path}/fix_keyed.scratch');
      final fixes = Directory('${base.path}/fix_keyed.fixes');
      final manifest = File('${base.path}/fix_keyed.manifest.json');

      fix_runner.main([
        '--dart',
        dartBin,
        '--project',
        project.path,
        '--scratch',
        scratch.path,
        '--fixes',
        fixes.path,
        '--manifest',
        manifest.path,
        '--eligible',
        eligible.path,
      ]);

      expect(
        optionsTarget.readAsStringSync(),
        contains('no_stdout_in_worker: true'),
      );
      expect(
        File('${fixes.path}/lib/a.dart').readAsStringSync(),
        contains('final value = 1;'),
      );
      final decoded =
          jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['dropped'], isEmpty);
      expect(decoded['fixed'], [
        {'staged': 'src/lib/a.dart', 'workspace': 'lib/a.dart'},
      ]);
    },
  );

  test(
    'fix_runner scopes dart fix to narrowest eligible directory and skips other packages',
    skip: args.isEmpty ? 'needs dart SDK runfiles path in args[0]' : null,
    () {
      final String dartBin = Runfiles.create().rlocation(args[0]);
      final Directory base = currentTmp();
      final project = Directory('${base.path}/scoped.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg/lib').createSync(recursive: true);
      Directory('${project.path}/src/other/lib').createSync(recursive: true);
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      File('${project.path}/pubspec.yaml')
          .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
      File(
        '${project.path}/analysis_options.yaml',
      ).writeAsStringSync('linter:\n  rules:\n    prefer_final_locals: true\n');
      File('${project.path}/.dart_tool/package_config.json').writeAsStringSync(
        '${jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/', 'languageVersion': '3.0'},
            {'name': 'other', 'rootUri': '../src/other', 'packageUri': 'lib/', 'languageVersion': '3.0'},
          ],
        })}\n',
      );
      File('${project.path}/src/pkg/lib/a.dart').writeAsStringSync(
        'int own() {\n  var value = 1;\n  return value;\n}\n',
      );
      // Unexcluded file in another directory: running `dart fix` at scratch
      // root would fix it and record it as dropped, whereas scoping to
      // `src/pkg/lib` never visits it.
      File('${project.path}/src/other/lib/b.dart').writeAsStringSync(
        'int dep() {\n  var otherValue = 2;\n  return otherValue;\n}\n',
      );
      final eligible = File('${base.path}/scoped.eligible')
        ..writeAsStringSync('src/pkg/lib/a.dart\tpkg/lib/a.dart\n');
      final scratch = Directory('${base.path}/scoped.scratch');
      final fixes = Directory('${base.path}/scoped.fixes');
      final manifest = File('${base.path}/scoped.manifest.json');

      fix_runner.main([
        '--dart',
        dartBin,
        '--project',
        project.path,
        '--scratch',
        scratch.path,
        '--fixes',
        fixes.path,
        '--manifest',
        manifest.path,
        '--eligible',
        eligible.path,
      ]);

      expect(
        File('${fixes.path}/pkg/lib/a.dart').readAsStringSync(),
        contains('final value = 1;'),
      );
      final decoded =
          jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
      expect(decoded['dropped'], isEmpty);
      expect(decoded['fixed'], [
        {'staged': 'src/pkg/lib/a.dart', 'workspace': 'pkg/lib/a.dart'},
      ]);
    },
  );

  test(
    'fix_runner parity across lib+test and generated parts matches scratch-root dart fix',
    skip: args.isEmpty ? 'needs dart SDK runfiles path in args[0]' : null,
    () {
      final String dartBin = Runfiles.create().rlocation(args[0]);
      final Directory base = currentTmp();

      void copyTree(Directory src, Directory dst) {
        dst.createSync(recursive: true);
        for (final FileSystemEntity entity in src.listSync(
          followLinks: false,
        )) {
          final String name = entity.path.substring(src.path.length + 1);
          if (entity is Directory) {
            copyTree(entity, Directory('${dst.path}/$name'));
          } else if (entity is File) {
            File('${dst.path}/$name')
                .writeAsBytesSync(entity.readAsBytesSync());
          }
        }
      }

      void assertParity(
        String label, {
        required Map<String, String> files,
        required Map<String, String> eligibleMap,
        required String expectedTargetSuffix,
      }) {
        final scopedProj = Directory('${base.path}/${label}_scoped.proj')
          ..createSync(recursive: true);
        for (final MapEntry<String, String> entry in files.entries) {
          File('${scopedProj.path}/${entry.key}')
            ..createSync(recursive: true)
            ..writeAsStringSync(entry.value);
        }
        final rootProj = Directory('${base.path}/${label}_root.proj');
        copyTree(scopedProj, rootProj);

        final eligible = File('${base.path}/$label.eligible')
          ..writeAsStringSync(
            eligibleMap.entries.map((e) => '${e.key}\t${e.value}\n').join(),
          );

        final scopedScratch = Directory('${base.path}/${label}_scoped.scratch');
        final scopedFixes = Directory('${base.path}/${label}_scoped.fixes');
        final scopedManifest = File('${base.path}/${label}_scoped.manifest');
        final observedTargets = <String>[];

        fix_runner.runFix(
          [
            '--dart',
            dartBin,
            '--project',
            scopedProj.path,
            '--scratch',
            scopedScratch.path,
            '--fixes',
            scopedFixes.path,
            '--manifest',
            scopedManifest.path,
            '--eligible',
            eligible.path,
          ],
          runDartFix: (String dart, String target, List<String> codes) {
            observedTargets.add(target);
            return fix_runner.runDartFixProcess(dart, target, codes);
          },
        );
        expect(observedTargets, ['${scopedScratch.path}$expectedTargetSuffix']);

        final rootScratch = Directory('${base.path}/${label}_root.scratch');
        final rootFixes = Directory('${base.path}/${label}_root.fixes');
        final rootManifest = File('${base.path}/${label}_root.manifest');

        fix_runner.runFix(
          [
            '--dart',
            dartBin,
            '--project',
            rootProj.path,
            '--scratch',
            rootScratch.path,
            '--fixes',
            rootFixes.path,
            '--manifest',
            rootManifest.path,
            '--eligible',
            eligible.path,
          ],
          runDartFix: (String dart, _, List<String> codes) =>
              fix_runner.runDartFixProcess(dart, rootScratch.path, codes),
        );

        expect(
          scopedManifest.readAsStringSync(),
          rootManifest.readAsStringSync(),
        );
        for (final String workspaceRel in eligibleMap.values) {
          final scopedOut = File('${scopedFixes.path}/$workspaceRel');
          final rootOut = File('${rootFixes.path}/$workspaceRel');
          expect(scopedOut.existsSync(), rootOut.existsSync());
          if (rootOut.existsSync()) {
            expect(scopedOut.readAsBytesSync(), rootOut.readAsBytesSync());
          }
        }
      }

      // Case 1: multiple files across `lib/` and `test/` in one package, plus
      // an excluded dependency package.
      assertParity(
        'lib_test',
        files: {
          'pubspec.yaml': 'name: analyze_stub\nenvironment:\n  sdk: "^3.0.0"\n',
          'analysis_options.yaml':
              'analyzer:\n  exclude:\n    - "src/dep/**"\n',
          '.dart_tool/package_config.json': jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'pkg',
                'rootUri': '../src/pkg',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
              {
                'name': 'dep',
                'rootUri': '../src/dep',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
          'src/analysis_options.yaml':
              'linter:\n  rules:\n    - prefer_final_locals\n',
          'src/pkg/pubspec.yaml': 'name: pkg\nenvironment:\n  sdk: "^3.0.0"\ndependencies:\n  dep: any\n',
          'src/pkg/lib/a.dart': "import 'package:dep/dep.dart';\nint a() {\n  var x = depVal();\n  return x;\n}\n",
          'src/pkg/test/a_test.dart': "import 'package:pkg/a.dart';\nvoid main() {\n  var y = a();\n  print(y);\n}\n",
          'src/dep/pubspec.yaml': 'name: dep\nenvironment:\n  sdk: "^3.0.0"\n',
          'src/dep/lib/dep.dart':
              'int depVal() {\n  var z = 1;\n  return z;\n}\n',
        },
        eligibleMap: {
          'src/pkg/lib/a.dart': 'pkg/lib/a.dart',
          'src/pkg/test/a_test.dart': 'pkg/test/a_test.dart',
        },
        expectedTargetSuffix: '/src/pkg',
      );

      // Case 2: generated parts alongside own file (dirty case) fall back to
      // scratch root so wrapper excludes keep `dart fix` off `.freezed.dart`.
      assertParity(
        'dirty_parts',
        files: {
          'pubspec.yaml': 'name: analyze_stub\nenvironment:\n  sdk: "^3.0.0"\n',
          'analysis_options.yaml': 'analyzer:\n  exclude:\n    - "src/dirty/lib/model.freezed.dart"\n    - "src/dirty/lib/model.g.dart"\n',
          '.dart_tool/package_config.json': jsonEncode({
            'configVersion': 2,
            'packages': [
              {
                'name': 'dirty',
                'rootUri': '../src/dirty',
                'packageUri': 'lib/',
                'languageVersion': '3.0',
              },
            ],
          }),
          'src/analysis_options.yaml': 'linter:\n  rules:\n    - annotate_overrides\n    - prefer_final_locals\n',
          'src/dirty/pubspec.yaml':
              'name: dirty\nenvironment:\n  sdk: "^3.0.0"\n',
          'src/dirty/lib/model.dart': "part 'model.freezed.dart';\npart 'model.g.dart';\nclass Model extends ModelBase {\n  String describe() {\n    var label = modelLabel();\n    return label;\n  }\n}\n",
          'src/dirty/lib/model.freezed.dart': "part of 'model.dart';\nabstract class ModelBase {\n  String describe();\n  String helper() {\n    var v = 'f';\n    return v;\n  }\n}\n",
          'src/dirty/lib/model.g.dart': "part of 'model.dart';\nString modelLabel() {\n  var v = 'g';\n  return v;\n}\n",
        },
        eligibleMap: {'src/dirty/lib/model.dart': 'dirty/lib/model.dart'},
        expectedTargetSuffix: '',
      );
    },
  );

  test(
    'fix_runner applies only each selected --code fix, including disabled lints',
    skip: args.isEmpty ? 'needs dart SDK runfiles path in args[0]' : null,
    () {
      final String dartBin = Runfiles.create().rlocation(args[0]);
      final Directory base = currentTmp();
      final project = Directory('${base.path}/codes.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/src/pkg/lib').createSync(recursive: true);
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      File('${project.path}/pubspec.yaml')
          .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
      File('${project.path}/analysis_options.yaml')
          .writeAsStringSync('linter:\n  rules:\n    - prefer_final_locals\n');
      File('${project.path}/.dart_tool/package_config.json').writeAsStringSync(
        '${jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'demo', 'rootUri': '../src/pkg', 'packageUri': 'lib/', 'languageVersion': '3.0'},
          ],
        })}\n',
      );
      File('${project.path}/src/pkg/pubspec.yaml')
          .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
      File('${project.path}/src/pkg/lib/a.dart').writeAsStringSync(
        'class Base {\n'
        '  int value() => 1;\n'
        '}\n'
        '\n'
        'class Child extends Base {\n'
        '  int value() {\n'
        '    var local = 2;\n'
        '    return local;\n'
        '  }\n'
        '}\n',
      );
      final eligible = File('${base.path}/codes.eligible')
        ..writeAsStringSync('src/pkg/lib/a.dart\tlib/a.dart\n');

      String fix(String label, List<String> codes) {
        final scratch = Directory('${base.path}/$label.scratch');
        final fixes = Directory('${base.path}/$label.fixes');
        final manifest = File('${base.path}/$label.manifest.json');
        fix_runner.main([
          '--dart',
          dartBin,
          '--project',
          project.path,
          '--scratch',
          scratch.path,
          '--fixes',
          fixes.path,
          '--manifest',
          manifest.path,
          '--eligible',
          eligible.path,
          for (final code in codes) '--code=$code',
        ]);
        return File('${fixes.path}/lib/a.dart').readAsStringSync();
      }

      final String onlyOverride = fix('override', ['annotate_overrides']);
      expect(onlyOverride, contains('@override'));
      expect(onlyOverride, contains('var local = 2;'));

      final String onlyFinal = fix('final', ['prefer_final_locals']);
      expect(onlyFinal, isNot(contains('@override')));
      expect(onlyFinal, contains('final local = 2;'));

      final String both = fix('both', [
        'annotate_overrides',
        'prefer_final_locals',
      ]);
      expect(both, contains('@override'));
      expect(both, contains('final local = 2;'));
    },
  );

  test(
    'fix_runner reports dart fix error for an unknown --code',
    skip: args.isEmpty ? 'needs dart SDK runfiles path in args[0]' : null,
    () {
      final String dartBin = Runfiles.create().rlocation(args[0]);
      final Directory base = currentTmp();
      final project = Directory('${base.path}/unknown.proj')
        ..createSync(recursive: true);
      Directory('${project.path}/lib').createSync(recursive: true);
      Directory('${project.path}/.dart_tool').createSync(recursive: true);
      File('${project.path}/pubspec.yaml')
          .writeAsStringSync('name: demo\nenvironment:\n  sdk: "^3.0.0"\n');
      File('${project.path}/.dart_tool/package_config.json').writeAsStringSync(
        '${jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'demo', 'rootUri': '..', 'packageUri': 'lib/', 'languageVersion': '3.0'},
          ],
        })}\n',
      );
      File('${project.path}/lib/a.dart').writeAsStringSync('const a = 1;\n');

      final ProcessResult result = fix_runner.runDartFixProcess(
        dartBin,
        project.path,
        ['no_such_code'],
      );
      expect(result.exitCode, isNot(0));
      final output = '${result.stdout}${result.stderr}';
      expect(output, contains('no_such_code'));
      expect(output, contains('not defined by the analyzer'));
    },
  );
}
