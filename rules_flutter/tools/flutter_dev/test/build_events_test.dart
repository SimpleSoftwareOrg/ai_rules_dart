import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/bazel.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart';
import 'package:test/test.dart';

/// Build event lines of the shape Bazel writes: the workspace, nested named file sets, and target
/// completions for the target itself and for an aspect on it.
List<String> _events() => <Map<String, Object?>>[
  <String, Object?>{
    'id': <String, Object?>{'workspace': <String, Object?>{}},
    'workspaceInfo': <String, Object?>{'localExecRoot': '/ob/execroot/_main'},
  },
  <String, Object?>{
    'id': <String, Object?>{
      'namedSet': <String, Object?>{'id': '1'},
    },
    'namedSetOfFiles': <String, Object?>{
      'files': <Object?>[
        <String, Object?>{
          'name': 'app.apk',
          'pathPrefix': <String>['bazel-out', 'k8-dbg', 'bin'],
        },
      ],
    },
  },
  <String, Object?>{
    'id': <String, Object?>{
      'namedSet': <String, Object?>{'id': '2'},
    },
    'namedSetOfFiles': <String, Object?>{
      'files': <Object?>[
        <String, Object?>{
          'name': 'app_flutter.flutter_stock_dev.json',
          'pathPrefix': <String>['bazel-out', 'k8-dbg-ST-1', 'bin'],
        },
      ],
      'fileSets': <Object?>[
        <String, Object?>{'id': '3'},
      ],
    },
  },
  <String, Object?>{
    'id': <String, Object?>{
      'namedSet': <String, Object?>{'id': '3'},
    },
    'namedSetOfFiles': <String, Object?>{
      'files': <Object?>[
        <String, Object?>{
          'name': 'app_flutter.package_config.json',
          'pathPrefix': <String>['bazel-out', 'k8-dbg-ST-1', 'bin'],
        },
      ],
    },
  },
  <String, Object?>{
    'id': <String, Object?>{
      'targetCompleted': <String, Object?>{'label': '@@//:app'},
    },
    'completed': <String, Object?>{
      'success': true,
      'outputGroup': <Object?>[
        <String, Object?>{
          'name': 'default',
          'fileSets': <Object?>[
            <String, Object?>{'id': '1'},
          ],
        },
      ],
    },
  },
  <String, Object?>{
    'id': <String, Object?>{
      'targetCompleted': <String, Object?>{
        'label': '//:app',
        'aspect': '@@rules+//flutter/internal:dev_files.bzl%flutter_dev_files',
      },
    },
    'completed': <String, Object?>{
      'success': true,
      'outputGroup': <Object?>[
        <String, Object?>{
          'name': 'flutter_stock_dev',
          'fileSets': <Object?>[
            <String, Object?>{'id': '2'},
            <String, Object?>{'id': '3'},
          ],
        },
      ],
    },
  },
].map(jsonEncode).toList();

void main() {
  test('files by target and group, nested sets expanded once, aspect groups under the target', () {
    final out = BuildOutputs.parse(_events());
    expect(out.execRoot, '/ob/execroot/_main');
    expect(out.outputBase, '/ob');
    expect(out.files('//:app', 'default'), <String>[
      'bazel-out/k8-dbg/bin/app.apk',
    ]);
    expect(out.files('@@//:app', 'flutter_stock_dev'), <String>[
      'bazel-out/k8-dbg-ST-1/bin/app_flutter.flutter_stock_dev.json',
      'bazel-out/k8-dbg-ST-1/bin/app_flutter.package_config.json',
    ]);
    expect(out.files('//:other', 'default'), isEmpty);
    expect(out.allFiles('default'), <String>['bazel-out/k8-dbg/bin/app.apk']);
    expect(out.absolute('bazel-out/x'), '/ob/execroot/_main/bazel-out/x');
  });

  test('a file without the workspace event is refused', () {
    expect(() => BuildOutputs.parse(_events().skip(1)), throwsFormatException);
  });

  test('labels compare without their repository prefix', () {
    expect(normalizeLabel('@@//:a'), '//:a');
    expect(normalizeLabel('@//p:a'), '//p:a');
    expect(normalizeLabel('@@ext+//p:a'), '@@ext+//p:a');
  });

  test('generatedSources reads external sources and package metadata across configurations', () {
    final Directory tmp = Directory.systemTemp.createTempSync('gen_srcs_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    File('${tmp.path}/$st/ext_lib.flutter_stock_dev_generated.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'sources': <String, Object?>{
            'external/ext_mod+/sub/pkg/lib/gen.dart': '@@ext_mod+//sub/pkg:gen',
            '../ext_root+/lib/root_gen.dart': '@@ext_root+//:gen',
          },
          'packages': <String, Object?>{
            'external/ext_mod+/sub/pkg/lib/gen.dart': <String, Object?>{
              'name': 'ext_sub',
              'root': 'external/ext_mod+/sub/pkg/',
            },
            '../ext_root+/lib/root_gen.dart': <String, Object?>{
              'name': 'ext_root',
              'root': '../ext_root+',
            },
          },
        }),
      );
    File('${tmp.path}/$st/local.flutter_stock_dev_generated.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'sources': <String, Object?>{'lib/local_gen.dart': '@@//:gen'},
        }),
      );

    final outputs = BuildOutputs(
      tmp.path,
      <String, Map<String, List<String>>>{
        '//:app': <String, List<String>>{
          generatedGroup: <String>[
            '$st/ext_lib.flutter_stock_dev_generated.json',
            '$st/local.flutter_stock_dev_generated.json',
            '$st/external/ext_mod+/sub/pkg/lib/gen.dart',
            '$st/external/ext_root+/lib/root_gen.dart',
            '$st/lib/local_gen.dart',
          ],
        },
      },
    );

    final ({List<GeneratedSource> sources, Set<String> stockGenerators}) got =
        generatedSources(outputs, '//:app');
    expect(got.sources, hasLength(3));

    final GeneratedSource sub = got.sources[0];
    expect(sub.path, 'external/ext_mod+/sub/pkg/lib/gen.dart');
    expect(sub.generator, '@@ext_mod+//sub/pkg:gen');
    expect(sub.packageName, 'ext_sub');
    expect(sub.packageRoot, 'external/ext_mod+/sub/pkg');
    expect(sub.isExternal, isTrue);

    final GeneratedSource root = got.sources[1];
    expect(root.path, 'external/ext_root+/lib/root_gen.dart');
    expect(root.generator, '@@ext_root+//:gen');
    expect(root.packageName, 'ext_root');
    expect(root.packageRoot, 'external/ext_root+');
    expect(root.isExternal, isTrue);

    final GeneratedSource local = got.sources[2];
    expect(local.path, 'lib/local_gen.dart');
    expect(local.packageName, isNull);
    expect(local.isExternal, isFalse);
  });
}
