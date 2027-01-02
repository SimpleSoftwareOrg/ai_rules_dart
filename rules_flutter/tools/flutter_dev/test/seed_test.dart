import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/seed.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'kernel_fixture.dart';

Map<String, Object?> _config(Map<String, String> roots) => <String, Object?>{
  'configVersion': 2,
  'packages': <Object?>[
    for (final MapEntry<String, String> e in roots.entries)
      <String, Object?>{
        'name': e.key,
        'rootUri': e.value,
        'packageUri': 'lib/',
      },
  ],
};

/// The `file:` URI of [path], as the seed names a source.
String _uri(String path) => Uri.file(path).toString();

void main() {
  group('seedMismatch', () {
    const env = <String, String>{
      'APP_ENV': 'dev',
      'API_URL': 'https://dev.example.com',
      'FLUTTER_APP_FLAVOR': 'dev',
    };
    String? mismatch(List<String> args, {bool track = true}) =>
        seedMismatch(args, trackWidgetCreation: track, environment: env);
    const same = <String>['APP_ENV=dev', 'API_URL=https://dev.example.com'];

    test('the same defines, however they are spelled', () {
      expect(
        mismatch(<String>[
          '-d',
          'emulator-5554',
          for (final d in same) '--dart-define=$d',
        ]),
        isNull,
      );
      expect(mismatch(<String>[for (final d in same) '-D$d']), isNull);
      expect(
        mismatch(<String>[
          for (final d in same) ...<String>['-D', d],
        ]),
        isNull,
      );
      expect(
        mismatch(<String>[
          for (final d in same) ...<String>['--dart-define', d],
        ]),
        isNull,
      );
      expect(
        mismatch(<String>[
          '--dart-defines=${same[0]}',
          '--dart-define=${same[1]}',
        ]),
        isNull,
      );
      // The flavor the stock tool sets itself is Bazel's unless --flavor says otherwise.
      expect(
        mismatch(<String>[for (final d in same) '-D$d', '--flavor', 'dev']),
        isNull,
      );
      expect(
        mismatch(<String>[for (final d in same) '-D$d', '--flavor=dev']),
        isNull,
      );
    });

    test('a define missing, extra or different', () {
      expect(mismatch(<String>[]), contains('(API_URL, APP_ENV)'));
      expect(
        mismatch(<String>[for (final d in same) '-D$d', '-DEXTRA=1']),
        contains('(EXTRA)'),
      );
      // The last define of a key wins, as in the stock tool.
      expect(
        mismatch(<String>[for (final d in same) '-D$d', '-DAPP_ENV=prod']),
        contains('(APP_ENV)'),
      );
      expect(
        mismatch(<String>['-DAPP_ENV=prod', for (final d in same) '-D$d']),
        isNull,
      );
      expect(
        mismatch(<String>[for (final d in same) '-D$d', '--flavor', 'prod']),
        contains('(FLUTTER_APP_FLAVOR)'),
      );
      // An unflavored app mismatches an explicit --flavor.
      expect(
        seedMismatch(
          <String>[for (final d in same) '-D$d', '--flavor', 'dev'],
          trackWidgetCreation: true,
          environment: const <String, String>{
            'APP_ENV': 'dev',
            'API_URL': 'https://dev.example.com',
          },
        ),
        contains('(FLUTTER_APP_FLAVOR)'),
      );
      // On attach (no --flavor on the stock command line), FLUTTER_APP_FLAVOR does not mismatch.
      expect(
        mismatch(<String>[for (final d in same) '-D$d']),
        isNull,
      );
    });

    test('widget tracking, define files and front-end options', () {
      final args = <String>[for (final d in same) '-D$d'];
      expect(
        mismatch(<String>[...args, '--no-track-widget-creation']),
        contains('widget tracking'),
      );
      expect(mismatch(<String>[...args, '--track-widget-creation']), isNull);
      expect(
        mismatch(args, track: false),
        contains('track_widget_creation = False'),
      );
      expect(
        mismatch(<String>[...args, '--no-track-widget-creation'], track: false),
        isNull,
      );
      expect(
        mismatch(<String>[...args, '--dart-define-from-file=env.json']),
        contains('--dart-define-from-file'),
      );
      expect(
        mismatch(<String>[...args, '--extra-front-end-options=--foo']),
        contains('--extra-front-end-options'),
      );
      expect(
        mismatch(<String>[...args, '--enable-experiment=x']),
        contains('--enable-experiment'),
      );
    });
  });

  test(
    'seedUriMap: each package root to its stock root, the longest first',
    () {
      final String? Function(String) map = seedUriMap(
        _config(<String, String>{
          'app': 'org-dartlang-app:///',
          'flutter': 'org-dartlang-app:///external/hub__flutter',
          'inner': 'org-dartlang-app:///external/hub__flutter/inner/',
          'ext_root': 'org-dartlang-app:///external/ext_root+',
          'ext_sub': 'org-dartlang-app:///external/ext_root+/sub/pkg',
          'sky_engine': 'file:///sdk/sky_engine/',
          'gone': 'org-dartlang-app:///external/gone/',
        }),
        _config(<String, String>{
          'app': 'file:///ws/',
          'flutter': 'file:///ob/external/hub__flutter',
          'inner': 'file:///elsewhere/inner/',
          'ext_root': 'file:///ws/.dart_tool/flutter_dev/packages/ext_root/',
          'ext_sub': 'file:///ws/.dart_tool/flutter_dev/packages/ext_sub/',
          'sky_engine': 'file:///sdk/sky_engine/',
        }),
      );
      expect(
        map('org-dartlang-app:///lib/main.dart'),
        'file:///ws/lib/main.dart',
      );
      expect(
        map('org-dartlang-app:///external/hub__flutter/lib/widgets.dart'),
        'file:///ob/external/hub__flutter/lib/widgets.dart',
      );
      expect(
        map('org-dartlang-app:///external/hub__flutter/inner/lib/a.dart'),
        'file:///elsewhere/inner/lib/a.dart',
      );
      expect(
        map('org-dartlang-app:///external/ext_root+/lib/gen.dart'),
        'file:///ws/.dart_tool/flutter_dev/packages/ext_root/lib/gen.dart',
      );
      expect(
        map('org-dartlang-app:///external/ext_root+/sub/pkg/lib/sub_gen.dart'),
        'file:///ws/.dart_tool/flutter_dev/packages/ext_sub/lib/sub_gen.dart',
      );
      // A package the stock config lacks falls to the root around it: no file, so no text.
      expect(
        map('org-dartlang-app:///external/gone/lib/a.dart'),
        'file:///ws/external/gone/lib/a.dart',
      );
      expect(map('dart:core'), isNull);
      expect(map('file:///sdk/sky_engine/lib/ui.dart'), isNull);
    },
  );

  test('stockFileUri', () {
    final Map<String, Object?> config = _config(<String, String>{
      'flutter': 'file:///ob/external/hub__flutter',
    });
    expect(
      stockFileUri(config, registrantLookupLibrary),
      'file:///ob/external/hub__flutter/lib/src/dart_plugin_registrant.dart',
    );
    expect(stockFileUri(config, 'package:other/a.dart'), isNull);
  });

  test('markBuildStart: the marker file sets the build start', () {
    final Directory tmp = Directory.systemTemp.createTempSync('mark_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final old = File('${tmp.path}/old.dart')..writeAsStringSync('');
    old.setLastModifiedSync(DateTime.utc(2020));
    final DateTime start = markBuildStart('${tmp.path}/tool');
    expect(File('${tmp.path}/tool/build_start').lastModifiedSync(), start);
    expect(old.lastModifiedSync().isBefore(start), isTrue);
    final edited = File('${tmp.path}/edited.dart')..writeAsStringSync('');
    edited.setLastModifiedSync(start.add(const Duration(seconds: 1)));
    expect(edited.lastModifiedSync().isBefore(start), isFalse);
  });

  test('sourceSince: a source of the workspace that is not older, no link, no other file', () {
    final Directory tmp = Directory.systemTemp.createTempSync('since_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final ws = '${tmp.path}/ws';
    final config = <String, Object?>{
      'packages': <Object?>[
        for (final root in <String>[ws, '$ws/packages/a', '${tmp.path}/ob/b'])
          <String, Object?>{
            'name': root,
            'rootUri': '${Uri.directory(root)}',
            'packageUri': 'lib/',
          },
        <String, Object?>{'name': 'c', 'rootUri': 'org-dartlang-app:///c'},
      ],
    };
    final start = DateTime.utc(2026, 6);
    File write(String path, DateTime time) => File('${tmp.path}/$path')
      ..createSync(recursive: true)
      ..setLastModifiedSync(time);
    String? since() => sourceSince(
      start,
      config: config,
      workspace: ws,
      entry: '$ws/bin/main.dart',
    );

    const second = Duration(seconds: 1);
    for (final path in <String>[
      'ws/lib/a.dart',
      'ws/packages/a/lib/src/b.dart',
      'ws/bin/main.dart',
    ]) {
      write(path, start.subtract(second));
    }
    write('ws/lib/a.txt', start.add(second));
    write('ws/test/a_test.dart', start.add(second));
    write('ob/b/lib/b.dart', start.add(second));
    if (!Platform.isWindows) {
      Link('$ws/lib/generated.dart').createSync('${tmp.path}/ob/b/lib/b.dart');
    }
    expect(since(), isNull);

    for (final path in <String>[
      'lib/a.dart',
      'packages/a/lib/src/b.dart',
      'bin/main.dart',
    ]) {
      final File file = write('ws/$path', start);
      expect(since(), p.normalize(path));
      file.setLastModifiedSync(start.subtract(second));
    }
  });

  group('writeSeed', () {
    late Directory tmp;
    late String ws;
    late String flutter;
    late Map<String, Object?> bazel;
    late Map<String, Object?> stock;
    late DateTime start;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('seed_test');
      ws = tmp.resolveSymbolicLinksSync();
      flutter = '$ws/flutter';
      bazel = _config(<String, String>{
        'app': 'org-dartlang-app:///',
        'flutter': 'org-dartlang-app:///external/hub__flutter/',
      });
      stock = _config(<String, String>{
        'app': Uri.directory('$ws/app').toString(),
        'flutter': Uri.directory(flutter).toString(),
      });
      start = DateTime.now().subtract(const Duration(minutes: 1));
      final DateTime before = start.subtract(const Duration(minutes: 1));
      for (final f in <String>[
        '$ws/app/lib/main.dart',
        '$ws/app/lib/old.dart',
        '$flutter/lib/src/dart_plugin_registrant.dart',
      ]) {
        File(f)
          ..createSync(recursive: true)
          ..writeAsStringSync('// $f\n')
          ..setLastModifiedSync(before);
      }
      // Edited during the build: not what Bazel compiled.
      File('$ws/app/lib/main.dart').setLastModifiedSync(DateTime.now());
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    SeedKernel kernel(List<Source> sources) {
      final path = '$ws/out/app.dill';
      File(path)
        ..createSync(recursive: true)
        ..writeAsBytesSync(writeComponent(Component(sources: sources)));
      return SeedKernel(path: path, trackWidgetCreation: true);
    }

    ({String path, Object? stats}) write(SeedKernel k) => writeSeed(
      kernel: k,
      dir: '$ws/app/.dart_tool/flutter_dev',
      bazelConfig: bazel,
      stockConfig: stock,
      buildStart: start,
    );

    test(
      'text for the files older than the build, but not the registrant lookup',
      () {
        final SeedKernel k = kernel(<Source>[
          Source('org-dartlang-app:///lib/main.dart'),
          Source('org-dartlang-app:///lib/old.dart'),
          Source('org-dartlang-app:///lib/missing.dart'),
          Source(
            'org-dartlang-app:///external/hub__flutter/lib/src/dart_plugin_registrant.dart',
          ),
          Source(
            'org-dartlang-app:///_flutter_debug_agent/plugin_registrant.dart',
          ),
        ]);
        final ({String path, Object? stats}) seed = write(k);
        expect(seed.path, '$ws/app/.dart_tool/flutter_dev/seed.dill');
        final Component got = readComponent(File(seed.path).readAsBytesSync());
        expect(
          <String, String>{for (final s in got.sources) s.uri: s.text},
          <String, String>{
            _uri('$ws/app/lib/main.dart'): '',
            _uri('$ws/app/lib/old.dart'): '// $ws/app/lib/old.dart\n',
            _uri('$ws/app/lib/missing.dart'): '',
            _uri('$flutter/lib/src/dart_plugin_registrant.dart'): '',
            _uri('$ws/app/_flutter_debug_agent/plugin_registrant.dart'): '',
          },
        );
        expect(seed.stats.toString(), contains('sources=1'));
      },
    );

    test(
      'clears pre-embedded text for the registrant lookup and newer files',
      () {
        final SeedKernel k = kernel(<Source>[
          Source(
            'org-dartlang-app:///lib/main.dart',
            text: '// stale main\n',
            lines: <int>[0],
          ),
          Source(
            'org-dartlang-app:///lib/old.dart',
            text: '// embedded old\n',
            lines: <int>[0],
          ),
          Source(
            'org-dartlang-app:///external/hub__flutter/lib/src/dart_plugin_registrant.dart',
            text: '// embedded registrant lookup\n',
            lines: <int>[0],
          ),
          Source(
            'org-dartlang-app:///_flutter_debug_agent/plugin_registrant.dart',
            text: '// bazel registrant\n',
            lines: <int>[0],
          ),
        ]);
        final ({String path, Object? stats}) seed = write(k);
        final Component got = readComponent(File(seed.path).readAsBytesSync());
        expect(
          <String, String>{for (final s in got.sources) s.uri: s.text},
          <String, String>{
            _uri('$ws/app/lib/main.dart'): '',
            _uri('$ws/app/lib/old.dart'): '// embedded old\n',
            _uri('$flutter/lib/src/dart_plugin_registrant.dart'): '',
            _uri('$ws/app/_flutter_debug_agent/plugin_registrant.dart'):
                '// bazel registrant\n',
          },
        );
        expect(seed.stats.toString(), contains('sources=0'));
      },
    );

    test('a newer file keeps the text that is still its own', () {
      final file = File('$flutter/lib/src/fetched.dart')
        ..writeAsStringSync('// fetched during the build\n')
        ..setLastModifiedSync(DateTime.now());
      final SeedKernel k = kernel(<Source>[
        Source(
          'org-dartlang-app:///external/hub__flutter/lib/src/fetched.dart',
          text: file.readAsStringSync(),
          lines: <int>[0],
        ),
        Source(
          'org-dartlang-app:///lib/main.dart',
          text: '// $ws/app/lib/main.dart ',
          lines: <int>[0],
        ),
      ]);
      final ({String path, Object? stats}) seed = write(k);
      final Component got = readComponent(File(seed.path).readAsBytesSync());
      expect(
        <String, String>{for (final s in got.sources) s.uri: s.text},
        <String, String>{
          _uri(file.path): '// fetched during the build\n',
          _uri('$ws/app/lib/main.dart'): '',
        },
      );
    });

    test('written again when a newer file was left without text', () {
      // `embed_sources=false`: the kernel has no text to compare the file with.
      final file = File('$flutter/lib/src/fetched.dart')
        ..writeAsStringSync('// fetched during the build\n')
        ..setLastModifiedSync(DateTime.now());
      final SeedKernel k = kernel(<Source>[
        Source(
          'org-dartlang-app:///external/hub__flutter/lib/src/fetched.dart',
          lines: <int>[0],
        ),
      ]);
      String text(String seed) => readComponent(
        File(seed).readAsBytesSync(),
      ).sources.single.text;
      expect(text(write(k).path), '');
      expect(write(k).stats, isNotNull, reason: 'still without text');
      start = file.lastModifiedSync().add(const Duration(seconds: 1));
      final ({String path, Object? stats}) next = write(k);
      expect(next.stats, isNotNull);
      expect(text(next.path), '// fetched during the build\n');
      expect(write(k).stats, isNull);
    });

    test('written again when an older flutter_dev wrote the seed', () {
      final SeedKernel k = kernel(<Source>[
        Source('org-dartlang-app:///lib/old.dart'),
      ]);
      final stamp = File('${File(write(k).path).parent.path}/seed.json');
      // Version 2 cleared the text of every newer file for good.
      final old = jsonDecode(stamp.readAsStringSync()) as Map<String, Object?>
        ..['version'] = 2;
      stamp.writeAsStringSync(jsonEncode(old));
      expect(write(k).stats, isNotNull);
      expect(write(k).stats, isNull);
    });

    test('kept while the kernel and the stock config are the same', () {
      final SeedKernel k = kernel(<Source>[
        Source('org-dartlang-app:///lib/old.dart'),
      ]);
      expect(write(k).stats, isNotNull);
      expect(write(k).stats, isNull);
      stock = jsonDecode(jsonEncode(stock)) as Map<String, Object?>
        ..['generator'] = 'other';
      expect(write(k).stats, isNotNull, reason: 'another stock config');
      expect(write(k).stats, isNull);
      File(k.path).writeAsBytesSync(
        writeComponent(
          Component(
            sources: <Source>[
              Source('org-dartlang-app:///lib/main.dart'),
              Source('b'),
            ],
          ),
        ),
      );
      expect(write(k).stats, isNotNull, reason: 'another kernel');
    });

    test('remaps synthesized external package URIs and reads through symlinks by mtime', () {
      final DateTime before = start.subtract(const Duration(minutes: 1));
      final extChecked =
          File('$ws/ob/external/ext_mod+/sub/pkg/lib/checked.dart')
            ..createSync(recursive: true)
            ..writeAsStringSync('// checked\n')
            ..setLastModifiedSync(before);
      final extGen =
          File(
              '$ws/ob/execroot/_main/bazel-out/k8-dbg/bin/external/ext_mod+/sub/pkg/lib/gen.dart',
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('// gen\n')
            ..setLastModifiedSync(DateTime.now());

      final pkgDir = '$ws/app/.dart_tool/flutter_dev/packages/ext_pkg';
      Link('$pkgDir/lib/checked.dart').createSync(
        extChecked.path,
        recursive: true,
      );
      Link('$pkgDir/lib/gen.dart').createSync(extGen.path, recursive: true);

      bazel = _config(<String, String>{
        'app': 'org-dartlang-app:///',
        'flutter': 'org-dartlang-app:///external/hub__flutter/',
        'ext_pkg': 'org-dartlang-app:///external/ext_mod+/sub/pkg',
      });
      stock = _config(<String, String>{
        'app': Uri.directory('$ws/app').toString(),
        'flutter': Uri.directory(flutter).toString(),
        'ext_pkg': Uri.directory(pkgDir).toString(),
      });

      final SeedKernel k = kernel(<Source>[
        Source(
          'org-dartlang-app:///external/ext_mod+/sub/pkg/lib/checked.dart',
        ),
        Source('org-dartlang-app:///external/ext_mod+/sub/pkg/lib/gen.dart'),
      ]);
      final ({String path, Object? stats}) seed = write(k);
      final Component got = readComponent(File(seed.path).readAsBytesSync());
      expect(
        <String, String>{for (final s in got.sources) s.uri: s.text},
        <String, String>{
          _uri('$pkgDir/lib/checked.dart'): '// checked\n',
          _uri('$pkgDir/lib/gen.dart'): '',
        },
      );
      expect(seed.stats.toString(), contains('sources=1'));
    });

    test('remaps hub path: package URIs to workspace source files', () {
      final DateTime before = start.subtract(const Duration(minutes: 1));
      final pathSrc = File('$ws/packages/counter_lib/lib/counter_lib.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// counter_lib\n')
        ..setLastModifiedSync(before);
      final editedSrc = File('$ws/packages/counter_lib/lib/edited.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('// edited\n')
        ..setLastModifiedSync(DateTime.now());
      expect(pathSrc.existsSync(), isTrue);
      expect(editedSrc.existsSync(), isTrue);

      bazel = _config(<String, String>{
        'app': 'org-dartlang-app:///',
        'flutter': 'org-dartlang-app:///external/hub__flutter/',
        'counter_lib': 'org-dartlang-app:///external/hub__counter_lib/',
      });
      stock = _config(<String, String>{
        'app': Uri.directory('$ws/app').toString(),
        'flutter': Uri.directory(flutter).toString(),
        'counter_lib': Uri.directory('$ws/packages/counter_lib').toString(),
      });

      final SeedKernel k = kernel(<Source>[
        Source(
          'org-dartlang-app:///external/hub__counter_lib/lib/counter_lib.dart',
        ),
        Source('org-dartlang-app:///external/hub__counter_lib/lib/edited.dart'),
      ]);
      final ({String path, Object? stats}) seed = write(k);
      final Component got = readComponent(File(seed.path).readAsBytesSync());
      expect(
        <String, String>{for (final s in got.sources) s.uri: s.text},
        <String, String>{
          _uri('$ws/packages/counter_lib/lib/counter_lib.dart'):
              '// counter_lib\n',
          _uri('$ws/packages/counter_lib/lib/edited.dart'): '',
        },
      );
      expect(seed.stats.toString(), contains('sources=1'));
    });
  });
}
