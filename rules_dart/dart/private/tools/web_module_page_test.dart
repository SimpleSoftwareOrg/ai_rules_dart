import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';

import 'lib/same_note.dart';
import 'lib/worker_protocol.dart';
import 'test_runner_web_modules.dart';
import 'web_module_page.dart';
import 'web_module_page_tool.dart';

const WebModuleSdk _sdk = (
  moduleLoader: 'sdk/ddc_module_loader.js',
  dartSdk: 'sdk/dart_sdk.js',
  stackTraceMapper: 'sdk/dart_stack_trace_mapper.js',
);

/// The frame of a request of Bazel's with [args].
Uint8List _request(List<String> args) {
  final body = WorkerWriter();
  for (final arg in args) {
    final Uint8List bytes = utf8.encode(arg);
    body
      ..varint((1 << 3) | 2)
      ..varint(bytes.length)
      ..raw(bytes);
  }
  final Uint8List payload = body.takeBytes();
  return (WorkerWriter()
        ..varint(payload.length)
        ..raw(payload))
      .takeBytes();
}

/// A module of one file, `<name>.js`, whose libraries all have [imports].
WebModule _module(
  String name, {
  required List<String> libraries,
  List<String> imports = const [],
}) => WebModule(
  name: name,
  files: [
    WebModuleFile(
      url: '$name/$name.js',
      libraries: {for (final library in libraries) library: imports},
    ),
  ],
);

Matcher _pageFault(Object message) => throwsA(
  isA<WebModulePageException>().having((e) => e.message, 'message', message),
);

/// The settings object that [script] hands to its loader.
Map<String, dynamic> _configOf(String script) {
  final int start = script.indexOf('})({') + 3;
  return jsonDecode(script.substring(start, script.lastIndexOf(');')))
      as Map<String, dynamic>;
}

void main() {
  group('filesOfProgram', _filesOfProgramTests);
  group('WebModule.parse', _parseTests);
  group('webModulePageScript', _scriptTests);
  group('layOutWebModules', _layOutTests);
  group('joined scripts', _joinTests);
  group('a group of tests', _groupTests);
  group('writeWebModulePage', _toolTests);
  group('a module that is a note of the shared one', _noteTests);
}

