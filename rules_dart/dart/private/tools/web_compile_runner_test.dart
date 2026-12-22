import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'web_compile_runner.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('web_compile_runner_test_');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  test('prunes orphaned symlinks in <name>.proj/src and <name>.extpkgs before dart compile js', () {
    final realDir = Directory('${tmp.path}/real')..createSync(recursive: true);
    final realMain = File('${realDir.path}/main.dart')
      ..writeAsStringSync(
        "import 'helper.dart';\n"
        "import 'package:ext_pkg/ext.dart';\n"
        "void main() => print('\$greeting \$extValue');\n",
      );
    final realHelper = File('${realDir.path}/helper.dart')
      ..writeAsStringSync("const String greeting = 'hello';\n");
    final realExt = File('${realDir.path}/ext.dart')
      ..writeAsStringSync("const int extValue = 42;\n");
    final realOrphanExt = File('${realDir.path}/orphan_ext.dart')
      ..writeAsStringSync("const int orphanExt = 99;\n");

    final projDir = Directory('${tmp.path}/app.proj');
    final extDir = Directory('${tmp.path}/app.extpkgs');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
    Directory('${extDir.path}/ext_pkg/lib').createSync(recursive: true);

    File(
      '${projDir.path}/src/pkg/pubspec.yaml',
    ).writeAsStringSync('name: pkg\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n');
    Link('${projDir.path}/src/pkg/main.dart').createSync(realMain.path);
    Link('${projDir.path}/src/pkg/helper.dart').createSync(realHelper.path);
    Link('${extDir.path}/ext_pkg/lib/ext.dart').createSync(realExt.path);
    Link('${extDir.path}/ext_pkg/lib/orphan_ext.dart')
        .createSync(realOrphanExt.path);

    final pkgConfig = File('${projDir.path}/.dart_tool/package_config.json')
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
            {
              'name': 'ext_pkg',
              'rootUri': '../../app.extpkgs/ext_pkg',
              'packageUri': 'lib/',
            },
          ],
        }),
      );

    // Build 1: helper.dart and ext.dart are in manifests; orphan_ext.dart is not.
    File(
      '${projDir.path}/.dart_tool/src_manifest.txt',
    ).writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\npkg/helper.dart\n');
    File('${projDir.path}/.dart_tool/extpkgs_manifest.txt')
        .writeAsStringSync('ext_pkg/lib/ext.dart\n');

    final outJs = File('${tmp.path}/app.js');
    final outBuf = StringBuffer();
    final errBuf = StringBuffer();

    int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=app.proj',
        'compile',
        'js',
        '--multi-root-scheme=org-dartlang-root',
        '--multi-root=.',
        '--packages=org-dartlang-root:///app.proj/.dart_tool/package_config.json',
        '-o',
        outJs.path,
        'org-dartlang-root:///app.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, 0, reason: '$outBuf\n$errBuf');
    expect(outJs.existsSync(), isTrue);
    expect(
      FileSystemEntity.typeSync(
        '${extDir.path}/ext_pkg/lib/orphan_ext.dart',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );

    // Build 2 (incremental local): helper.dart is removed from srcs (and thus
    // from src_manifest.txt), but its symlink remains on disk in app.proj/src/pkg/.
    // Compilation must prune the orphaned symlink and fail just like a clean build.
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\n');
    expect(
      FileSystemEntity.typeSync(
        '${projDir.path}/src/pkg/helper.dart',
        followLinks: false,
      ),
      FileSystemEntityType.link,
    );

    outBuf.clear();
    errBuf.clear();
    code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=app.proj',
        'compile',
        'js',
        '--multi-root-scheme=org-dartlang-root',
        '--multi-root=.',
        '--packages=org-dartlang-root:///app.proj/.dart_tool/package_config.json',
        '-o',
        outJs.path,
        'org-dartlang-root:///app.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero);
    expect(
      FileSystemEntity.typeSync(
        '${projDir.path}/src/pkg/helper.dart',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
    expect(outJs.existsSync(), isFalse);
    expect(pkgConfig.existsSync(), isTrue);

    // Build 3 (incremental local): restore helper.dart to src_manifest.txt,
    // but remove ext.dart from extpkgs_manifest.txt while leaving its symlink
    // on disk in app.extpkgs/ext_pkg/lib/ext.dart.
    Link('${projDir.path}/src/pkg/helper.dart').createSync(realHelper.path);
    File(
      '${projDir.path}/.dart_tool/src_manifest.txt',
    ).writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\npkg/helper.dart\n');
    File('${projDir.path}/.dart_tool/extpkgs_manifest.txt')
        .writeAsStringSync('');
    expect(
      FileSystemEntity.typeSync(
        '${extDir.path}/ext_pkg/lib/ext.dart',
        followLinks: false,
      ),
      FileSystemEntityType.link,
    );

    outBuf.clear();
    errBuf.clear();
    code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=app.proj',
        'compile',
        'js',
        '--multi-root-scheme=org-dartlang-root',
        '--multi-root=.',
        '--packages=org-dartlang-root:///app.proj/.dart_tool/package_config.json',
        '-o',
        outJs.path,
        'org-dartlang-root:///app.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero);
    expect(
      FileSystemEntity.typeSync(
        '${extDir.path}/ext_pkg/lib/ext.dart',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
    expect(outJs.existsSync(), isFalse);
  });

  test('deletes the undeclared .deps sidecar while keeping the map', () {
    // Drives `runWebCompileRequest` with a stub compiler (a Dart script run
    // through the real `dart` binary) that writes the `<output>.js`,
    // `<output>.js.map` and `<output>.js.deps` sidecars a real `dart compile
    // js` writes. The `.deps` file carries absolute `file:` paths, so it is
    // never a declared output: the runner removes it before it exits while
    // the declared `.js` and `.js.map` stay.
    final projDir = Directory('${tmp.path}/sidecar.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
    File('${projDir.path}/src/pkg/main.dart')
        .writeAsStringSync('void main() {}\n');
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/main.dart\n');
    File('${projDir.path}/.dart_tool/package_config.json').writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
        ],
      }),
    );

    final stub = File('${tmp.path}/stub_compiler.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        'void main(List<String> args) {\n'
        '  final out = args[args.indexOf("-o") + 1];\n'
        "  File(out).writeAsStringSync('js');\n"
        "  File('\$out.map').writeAsStringSync('map');\n"
        "  File('\$out.deps').writeAsStringSync('deps');\n"
        '}\n',
      );
    final outJs = File('${tmp.path}/sidecar.js');
    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=sidecar.proj',
        stub.path,
        '-o',
        outJs.path,
        'sidecar.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, 0, reason: '$outBuf\n$errBuf');
    expect(outJs.existsSync(), isTrue, reason: 'the declared .js stays');
    expect(
      File('${outJs.path}.map').existsSync(),
      isTrue,
      reason: 'the declared .js.map stays',
    );
    expect(
      File('${outJs.path}.deps').existsSync(),
      isFalse,
      reason: 'the undeclared .deps sidecar is removed before exit',
    );
  });

  test('a sidecar that cannot be removed fails loudly', () {
    // Drives `runWebCompileRequest` with a stub compiler that leaves an
    // undeletable `<output>.js.deps` behind (a non-empty directory, which
    // `deleteSync` refuses). The runner must fail with a message naming the
    // path, never let the stray file survive silently.
    final projDir = Directory('${tmp.path}/stuck.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
    File('${projDir.path}/src/pkg/main.dart')
        .writeAsStringSync('void main() {}\n');
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/main.dart\n');
    File('${projDir.path}/.dart_tool/package_config.json').writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
        ],
      }),
    );

    final stub = File('${tmp.path}/stuck_compiler.dart')
      ..writeAsStringSync(
        "import 'dart:io';\n"
        'void main(List<String> args) {\n'
        '  final out = args[args.indexOf("-o") + 1];\n'
        "  File(out).writeAsStringSync('js');\n"
        "  File('\$out.map').writeAsStringSync('map');\n"
        "  Directory('\$out.deps').createSync();\n"
        "  File('\$out.deps/stale.txt').writeAsStringSync('stale');\n"
        '}\n',
      );
    final outJs = File('${tmp.path}/stuck.js');
    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=stuck.proj',
        stub.path,
        '-o',
        outJs.path,
        'stuck.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero, reason: '$outBuf\n$errBuf');
    expect(
      errBuf.toString(),
      contains('${outJs.path}.deps'),
      reason: 'the message names the leftover sidecar',
    );
    expect(
      Directory('${outJs.path}.deps').existsSync(),
      isTrue,
      reason: 'the leftover sidecar is reported, not hidden',
    );
  });

  test('never prunes without a manifest or when manifest is wildcard *', () {
    final projDir = Directory('${tmp.path}/nomani.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
    final f = File('${projDir.path}/src/pkg/a.dart')
      ..writeAsStringSync('void main() {}\n');

    expect(pruneOrphanedStagedFiles(projDir.path), isNull);
    expect(f.existsSync(), isTrue);

    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('*\n');
    expect(pruneOrphanedStagedFiles(projDir.path), isNull);
    expect(f.existsSync(), isTrue);
  });

  test('prunes orphaned symlinks before dart compile wasm', () {
    final realDir = Directory('${tmp.path}/real_wasm')
      ..createSync(recursive: true);
    final realMain = File('${realDir.path}/main.dart')
      ..writeAsStringSync(
        "import 'helper.dart';\n"
        "void main() => print(greeting);\n",
      );
    final realHelper = File('${realDir.path}/helper.dart')
      ..writeAsStringSync("const String greeting = 'wasm';\n");

    final projDir = Directory('${tmp.path}/wasm_app.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);

    File(
      '${projDir.path}/src/pkg/pubspec.yaml',
    ).writeAsStringSync('name: pkg\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n');
    Link('${projDir.path}/src/pkg/main.dart').createSync(realMain.path);
    Link('${projDir.path}/src/pkg/helper.dart').createSync(realHelper.path);

    File('${projDir.path}/.dart_tool/package_config.json').writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
        ],
      }),
    );

    // Simulate incremental local build where helper.dart was removed from srcs
    // (and thus from src_manifest.txt), leaving its symlink in wasm_app.proj/src/pkg/.
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\n');
    File('${projDir.path}/.dart_tool/extpkgs_manifest.txt')
        .writeAsStringSync('');

    final outWasm = File('${tmp.path}/wasm_app.wasm');
    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=wasm_app.proj',
        'compile',
        'wasm',
        '-E--multi-root-scheme=org-dartlang-root',
        '-E--multi-root=.',
        '--packages=org-dartlang-root:///wasm_app.proj/.dart_tool/package_config.json',
        '-o',
        outWasm.path,
        'org-dartlang-root:///wasm_app.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero);
    expect(
      FileSystemEntity.typeSync(
        '${projDir.path}/src/pkg/helper.dart',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
    expect(outWasm.existsSync(), isFalse);
  });

  test('refuses a staged source with a file: import before compiling', () {
    final projDir = Directory('${tmp.path}/file_app.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);

    File('${projDir.path}/src/pkg/main.dart').writeAsStringSync(
      "import 'file:///proc/self/cwd/pkg/lib/secret.dart';\n"
      'void main() => print(secretValue);\n',
    );
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/main.dart\n');

    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=file_app.proj',
        'compile',
        'js',
        '-o',
        '${tmp.path}/file_app.js',
        'org-dartlang-root:///file_app.proj/src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero);
    expect(
      errBuf.toString(),
      contains(
        "import 'file:///proc/self/cwd/pkg/lib/secret.dart' "
        'is not a declared input',
      ),
    );
    expect(File('${tmp.path}/file_app.js').existsSync(), isFalse);
  });

  test('refuses triple-quoted directive URIs before compiling', () {
    // The compile is rooted at the staged project (the argv shape
    // `dart_web_application.bzl` emits): the multi-root names the `.proj`
    // directory, and the package config and entrypoint are addressed under it.
    final projDir = Directory('${tmp.path}/tq_app.proj');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);

    File('${projDir.path}/src/pkg/main.dart').writeAsStringSync(
      "import '''   \n/secret/s.dart''';\n"
      'void main() => print(hostSecret);\n',
    );
    File('${projDir.path}/src/pkg/evil_export.dart')
        .writeAsStringSync("export r'''\t\n/secret/s.dart''';\n");
    File('${projDir.path}/src/pkg/missing.dart')
        .writeAsStringSync("import 'nosuch.dart';\n");
    File('${projDir.path}/.dart_tool/src_manifest.txt').writeAsStringSync(
      'pkg/main.dart\npkg/evil_export.dart\npkg/missing.dart\n',
    );

    final outBuf = StringBuffer();
    final errBuf = StringBuffer();
    final int code = runWebCompileRequest(
      [
        '--dart=${Platform.resolvedExecutable}',
        '--project=tq_app.proj',
        'compile',
        'js',
        '--multi-root-scheme=org-dartlang-root',
        '--multi-root=tq_app.proj/',
        '--packages=org-dartlang-root:///.dart_tool/package_config.json',
        '-o',
        '${tmp.path}/tq_app.js',
        'org-dartlang-root:///src/pkg/main.dart',
      ],
      outSink: outBuf,
      errSink: errBuf,
      workingDirectory: tmp.path,
    );
    expect(code, isNonZero);
    expect(
      errBuf.toString(),
      contains("import '   \n/secret/s.dart' is not a declared input"),
    );
    expect(
      errBuf.toString(),
      contains("export '\t\n/secret/s.dart' is not a declared input"),
    );
    expect(
      errBuf.toString(),
      contains("import 'nosuch.dart' is not a declared input"),
    );
    expect(File('${tmp.path}/tq_app.js').existsSync(), isFalse);
  });

  test('an unreadable package config skips the extpkgs prune', () {
    // Drives `_referencedExtPackages` with configs it cannot use: malformed
    // JSON (`FormatException`) and a config path that cannot be read
    // (`FileSystemException`). Both read as no referenced packages, so the
    // extpkgs prune is skipped while `src/` orphans are still pruned.
    for (final String? config in ['{oops', null]) {
      final tag = config == null ? 'unreadable' : 'malformed';
      final projDir = Directory('${tmp.path}/${tag}_app.proj');
      final extDir = Directory('${tmp.path}/${tag}_app.extpkgs');
      Directory('${projDir.path}/src/pkg').createSync(recursive: true);
      Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
      Directory('${extDir.path}/orphan_pkg/lib').createSync(recursive: true);
      File('${projDir.path}/src/pkg/pubspec.yaml')
          .writeAsStringSync('name: pkg\n');
      File('${projDir.path}/src/pkg/main.dart')
          .writeAsStringSync('void main() {}\n');
      File('${projDir.path}/src/pkg/orphan.dart')
          .writeAsStringSync('void orphan() {}\n');
      File('${extDir.path}/orphan_pkg/lib/o.dart')
          .writeAsStringSync('void o() {}\n');
      File('${projDir.path}/.dart_tool/src_manifest.txt')
          .writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\n');
      if (config == null) {
        Directory('${projDir.path}/.dart_tool/package_config.json')
            .createSync();
      } else {
        File('${projDir.path}/.dart_tool/package_config.json')
            .writeAsStringSync(config);
      }

      final Set<String>? allowed = pruneOrphanedStagedFiles(projDir.path);
      expect(allowed, contains('pkg/main.dart'));
      expect(
        File('${projDir.path}/src/pkg/orphan.dart').existsSync(),
        isFalse,
        reason: '$tag config still prunes unlisted src files',
      );
      expect(
        File('${extDir.path}/orphan_pkg/lib/o.dart').existsSync(),
        isTrue,
        reason:
            '$tag config names no referenced packages, so nothing '
            'is pruned from extpkgs',
      );
    }
  });

  test('a valid package config prunes unreferenced extpkgs', () {
    final projDir = Directory('${tmp.path}/valid_app.proj');
    final extDir = Directory('${tmp.path}/valid_app.extpkgs');
    Directory('${projDir.path}/src/pkg').createSync(recursive: true);
    Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
    Directory('${extDir.path}/kept_pkg/lib').createSync(recursive: true);
    Directory('${extDir.path}/orphan_pkg/lib').createSync(recursive: true);
    File('${projDir.path}/src/pkg/pubspec.yaml')
        .writeAsStringSync('name: pkg\n');
    File('${projDir.path}/src/pkg/main.dart')
        .writeAsStringSync('void main() {}\n');
    File('${extDir.path}/kept_pkg/lib/k.dart')
        .writeAsStringSync('void k() {}\n');
    File('${extDir.path}/orphan_pkg/lib/o.dart')
        .writeAsStringSync('void o() {}\n');
    File('${projDir.path}/.dart_tool/src_manifest.txt')
        .writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\n');
    File('${projDir.path}/.dart_tool/package_config.json').writeAsStringSync(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
          {
            'name': 'kept_pkg',
            'rootUri': '../../valid_app.extpkgs/kept_pkg',
            'packageUri': 'lib/',
          },
        ],
      }),
    );

    pruneOrphanedStagedFiles(projDir.path);
    expect(File('${extDir.path}/kept_pkg/lib/k.dart').existsSync(), isTrue);
    expect(
      FileSystemEntity.typeSync(
        '${extDir.path}/orphan_pkg',
        followLinks: false,
      ),
      FileSystemEntityType.notFound,
    );
  });

  group('--output-dir and copy mode', () {
    Directory stageMinimalProject(String name) {
      final projDir = Directory('${tmp.path}/$name.proj');
      Directory('${projDir.path}/src/pkg').createSync(recursive: true);
      Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
      File('${projDir.path}/src/pkg/main.dart')
          .writeAsStringSync('void main() {}\n');
      File('${projDir.path}/.dart_tool/src_manifest.txt')
          .writeAsStringSync('pkg/main.dart\n');
      File('${projDir.path}/.dart_tool/package_config.json').writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
          ],
        }),
      );
      return projDir;
    }

    test('cleans stale files in --output-dir and stays silent without deferred parts', () {
      stageMinimalProject('clean_dir');
      final webDir = Directory('${tmp.path}/app.web')..createSync();
      File('${webDir.path}/app.js_1.part.js').writeAsStringSync('stale');
      Directory('${webDir.path}/stale_sub').createSync();
      File('${webDir.path}/stale_sub/old.txt').writeAsStringSync('old');

      final stub = File('${tmp.path}/stub_clean.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          '  final out = args[args.indexOf("-o") + 1];\n'
          "  File(out).writeAsStringSync('js');\n"
          "  File('\$out.map').writeAsStringSync('map');\n"
          "  File('\$out.deps').writeAsStringSync('deps');\n"
          '}\n',
        );

      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int code = runWebCompileRequest(
        [
          '--dart=${Platform.resolvedExecutable}',
          '--project=clean_dir.proj',
          '--output-dir=app.web',
          stub.path,
          '-o',
          'app.web/app.js',
          'clean_dir.proj/src/pkg/main.dart',
        ],
        outSink: outBuf,
        errSink: errBuf,
        workingDirectory: tmp.path,
      );

      expect(code, 0, reason: '$outBuf\n$errBuf');
      expect(errBuf.toString(), isEmpty);
      expect(File('${webDir.path}/app.js').existsSync(), isTrue);
      expect(File('${webDir.path}/app.js.map').existsSync(), isTrue);
      expect(File('${webDir.path}/app.js.deps').existsSync(), isFalse);
      expect(File('${webDir.path}/app.js_1.part.js').existsSync(), isFalse);
      expect(Directory('${webDir.path}/stale_sub').existsSync(), isFalse);
    });

    test('creates nested output parents and accepts deferred parts in default outputs', () {
      stageMinimalProject('nested_out');
      final precompiled = Directory('${tmp.path}/web_test.precompiled')
        ..createSync();
      final stub = File('${tmp.path}/stub_nested.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          '  final out = args[args.indexOf("-o") + 1];\n'
          "  File(out).writeAsStringSync('js');\n"
          "  File('\$out.map').writeAsStringSync('map');\n"
          "  File('\$out.deps').writeAsStringSync('deps');\n"
          "  File('\${out}_1.part.js').writeAsStringSync('part');\n"
          '}\n',
        );

      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int code = runWebCompileRequest(
        [
          '--dart=${Platform.resolvedExecutable}',
          '--project=nested_out.proj',
          '--output-dir=web_test.precompiled',
          '--deferred-in-default-outputs',
          stub.path,
          '-o',
          'web_test.precompiled/test/nested_test.dart.browser_test.dart.js',
          'nested_out.proj/src/pkg/main.dart',
        ],
        outSink: outBuf,
        errSink: errBuf,
        workingDirectory: tmp.path,
      );

      expect(code, 0, reason: '$outBuf\n$errBuf');
      expect(errBuf.toString(), isEmpty);
      final js =
          '${precompiled.path}/test/nested_test.dart.browser_test.dart.js';
      expect(File(js).existsSync(), isTrue);
      expect(File('$js.map').existsSync(), isTrue);
      expect(File('$js.deps').existsSync(), isFalse);
      expect(File('${js}_1.part.js').existsSync(), isTrue);
    });

    test('emits one sorted warning naming JS deferred parts and web_dir output group', () {
      stageMinimalProject('js_def');
      final stub = File('${tmp.path}/stub_js_def.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          '  final out = args[args.indexOf("-o") + 1];\n'
          "  File(out).writeAsStringSync('js');\n"
          "  File('\$out.map').writeAsStringSync('map');\n"
          "  File('\$out.deps').writeAsStringSync('deps');\n"
          "  File('\${out}_10.part.js').writeAsStringSync('part10');\n"
          "  File('\${out}_2.part.js').writeAsStringSync('part2');\n"
          "  File('\${out}_1.part.js').writeAsStringSync('part1');\n"
          "  File('\${out}_1.part.js.map').writeAsStringSync('part1map');\n"
          '}\n',
        );

      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int code = runWebCompileRequest(
        [
          '--dart=${Platform.resolvedExecutable}',
          '--project=js_def.proj',
          '--output-dir=js_def.web',
          stub.path,
          '-o',
          'js_def.web/app.js',
          'js_def.proj/src/pkg/main.dart',
        ],
        outSink: outBuf,
        errSink: errBuf,
        workingDirectory: tmp.path,
      );

      expect(code, 0, reason: '$outBuf\n$errBuf');
      final List<String> lines = errBuf
          .toString()
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('web_dir'));
      expect(
        lines.single,
        contains('app.js_1.part.js, app.js_10.part.js, app.js_2.part.js'),
      );
      expect(File('${tmp.path}/js_def.web/app.js.deps').existsSync(), isFalse);
      expect(
        File('${tmp.path}/js_def.web/app.js_1.part.js.map').existsSync(),
        isTrue,
      );
    });

    test('deletes all *.deps and *.unopt.wasm sidecars and warns on sorted WASM modules', () {
      stageMinimalProject('wasm_def');
      final stub = File('${tmp.path}/stub_wasm_def.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          '  final out = args[args.indexOf("-o") + 1];\n'
          "  final stem = out.substring(0, out.length - '.wasm'.length);\n"
          "  File(out).writeAsStringSync('wasm');\n"
          "  File('\$stem.mjs').writeAsStringSync('mjs');\n"
          "  File('\$stem.support.js').writeAsStringSync('support');\n"
          "  File('\$out.map').writeAsStringSync('map');\n"
          "  File('\$out.deps').writeAsStringSync('deps');\n"
          "  File('\$stem.unopt.wasm').writeAsStringSync('unopt');\n"
          "  File('\${stem}_module2.wasm').writeAsStringSync('mod2');\n"
          "  File('\${stem}_module1.wasm').writeAsStringSync('mod1');\n"
          "  File('\${stem}_module1.unopt.wasm').writeAsStringSync('unopt1');\n"
          "  File('\${stem}_module2.unopt.wasm').writeAsStringSync('unopt2');\n"
          "  File('\${stem}_module1.wasm.deps').writeAsStringSync('mod1deps');\n"
          "  File('\${stem}_module1.wasm.map').writeAsStringSync('mod1map');\n"
          '}\n',
        );

      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int code = runWebCompileRequest(
        [
          '--dart=${Platform.resolvedExecutable}',
          '--project=wasm_def.proj',
          '--output-dir=wasm_def.web',
          stub.path,
          '-o',
          'wasm_def.web/app_wasm.wasm',
          'wasm_def.proj/src/pkg/main.dart',
        ],
        outSink: outBuf,
        errSink: errBuf,
        workingDirectory: tmp.path,
      );

      expect(code, 0, reason: '$outBuf\n$errBuf');
      final List<String> lines = errBuf
          .toString()
          .trim()
          .split('\n')
          .where((line) => line.isNotEmpty)
          .toList();
      expect(lines, hasLength(1));
      expect(lines.single, contains('web_dir'));
      expect(
        lines.single,
        contains('app_wasm_module1.wasm, app_wasm_module2.wasm'),
      );

      final webDir = '${tmp.path}/wasm_def.web';
      expect(File('$webDir/app_wasm.wasm').existsSync(), isTrue);
      expect(File('$webDir/app_wasm.mjs').existsSync(), isTrue);
      expect(File('$webDir/app_wasm.support.js').existsSync(), isTrue);
      expect(File('$webDir/app_wasm.wasm.map').existsSync(), isTrue);
      expect(File('$webDir/app_wasm_module1.wasm').existsSync(), isTrue);
      expect(File('$webDir/app_wasm_module2.wasm').existsSync(), isTrue);
      expect(File('$webDir/app_wasm_module1.wasm.map').existsSync(), isTrue);

      expect(File('$webDir/app_wasm.wasm.deps').existsSync(), isFalse);
      expect(File('$webDir/app_wasm.unopt.wasm').existsSync(), isFalse);
      expect(File('$webDir/app_wasm_module1.unopt.wasm').existsSync(), isFalse);
      expect(File('$webDir/app_wasm_module2.unopt.wasm').existsSync(), isFalse);
      expect(File('$webDir/app_wasm_module1.wasm.deps').existsSync(), isFalse);
    });

    test(
      'WASM without deferred modules deletes .unopt.wasm and stays silent',
      () {
        stageMinimalProject('wasm_nodef');
        final stub = File('${tmp.path}/stub_wasm_nodef.dart')
          ..writeAsStringSync(
            "import 'dart:io';\n"
            'void main(List<String> args) {\n'
            '  final out = args[args.indexOf("-o") + 1];\n'
            "  final stem = out.substring(0, out.length - '.wasm'.length);\n"
            "  File(out).writeAsStringSync('wasm');\n"
            "  File('\$stem.mjs').writeAsStringSync('mjs');\n"
            "  File('\$stem.support.js').writeAsStringSync('support');\n"
            "  File('\$stem.unopt.wasm').writeAsStringSync('unopt');\n"
            '}\n',
          );

        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        final int code = runWebCompileRequest(
          [
            '--dart=${Platform.resolvedExecutable}',
            '--project=wasm_nodef.proj',
            '--output-dir=wasm_nodef.web',
            stub.path,
            '-o',
            'wasm_nodef.web/app_wasm.wasm',
            'wasm_nodef.proj/src/pkg/main.dart',
          ],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );

        expect(code, 0, reason: '$outBuf\n$errBuf');
        expect(errBuf.toString(), isEmpty);
        expect(
          File('${tmp.path}/wasm_nodef.web/app_wasm.unopt.wasm').existsSync(),
          isFalse,
        );
      },
    );

    test('undeletable sidecar in --output-dir fails loudly', () {
      stageMinimalProject('stuck_dir');
      final stub = File('${tmp.path}/stub_stuck_dir.dart')
        ..writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          '  final out = args[args.indexOf("-o") + 1];\n'
          "  final stem = out.substring(0, out.length - '.wasm'.length);\n"
          "  File(out).writeAsStringSync('wasm');\n"
          "  Directory('\${stem}_module1.unopt.wasm').createSync();\n"
          "  File('\${stem}_module1.unopt.wasm/lock').writeAsStringSync('x');\n"
          '}\n',
        );

      final outBuf = StringBuffer();
      final errBuf = StringBuffer();
      final int code = runWebCompileRequest(
        [
          '--dart=${Platform.resolvedExecutable}',
          '--project=stuck_dir.proj',
          '--output-dir=stuck_dir.web',
          stub.path,
          '-o',
          'stuck_dir.web/app_wasm.wasm',
          'stuck_dir.proj/src/pkg/main.dart',
        ],
        outSink: outBuf,
        errSink: errBuf,
        workingDirectory: tmp.path,
      );

      expect(code, isNonZero);
      expect(errBuf.toString(), contains('app_wasm_module1.unopt.wasm'));
    });

    test(
      'copy subcommand copies expected files and fails loudly if missing',
      () {
        final webDir = Directory('${tmp.path}/copy.web')..createSync();
        File('${webDir.path}/app.js').writeAsBytesSync([1, 2, 3, 4]);
        File('${webDir.path}/app.js.map').writeAsStringSync('{"version":3}');
        File('${webDir.path}/app.js_1.part.js').writeAsStringSync('part1');

        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        int code = runWebCompileRequest(
          [
            'copy',
            '--from-dir=copy.web',
            'app.js=copied/app.js',
            'app.js.map=copied/app.js.map',
          ],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );

        expect(code, 0, reason: '$outBuf\n$errBuf');
        expect(outBuf.toString(), isEmpty);
        expect(errBuf.toString(), isEmpty);
        expect(
          File('${tmp.path}/copied/app.js').readAsBytesSync(),
          equals([1, 2, 3, 4]),
        );
        expect(
          File('${tmp.path}/copied/app.js.map').readAsStringSync(),
          equals('{"version":3}'),
        );

        outBuf.clear();
        errBuf.clear();
        code = runWebCompileRequest(
          [
            'copy',
            '--from-dir=copy.web',
            'app.js=copied/app2.js',
            'missing.js=copied/missing.js',
          ],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );
        expect(code, isNonZero);
        expect(errBuf.toString(), contains('missing.js'));

        outBuf.clear();
        errBuf.clear();
        code = runWebCompileRequest(
          ['copy', '--from-dir=copy.web', '../escape.js=copied/escape.js'],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );
        expect(code, isNonZero);
        expect(errBuf.toString(), contains('invalid relative source path'));
      },
    );

    test(
      'real dart compile js emits sorted deferred warning and cleans .deps',
      () {
        final projDir = Directory('${tmp.path}/real_def.proj');
        Directory('${projDir.path}/src/pkg').createSync(recursive: true);
        Directory('${projDir.path}/.dart_tool').createSync(recursive: true);
        File('${projDir.path}/src/pkg/pubspec.yaml').writeAsStringSync(
          'name: pkg\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n',
        );
        File('${projDir.path}/src/pkg/deferred_lib.dart')
            .writeAsStringSync("String deferredText() => 'deferred-ok';\n");
        File('${projDir.path}/src/pkg/main.dart').writeAsStringSync(
          "import 'deferred_lib.dart' deferred as d;\n"
          'Future<void> main() async {\n'
          '  await d.loadLibrary();\n'
          '  print(d.deferredText());\n'
          '}\n',
        );
        File('${projDir.path}/.dart_tool/src_manifest.txt').writeAsStringSync(
          'pkg/pubspec.yaml\npkg/main.dart\npkg/deferred_lib.dart\n',
        );
        File(
          '${projDir.path}/.dart_tool/package_config.json',
        ).writeAsStringSync(
          jsonEncode({
            'configVersion': 2,
            'packages': [
              {'name': 'pkg', 'rootUri': '../src/pkg', 'packageUri': 'lib/'},
            ],
          }),
        );

        final outBuf = StringBuffer();
        final errBuf = StringBuffer();
        final int code = runWebCompileRequest(
          [
            '--dart=${Platform.resolvedExecutable}',
            '--project=real_def.proj',
            '--output-dir=real_def.web',
            'compile',
            'js',
            '--multi-root-scheme=org-dartlang-root',
            '--multi-root=.',
            '--packages=org-dartlang-root:///real_def.proj/.dart_tool/package_config.json',
            '-o',
            'real_def.web/real_def.js',
            'org-dartlang-root:///real_def.proj/src/pkg/main.dart',
          ],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );

        expect(code, 0, reason: '$outBuf\n$errBuf');
        final webDir = Directory('${tmp.path}/real_def.web');
        final List<String> names = webDir
            .listSync(followLinks: false)
            .map((e) => e.uri.pathSegments.last)
            .toList();
        expect(names, contains('real_def.js'));
        expect(names, contains('real_def.js_1.part.js'));
        expect(names.any((n) => n.endsWith('.deps')), isFalse);
        expect(errBuf.toString(), contains('real_def.js_1.part.js'));
        expect(errBuf.toString(), contains('web_dir'));

        // Incremental local build: remove the deferred import and recompile
        // into the same --output-dir. Stale .part.js files must be cleaned
        // before compiling, and no warning may be emitted.
        File('${projDir.path}/src/pkg/main.dart')
            .writeAsStringSync("void main() => print('no-deferred');\n");
        File('${projDir.path}/.dart_tool/src_manifest.txt')
            .writeAsStringSync('pkg/pubspec.yaml\npkg/main.dart\n');
        outBuf.clear();
        errBuf.clear();
        final int code2 = runWebCompileRequest(
          [
            '--dart=${Platform.resolvedExecutable}',
            '--project=real_def.proj',
            '--output-dir=real_def.web',
            'compile',
            'js',
            '--no-source-maps',
            '--multi-root-scheme=org-dartlang-root',
            '--multi-root=.',
            '--packages=org-dartlang-root:///real_def.proj/.dart_tool/package_config.json',
            '-o',
            'real_def.web/real_def.js',
            'org-dartlang-root:///real_def.proj/src/pkg/main.dart',
          ],
          outSink: outBuf,
          errSink: errBuf,
          workingDirectory: tmp.path,
        );

        expect(code2, 0, reason: '$outBuf\n$errBuf');
        expect(errBuf.toString(), isEmpty);
        final List<String> namesAfter = webDir
            .listSync(followLinks: false)
            .map((e) => e.uri.pathSegments.last)
            .toList();
        expect(namesAfter, equals(['real_def.js']));
      },
    );
  });
}
