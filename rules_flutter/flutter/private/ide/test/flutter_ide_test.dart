import 'dart:convert';
import 'dart:io';

import 'package:flutter_ide/flutter_ide.dart';
import 'package:path/path.dart' as p;
import 'package:rules_dart_ide/rules_dart_ide.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('flutter_ide_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) {
      tmp.deleteSync(recursive: true);
    }
  });

  String writeFile(String rel, String content) {
    final file = File(p.join(tmp.path, rel));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
    return file.path;
  }

  test('enrichFlutterPackages fetches missing SDK/dev packages with flutter_dev_packages only', () async {
    final String ws = p.join(tmp.path, 'ws');
    final String ob = p.join(tmp.path, 'ob');
    final String execRoot = p.join(ob, 'execroot', '_main');
    Directory(ws).createSync(recursive: true);
    Directory(execRoot).createSync(recursive: true);

    File(p.join(ws, 'pkg_a/pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: pkg_a
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
  flutter_lints: ^5.0.0
''');
    File(p.join(ws, 'pure_dart/pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: pure_dart
environment:
  sdk: ^3.13.0
''');

    final layout = WorkspaceLayout(ws);
    final initialOutputs = BuildOutputs(
      execRoot,
      const <String, Map<String, List<String>>>{},
    );
    final recordsByRoot = <String, List<PackageRecord>>{
      'pkg_a': const <PackageRecord>[
        PackageRecord(name: 'pkg_a', root: 'pkg_a'),
        PackageRecord(
          name: 'flutter',
          root: 'external/hub__flutter/packages/flutter',
        ),
      ],
      'pure_dart': const <PackageRecord>[
        PackageRecord(name: 'pure_dart', root: 'pure_dart'),
      ],
    };

    final capturedArgs = <List<String>>[];
    final Map<String, List<PackageRecord>> enriched =
        await enrichFlutterPackages(
          layout: layout,
          outputs: initialOutputs,
          recordsByRoot: recordsByRoot,
          aspectLabel: flutterDevPackagesAspectLabel,
          bazel: 'bazel',
          bazelStartupArgs: const <String>[],
          bazelArgs: const <String>[],
          environment: const <String, String>{},
          err: StringBuffer(),
          metadataBuilder:
              ({
                required String bazel,
                required List<String> args,
                required String workingDirectory,
                required Map<String, String> environment,
                required StringSink err,
              }) async {
                capturedArgs.add(args);
                final String outDir = p.join(
                  execRoot,
                  'bazel-out',
                  'k8-fastbuild',
                  'bin',
                );
                Directory(outDir).createSync(recursive: true);
                File(
                  p.join(outDir, 'extra.flutter_stock_dev_packages.json'),
                ).writeAsStringSync(
                  jsonEncode(<String, Object?>{
                    'packages': <Object?>[
                      <String, Object?>{
                        'name': 'flutter_test',
                        'root': 'external/hub__flutter_test',
                      },
                      <String, Object?>{
                        'name': 'flutter_lints',
                        'root': 'external/hub__flutter_lints',
                      },
                      <String, Object?>{
                        'name': 'sky_engine',
                        'root':
                            'external/+flutter+flutter_sky_engine/sky_engine',
                      },
                      <String, Object?>{
                        'name': 'other_hub',
                        'root': 'external/other_hub__pkg',
                      },
                    ],
                  }),
                );
                return BuildOutputs(
                  execRoot,
                  <String, Map<String, List<String>>>{
                    '@@hub//:flutter_test': <String, List<String>>{
                      flutterDevPackagesGroup: <String>[
                        'bazel-out/k8-fastbuild/bin/extra.flutter_stock_dev_packages.json',
                      ],
                    },
                  },
                );
              },
        );

    expect(capturedArgs, hasLength(1));
    expect(
      capturedArgs.single,
      contains('--aspects=$flutterDevPackagesAspectLabel'),
    );
    expect(
      capturedArgs.single,
      contains('--output_groups=$flutterDevPackagesGroup'),
    );
    expect(capturedArgs.single, isNot(contains(ideGeneratedGroup)));
    expect(
      capturedArgs.single,
      containsAll(<String>[
        flutterIdeSkyEngineLabel,
        '@@hub//:flutter_lints',
        '@@hub//:flutter_test',
      ]),
    );

    expect(enriched.keys, <String>['pkg_a']);
    final List<String> addedNames = enriched['pkg_a']!
        .map((PackageRecord r) => r.name)
        .toList();
    expect(
      addedNames,
      containsAll(<String>['flutter_test', 'flutter_lints', 'sky_engine']),
    );
    expect(addedNames, isNot(contains('other_hub')));
  });

  test('writes configs for mixed Flutter + Dart packages, links gen-l10n, and refuses file conflicts', () {
    final String ws = p.join(tmp.path, 'ws');
    final String ob = p.join(tmp.path, 'ob');
    final String execRoot = p.join(ob, 'execroot', '_main');
    Directory(ws).createSync(recursive: true);
    Directory(execRoot).createSync(recursive: true);

    File(p.join(ws, 'app_a/pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'name: app_a\ndependencies:\n  flutter:\n    sdk: flutter\n',
      );
    File(p.join(ws, 'dart_b/pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: dart_b\n');

    final String outBin = p.join(execRoot, 'bazel-out', 'k8-fastbuild', 'bin');
    Directory(p.join(outBin, 'app_a/lib/l10n')).createSync(recursive: true);
    File(p.join(outBin, 'app_a/lib/l10n/app_localizations.dart'))
        .writeAsStringSync('// generated l10n\nclass AppLocalizations {}\n');

    File(p.join(outBin, 'app_a/lib.dart_ide_packages.jsonl')).writeAsStringSync(
      '${jsonEncode(<String, Object?>{'name': 'flutter', 'root': 'external/hub__flutter'})}\n'
      '${jsonEncode(<String, Object?>{'name': 'sky_engine', 'root': 'external/+flutter+flutter_sky_engine/sky_engine'})}\n',
    );
    File(p.join(outBin, 'app_a/lib.dart_ide_target.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'bazelPackage': 'app_a',
        'kind': 'flutter_library',
        'label': '//app_a:lib',
        'owned': <Object?>[
          <String, Object?>{'name': 'app_a', 'root': 'app_a'},
        ],
        'packagesFile':
            'bazel-out/k8-fastbuild/bin/app_a/lib.dart_ide_packages.jsonl',
      }),
    );
    File(p.join(outBin, 'app_a/_l10n.dart_ide_generated.json'))
        .writeAsStringSync(
          jsonEncode(<String, Object?>{
            'sources': <String, Object?>{
              'app_a/lib/l10n/app_localizations.dart': '//app_a:_gen_l10n',
            },
          }),
        );

    Directory(p.join(outBin, 'dart_b')).createSync(recursive: true);
    File(p.join(outBin, 'dart_b/lib.dart_ide_packages.jsonl'))
        .writeAsStringSync('');
    File(p.join(outBin, 'dart_b/lib.dart_ide_target.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'bazelPackage': 'dart_b',
        'kind': 'dart_library',
        'label': '//dart_b:lib',
        'owned': <Object?>[
          <String, Object?>{'name': 'dart_b', 'root': 'dart_b'},
        ],
        'packagesFile':
            'bazel-out/k8-fastbuild/bin/dart_b/lib.dart_ide_packages.jsonl',
      }),
    );

    final outputs = BuildOutputs(execRoot, <String, Map<String, List<String>>>{
      '//app_a:lib': <String, List<String>>{
        idePackagesGroup: <String>[
          'bazel-out/k8-fastbuild/bin/app_a/lib.dart_ide_target.json',
          'bazel-out/k8-fastbuild/bin/app_a/lib.dart_ide_packages.jsonl',
        ],
        ideGeneratedGroup: <String>[
          'bazel-out/k8-fastbuild/bin/app_a/_l10n.dart_ide_generated.json',
          'bazel-out/k8-fastbuild/bin/app_a/lib/l10n/app_localizations.dart',
        ],
      },
      '//dart_b:lib': <String, List<String>>{
        idePackagesGroup: <String>[
          'bazel-out/k8-fastbuild/bin/dart_b/lib.dart_ide_target.json',
          'bazel-out/k8-fastbuild/bin/dart_b/lib.dart_ide_packages.jsonl',
        ],
      },
    });

    final out = StringBuffer();
    final err = StringBuffer();
    final int code = applyIdeOutputs(
      workspace: ws,
      outputs: outputs,
      toolName: 'flutter:ide',
      generator: 'rules_flutter',
      inferPathPackageRoots: true,
      out: out,
      err: err,
    );

    expect(code, 0, reason: err.toString());
    expect(out.toString(), contains('flutter:ide: configured 2 package(s).'));

    final appConfig = jsonDecode(
      File(p.join(ws, 'app_a/.dart_tool/package_config.json'))
          .readAsStringSync(),
    ) as Map<String, Object?>;
    expect(appConfig['generator'], 'rules_flutter');
    final List<String> appPkgNames = (appConfig['packages']! as List<Object?>)
        .map((Object? e) => (e! as Map<String, Object?>)['name']! as String)
        .toList();
    expect(
      appPkgNames,
      containsAll(<String>['app_a', 'flutter', 'sky_engine']),
    );

    // Generated l10n file is linked into source tree.
    final l10nFile = File(p.join(ws, 'app_a/lib/l10n/app_localizations.dart'));
    expect(
      FileSystemEntity.typeSync(l10nFile.path, followLinks: false),
      FileSystemEntityType.link,
    );
    expect(l10nFile.readAsStringSync(), contains('class AppLocalizations'));

    // Check mode succeeds when up to date.
    expect(
      applyIdeOutputs(
        workspace: ws,
        outputs: outputs,
        checkOnly: true,
        toolName: 'flutter:ide',
        generator: 'rules_flutter',
        out: StringBuffer(),
        err: StringBuffer(),
      ),
      0,
    );

    // Replace link with a hand-written file -> ide must refuse to overwrite.
    Link(l10nFile.path).deleteSync();
    writeFile('ws/app_a/lib/l10n/app_localizations.dart', '// hand edited\n');
    expect(
      () => applyIdeOutputs(
        workspace: ws,
        outputs: outputs,
        toolName: 'flutter:ide',
        generator: 'rules_flutter',
        out: StringBuffer(),
        err: StringBuffer(),
      ),
      throwsA(isA<IdeUsageException>()),
    );
    expect(l10nFile.readAsStringSync(), '// hand edited\n');
  });
}
