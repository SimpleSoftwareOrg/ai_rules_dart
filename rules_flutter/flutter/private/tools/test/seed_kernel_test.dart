// Tagged `runfiles`: `seed_kernel` imports `package:rules_flutter_kernel_seed`,
// which Bazel supplies via the `:kernel_seed` dep its `dart_test` declares.
// A bare `dart test` resolves only this package's pubspec, where that import
// does not exist, so the file fails to load rather than failing a test.
// Coverage comes from //flutter/private/tools:seed_kernel_test.
@Tags(['runfiles'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:rules_flutter_kernel_seed/kernel_seed.dart';
import 'package:test/test.dart';

import '../seed_kernel.dart';

class _Source {
  _Source(this.uri, {this.text = ''});

  final String uri;
  final String text;
  final List<int> lines = const <int>[0];
}

Uint8List _writeKernel(List<_Source> sources) {
  final b = BytesBuilder();
  void u32(int v) =>
      b.add(<int>[v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]);
  void u30(int v) {
    if (v < 0x80) {
      b.addByte(v);
    } else if (v < 0x4000) {
      b.add(<int>[v >> 8 | 0x80, v & 0xFF]);
    } else {
      b.add(<int>[v >> 24 | 0xC0, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]);
    }
  }

  void bytes(List<int> s) {
    u30(s.length);
    b.add(s);
  }

  void pad8() {
    while (b.length % 8 != 0) {
      b.addByte(0);
    }
  }

  // Minimal 24-byte library section (magic + 20 bytes).
  b.add(<int>[
    0x90, 0xAB, 0xCD, 0xEF, 0, 0, 0, 138, //
    for (var i = 0; i < 16; i++) i + 10,
  ]);
  final int sourceTable = b.length;
  u32(sources.length);
  final offsets = <int>[];
  for (final s in sources) {
    offsets.add(b.length);
    bytes(utf8.encode(s.uri));
    bytes(utf8.encode(s.text));
    u30(s.lines.length);
    s.lines.forEach(u30);
    bytes(const <int>[]);
    u30(0);
  }
  offsets.forEach(u32);
  final int constantTable = b.length;
  b.add(<int>[1, 2, 3, 4]);
  final int constantIndex = b.length;
  b.add(<int>[5, 6, 7, 8]);
  final int linkTable = b.length;
  u30(0);
  pad8();
  final int payloads = b.length;
  b.add(<int>[9, 9, 9, 9, 9, 9, 9, 9]);
  final int mappings = b.length;
  b.add(<int>[11, 12]);
  final int stringTable = b.length;
  b.add(<int>[13, 14]);
  final int indexOffset = b.length;
  const libraryCount = 1;
  const int fields = 9 + libraryCount + 1 + 2;
  while ((b.length + fields * 4) % 8 != 0) {
    b.addByte(0);
  }
  <int>[
    sourceTable,
    constantTable,
    constantIndex,
    linkTable,
    payloads,
    mappings,
    stringTable,
    indexOffset,
    42,
    8,
    sourceTable,
    libraryCount,
  ].forEach(u32);
  u32(b.length + 4);
  return b.takeBytes();
}

Map<String, String> _readSourceTexts(Uint8List bytes) {
  final int n = bytes.length;
  int u32At(int o) =>
      bytes[o] << 24 | bytes[o + 1] << 16 | bytes[o + 2] << 8 | bytes[o + 3];
  final int libraryCount = u32At(n - 8);
  final int indexStart = n - (9 + libraryCount + 1 + 2) * 4;
  final int sourceTable = u32At(indexStart);
  int o = sourceTable + 4;
  int u30() {
    final int b = bytes[o++];
    if (b & 0x80 == 0) return b;
    if (b & 0x40 == 0) return (b & 0x3F) << 8 | bytes[o++];
    return (b & 0x3F) << 24 | bytes[o++] << 16 | bytes[o++] << 8 | bytes[o++];
  }

  String str() {
    final int len = u30();
    o += len;
    return utf8.decode(bytes.sublist(o - len, o));
  }

  final int count = u32At(sourceTable);
  final out = <String, String>{};
  for (var i = 0; i < count; i++) {
    final String uri = str();
    final String text = str();
    final int lines = u30();
    for (var j = 0; j < lines; j++) {
      u30();
    }
    str();
    final int cov = u30();
    for (var j = 0; j < cov; j++) {
      u30();
    }
    out[uri] = text;
  }
  return out;
}

void main() {
  late Directory tmp;
  late String root;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('seed_kernel_test');
    root = tmp.resolveSymbolicLinksSync();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('parseSeedKernelArgs expands @paramfile and validates flags', () {
    final param = File('$root/args.params')
      ..writeAsStringSync(
        '--app-package=\n'
        '--source\n1\tlib/main.dart\tlib/main.dart\n'
        '--path-package=counter_lib=packages/counter_lib\n\n',
      );
    final SeedKernelArgs parsed = parseSeedKernelArgs(<String>[
      '--kernel',
      'in.dill',
      '--package-config',
      'pkg.json',
      '--output',
      'out.dill',
      '@${param.path}',
    ]);
    expect(parsed.kernelPath, 'in.dill');
    expect(parsed.packageConfigPath, 'pkg.json');
    expect(parsed.outputPath, 'out.dill');
    expect(parsed.appPackage, isEmpty);
    expect(parsed.pathPackages, <String, String>{
      'counter_lib': 'packages/counter_lib',
    });
    expect(parsed.sources, hasLength(1));
    expect(parsed.sources.single.isSource, isTrue);
    expect(parsed.sources.single.shortPath, 'lib/main.dart');

    expect(
      () => parseSeedKernelArgs(<String>['--kernel', 'in.dill']),
      throwsFormatException,
    );
    expect(
      () => parseSeedKernelArgs(<String>['--unknown']),
      throwsFormatException,
    );
  });

  test('runSeedKernel rewrites workspace, external, generated, and path package URIs', () {
    final ws = '$root/ws';
    final ob = '$root/ob';
    final realExecRoot = '$ob/execroot/_main';
    final sandboxExecRoot = '$ob/sandbox/linux-sandbox/1/execroot/_main';

    void write(String path, String content) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    }

    // Real workspace files.
    write('$ws/lib/main.dart', '// ws main\n');
    write('$ws/packages/counter_lib/lib/counter_lib.dart', '// path lib\n');
    // Unpatched hub spoke links into workspace.
    Link('$ob/external/deps__counter_lib/lib/counter_lib.dart').createSync(
      '$ws/packages/counter_lib/lib/counter_lib.dart',
      recursive: true,
    );
    // Patched hub spoke holds its own file rather than linking into workspace.
    write(
      '$ob/external/deps__patched_lib/lib/patched_lib.dart',
      '// patched\n',
    );
    // Normal external repo.
    write('$ob/external/deps__flutter/lib/widgets.dart', '// widgets\n');
    write(
      '$ob/external/deps__flutter/lib/src/dart_plugin_registrant.dart',
      '// registrant\n',
    );
    // External module with generated source.
    write('$ob/external/ext_mod+/lib/checked.dart', '// ext checked\n');
    write(
      '$realExecRoot/bazel-out/android_x86_64-dbg/bin/external/ext_mod+/lib/gen.dart',
      '// ext gen\n',
    );
    // Main-repo generated source.
    write(
      '$realExecRoot/bazel-out/android_x86_64-dbg/bin/lib/l10n/strings.dart',
      '// l10n\n',
    );

    // Real execroot links/files + sandbox symlinks.
    Link('$realExecRoot/lib/main.dart').createSync(
      '$ws/lib/main.dart',
      recursive: true,
    );
    Link('$realExecRoot/external/deps__flutter/lib/widgets.dart').createSync(
      '$ob/external/deps__flutter/lib/widgets.dart',
      recursive: true,
    );
    Link(
      '$realExecRoot/external/deps__flutter/lib/src/dart_plugin_registrant.dart',
    ).createSync(
      '$ob/external/deps__flutter/lib/src/dart_plugin_registrant.dart',
      recursive: true,
    );
    Link('$realExecRoot/external/deps__counter_lib/lib/counter_lib.dart')
        .createSync(
          '$ob/external/deps__counter_lib/lib/counter_lib.dart',
          recursive: true,
        );
    Link('$realExecRoot/external/deps__patched_lib/lib/patched_lib.dart')
        .createSync(
          '$ob/external/deps__patched_lib/lib/patched_lib.dart',
          recursive: true,
        );
    Link('$realExecRoot/external/ext_mod+/lib/checked.dart').createSync(
      '$ob/external/ext_mod+/lib/checked.dart',
      recursive: true,
    );

    const cfgRel = 'bazel-out/android_x86_64-dbg/bin/app.package_config.json';
    write(
      '$realExecRoot/$cfgRel',
      jsonEncode(<String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'counter',
            'rootUri': 'org-dartlang-app:///',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'flutter',
            'rootUri': 'org-dartlang-app:///external/deps__flutter',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'counter_lib',
            'rootUri': 'org-dartlang-app:///external/deps__counter_lib',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'patched_lib',
            'rootUri': 'org-dartlang-app:///external/deps__patched_lib',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'ext_mod',
            'rootUri': 'org-dartlang-app:///external/ext_mod+',
            'packageUri': 'lib/',
          },
        ],
      }),
    );

    final Uint8List kernelBytes = _writeKernel(<_Source>[
      _Source('org-dartlang-app:///lib/main.dart'),
      _Source('org-dartlang-app:///lib/l10n/strings.dart'),
      _Source(
        'org-dartlang-app:///_flutter_debug_agent/plugin_registrant.dart',
      ),
      _Source('org-dartlang-app:///external/deps__flutter/lib/widgets.dart'),
      _Source(
        'org-dartlang-app:///external/deps__flutter/lib/src/dart_plugin_registrant.dart',
        text: '// embedded registrant\n',
      ),
      _Source(
        'org-dartlang-app:///external/deps__counter_lib/lib/counter_lib.dart',
      ),
      _Source(
        'org-dartlang-app:///external/deps__patched_lib/lib/patched_lib.dart',
      ),
      _Source('org-dartlang-app:///external/ext_mod+/lib/checked.dart'),
      _Source('org-dartlang-app:///external/ext_mod+/lib/gen.dart'),
    ]);
    const kernelRel = 'bazel-out/android_x86_64-dbg/bin/app.dill';
    File('$realExecRoot/$kernelRel')
      ..createSync(recursive: true)
      ..writeAsBytesSync(kernelBytes);

    // Populate sandbox symlinks mimicking linux-sandbox.
    Directory(sandboxExecRoot).createSync(recursive: true);
    for (final rel in <String>[
      cfgRel,
      kernelRel,
      'lib/main.dart',
      'bazel-out/android_x86_64-dbg/bin/lib/l10n/strings.dart',
      'external/deps__flutter/lib/widgets.dart',
      'external/deps__flutter/lib/src/dart_plugin_registrant.dart',
      'external/deps__counter_lib/lib/counter_lib.dart',
      'external/deps__patched_lib/lib/patched_lib.dart',
      'external/ext_mod+/lib/checked.dart',
      'bazel-out/android_x86_64-dbg/bin/external/ext_mod+/lib/gen.dart',
    ]) {
      Link('$sandboxExecRoot/$rel').createSync(
        '$realExecRoot/$rel',
        recursive: true,
      );
    }

    final Directory prevCwd = Directory.current;
    Directory.current = Directory(sandboxExecRoot);
    try {
      const outRel = 'bazel-out/android_x86_64-dbg/bin/app_seed.dill';
      File('$sandboxExecRoot/$outRel').parent.createSync(recursive: true);
      final SeedStats stats = runSeedKernel(
        const SeedKernelArgs(
          kernelPath: kernelRel,
          packageConfigPath: cfgRel,
          outputPath: outRel,
          appPackage: '',
          pathPackages: <String, String>{
            'counter_lib': 'packages/counter_lib',
            'patched_lib': 'packages/patched_lib',
          },
          sources: <SeedSourceInput>[
            SeedSourceInput(
              isSource: true,
              shortPath: 'lib/main.dart',
              execPath: 'lib/main.dart',
            ),
            SeedSourceInput(
              isSource: false,
              shortPath: 'lib/l10n/strings.dart',
              execPath:
                  'bazel-out/android_x86_64-dbg/bin/lib/l10n/strings.dart',
            ),
            SeedSourceInput(
              isSource: true,
              shortPath: '../deps__flutter/lib/widgets.dart',
              execPath: 'external/deps__flutter/lib/widgets.dart',
            ),
            SeedSourceInput(
              isSource: true,
              shortPath: '../deps__flutter/lib/src/dart_plugin_registrant.dart',
              execPath:
                  'external/deps__flutter/lib/src/dart_plugin_registrant.dart',
            ),
            SeedSourceInput(
              isSource: true,
              shortPath: '../deps__counter_lib/lib/counter_lib.dart',
              execPath: 'external/deps__counter_lib/lib/counter_lib.dart',
            ),
            SeedSourceInput(
              isSource: true,
              shortPath: '../deps__patched_lib/lib/patched_lib.dart',
              execPath: 'external/deps__patched_lib/lib/patched_lib.dart',
            ),
            SeedSourceInput(
              isSource: true,
              shortPath: '../ext_mod+/lib/checked.dart',
              execPath: 'external/ext_mod+/lib/checked.dart',
            ),
            SeedSourceInput(
              isSource: false,
              shortPath: '../ext_mod+/lib/gen.dart',
              execPath: 'bazel-out/android_x86_64-dbg/bin/external/ext_mod+/lib/gen.dart',
            ),
          ],
        ),
      );
      expect(stats.components, 1);
      final Map<String, String> got = _readSourceTexts(
        File('$sandboxExecRoot/$outRel').readAsBytesSync(),
      );
      expect(got, <String, String>{
        'file://$ws/lib/main.dart': '// ws main\n',
        'file://$ws/lib/l10n/strings.dart': '// l10n\n',
        'file://$ws/_flutter_debug_agent/plugin_registrant.dart': '',
        'file://$ob/external/deps__flutter/lib/widgets.dart': '// widgets\n',
        'file://$ob/external/deps__flutter/lib/src/dart_plugin_registrant.dart':
            '',
        'file://$ws/packages/counter_lib/lib/counter_lib.dart': '// path lib\n',
        'file://$ob/external/deps__patched_lib/lib/patched_lib.dart':
            '// patched\n',
        'file://$ws/.dart_tool/flutter_dev/packages/ext_mod/lib/checked.dart':
            '// ext checked\n',
        'file://$ws/.dart_tool/flutter_dev/packages/ext_mod/lib/gen.dart':
            '// ext gen\n',
      });
    } finally {
      Directory.current = prevCwd;
    }
  });

  test('does not crash when no workspace source input is resolvable', () {
    final execDir = Directory('$root/ob/execroot/_main')
      ..createSync(recursive: true);
    final cfg = File('${execDir.path}/pkg.json')
      ..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'configVersion': 2,
          'packages': <Object?>[
            <String, Object?>{
              'name': 'counter',
              'rootUri': 'org-dartlang-app:///',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
    final kernel = File('${execDir.path}/app.dill')
      ..writeAsBytesSync(
        _writeKernel(<_Source>[_Source('org-dartlang-app:///lib/gen.dart')]),
      );
    final out = File('${execDir.path}/seed.dill');
    final Directory prevCwd = Directory.current;
    Directory.current = execDir;
    try {
      runSeedKernel(
        SeedKernelArgs(
          kernelPath: kernel.path,
          packageConfigPath: cfg.path,
          outputPath: out.path,
          appPackage: '',
          pathPackages: const <String, String>{},
          sources: const <SeedSourceInput>[
            SeedSourceInput(
              isSource: false,
              shortPath: 'lib/gen.dart',
              execPath: 'missing/lib/gen.dart',
            ),
          ],
        ),
      );
      expect(out.existsSync(), isTrue);
      expect(_readSourceTexts(out.readAsBytesSync()), <String, String>{
        'org-dartlang-app:///lib/gen.dart': '',
      });
    } finally {
      Directory.current = prevCwd;
    }
  });
}