void _noteTests() {
  late Directory root;
  String at(String path) => '${root.path}/$path';
  void write(String path, String text) => File(at(path))
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  /// Makes [dir] a note of [shared].
  void note(String dir, String shared) => write(
    '$dir/$sameNoteName',
    sameNoteText({
      for (final FileSystemEntity file in Directory(at(shared)).listSync())
        file.uri.pathSegments.last: notedFileOf(
          File(file.path).readAsBytesSync(),
        ),
    }),
  );

  // `b` is the same in two flavours, `a` is not.
  setUp(() {
    root = Directory(
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    ).createTempSync('web_module_note');
    for (final file in ['loader.js', 'sdk.js', 'sdk.js.map', 'mapper.js']) {
      write(file, file);
    }
    write(
      'shared/b/index.json',
      '{"files": [{"path": "0.js", "libraries": {"b:b": []}},'
          ' {"path": "1.js", "libraries": {"b:unused": []}}]}',
    );
    for (final file in ['0.js', '1.js']) {
      write('shared/b/$file', 'dartDevEmbedder.defineLibrary("$file");\n');
      write('shared/b/$file.map', '{}');
    }
    for (final flavour in ['one', 'two']) {
      note('$flavour/b', 'shared/b');
      write(
        '$flavour/a/index.json',
        '{"files": [{"path": "0.js", "libraries": {"a:a": ["b:b"]}}]}',
      );
      write('$flavour/a/0.js', 'dartDevEmbedder.defineLibrary("$flavour");\n');
    }
  });
  tearDown(() => root.deleteSync(recursive: true));

  List<String> pageArgs() => [
    '--output=${at('out.js')}',
    '--entry=a:a',
    '--module-loader=loader.js',
    '--dart-sdk=sdk.js',
    '--stack-trace-mapper=mapper.js',
    '--module=${at('one/b')}=modules/one/b',
    '--shared=${at('shared/b')}=modules/shared/b',
    '--module=${at('one/a')}=modules/one/a',
    '--shared=${at('shared/a')}=modules/shared/a',
  ];

  (int, String) page([NotedFiles? files]) {
    final err = StringBuffer();
    final int code = writeWebModulePage(pageArgs(), errSink: err, files: files);
    return (code, '$err');
  }

  /// Each file below the root, with its digest as Bazel sends it.
  Map<String, Uint8List> inputs() => {
    for (final FileSystemEntity file in root.listSync(recursive: true))
      if (file is File)
        at(
          file.path.substring(root.path.length + 1).replaceAll(r'\', '/'),
        ): ascii.encode(
          [
            for (final int byte in sha256Of(file.readAsBytesSync()))
              byte.toRadixString(16).padLeft(2, '0'),
          ].join(),
        ),
  };

  WebModulesSpec spec(String flavour) => parseWebModulesSpec([
    'entry=a:a',
    'module_loader=loader.js',
    'dart_sdk=sdk.js',
    'dart_sdk_map=sdk.js.map',
    'stack_trace_mapper=mapper.js',
    'module=$flavour/b',
    'module=$flavour/a',
    for (final name in ['b', 'a']) ...[
      'noted=$flavour/$name',
      'shared=shared/$name',
    ],
  ]);

  Map<String, dynamic> layOut(List<String> flavours, {bool join = true}) {
    final served = join ? 'served' : 'served_apart';
    layOutWebModuleGroup(
      tests: [
        for (final flavour in flavours)
          (testPath: '${flavour}_test.dart', spec: spec(flavour)),
      ],
      directory: Directory(at(served)),
      locate: at,
      join: join,
    );
    return _configOf(
      File(at('$served/${flavours.last}_test.dart.browser_test.dart.js'))
          .readAsStringSync(),
    );
  }

  test('is loaded from the shared one by the page', () {
    expect(page(), (0, ''));
    expect(_configOf(File(at('out.js')).readAsStringSync())['files'], [
      'modules/shared/b/0.js',
      'modules/one/a/0.js',
    ]);
  });

  test('is loaded from the shared one by a browser test', () {
    final Map<String, dynamic> config = layOut(['one']);
    expect(config['files'], ['modules/shared/b/0.js', 'modules/one/a/0.js']);
    expect(
      File(at('served/joined/deps.js')).readAsStringSync(),
      contains('0.js'),
    );
    expect(File(at('served/modules/shared/b/0.js.map')).existsSync(), isTrue);
  });

  test('is one module for two tests in one browser, which are then joined', () {
    final Map<String, dynamic> config = layOut(['one', 'two']);
    expect(config['files'], ['modules/shared/b/0.js', 'modules/two/a/0.js']);
    expect(config['joined'], hasLength(2));
  });

  for (final MapEntry(key: fault, value: damage) in {
    'is missing': () => Directory(at('shared/b')).deleteSync(recursive: true),
    'has another index': () => write(
      'shared/b/index.json',
      '{"files": [{"path": "0.js", "libraries": {"b:b": ["dart:io"]}}]}',
    ),
    'lacks a file': () => File(at('shared/b/0.js')).deleteSync(),
    'has other code of the same length': () =>
        write('shared/b/0.js', 'dartDevEmbedder.defineLibrary("9.js");\n'),
    'lacks a source map': () => File(at('shared/b/0.js.map')).deleteSync(),
    'has another source map': () => write('shared/b/0.js.map', '{"a": 1}'),
  }.entries) {
    test('fails when the shared one $fault, and names both', () {
      damage();
      final Matcher both = allOf(
        contains('one/b/$sameNoteName'),
        contains('shared/b'),
      );
      final (int code, String err) = page();
      expect(code, 1);
      expect(err, both);
      expect(File(at('out.js')).existsSync(), isFalse);
      for (final join in [true, false]) {
        expect(() => layOut(['one'], join: join), _pageFault(both));
      }
    });
  }

  test('is read once for each digest by a worker', () {
    final files = NotedFiles()..inputs = inputs();
    expect(page(files), (0, ''));
    final Map<String, Uint8List> before = files.inputs;
    File(at('shared/b/0.js')).deleteSync();
    expect(page(files), (0, ''), reason: 'the digest is the same');
    files.inputs = {...before}..remove('${at('shared/b')}/0.js');
    expect(page(files).$1, 1, reason: 'there is no digest');
  });

  test('a worker answers what a program of its own does', () {
    final random = Random(2063);
    final kept = NotedFiles();
    final codes = <int>{};
    for (var step = 0; step < 120; step++) {
      final file = '${random.nextInt(2)}.js';
      switch (random.nextInt(4)) {
        case 0: // An edit, which the note may not know of yet.
          write('shared/b/$file', 'dartDevEmbedder.x(${random.nextInt(3)});\n');
        case 1:
          write('shared/b/$file.map', '{}' * (1 + random.nextInt(2)));
        case 2:
          final gone = File(at('shared/b/$file'));
          if (gone.existsSync() && random.nextInt(4) == 0) gone.deleteSync();
        default:
          note('one/b', 'shared/b');
      }
      final out = File(at('out.js'));
      (int, String, String?) run([NotedFiles? files]) {
        if (out.existsSync()) out.deleteSync();
        final (int code, String err) = page(files);
        return (code, err, out.existsSync() ? out.readAsStringSync() : null);
      }

      final (int, String, String?) fresh = run();
      kept.inputs = inputs();
      expect(run(kept), fresh, reason: 'step $step');
      codes.add(fresh.$1);
    }
    expect(codes, {0, 1}, reason: 'the series has both');
  });

  test('the worker answers a page and a fault', () async {
    final requests = StreamController<List<int>>();
    final answers = StreamController<List<int>>();
    final sink = IOSink(answers);
    final Future<void> served = servePages(
      input: requests.stream,
      output: sink,
    );
    final StreamIterator<Uint8List> frames = StreamIterator(
      WorkerFrames(answers.stream),
    );
    Future<String> ask(List<String> args) async {
      requests.add(_request(args));
      expect(await frames.moveNext(), isTrue);
      return utf8.decode(frames.current, allowMalformed: true);
    }

    await ask(pageArgs());
    expect(_configOf(File(at('out.js')).readAsStringSync())['files'], [
      'modules/shared/b/0.js',
      'modules/one/a/0.js',
    ]);
    File(at('shared/b/0.js')).deleteSync();
    expect(await ask(pageArgs()), contains('one/b/$sameNoteName'));
    await requests.close();
    await served;
    await frames.cancel();
    await sink.close();
    await answers.close();
  });

  test('fails when one of two tests means another shared one', () {
    write('two/b/$sameNoteName', sameNoteText({}));
    expect(
      () => layOut(['one', 'two']),
      _pageFault(contains('two/b/$sameNoteName')),
    );
  });

  test('--shared needs a module before it', () {
    final err = StringBuffer();
    expect(writeWebModulePage(['--shared=b=b'], errSink: err), 64);
    expect('$err', contains('--shared comes after its --module'));
  });

  test('a shared line needs its noted line', () {
    expect(() => parseWebModulesSpec(['shared=b']), throwsFormatException);
  });
}

void _filesOfProgramTests() {
  final WebModule base = _module(
    'base',
    libraries: ['package:base/base.dart'],
    imports: ['dart:core', 'dart:async', 'dartx'],
  );
  final WebModule app = _module(
    'app',
    libraries: ['package:app/main.dart'],
    imports: ['dart:core', 'package:base/base.dart'],
  );

  test('keeps the given order', () {
    expect(
      filesOfProgram([base, app], 'package:app/main.dart').map((f) => f.url),
      ['base/base.js', 'app/app.js'],
    );
  });

  test('names a library that no module defines, and who imports it', () {
    expect(
      () => filesOfProgram([app], 'package:app/main.dart'),
      _pageFault(
        allOf(
          contains('package:base/base.dart is in none of the 1 web modules'),
          contains('package:app/main.dart of app imports it (app/app.js)'),
        ),
      ),
    );
  });

  test('names both modules that define one library', () {
    expect(
      () => filesOfProgram([
        base,
        _module('copy', libraries: ['package:base/base.dart']),
        app,
      ], 'package:app/main.dart'),
      _pageFault(
        contains('package:base/base.dart is defined by two modules: base and '),
      ),
    );
  });

  test('reports a library defined twice in one module', () {
    final twice = WebModule(
      name: 'twice',
      files: [
        for (final path in ['0.js', '1.js'])
          WebModuleFile(
            url: 'twice/$path',
            libraries: {'package:twice/a.dart': []},
          ),
      ],
    );
    expect(
      () => filesOfProgram([twice], 'package:twice/a.dart'),
      _pageFault(contains('defined twice in twice: in twice/0.js and in ')),
    );
  });

  test('reports an entry library that no module defines', () {
    expect(
      () => filesOfProgram([base], 'package:app/main.dart'),
      _pageFault(contains('defines the entry library package:app/main.dart')),
    );
  });

  test('leaves out what the program does not reach', () {
    final WebModule unused = _module(
      'unused',
      libraries: ['package:unused/unused.dart'],
      imports: ['package:nowhere/nowhere.dart'],
    );
    expect(
      filesOfProgram([
        base,
        unused,
        app,
      ], 'package:app/main.dart').map((f) => f.url),
      ['base/base.js', 'app/app.js'],
    );
  });

  test('leaves out what only a neighbour in a loaded file imports', () {
    final WebModule heavy = _module('heavy', libraries: ['h:h']);
    final tools = WebModule(
      name: 'tools',
      files: [
        WebModuleFile(
          url: 'tools/0.js',
          libraries: {
            't:used': ['t:inner'],
            't:inner': [],
            't:unused': ['h:h', 'package:nowhere/nowhere.dart'],
          },
        ),
      ],
    );
    final WebModule app = _module(
      'app',
      libraries: ['a:a'],
      imports: ['t:used'],
    );
    expect(filesOfProgram([heavy, tools, app], 'a:a').map((f) => f.url), [
      'tools/0.js',
      'app/app.js',
    ]);
  });

  test('follows libraries of one file to another', () {
    final pair = WebModule(
      name: 'pair',
      files: [
        WebModuleFile(
          url: 'pair/0.js',
          libraries: {
            'p:a': ['p:b'],
            'p:b': ['p:c'],
          },
        ),
        WebModuleFile(url: 'pair/1.js', libraries: {'p:c': []}),
      ],
    );
    expect(filesOfProgram([pair], 'p:a'), hasLength(2));
  });

  test('follows libraries that import each other', () {
    final WebModule a = _module('a', libraries: ['a:a'], imports: ['b:b']);
    final WebModule b = _module('b', libraries: ['b:b'], imports: ['a:a']);
    expect(filesOfProgram([a, b], 'b:b'), hasLength(2));
  });
}

void _parseTests() {
  WebModule parse(String text) => WebModule.parse(text, name: 'm', url: 'u/m');

  test('reads the files of an index', () {
    final WebModule module = parse(
      '{"files": [{"path": "0.js", "libraries": {"a:a": ["b:b"]}}]}',
    );
    expect(module.files.single.url, 'u/m/0.js');
    expect(module.files.single.libraries, {
      'a:a': ['b:b'],
    });
  });

  for (final (text, fault) in [
    ('{', 'malformed'),
    ('[]', '"files" is not a list'),
    ('{"files": [1]}', 'a file is not an object'),
    ('{"files": [{"libraries": {}}]}', 'a file has no "path"'),
    (
      '{"files": [{"path": "0.js", "libraries": []}]}',
      '"libraries" of 0.js is not an object',
    ),
    (
      '{"files": [{"path": "0.js", "libraries": {"a:a": [1]}}]}',
      'the imports of a:a are not a list of library URIs',
    ),
  ]) {
    test('refuses $text', () {
      expect(
        () => parse(text),
        _pageFault(allOf(contains('web module m'), contains(fault))),
      );
    });
  }

  test('says which module has no index', () {
    expect(
      () => WebModule.read('no_such_directory', name: 'm', url: 'm'),
      _pageFault(contains('cannot read the index of web module m')),
    );
  });
}

void _scriptTests() {
  test('puts the root where the page is', () {
    final WebModule app = _module('app', libraries: ['a:a']);
    Map<String, dynamic> config({required int depth}) => _configOf(
      webModulePageScript(
        files: app.files,
        entry: 'a:a',
        sdk: _sdk,
        rootDepth: depth,
      ),
    );
    expect(config(depth: 0)['root'], './');
    expect(config(depth: 2)['root'], '../../');
    expect(config(depth: 0)['files'], ['app/app.js']);
    expect(config(depth: 0)['options'], isEmpty);
  });

  test('is ASCII, and escapes what means something in a URL', () {
    final String script = webModulePageScript(
      files: _module('a#b c', libraries: ['package:ü/\u{1F600}.dart']).files,
      entry: 'package:ü/\u{1F600}.dart',
      sdk: _sdk,
    );
    expect(script.codeUnits.every((c) => c < 0x80), isTrue);
    final Map<String, dynamic> config = _configOf(script);
    expect(config['entry'], 'package:ü/\u{1F600}.dart');
    expect(config['files'], ['a%23b%20c/a%23b%20c.js']);
  });
}

void _layOutTests() {
  test('links the modules and writes the page part beside the suite', () {
    final Directory root = Directory(
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    ).createTempSync('web_modules');
    addTearDown(() => root.deleteSync(recursive: true));
    String locate(String path) => path.startsWith('../')
        ? '${root.path}/runfiles/${path.substring(3)}'
        : '${root.path}/runfiles/_main/$path';
    void write(String path, String text) => File(locate(path))
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    for (final file in [
      'loader.js',
      'dart_sdk.js',
      'dart_sdk.js.map',
      'm.js',
    ]) {
      write('../sdk/$file', file);
    }
    write(
      '../dep/dep.web.jsmod/index.json',
      '{"files": [{"path": "0.js", "libraries": {"b:b": []}}]}',
    );
    write('../dep/dep.web.jsmod/0.js', 'dep');
    write(
      't.web.jsmod/index.json',
      '{"files": [{"path": "0.js", "libraries": {"a:a": ["b:b"]}}]}',
    );

    final served = Directory('${root.path}/served');
    layOutWebModules(
      spec: parseWebModulesSpec([
        'entry=a:a',
        'module_loader=../sdk/loader.js',
        'dart_sdk=../sdk/dart_sdk.js',
        'dart_sdk_map=../sdk/dart_sdk.js.map',
        'stack_trace_mapper=../sdk/m.js',
        'native_non_null_asserts=true',
        'module=../dep/dep.web.jsmod',
        'module=t.web.jsmod',
      ]),
      directory: served,
      testPath: 'test/a_test.dart',
      locate: locate,
    );

    final String script = File(
      '${served.path}/test/a_test.dart.browser_test.dart.js',
    ).readAsStringSync();
    final Map<String, dynamic> config = _configOf(script);
    expect(config['root'], '../');
    expect(config['files'], [
      'modules/external/dep/dep.web.jsmod/0.js',
      'modules/t.web.jsmod/0.js',
    ]);
    expect(config['options'], {'nativeNonNullAsserts': true});
    for (final key in ['moduleLoader', 'dartSdk', 'stackTraceMapper']) {
      expect(File('${served.path}/${config[key]}').existsSync(), isTrue);
    }
    expect(File('${served.path}/sdk/dart_sdk.js.map').existsSync(), isTrue);
    expect(
      File('${served.path}/modules/external/dep/dep.web.jsmod/0.js')
          .readAsStringSync(),
      'dep',
    );
  });

  test('refuses a list without an entry', () {
    expect(() => parseWebModulesSpec(['module=a']), throwsFormatException);
    expect(() => parseWebModulesSpec(['entry']), throwsFormatException);
  });
}

/// What [_program] makes: the directory to serve, and the call that fills it
/// and gives the settings of the page.
typedef _Program = ({
  Directory served,
  Map<String, dynamic> Function({bool join}) layOut,
});

/// The modules `dep` and `t` of the test on `a:a` below a new directory, with
/// [files] in `dep`.
_Program _program(List<String> files) {
  final Directory root = Directory(
    Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
  ).createTempSync('web_modules');
  addTearDown(() => root.deleteSync(recursive: true));
  void write(String path, String text) => File('${root.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);
  write(
    'dep/index.json',
    jsonEncode({
      'files': [
        for (var i = 0; i < files.length; i++)
          {
            'path': '$i.js',
            'libraries': {'d:$i': <String>[]},
          },
      ],
    }),
  );
  for (final (int i, String text) in files.indexed) {
    write('dep/$i.js', text);
  }
  write(
    't/index.json',
    jsonEncode({
      'files': [
        {
          'path': '0.js',
          'libraries': {
            'a:a': [for (var i = 0; i < files.length; i++) 'd:$i'],
          },
        },
      ],
    }),
  );
  write('t/0.js', 'dartDevEmbedder.own();');
  write('sdk.js', 'sdk');
  final served = Directory('${root.path}/served');
  return (
    served: served,
    layOut: ({bool join = true}) {
      layOutWebModules(
        spec: parseWebModulesSpec([
          'entry=a:a',
          for (final key in [
            'module_loader',
            'dart_sdk',
            'dart_sdk_map',
            'stack_trace_mapper',
          ])
            '$key=sdk.js',
          'module=dep',
          'module=t',
        ]),
        directory: served,
        testPath: 'a_test.dart',
        locate: (path) => '${root.path}/$path',
        join: join,
      );
      return _configOf(
        File('${served.path}/a_test.dart.browser_test.dart.js')
            .readAsStringSync(),
      );
    },
  );
}

void _joinTests() {
  test('puts the files of dependencies in one script, the own in another', () {
    final _Program program = _program([
      'dartDevEmbedder.a();\nsecond',
      'dartDevEmbedder.b();\n',
    ]);
    final Map<String, dynamic> config = program.layOut();
    expect(config['files'], [
      'modules/dep/0.js',
      'modules/dep/1.js',
      'modules/t/0.js',
    ]);
    expect(config['joined'], [
      {
        'url': 'joined/deps.js',
        'lines': [1, 3],
      },
      {
        'url': 'joined/main.js',
        'lines': [1],
      },
    ]);
    String served(String url) =>
        File('${program.served.path}/$url').readAsStringSync();
    expect(
      served('joined/deps.js'),
      'dartDevEmbedder.a();\nsecond\ndartDevEmbedder.b();\n\n',
    );
    expect(served('joined/main.js'), 'dartDevEmbedder.own();\n');
  });

  test('joins nothing for a debugger', () {
    final _Program program = _program(['dartDevEmbedder.a();']);
    expect(program.layOut(join: false)['joined'], isEmpty);
    expect(Directory('${program.served.path}/joined').existsSync(), isFalse);
  });

  for (final file in [
    '"use strict";\ndartDevEmbedder.b();',
    '\ufeffdartDevEmbedder.b();',
    ' dartDevEmbedder.b();',
    '',
  ]) {
    test('joins nothing when a file is ${jsonEncode(file)}', () {
      final _Program program = _program(['dartDevEmbedder.a();', file]);
      final Map<String, dynamic> config = program.layOut();
      expect(config['joined'], isEmpty);
      expect(config['files'], hasLength(3));
    });
  }

  test('names a file that the index has and the module has not', () {
    final _Program program = _program(['dartDevEmbedder.a();']);
    File('${program.served.parent.path}/dep/0.js').deleteSync();
    expect(
      program.layOut,
      _pageFault(contains('cannot read modules/dep/0.js')),
    );
  });

  // V8 ends a line at each of these, and the table has to agree with it.
  for (final (text, count) in [
    ('', 0),
    ('a', 0),
    ('a\nb\n', 2),
    ('a\r\nb', 1),
    ('a\rb', 1),
    ('a\r', 0),
    ('\u2028\u2029', 2),
    ('\u2027\u202a\u00e2\u0080', 0),
  ]) {
    test('counts $count line ends in ${jsonEncode(text)}', () {
      expect(lineEndsIn(utf8.encode(text)), count);
    });
  }
}

void _groupTests() {
  late Directory root;
  setUp(() {
    root = Directory(
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    ).createTempSync('web_module_group');
    File('${root.path}/sdk.js').writeAsStringSync('sdk');
  });
  tearDown(() => root.deleteSync(recursive: true));

  void module(String name, Map<String, List<String>> libraries) {
    File('${root.path}/$name/index.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'files': [
            {'path': '0.js', 'libraries': libraries},
          ],
        }),
      );
    File('${root.path}/$name/0.js').writeAsStringSync('dartDevEmbedder.$name;');
  }

  // Lays out the tests `<name>_test.dart` on the modules of each, the last of
  // which is its own, and returns the settings of their pages.
  List<Map<String, dynamic>> layOut(Map<String, List<String>> tests) {
    final served = Directory('${root.path}/served');
    layOutWebModuleGroup(
      tests: [
        for (final MapEntry(key: name, value: modules) in tests.entries)
          (
            testPath: '${name}_test.dart',
            spec: parseWebModulesSpec([
              'entry=$name:main',
              for (final key in [
                'module_loader',
                'dart_sdk',
                'dart_sdk_map',
                'stack_trace_mapper',
              ])
                '$key=sdk.js',
              for (final module in modules) 'module=$module',
            ]),
          ),
      ],
      directory: served,
      locate: (path) => '${root.path}/$path',
    );
    return [
      for (final name in tests.keys)
        _configOf(
          File('${served.path}/${name}_test.dart.browser_test.dart.js')
              .readAsStringSync(),
        ),
    ];
  }

  List<Object?> scripts(Map<String, dynamic> config) => [
    for (final script in config['joined'] as List<dynamic>)
      (script as Map<String, dynamic>)['url'],
  ];

  test('gives all pages one script of what any of them depends on', () {
    module('common', {'common:lib': []});
    module('only', {'only:lib': []});
    module('a', {
      'a:main': ['common:lib'],
    });
    module('b', {
      'b:main': ['common:lib', 'only:lib'],
    });
    final List<Map<String, dynamic>> pages = layOut({
      'a': ['common', 'a'],
      'b': ['common', 'only', 'b'],
    });
    expect(scripts(pages[0]), ['joined/deps.js', 'joined/0/main.js']);
    expect(scripts(pages[1]), ['joined/deps.js', 'joined/1/main.js']);
    expect(
      File('${root.path}/served/joined/deps.js').readAsStringSync(),
      'dartDevEmbedder.common;\ndartDevEmbedder.only;\n',
    );
    // The table of a page has to name the files of its own scripts.
    expect(pages[0]['files'], [
      'modules/common/0.js',
      'modules/only/0.js',
      'modules/a/0.js',
    ]);
    expect(pages.map((page) => page['clearStorage']), everyElement(isTrue));
  });

  test('joins nothing when a library would be defined twice', () {
    module('one', {'x:lib': []});
    module('two', {'x:lib': []});
    for (final name in ['a', 'b']) {
      module(name, {
        '$name:main': ['x:lib'],
      });
    }
    final List<Map<String, dynamic>> pages = layOut({
      'a': ['one', 'a'],
      'b': ['two', 'b'],
    });
    expect(pages.map((page) => page['joined']), everyElement(isEmpty));
    expect(pages[0]['files'], ['modules/one/0.js', 'modules/a/0.js']);
    expect(pages[1]['files'], ['modules/two/0.js', 'modules/b/0.js']);
  });

  test('joins nothing when a file of one test is a dependency of another', () {
    module('dep', {'x:lib': []});
    module('a', {
      'a:main': ['x:lib'],
    });
    module('b', {
      'b:main': ['x:lib'],
      'x:lib': [],
    });
    final List<Map<String, dynamic>> pages = layOut({
      'a': ['dep', 'a'],
      'b': ['b'],
    });
    expect(pages.map((page) => page['joined']), everyElement(isEmpty));
  });

  test('a page alone clears nothing', () {
    module('a', {'a:main': []});
    final Map<String, dynamic> page = layOut({
      'a': ['a'],
    }).single;
    expect(page, isNot(contains('clearStorage')));
    expect(scripts(page), ['joined/main.js']);
  });
}

