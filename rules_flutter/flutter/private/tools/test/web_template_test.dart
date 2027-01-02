import 'dart:io';

import 'package:test/test.dart';

// Import the library directly.
import '../web_template.dart';

late Directory _tmp;

void main() {
  setUp(() => _tmp = Directory.systemTemp.createTempSync('web_template_test'));
  tearDown(() => _tmp.deleteSync(recursive: true));

  group('define files', () {
    test(
      'each --define-file becomes its -D lines in place, before later -Ds',
      () {
        final file = File('${_tmp.path}/app.version.defines')
          ..writeAsStringSync(
            '-DFLUTTER_BUILD_NAME=1.2.3\n-DFLUTTER_BUILD_NUMBER=45\n',
          );
        expect(
          expandDefineFiles([
            'js',
            '-Da=1',
            '--define-file=${file.path}',
            '-DFLUTTER_BUILD_NAME=x',
            'main.dart',
          ]),
          [
            'js',
            '-Da=1',
            '-DFLUTTER_BUILD_NAME=1.2.3',
            '-DFLUTTER_BUILD_NUMBER=45',
            '-DFLUTTER_BUILD_NAME=x',
            'main.dart',
          ],
        );
      },
    );

    test('an empty file adds nothing, and a value keeps its = and commas', () {
      final empty = File('${_tmp.path}/empty.defines')..writeAsStringSync('');
      final file = File('${_tmp.path}/v.defines')
        ..writeAsStringSync('-DK=a=b,c\n');
      expect(
        expandDefineFiles([
          'wasm',
          '--define-file=${empty.path}',
          '--define-file=${file.path}',
        ]),
        ['wasm', '-DK=a=b,c'],
      );
    });

    test('a line that is not -DKEY=VALUE fails, naming the file', () {
      final file = File('${_tmp.path}/bad.defines')
        ..writeAsStringSync('FLUTTER_BUILD_NAME=1\n');
      expect(
        () => expandDefineFiles(['js', '--define-file=${file.path}']),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('bad.defines'),
          ),
        ),
      );
    });
  });

  group('dart2js stable scheme', () {
    test(
      'snapshot args compile the entry and packages under org-dartlang-app across every root',
      () {
        const binRootUri = 'file:///execroot/_main/bazel-out/k8-fastbuild/bin/';
        const execRootUri = 'file:///execroot/_main/';
        final List<String> args = buildDart2JsSnapshotArgs(
          forwardArgs: [
            '--packages=/tmp/rewritten/package_config.json',
            '-Ddart.vm.product=true',
            '-o',
            'out.dill',
          ],
          rewrittenPkgPath: '/tmp/rewritten/package_config.json',
          rootUris: [binRootUri, execRootUri],
          normMainDart: 'pkg/lib/main.dart',
        );

        expect(args, contains('--multi-root-scheme=org-dartlang-app'));
        // The generated root first, so a generated file shadows a source at
        // the same workspace path, then the exec root the sources sit in.
        final List<String> roots = [
          for (final a in args)
            if (a.startsWith('--multi-root=')) a,
        ];
        expect(roots, [
          '--multi-root=$binRootUri',
          '--multi-root=$execRootUri',
        ]);
        expect(args, contains('--packages=/tmp/rewritten/package_config.json'));
        for (final a in args) {
          expect(a, isNot(contains('sandbox')));
        }
        expect(args.last, 'org-dartlang-app:///pkg/lib/main.dart');
      },
    );

    test('root URIs name the directory, the exec root as `.`', () {
      final cwd = Uri.directory(
        Directory.current.absolute.path,
      ).normalizePath().toString();
      expect(rootDirUri('.'), cwd);
      expect(
        rootDirUri('bazel-out/k8-fastbuild/bin'),
        '${cwd}bazel-out/k8-fastbuild/bin/',
      );
      expect(
        rootDirUri('file:///execroot/_main/bazel-out/k8-fastbuild/bin'),
        'file:///execroot/_main/bazel-out/k8-fastbuild/bin/',
      );
    });
  });

  group('read set', () {
    test('dart2js .deps name their file: reads only', () {
      expect(
        dart2JsDepsReads(
          'file:///execroot/_main/pkg/lib/main.dart\n'
          'org-dartlang-app:///pkg/lib/main.dart\n'
          'file:///execroot/_main/a%20b/lib/x.dart\n'
          '\n',
        ),
        ['/execroot/_main/pkg/lib/main.dart', '/execroot/_main/a b/lib/x.dart'],
      );
    });

    test('a dart2wasm depfile names its prerequisites, escapes decoded', () {
      expect(
        depfileReads(
          'out/main.dart.wasm: /e/pkg/lib/main.dart /e/a\\ b/x.dart \\\n'
          ' /e/bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart\n',
        ),
        [
          '/e/pkg/lib/main.dart',
          '/e/a b/x.dart',
          '/e/bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart',
        ],
      );
    });

    test('only declared inputs and the scratch directory may be read', () {
      final manifest = File('${_tmp.path}/app.web_inputs')
        ..writeAsStringSync(
          'pkg/lib/main.dart\n'
          'bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart\n'
          '# allowed-reads\n'
          'external/flutter_web_sdk/kernel/dart2js_platform.dill\n',
        );
      final Set<String> declared = readDeclaredInputs(manifest.path);
      expect(declared, {
        'pkg/lib/main.dart',
        'bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart',
        'external/flutter_web_sdk/kernel/dart2js_platform.dill',
      });
      expect(
        undeclaredWebReads(
          [
            '/e/pkg/lib/main.dart',
            '/e/pkg//lib/../lib/main.dart',
            '/e/bazel-out/k8-fastbuild/bin/pkg/lib/gen.dart',
            'external/flutter_web_sdk/kernel/dart2js_platform.dill',
            '/e/out/_dart2js_tmp/package_config.json',
            // Undeclared: a source no target lists, a stale output, a host file.
            '/e/pkg/lib/undeclared.dart',
            '/e/bazel-out/k8-fastbuild/bin/pkg/lib/stale.dart',
            '/etc/passwd',
          ],
          declared,
          cwdPath: '/e',
          scratchPath: '/e/out/_dart2js_tmp',
        ),
        [
          '/e/pkg/lib/undeclared.dart',
          '/e/bazel-out/k8-fastbuild/bin/pkg/lib/stale.dart',
          '/etc/passwd',
        ],
      );
    });
  });

  group('scrubDart2JsOutputs', () {
    test(
      'rewrites temp package_config.json, output-directory and cwd file URIs in .deps, .map, and .info.json',
      () {
        final fakeCwd = Directory('${_tmp.path}/execroot/_main')
          ..createSync(recursive: true);
        final outDir = Directory(
          '${fakeCwd.path}/bazel-out/k8-fastbuild/bin/pkg/app_dart2js_fallback',
        )..createSync(recursive: true);
        final tmpDir = Directory('${outDir.path}/_dart2js_tmp')
          ..createSync(recursive: true);

        const relPkgPath =
            'bazel-out/k8-fastbuild/bin/pkg/app.package_config.json';
        final origPkgFile = File('${fakeCwd.path}/$relPkgPath')
          ..parent.createSync(recursive: true)
          ..writeAsStringSync('{"configVersion":2,"packages":[]}');
        final rewrittenPkgFile = File('${tmpDir.path}/package_config.json')
          ..writeAsStringSync('{"configVersion":2,"packages":[]}');
        tmpDir.deleteSync(recursive: true);

        final cwdUri = Uri.directory(fakeCwd.path).toString();
        final binUri = '${cwdUri}bazel-out/k8-fastbuild/bin/';
        final rewrittenPkgUri = Uri.file(rewrittenPkgFile.path).toString();

        final depsFile = File('${outDir.path}/main.dart.js.deps')
          ..writeAsStringSync(
            '${cwdUri}pkg/lib/main.dart\n'
            '${binUri}pkg/lib/main.g.dart\n'
            '$rewrittenPkgUri\n'
            '${cwdUri}external/flutter_sdk/lib/core.dart\n'
            'org-dartlang-sdk:///lib/core/core.dart\n',
          );
        final mapFile = File('${outDir.path}/main.dart.js.map')
          ..writeAsStringSync(
            '{"sources":["org-dartlang-app:///pkg/lib/main.dart","${binUri}pkg/lib/other.dart"]}',
          );
        final infoFile = File('${outDir.path}/main.dart.js.info.json')
          ..writeAsStringSync(
            '{"compilationMoment": "2026-04-18 12:34:56.789012", '
            '"compilationDuration": 12345, '
            '"toJsonDuration": 678, '
            '"dumpInfoDuration": 90, '
            '"uri": "${cwdUri}pkg/lib/main.dart", '
            '"rel": "bazel-out/k8-fastbuild/bin/pkg/lib/main.g.dart"}',
          );

        scrubDart2JsOutputs(
          outDir,
          cwdPath: fakeCwd.path,
          tmpDirPath: tmpDir.path,
          packagesPath: origPkgFile.path,
          rewrittenPkgPath: rewrittenPkgFile.path,
        );

        final List<String> depsLines = depsFile
            .readAsStringSync()
            .split('\n')
            .where((l) => l.isNotEmpty)
            .toList();
        expect(
          depsLines,
          equals([
            'org-dartlang-app:///external/flutter_sdk/lib/core.dart',
            'org-dartlang-app:///pkg/app.package_config.json',
            'org-dartlang-app:///pkg/lib/main.dart',
            'org-dartlang-app:///pkg/lib/main.g.dart',
            'org-dartlang-sdk:///lib/core/core.dart',
          ]),
        );

        final String mapContent = mapFile.readAsStringSync();
        expect(
          mapContent,
          equals(
            '{"sources":["org-dartlang-app:///pkg/lib/main.dart","org-dartlang-app:///pkg/lib/other.dart"]}',
          ),
        );

        final String infoContent = infoFile.readAsStringSync();
        expect(infoContent, isNot(contains('file:')));
        expect(infoContent, isNot(contains('bazel-out')));
        expect(
          infoContent,
          contains('"compilationMoment": "1970-01-01 00:00:00.000000"'),
        );
        expect(infoContent, contains('"compilationDuration": 0'));
        expect(infoContent, contains('"toJsonDuration": 0'));
        expect(infoContent, contains('"dumpInfoDuration": 0'));
      },
    );
  });

  group('dart2wasm arg parsing', () {
    test('-O0 emits --optimization-level=0 without --phases=', () {
      final List<String> forwardArgs = parseDart2WasmArgs([
        '-O0',
        'web/main.dart',
      ]).forwardArgs;
      expect(forwardArgs, ['--optimization-level=0']);
      expect(forwardArgs.any((a) => a.startsWith('--phases=')), isFalse);
    });

    test('-O1, -O2, and -O4 emit --optimization-level=N and opt phase', () {
      for (final level in [1, 2, 4]) {
        final List<String> forwardArgs = parseDart2WasmArgs([
          '-O$level',
          'web/main.dart',
        ]).forwardArgs;
        expect(forwardArgs, [
          '--optimization-level=$level',
          '--phases=cfe,tfa,codegen,opt',
        ], reason: 'for -O$level');
      }
    });

    test('an unoptimized output stops the compile before the opt phase', () {
      for (final args in const [
        ['-O2', '--unoptimized-output=out/unopt/main.dart.wasm'],
        ['--unoptimized-output=out/unopt/main.dart.wasm', '-O2'],
      ]) {
        final ({
          String? packagesPath,
          String? outputWasm,
          String? unoptimizedWasm,
          String? mainDart,
          List<String> multiRoots,
          String? declaredInputs,
          bool noSourceMaps,
          List<String> extraOptions,
          List<String> forwardArgs,
        })
        parsed = parseDart2WasmArgs(args);
        expect(parsed.unoptimizedWasm, 'out/unopt/main.dart.wasm');
        expect(parsed.forwardArgs, [
          '--optimization-level=2',
          '--phases=cfe,tfa,codegen',
        ]);
      }
    });

    test('the optimizer step is the opt phase of the compiler itself', () {
      expect(
        wasmOptCompilerArgs([
          '-O2',
          '--strip-wasm',
          '--no-source-maps',
          '-o',
          'out/app_wasm/main.dart.wasm',
          'out/app_wasm_unoptimized/main.dart.wasm',
        ], wasmOpt: 'sdk/bin/utils/wasm-opt'),
        [
          '--platform=not_read_by_wasm_opt.dill',
          '--wasm-opt=sdk/bin/utils/wasm-opt',
          '--phases=opt',
          '--optimization-level=2',
          '--strip-wasm',
          '--no-source-maps',
          'out/app_wasm_unoptimized/main.dart.wasm',
          'out/app_wasm/main.dart.wasm',
        ],
      );
      expect(
        () => wasmOptCompilerArgs(['-O2', '-o', 'a.wasm'], wasmOpt: 'x'),
        throwsFormatException,
      );
    });

    test(
      'parses packages, multi-root, output, source-maps, extra options, and entrypoint',
      () {
        final ({
          String? packagesPath,
          String? outputWasm,
          String? unoptimizedWasm,
          String? mainDart,
          List<String> multiRoots,
          String? declaredInputs,
          bool noSourceMaps,
          List<String> extraOptions,
          List<String> forwardArgs,
        })
        parsed = parseDart2WasmArgs([
          '--packages=bazel-out/pkg/package_config.json',
          '--multi-root=bazel-out/k8-opt/bin',
          '--multi-root=.',
          '-o',
          'bazel-out/pkg/main.dart.wasm',
          '--no-source-maps',
          '--extra-compiler-option=--minify',
          '--extra-compiler-option=--strip-wasm',
          '-O2',
          '-Ddart.vm.product=true',
          'pkg/lib/main.dart',
        ]);

        expect(parsed.packagesPath, 'bazel-out/pkg/package_config.json');
        expect(parsed.multiRoots, ['bazel-out/k8-opt/bin', '.']);
        expect(parsed.outputWasm, 'bazel-out/pkg/main.dart.wasm');
        expect(parsed.unoptimizedWasm, isNull);
        expect(parsed.noSourceMaps, isTrue);
        expect(parsed.extraOptions, ['--minify', '--strip-wasm']);
        expect(parsed.mainDart, 'pkg/lib/main.dart');
        expect(parsed.forwardArgs, [
          '--no-source-maps',
          '--optimization-level=2',
          '--phases=cfe,tfa,codegen,opt',
          '-Ddart.vm.product=true',
        ]);
      },
    );
  });
}