void _toolTests() {
  const sdk = [
    '--module-loader=sdk/loader.js',
    '--dart-sdk=sdk/dart_sdk.js',
    '--stack-trace-mapper=sdk/mapper.js',
  ];
  late Directory root;
  setUp(() {
    root = Directory(
      Platform.environment['TEST_TMPDIR'] ?? Directory.systemTemp.path,
    ).createTempSync('web_module_page_tool');
    File('${root.path}/a=b/index.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{"files": [{"path": "0.js", "libraries": {"a:a": ["b:b"]}}]}',
      );
    File('${root.path}/b/index.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '{"files": [{"path": "0.js", "libraries": {"b:b": []}}]}',
      );
  });
  tearDown(() => root.deleteSync(recursive: true));

  (int, String) run(List<String> args) {
    final err = StringBuffer();
    return (writeWebModulePage(args, errSink: err), '$err');
  }

  test('writes the page part', () {
    final (int code, String err) = run([
      '--output=${root.path}/out.js',
      '--entry=a:a',
      ...sdk,
      '--root-depth=1',
      '--module=${root.path}/b=modules/b',
      '--module=${root.path}/a=b=modules/a',
    ]);
    expect((code, err), (0, ''));
    final Map<String, dynamic> config = _configOf(
      File('${root.path}/out.js').readAsStringSync(),
    );
    expect(config['files'], ['modules/b/0.js', 'modules/a/0.js']);
    expect(config['root'], '../');
  });

  test('fails for a missing module and writes nothing', () {
    final (int code, String err) = run([
      '--output=${root.path}/out.js',
      '--entry=a:a',
      ...sdk,
      '--module=${root.path}/a=b=modules/a',
    ]);
    expect(code, 1);
    expect(err, contains('b:b is in none of the 1 web modules'));
    expect(File('${root.path}/out.js').existsSync(), isFalse);
  });

  test('refuses an unknown or a missing argument', () {
    void refuses(List<String> args, String message) {
      final (int code, String err) = run(args);
      expect(code, 64);
      expect(err, contains(message));
    }

    refuses(['--what'], 'unknown argument: --what');
    refuses([], '--output is missing');
    refuses(['--module=x'], '--module needs <directory>=<url>');
  });
}
