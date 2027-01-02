// Behaviour tests of the module compiler: what it writes for a set of small
// packages, compared byte for byte and by running the linked program. Nothing
// here reads a kernel: the files are compared whole, concatenated in link
// order and run by the SDK's VM.
//
// The tool under test is the one module actions run: the exec SDK's module
// compiler, built from the pinned sources of that SDK's tag (see
// `//dart/private:module_compiler_tools.bzl`).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'kernel_link.dart' show KernelLinkCache, linkOne;
import 'lib/kernel_text.dart';
import 'lib/same_note.dart' show sameNoteName;
import 'lib/worker_protocol.dart' show sha256Of;
import 'module_edit_series.dart';
import 'module_flavour_series.dart';
import 'module_uri_cache.dart';
import 'worker_test_encode.dart';

late String _tool;
late String _dartaotruntime;
late String _platform;
late String _webPlatform;
late String _dart;
late Directory _ws;

void _write(String path, String text) => File('${_ws.path}/$path')
  ..parent.createSync(recursive: true)
  ..writeAsStringSync(text);

Uint8List _read(String path) => File('${_ws.path}/$path').readAsBytesSync();

/// A run's standard output with Windows' `\r\n` as `\n`.
String _lines(ProcessResult result) =>
    (result.stdout as String).replaceAll('\r\n', '\n');

String _text(String path) => File('${_ws.path}/$path').readAsStringSync();

/// [entity]'s path below the workspace's directory [dir] (the workspace when
/// null), with `/` between its segments: a listing names what it finds with
/// the host's separator, a request and a list name it with `/`.
String _relative(FileSystemEntity entity, String? dir) => entity.path
    .substring('${_ws.path}/${dir == null ? '' : '$dir/'}'.length)
    .replaceAll(r'\', '/');

/// The kernels of the module directories [a] and [b] that differ, as the
/// index of `a` names them.
String _differingKernels(String a, String b) {
  final List<List<int>> left = _kernelsOf(a);
  final List<List<int>> right = _kernelsOf(b);
  final index = jsonDecode(_text('$a/index.json')) as Map<String, dynamic>;
  final List<Map<String, dynamic>> sccs = (index['sccs'] as List)
      .cast<Map<String, dynamic>>();
  return [
    for (var i = 0; i < left.length; i++)
      if (i >= right.length || !_sameBytes(left[i], right[i]))
        '$i ${[for (final String key in sccs[i].keys)
          if (key != 'offset' && key != 'length') '${sccs[i][key]}'].join(' ')}',
  ].join('; ');
}

List<String> _dills(String dir) => [
  for (final FileSystemEntity entity in Directory(
    '${_ws.path}/$dir',
  ).listSync()..sort((a, b) => a.path.compareTo(b.path)))
    if (entity.path.endsWith('.dill')) entity.uri.pathSegments.last,
];

/// The bytes of each kernel of the module [dir], in the order its index lists
/// them, wherever they are: a file of their own or a slice of a bundle.
List<List<int>> _kernelsOf(String dir) {
  final index = jsonDecode(_text('$dir/index.json')) as Map<String, dynamic>;
  return [
    for (final Map<String, dynamic> scc
        in (index['sccs'] as List).cast<Map<String, dynamic>>())
      if (scc['bundle'] case final String bundle)
        _read('$dir/$bundle').sublist(
          scc['offset'] as int,
          (scc['offset'] as int) + (scc['length'] as int),
        )
      else
        _read('$dir/${scc['dill']}'),
  ];
}

/// The request that compiles package [name] (every file below `<name>/lib`)
/// against the outlines of [deps], into `<out>/<name>.kmod` and
/// `<out>/<name>.koutline`. [inputs] maps a dependency to the directory it
/// is read from, when that is not its outline.
List<String> _moduleArgs(
  String name, {
  List<String> deps = const [],
  String out = 'out',
  Map<String, String> inputs = const {},
  List<String> extra = const [],
  Set<String> undeclared = const {},
}) {
  final List<String> files = [
    for (final FileSystemEntity entity in Directory(
      '${_ws.path}/$name/lib',
    ).listSync(recursive: true))
      if (entity.path.endsWith('.dart')) _relative(entity, '$name/lib'),
  ]..sort();
  return [
    ..._common('$out/$name.package_config.json', [name, ...deps]),
    for (final String dep in deps) ...[
      '--input-kmod',
      inputs[dep] ?? '$out/$dep.koutline',
    ],
    for (final String file in files) ...[
      '--source',
      'package:$name/$file',
      if (!undeclared.contains(file)) ...['--input-source', '$name/lib/$file'],
    ],
    '--output',
    '$out/$name.kmod',
    '--output-outline',
    '$out/$name.koutline',
    '--excluded-output',
    '$out/$name.excluded',
    '--unused-inputs-list',
    '$out/$name.unused',
    ...extra,
  ];
}

/// [_moduleArgs], writing the module's library digests to `<out>/<name>.klib`
/// (one per file below `<name>/lib`, keyed as the rules key it, and its
/// exported names in [shards] shards), with the digests of [digestDeps] as
/// inputs.
List<String> _digestArgs(
  String name, {
  List<String> deps = const [],
  List<String> digestDeps = const [],
  String out = 'out',
  int shards = 64,
  Map<String, String> inputs = const {},
}) => [
  ..._moduleArgs(name, deps: deps, out: out, inputs: inputs),
  '--output-library-digests',
  '$out/$name.klib',
  '--name-shards',
  '$shards',
  for (final FileSystemEntity entity in Directory(
    '${_ws.path}/$name/lib',
  ).listSync(recursive: true))
    if (entity.path.endsWith('.dart')) ...[
      '--library-digest',
      _relative(entity, null),
    ],
  for (final String dep in digestDeps) ...[
    '--input-library-digests',
    '$out/$dep.koutline',
    '$out/$dep.klib',
  ],
];

/// The lines of the unused-inputs list `<out>/<name>.unused`.
Set<String> _unused(String name, {String out = 'out'}) =>
    _text('$out/$name.unused').split('\n').where((l) => l.isNotEmpty).toSet();

/// The keys of the library digests [_unused] names, of any module.
Set<String> _unusedKeys(String name) => {
  for (final String line in _unused(name))
    if (RegExp(r'^out/[^/]+\.klib/(.*)$').firstMatch(line)?[1]
        case final String key when !key.startsWith('.'))
      key,
};

/// The name shards of `core` that [_unused] names.
Set<int> _unusedShards(String name) => {
  for (final String line in _unused(name))
    if (line.startsWith('out/core.klib/.names/'))
      int.parse(line.substring('out/core.klib/.names/'.length)),
};

/// The shard a module writes [name] in, among [shards]: FNV-1a of its bytes.
int _shardOf(String name, int shards) {
  var hash = 0x811c9dc5;
  for (final int byte in utf8.encode(name)) {
    hash = ((hash ^ byte) * 0x01000193) & 0xffffffff;
  }
  return hash % shards;
}

void _edit(String path, String from, String to) {
  final String before = _text(path);
  expect(before, contains(from), reason: path);
  _write(path, before.replaceFirst(from, to));
}

void _append(String path, String text) => _write(path, '${_text(path)}\n$text');

/// The files below [dir], relative to it, each with its bytes.
Map<String, List<int>> _tree(String dir) => {
  for (final FileSystemEntity entity in Directory(
    '${_ws.path}/$dir',
  ).listSync(recursive: true))
    if (entity is File) _relative(entity, dir): entity.readAsBytesSync(),
};

/// Whether Bazel reruns [user], compiled with the digests of `core` into
/// `out`, after [edit] to `core`'s sources: `core` (into `edited`) and
/// [deps]'s other modules (into both) are compiled, and an input of [user]
/// changed that its unused-inputs list does not name.
///
/// An outline is one input, a tree; each file below `core.klib` is one.
bool _rerunsAfter(
  String user,
  void Function() edit, {
  List<String> deps = const ['core'],
  int shards = 64,
}) {
  for (final String dep in deps.where((dep) => dep != 'core')) {
    _compile(_moduleArgs(dep));
    _compile(_moduleArgs(dep, out: 'edited'));
  }
  _compile(_digestArgs('core', shards: shards));
  _compile(_digestArgs(user, deps: deps, digestDeps: ['core']));
  edit();
  _compile(_digestArgs('core', out: 'edited', shards: shards));
  return _usedInputChanged(_unused(user), deps);
}

/// Whether an input that [unused], the list of a compile against `out`, does
/// not name differs in `edited`: the outlines of [deps] and each digest file
/// of `core`. Bazel compares the inputs the last run used, so it notices a
/// used file that is gone, and never a file that is new.
bool _usedInputChanged(Set<String> unused, List<String> deps) {
  final changed = <String>{
    for (final String dep in deps)
      if (!_sameTree('out/$dep.koutline', 'edited/$dep.koutline'))
        'out/$dep.koutline',
  };
  final Map<String, List<int>> before = _tree('out/core.klib');
  final Map<String, List<int>> after = _tree('edited/core.klib');
  before.forEach((file, bytes) {
    final List<int>? now = after[file];
    if (now == null || !_sameBytes(bytes, now)) {
      changed.add('out/core.klib/$file');
    }
  });
  return changed.difference(unused).isNotEmpty;
}

bool _sameTree(String a, String b) {
  final Map<String, List<int>> left = _tree(a);
  final Map<String, List<int>> right = _tree(b);
  return left.length == right.length &&
      left.entries.every(
        (entry) =>
            right[entry.key] != null &&
            _sameBytes(entry.value, right[entry.key]!),
      );
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

List<String> _noOptions() => const [];

int _shards() => 64;

/// What compiling a dependant again, against the outlines in `edited`, gives.
enum _Recompiled { same, changed, fails }

/// Compiles [user] into `edited`, against `edited`'s outlines of [deps], and
/// compares its kernel and outline with those in `out`.
_Recompiled _recompile(String user, {List<String> deps = const ['core']}) {
  final ProcessResult result = _run(
    _digestArgs(user, deps: deps, digestDeps: ['core'], out: 'edited'),
  );
  if (result.exitCode != 0) return _Recompiled.fails;
  return _sameTree('out/$user.kmod', 'edited/$user.kmod') &&
          _sameTree('out/$user.koutline', 'edited/$user.koutline')
      ? _Recompiled.same
      : _Recompiled.changed;
}

/// The request that compiles the entry [main] against the outlines of [deps].
List<String> _entryArgs(
  String main, {
  required List<String> deps,
  String out = 'out',
  List<String> extra = const [],
}) => [
  ..._common('$out/entry.package_config.json', deps),
  for (final String dep in deps) ...['--input-kmod', '$out/$dep.koutline'],
  '--source',
  'org-dartlang-root:///$main',
  '--input-source',
  main,
  '--own-source-file',
  main,
  '--no-drop',
  '--output',
  '$out/entry.kmod',
  '--excluded-output',
  '$out/entry.excluded',
  '--unused-inputs-list',
  '$out/entry.unused',
  ...extra,
];

List<String> _common(String packageConfig, List<String> packages) => [
  '--target',
  'vm',
  '--dart-sdk-summary',
  _platform,
  '--packages-file',
  packageConfig,
  for (final String package in packages) ...['--record', '$package|$package|'],
  '--multi-root',
  '.',
  '--multi-root-scheme',
  'org-dartlang-root',
  '-Ddart.vm.product=false',
];

ProcessResult _run(List<String> args, {Map<String, String>? environment}) {
  final int out = args.indexOf('--output');
  Directory('${_ws.path}/${args[out + 1]}').parent.createSync(recursive: true);
  var given = args;
  // Windows takes no command of more than 32,767 characters.
  if (args.fold(0, (length, arg) => length + arg.length + 1) > 16000) {
    _write('args.params', args.join('\n'));
    given = ['@args.params'];
  }
  return Process.runSync(
    _dartaotruntime,
    [_tool, ...given],
    workingDirectory: _ws.path,
    environment: environment,
  );
}

/// The request [args] for the web: JavaScript in place of kernels.
List<String> _forWeb(List<String> args) => [
  for (final arg in args)
    if (arg == 'vm')
      'dartdevc'
    else if (arg == _platform)
      _webPlatform
    else if (!arg.startsWith('-Ddart.vm.'))
      arg,
];

/// What the index of the web module [dir] says of each of its files.
List<({String path, Map<String, List<String>> libraries})> _webFiles(
  String dir,
) => [
  for (final Map<String, dynamic> file
      in ((jsonDecode(_text('$dir/index.json'))
                  as Map<String, dynamic>)['files']
              as List)
          .cast<Map<String, dynamic>>())
    (
      path: file['path'] as String,
      libraries: {
        for (final MapEntry(:key, :value)
            in (file['libraries'] as Map<String, dynamic>).entries)
          key: (value as List).cast<String>(),
      },
    ),
];

/// The digest of each file below [tops] as Bazel sends it, by its path.
Map<String, Uint8List> _sent(List<String> tops) => {
  for (final top in tops)
    for (final FileSystemEntity entity in [
      if (FileSystemEntity.isFileSync('${_ws.path}/$top'))
        File('${_ws.path}/$top')
      else if (Directory('${_ws.path}/$top') case final directory
          when directory.existsSync())
        ...directory.listSync(recursive: true),
    ])
      if (entity is File)
        entity.path.substring('${_ws.path}/'.length).replaceAll(r'\', '/'): utf8
            .encode(
              [
                for (final int byte in sha256Of(entity.readAsBytesSync()))
                  byte.toRadixString(16).padLeft(2, '0'),
              ].join(),
            ),
};

void _compile(List<String> args) {
  final ProcessResult result = _run(args);
  expect(result.exitCode, 0, reason: '${result.stderr}');
}

/// Runs the program linked from [entry] and the kernels of [modules], the
/// entry first, as `kernel_link` orders them.
ProcessResult _runLinked(String entry, List<String> modules) {
  final bytes = BytesBuilder()..add(_read('$entry/entry.dill'));
  for (final module in modules) {
    _kernelsOf(module).forEach(bytes.add);
  }
  File('${_ws.path}/app.dill').writeAsBytesSync(bytes.takeBytes());
  return Process.runSync(_dart, ['app.dill'], workingDirectory: _ws.path);
}

const _leaf = r'''
import 'src/shapes.dart';

export 'src/shapes.dart';

/// Greets [name].
String greet(String name, {String punctuation = '!'}) {
  return 'hello $name$punctuation ${_twice(defaultSides)}';
}

int _twice(int n) => n * 2;

const int defaultSides = 4;

final List<int> cache = [1, 2, 3];

class Counter {
  int count = 0;

  int next() {
    count += 1;
    return count;
  }
}
''';

const _shapes = '''
class Point {
  const Point(this.x, this.y);

  final int x;
  final int y;
}
''';

const _mixins = '''
mixin Loud {
  String shout(String text) {
    if (text.isEmpty) throw StateError('nothing to shout');
    return text.toUpperCase();
  }
}
''';

const _mid = r'''
import 'package:leaf/leaf.dart';
import 'package:leaf/mixins.dart';

class Speaker with Loud {
  const Speaker();
}

const origin = Point(0, 0);

String announce(String name) =>
    const Speaker().shout(greet(name)) + ' ${origin.x} ${Counter().next()}';
''';

const _top = '''
import 'package:mid/mid.dart';

String headline() => announce('top');
''';

const _main = r'''
import 'package:mid/mid.dart';
import 'package:top/top.dart';

void main() {
  print(headline());
  try {
    const Speaker().shout('');
  } on StateError catch (error, stack) {
    print(error.message);
    print(stack.toString().split('\n').first);
  }
}
''';

/// A persistent worker of the module compiler, driven as Bazel drives one:
/// one request at a time, each answered with its exit code and output.
/// [log] is what the worker wrote to stderr, which Bazel keeps as the
/// worker's log.
class _Worker {
  _Worker._(this._process) {
    _process.stdout.listen(_bytes.addAll);
    _process.stderr.transform(utf8.decoder).listen(_log.write);
  }

  static Future<_Worker> start({
    List<String> flags = const [],
    Map<String, String>? environment,
  }) async => _Worker._(
    await Process.start(
      _dartaotruntime,
      [_tool, '--persistent_worker', ...flags],
      workingDirectory: _ws.path,
      environment: environment,
    ),
  );

  final Process _process;
  final List<int> _bytes = [];
  final StringBuffer _log = StringBuffer();

  String get log => '$_log';

  /// Sends [args] as one request, with the digest of each path in [inputs].
  Future<({int exitCode, String output})> request(
    List<String> args, {
    Map<String, Uint8List> inputs = const {},
  }) async {
    final int out = args.indexOf('--output');
    Directory('${_ws.path}/${args[out + 1]}').parent
        .createSync(recursive: true);
    final Uint8List payload = encodeWorkRequestForTest(
      arguments: args,
      inputs: inputs,
    );
    _process.stdin
      ..add(encodeVarintForTest(payload.length))
      ..add(payload);
    await _process.stdin.flush();
    while (true) {
      final ({int at, int value})? length = _varint(_bytes, 0);
      if (length != null && _bytes.length >= length.at + length.value) {
        final List<int> frame = _bytes.sublist(
          length.at,
          length.at + length.value,
        );
        _bytes.removeRange(0, length.at + length.value);
        return _response(frame);
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  Future<int> close() async {
    await _process.stdin.close();
    return await _process.exitCode;
  }

  static ({int at, int value})? _varint(List<int> bytes, int start) {
    var value = 0;
    var at = start;
    for (var shift = 0; at < bytes.length; shift += 7) {
      final int byte = bytes[at++];
      value |= (byte & 0x7f) << shift;
      if (byte < 0x80) return (at: at, value: value);
    }
    return null;
  }

  /// The exit code (field 1) and output (field 2) of a `WorkResponse`.
  static ({int exitCode, String output}) _response(List<int> frame) {
    var exitCode = 0;
    var output = '';
    var at = 0;
    while (at < frame.length) {
      final ({int at, int value}) tag = _varint(frame, at)!;
      final ({int at, int value}) value = _varint(frame, tag.at)!;
      at = value.at;
      if (tag.value & 7 == 2) {
        if (tag.value >> 3 == 2) {
          output = utf8.decode(frame.sublist(at, at + value.value));
        }
        at += value.value;
      } else if (tag.value >> 3 == 1) {
        exitCode = value.value;
      }
    }
    return (exitCode: exitCode, output: output);
  }
}

/// A plugin's platform interface, as `package:plugin_platform_interface`
/// shapes one: the class every implementation extends, with a named token.
const _pluginInterface = '''
abstract class PlatformInterface {
  PlatformInterface({required Object token}) : _token = token;

  final Object _token;

  Object get token => _token;
}
''';

/// A package that extends it with a `super(...)` initializer, as every
/// `*_platform_interface` package does.
const _pluginPlatform = '''
import 'package:plugin/plugin.dart';

abstract class CookiePlatform extends PlatformInterface {
  CookiePlatform() : super(token: _token);

  static final Object _token = Object();
}
''';

void _writeClosure() {
  _write('leaf/lib/leaf.dart', _leaf);
  _write('leaf/lib/src/shapes.dart', _shapes);
  _write('leaf/lib/mixins.dart', _mixins);
  _write('mid/lib/mid.dart', _mid);
  _write('top/lib/top.dart', _top);
  _write('app/main.dart', _main);
}

/// A cache that keeps nothing and wipes a file of source texts when the next is
/// read, so a link that holds the texts of the whole program links zeros.
class _OneTextFile extends KernelLinkCache {
  _OneTextFile() : super(maxCacheBytes: 0);

  Uint8List? _last;

  @override
  Uint8List dillBytesOf(String path, Map<String, Uint8List>? inputs) {
    final Uint8List bytes = super.dillBytesOf(path, inputs);
    if (path.endsWith('.texts')) {
      _last?.fillRange(0, _last!.length, 0);
      _last = bytes;
    }
    return bytes;
  }
}

/// Where the source map of [file] of the web module [dir] says each line of it
/// that holds a `mark<n>` comes from: `mark<n>` by `<source>:<line>`.
Map<String, String> _marks(String dir, String file) {
  final map = jsonDecode(_text('$dir/$file.map')) as Map<String, dynamic>;
  final List<String> sources = (map['sources'] as List).cast<String>();
  const digits =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final List<String> lines = _text('$dir/$file').split('\n');
  final marks = <String, String>{};
  var source = 0;
  var line = 0;
  for (final (int i, String row)
      in (map['mappings'] as String).split(';').indexed) {
    String? first;
    for (final String segment in row.split(',')) {
      final numbers = <int>[];
      var value = 0;
      var shift = 0;
      for (final String letter in segment.split('')) {
        final int digit = digits.indexOf(letter);
        value |= (digit & 31) << shift;
        shift += 5;
        if (digit & 32 != 0) continue;
        numbers.add(value.isOdd ? -(value >> 1) : value >> 1);
        value = shift = 0;
      }
      if (numbers.length < 4) continue;
      source += numbers[1];
      line += numbers[2];
      first ??= '${sources[source]}:${line + 1}';
    }
    final String? mark = RegExp(r'mark\d+').firstMatch(lines[i])?[0];
    if (mark != null && first != null) marks[mark] = first;
  }
  return marks;
}

void main(List<String> args) {
  final runfiles = Runfiles.create();
  final tools = jsonDecode(
    File(runfiles.rlocation(args.single)).readAsStringSync(),
  ) as Map<String, dynamic>;
  String tool(String key) =>
      File(runfiles.rlocation(tools[key] as String)).absolute.path;
  _tool = tool('module_compiler');
  _dartaotruntime = tool('dartaotruntime');
  _platform = tool('platform');
  _webPlatform = tool('web_platform');
  _dart = tool('dart');

  setUp(() {
    _ws = Directory.systemTemp.createTempSync('module_compiler_test_');
    _writeClosure();
  });

  tearDown(() {
    _ws.deleteSync(recursive: true);
  });

  group('an outline', () {
    // What an edit to `leaf.dart` does to the module's outline: only an edit
    // a dependant can observe changes it, so only that edit recompiles the
    // dependants. The kernel changes with every one of them.
    final edits = <String, (String Function(String), bool)>{
      'a body edit of a function': (
        (s) => s.replaceFirst("'hello ", "'good day "),
        false,
      ),
      'a body edit of a method': (
        (s) => s.replaceFirst('count += 1;', 'count += 2;'),
        false,
      ),
      'a body edit of a private function': (
        (s) => s.replaceFirst('n * 2', 'n + n'),
        false,
      ),
      'a comment that moves every line': (
        (s) => '// A comment.\n// And another.\n$s',
        false,
      ),
      'a doc comment': (
        (s) =>
            s.replaceFirst('/// Greets [name].', '/// Says hello to [name].'),
        false,
      ),
      'an initializer of the same type': (
        (s) => s.replaceFirst('[1, 2, 3]', '[4, 5]'),
        false,
      ),
      'a changed signature': (
        (s) => s.replaceFirst(
          'String greet(String name,',
          'String greet(Object name,',
        ),
        true,
      ),
      'a changed default value': (
        (s) => s.replaceFirst("punctuation = '!'", "punctuation = '?'"),
        true,
      ),
      'a changed const value': (
        (s) => s.replaceFirst('defaultSides = 4', 'defaultSides = 5'),
        true,
      ),
      'an initializer that changes the inferred type': (
        (s) => s
            .replaceFirst('[1, 2, 3]', '[1.5]')
            .replaceFirst('List<int> cache', 'cache'),
        true,
      ),
      'a new public function': ((s) => '$s\nint added() => 1;\n', true),
      // Private members are part of the outline: a dependant's classes can
      // inherit them.
      'a new private function': ((s) => '$s\nint _added() => 1;\n', true),
    };
    for (final MapEntry<String, (String Function(String), bool)> edit
        in edits.entries) {
      final (String Function(String) apply, bool changes) = edit.value;
      test(
        '${changes ? 'changes' : 'is byte-identical'} after ${edit.key}',
        () {
          _compile(_moduleArgs('leaf'));
          final Uint8List outline = _read('out/leaf.koutline/outline.dill');
          final List<List<int>> kernels = _kernelsOf('out/leaf.kmod');
          final String edited = apply(_leaf);
          expect(edited, isNot(_leaf), reason: 'the edit must apply');
          _write('leaf/lib/leaf.dart', edited);
          _compile(_moduleArgs('leaf', out: 'edited'));
          expect(
            _read('edited/leaf.koutline/outline.dill'),
            changes ? isNot(outline) : outline,
          );
          expect(_kernelsOf('edited/leaf.kmod'), isNot(kernels));
        },
      );
    }

    test('keeps a mixin whole, so a body edit of one changes it', () {
      _compile(_moduleArgs('leaf'));
      final Uint8List outline = _read('out/leaf.koutline/outline.dill');
      _write(
        'leaf/lib/mixins.dart',
        _mixins.replaceFirst('toUpperCase', 'toLowerCase'),
      );
      _compile(_moduleArgs('leaf', out: 'edited'));
      expect(_read('edited/leaf.koutline/outline.dill'), isNot(outline));
    });
  });

  group('a closed outline', () {
    const closed = ['--write-closure'];

    Map<String, dynamic> index(String name) =>
        jsonDecode(_text('out/$name.koutline/index.json'))
            as Map<String, dynamic>;

    test('carries the modules its declarations name, and no others', () {
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      _compile(_moduleArgs('top', deps: ['mid'], extra: closed));
      expect(index('leaf')['closure'], isEmpty);
      expect(index('leaf')['refs'], isEmpty);
      // `mid` mixes in `Loud` and keeps a const `Point`: it names `leaf`.
      expect(index('mid')['closure'], [index('leaf')['id']]);
      expect(index('mid')['refs'], [
        'package:leaf/mixins.dart',
        'package:leaf/src/shapes.dart',
      ]);
      // `top` uses `mid` in a body only: its outline names nothing.
      expect(index('top')['closure'], isEmpty);
      expect(index('top')['refs'], isEmpty);
      final id = index('leaf')['id'] as String;
      expect(
        _read('out/mid.koutline/closure/$id/outline.dill'),
        _read('out/leaf.koutline/outline.dill'),
      );
    });

    test('a dependant compiles against a module whose imports it does not '
        'carry', () {
      // `body` imports `leaf` and uses it in a body only: its outline names
      // nothing of `leaf`, so a dependant has no `leaf` to bind its import to.
      _write('body/lib/body.dart', '''
import 'package:leaf/leaf.dart';

String shout() => greet('body');
''');
      _write('user/lib/user.dart', '''
import 'package:body/body.dart';

String twice() => shout() + shout();
''');
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('body', deps: ['leaf'], extra: closed));
      expect(index('body')['closure'], isEmpty);
      _compile(_moduleArgs('user', deps: ['body'], extra: closed));
      _compile(
        _moduleArgs(
          'user',
          deps: ['leaf', 'body'],
          out: 'full',
          inputs: {'leaf': 'out/leaf.koutline', 'body': 'out/body.koutline'},
        ),
      );
      expect(_sameTree('out/user.kmod', 'full/user.kmod'), isTrue);
    });

    test('a library only another library of its module imports, and one a '
        'facade re-exports, stay loadable', () {
      // The shape of `material_color_utilities`: `result.dart` is reached by
      // the facade's export and by `impl.dart`'s import only, and a dependant
      // names `Result` in a signature.
      _write('facade/lib/src/result.dart', '''
class Result {
  const Result();

  int get v => 7;
}
''');
      _write('facade/lib/src/impl.dart', """
import 'result.dart';

Future<Result> runImpl() async => const Result();
""");
      _write('facade/lib/facade.dart', """
export 'src/impl.dart';
export 'src/result.dart';
""");
      _write('client/lib/client.dart', """
import 'package:facade/facade.dart';

Future<Result> client() async {
  final Result r = await runImpl();
  return r;
}
""");
      _compile(_moduleArgs('facade', extra: closed));
      _compile(_moduleArgs('client', deps: ['facade'], extra: closed));
      _compile(
        _moduleArgs(
          'client',
          deps: ['facade'],
          out: 'full',
          inputs: {'facade': 'out/facade.koutline'},
        ),
      );
      expect(_sameTree('out/client.kmod', 'full/client.kmod'), isTrue);
    });

    test('an export of a library of another module is carried', () {
      // `reexport` only re-exports `Point` from `leaf`: a dependant that
      // names `Point` binds it through `reexport`'s outline.
      _write('reexport/lib/reexport.dart', """
export 'package:leaf/src/shapes.dart';
""");
      _write('client/lib/client.dart', """
import 'package:reexport/reexport.dart';

const Point origin = Point(0, 0);
""");
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('reexport', deps: ['leaf'], extra: closed));
      expect(index('reexport')['closure'], [index('leaf')['id']]);
      expect(index('reexport')['refs'], ['package:leaf/src/shapes.dart']);
      _compile(_moduleArgs('client', deps: ['reexport'], extra: closed));
    });

    test('a static module is carried by no outline, and a dependant that '
        'declares it compiles to the same bytes', () {
      _compile(_moduleArgs('leaf', extra: ['--static-outline']));
      expect(index('leaf')['static'], isTrue);
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      // `mid` names `leaf`'s classes, and carries none of it.
      expect(index('mid')['closure'], isEmpty);
      expect(index('mid')['refs'], isNotEmpty);
      final carried = Directory('${_ws.path}/out/mid.koutline/closure');
      expect(
        carried.existsSync() ? carried.listSync() : <FileSystemEntity>[],
        isEmpty,
      );
      _compile(_moduleArgs('top', deps: ['leaf', 'mid'], extra: closed));
      _compile(
        _moduleArgs(
          'top',
          deps: ['leaf', 'mid'],
          out: 'full',
          inputs: {'leaf': 'out/leaf.koutline', 'mid': 'out/mid.koutline'},
        ),
      );
      expect(_sameTree('out/top.kmod', 'full/top.kmod'), isTrue);
    });

    test('compiles a dependant to the bytes the whole closure gives', () {
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
      _compile(
        _moduleArgs(
          'top',
          deps: ['mid'],
          out: 'direct',
          inputs: {'mid': 'out/mid.koutline'},
        ),
      );
      expect(_sameTree('direct/top.kmod', 'out/top.kmod'), isTrue);
      expect(
        _read('direct/top.koutline/outline.dill'),
        _read('out/top.koutline/outline.dill'),
      );
    });

    test('a dependant reads a carried module, and its unused list keeps the '
        'carrier', () {
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      // `top` builds on `Speaker`, which mixes in a carried `Loud`.
      _write('top/lib/top.dart', """
import 'package:mid/mid.dart';

class Loudest extends Speaker {
  const Loudest();
}
""");
      _compile(_moduleArgs('top', deps: ['mid'], extra: closed));
      expect(_text('out/top.unused'), '');
    });

    test(
      'a dependant of a closed outline that is not read leaves it unused',
      () {
        _write('top/lib/top.dart', "String headline() => 'alone';\n");
        _compile(_moduleArgs('leaf', extra: closed));
        _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
        _compile(_moduleArgs('top', deps: ['mid'], extra: closed));
        expect(_text('out/top.unused'), 'out/mid.koutline\n');
      },
    );

    test(
      'an outline that records no refs carries every module it was given',
      () {
        _write('top/lib/top.dart', '''
import 'package:mid/mid.dart';

class Loudest extends Speaker {
  const Loudest();
}
''');
        _compile(_moduleArgs('leaf'));
        _compile(_moduleArgs('mid', deps: ['leaf']));
        _compile(_moduleArgs('top', deps: ['leaf', 'mid'], extra: closed));
        expect(index('top')['closure'], hasLength(2));
      },
    );

    test('keeps only the carriers of needed modules across multiple declared '
        'deps', () {
      _write('quiet/lib/quiet.dart', '''
mixin Quiet {
  String whisper() => 'shh';
}
''');
      _write('unused_mid/lib/unused_mid.dart', '''
import 'package:quiet/quiet.dart';

class Whisper with Quiet {
  const Whisper();
}
''');
      _write('direct/lib/direct.dart', '''
import 'package:quiet/quiet.dart';

class Direct with Quiet {
  const Direct();
}

String ping() => 'pong';
''');
      _write('top/lib/top.dart', '''
import 'package:direct/direct.dart';
import 'package:mid/mid.dart';

class Loudest extends Speaker {
  const Loudest();
}

String callDirect() => ping();
''');
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      _compile(_moduleArgs('quiet', extra: closed));
      _compile(_moduleArgs('unused_mid', deps: ['quiet'], extra: closed));
      _compile(_moduleArgs('direct', deps: ['quiet'], extra: closed));
      _compile(
        _moduleArgs(
          'top',
          deps: ['mid', 'unused_mid', 'direct'],
          extra: closed,
        ),
      );
      expect(_unused('top'), {'out/unused_mid.koutline'});
    });

    test('keeps a transitive carrier when only a carried leaf is needed', () {
      _write('high/lib/high.dart', '''
import 'package:mid/mid.dart';

class Broadcaster extends Speaker {
  const Broadcaster();
}
''');
      _write('top/lib/top.dart', '''
import 'package:high/high.dart';

class TopBroadcaster extends Broadcaster {
  const TopBroadcaster();
}
''');
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      _compile(_moduleArgs('high', deps: ['mid'], extra: closed));
      expect(index('high')['closure'], hasLength(2));
      _compile(_moduleArgs('top', deps: ['high'], extra: closed));
      expect(_text('out/top.unused'), '');

      _write('top/lib/top.dart', "String headline() => 'alone';\n");
      _compile(
        _moduleArgs(
          'top',
          deps: ['high'],
          out: 'alone',
          inputs: {'high': 'out/high.koutline'},
          extra: closed,
        ),
      );
      expect(_text('alone/top.unused'), 'out/high.koutline\n');
    });

    test('library digests with a closed outline keep per-library digests when '
        'only the declared module is needed, and drop them when a carried '
        'module is needed', () {
      _write('mid/lib/direct_only.dart', 'int directOnly() => 1;\n');
      _write('mid/lib/extra.dart', 'int unusedMid() => 0;\n');
      _write('direct_user/lib/direct_user.dart', '''
import 'package:mid/direct_only.dart';

int callDirect() => directOnly();
''');
      _write('carried_user/lib/carried_user.dart', '''
import 'package:mid/mid.dart';

class Loudest extends Speaker {
  const Loudest();
}
''');
      _compile([..._moduleArgs('leaf'), ...closed]);
      _compile([
        ..._digestArgs('mid', deps: ['leaf']),
        ...closed,
      ]);

      _compile([
        ..._digestArgs('direct_user', deps: ['mid'], digestDeps: ['mid']),
        ...closed,
      ]);
      expect(_unused('direct_user'), contains('out/mid.koutline'));
      expect(_unusedKeys('direct_user'), {
        'mid/lib/extra.dart',
        'mid/lib/mid.dart',
      });

      _compile([
        ..._digestArgs('carried_user', deps: ['mid'], digestDeps: ['mid']),
        ...closed,
      ]);
      final Set<String> carriedUnused = _unused('carried_user');
      expect(carriedUnused, isNot(contains('out/mid.koutline')));
      expect(carriedUnused, contains('out/mid.klib/.libraries'));
      expect(carriedUnused, contains('out/mid.klib/.extensions'));
      expect(_unusedKeys('carried_user'), {
        'mid/lib/direct_only.dart',
        'mid/lib/extra.dart',
        'mid/lib/mid.dart',
      });
    });

    test('leaves unused-inputs empty and writes excluded output when a '
        'library is left out with closed-outline deps', () {
      _write('unused_dep/lib/unused_dep.dart', 'int u() => 0;\n');
      _write('top/lib/top.dart', '''
import 'package:mid/mid.dart';

class Loudest extends Speaker {
  const Loudest();
}
''');
      _write('top/lib/web.dart', '''
import 'dart:html';

String web() => '';
''');
      _compile(_moduleArgs('leaf', extra: closed));
      _compile(_moduleArgs('mid', deps: ['leaf'], extra: closed));
      _compile(_moduleArgs('unused_dep', extra: closed));
      _compile(_moduleArgs('top', deps: ['mid', 'unused_dep'], extra: closed));
      expect(_text('out/top.unused'), '');
      expect(
        _text('out/top.excluded'),
        contains('package:top/web.dart\tcompile error:'),
      );
    });
  });

  test('kernels are byte-identical compiled against outlines and against '
      'full kernels', () {
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
    // Each dependency once more as its whole kernels in one file, named by an
    // index as an outline is.
    for (final name in ['leaf', 'mid']) {
      final bytes = BytesBuilder();
      _kernelsOf('out/$name.kmod').forEach(bytes.add);
      File('${_ws.path}/out/$name.full/full.dill')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(bytes.takeBytes());
      _write(
        'out/$name.full/index.json',
        jsonEncode({
          'version': 2,
          'outline': 'full.dill',
          'excluded': <String>[],
        }),
      );
    }
    const full = {'leaf': 'out/leaf.full', 'mid': 'out/mid.full'};
    _compile(_moduleArgs('mid', deps: ['leaf'], out: 'full', inputs: full));
    _compile(
      _moduleArgs('top', deps: ['leaf', 'mid'], out: 'full', inputs: full),
    );
    for (final name in ['mid', 'top']) {
      expect(_sameTree('full/$name.kmod', 'out/$name.kmod'), isTrue);
      expect(
        _read('full/$name.koutline/outline.dill'),
        _read('out/$name.koutline/outline.dill'),
      );
    }
  });

  test('a linked closure runs, with the position of a mixed-in member', () {
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
    _compile(_entryArgs('app/main.dart', deps: ['leaf', 'mid', 'top']));
    final ProcessResult result = _runLinked('out/entry.kmod', [
      'out/leaf.kmod',
      'out/mid.kmod',
      'out/top.kmod',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final List<String> lines = const LineSplitter().convert(
      result.stdout as String,
    );
    expect(lines[0], 'HELLO TOP! 8 0 1');
    expect(lines[1], 'nothing to shout');
    // The frame of the member `Speaker` took from `Loud`, in another module.
    expect(lines[2], contains('package:leaf/mixins.dart:3:23'));
  });

  group('an entry point a dependency module defines', () {
    // An app's `lib/main.dart` that its library lists: the entry names it by
    // its `package:` URI and declares no file for it.
    List<String> linkedEntry(List<String> deps) => [
      ..._common('out/entry.package_config.json', deps),
      for (final String dep in deps) ...['--input-kmod', 'out/$dep.koutline'],
      '--source',
      'package:app/main.dart',
      '--no-drop',
      '--output',
      'out/entry.kmod',
      '--excluded-output',
      'out/entry.excluded',
      '--unused-inputs-list',
      'out/entry.unused',
    ];

    setUp(() {
      _write(
        'app/lib/main.dart',
        _main.replaceFirst(
          'void main() {',
          "void main() {\n  print(StackTrace.current.toString().split('\\n').first);",
        ),
      );
    });

    test("runs that library's main, under its package: URI, compiled once", () {
      _compile(_moduleArgs('leaf'));
      _compile(_moduleArgs('mid', deps: ['leaf']));
      _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
      _compile(_moduleArgs('app', deps: ['leaf', 'mid', 'top']));
      _compile(linkedEntry(['leaf', 'mid', 'top', 'app']));
      // The entry defines no library: `main.dart` is the app module's.
      final index = jsonDecode(_text('out/entry.kmod/index.json')) as Map;
      final kernel = (index['sccs'] as List).single as Map;
      expect(kernel['imports'], ['app/lib/main.dart']);
      // The app module is used: the program's `main` is there.
      expect(_text('out/entry.unused'), isNot(contains('app.koutline')));
      final ProcessResult result = _runLinked('out/entry.kmod', [
        'out/app.kmod',
        'out/leaf.kmod',
        'out/mid.kmod',
        'out/top.kmod',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final List<String> lines = const LineSplitter().convert(
        result.stdout as String,
      );
      expect(lines[0], contains('main (package:app/main.dart:5:'));
      expect(lines[1], 'HELLO TOP! 8 0 1');
    });

    test('fails when the library declares no main', () {
      _write('app/lib/main.dart', "String notMain() => 'x';\n");
      _compile(_moduleArgs('leaf'));
      _compile(_moduleArgs('app', deps: ['leaf']));
      final ProcessResult result = _run(linkedEntry(['leaf', 'app']));
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'the entry point package:app/main.dart declares no '
          'top-level `main`',
        ),
      );
    });

    test('fails when no dependency module defines it', () {
      _compile(_moduleArgs('leaf'));
      final ProcessResult result = _run(linkedEntry(['leaf']));
      expect(result.exitCode, isNot(0));
    });
  });

  test('the same request gives the same bytes in a worker and by itself, '
      'whatever order names the inputs', () async {
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
    final Process worker = await Process.start(_dartaotruntime, [
      _tool,
      '--persistent_worker',
    ], workingDirectory: _ws.path);
    final responses = <int>[];
    worker.stdout.listen(responses.addAll);
    Future<void> request(List<String> args) async {
      final int out = args.indexOf('--output');
      Directory('${_ws.path}/${args[out + 1]}').parent
          .createSync(recursive: true);
      final Uint8List payload = encodeWorkRequestForTest(
        arguments: args,
        inputs: const {},
      );
      final int before = responses.length;
      worker.stdin
        ..add(encodeVarintForTest(payload.length))
        ..add(payload);
      await worker.stdin.flush();
      while (responses.length == before) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await request(_moduleArgs('leaf', out: 'warm'));
    await request(_moduleArgs('mid', deps: ['leaf'], out: 'warm'));
    // The dependencies named in the other order.
    await request(_moduleArgs('top', deps: ['mid', 'leaf'], out: 'warm'));
    await worker.stdin.close();
    expect(await worker.exitCode, 0);
    for (final name in ['leaf', 'mid', 'top']) {
      expect(_sameTree('warm/$name.kmod', 'out/$name.kmod'), isTrue);
      expect(
        _read('warm/$name.koutline/outline.dill'),
        _read('out/$name.koutline/outline.dill'),
      );
    }
  });

  group('a worker that keeps the front end state', () {
    setUp(() {
      _write('plugin/lib/plugin.dart', _pluginInterface);
      _write('platform/lib/platform.dart', _pluginPlatform);
      // One module in two configurations, as `bazel-out/k8-dbg` and
      // `bazel-out/k8-dbg-ST-<hash>` hold it in one build: the same
      // libraries, in outlines under two paths.
      _compile(_moduleArgs('plugin', out: 'x'));
      _compile(_moduleArgs('plugin', out: 'y'));
      _compile(_moduleArgs('platform', deps: ['plugin'], out: 'x'));
    });

    // The shortest sequence of the crash that `e2e/android_plugins` showed
    // in a worker (`Null check operator used on a null value` in
    // `InferenceVisitorImpl.visitInternalSuperInitializer`): each
    // configuration's outline loaded twice, alternating. The last request
    // reused the first outline of `x` while the library's references pointed
    // into the outline of `y` loaded after it.
    test('compiles a module against one configuration after the other, '
        'alternating, as by itself', () async {
      final _Worker worker = await _Worker.start();
      for (final (int i, String config) in ['y', 'x', 'y', 'x'].indexed) {
        final ({int exitCode, String output}) result = await worker.request(
          _moduleArgs(
            'platform',
            deps: ['plugin'],
            out: 'w$i',
            inputs: {'plugin': '$config/plugin.koutline'},
          ),
        );
        expect(result.exitCode, 0, reason: 'request $i: ${result.output}');
        expect(_sameTree('w$i/platform.kmod', 'x/platform.kmod'), isTrue);
      }
      expect(await worker.close(), 0);
      expect(worker.log, isNot(contains('module_compiler:')));
    });

    // The two configurations above hold the same bytes, as those of a package
    // and of an app's fix-up that changed nothing do.
    for (final (String target, List<String> Function(List<String>) forTarget)
        in <(String, List<String> Function(List<String>))>[
          ('the VM', (args) => args),
          ('the web', _forWeb),
        ]) {
      group('for $target, with outlines of the same bytes under two paths', () {
        List<String> request(String config, String out) => forTarget(
          _moduleArgs(
            'platform',
            deps: ['plugin', 'idle'],
            out: out,
            inputs: {
              for (final dep in ['plugin', 'idle'])
                dep: '$config/$dep.koutline',
            },
          ),
        );

        /// Serves [configs] in turn, as Bazel asks for it, and compares all that
        /// each request writes with a compile of its own. Returns how many
        /// outlines each loaded.
        Future<List<int>> serve(
          List<({String config, void Function() before})> configs,
        ) async {
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing'],
          );
          for (final (int i, (:config, :before)) in configs.indexed) {
            before();
            _compile(request(config, 'cold$i'));
            final ({int exitCode, String output}) result = await worker.request(
              request(config, 'warm$i'),
              inputs: _sent(['x', 'y']),
            );
            expect(result.exitCode, 0, reason: 'request $i: ${result.output}');
            for (final tree in ['platform.kmod', 'platform.koutline']) {
              expect(
                _sameTree('warm$i/$tree', 'cold$i/$tree'),
                isTrue,
                reason: 'request $i: $tree',
              );
            }
            final String unused = _text('warm$i/platform.unused');
            expect(unused, _text('cold$i/platform.unused'));
            expect(unused, '$config/idle.koutline\n');
            expect(
              _text('warm$i/platform.excluded'),
              _text('cold$i/platform.excluded'),
            );
          }
          expect(await worker.close(), 0);
          return [
            for (final Match match in RegExp(
              r' loaded=(\d+) ',
            ).allMatches(worker.log))
              int.parse(match[1]!),
          ];
        }

        setUp(() {
          _write('idle/lib/idle.dart', 'int idle() => 0;\n');
          for (final config in ['x', 'y']) {
            for (final module in ['plugin', 'idle']) {
              _compile(forTarget(_moduleArgs(module, out: config)));
            }
          }
        });

        test('reads each of them once', () async {
          expect(
            _read('x/plugin.koutline/outline.dill'),
            _read('y/plugin.koutline/outline.dill'),
          );
          expect(
            await serve([
              for (final config in ['x', 'y', 'x', 'y', 'y', 'x'])
                (config: config, before: () {}),
            ]),
            [2, 0, 0, 0, 0, 0],
          );
        });

        test('takes its own when the bytes of one path change', () async {
          void edit(String config, String from, String to) {
            _edit('plugin/lib/plugin.dart', from, to);
            _compile(forTarget(_moduleArgs('plugin', out: config)));
          }

          const one = 'Object get token => _token;';
          const two = 'Object get token => _token;\n\n  int get added => 1;';
          expect(
            await serve([
              (config: 'x', before: () {}),
              (config: 'y', before: () {}),
              // Only `y` has the new member, then both have, then only `x`.
              (config: 'y', before: () => edit('y', one, two)),
              (config: 'x', before: () {}),
              (config: 'y', before: () {}),
              (
                config: 'x',
                before: () =>
                    _compile(forTarget(_moduleArgs('plugin', out: 'x'))),
              ),
              (config: 'y', before: () => edit('y', two, one)),
              (config: 'x', before: () {}),
            ]),
            [2, 0, 1, 1, 1, 0, 1, 1],
          );
        });

        test('answers a request that names both as a compile of its own '
            'does', () async {
          List<String> both(String out) => [
            ...request('x', out),
            '--input-kmod',
            'y/plugin.koutline',
          ];
          final ProcessResult cold = _run(both('cold'));
          expect(cold.exitCode, isNot(0), reason: '${cold.stderr}');
          final _Worker worker = await _Worker.start();
          for (final config in ['x', 'y']) {
            final Map<String, Uint8List> inputs = _sent(['x', 'y']);
            final ({int exitCode, String output}) before = await worker.request(
              request(config, 'before$config'),
              inputs: inputs,
            );
            expect(before.exitCode, 0, reason: before.output);
            final ({int exitCode, String output}) named = await worker.request(
              both('both$config'),
              inputs: inputs,
            );
            expect(
              named.exitCode,
              cold.exitCode,
              reason: 'by itself: ${cold.stderr}\nhere: ${named.output}',
            );
            final ({int exitCode, String output}) after = await worker.request(
              request(config, 'after$config'),
              inputs: inputs,
            );
            expect(after.exitCode, 0, reason: after.output);
            expect(
              _sameTree(
                'after$config/platform.kmod',
                'before$config/platform.kmod',
              ),
              isTrue,
            );
          }
          expect(await worker.close(), 0);
        });
      });
    }

    // A pub package goes to another version and back: its outputs keep their
    // paths, and its language version decides what `_` is.
    test('reads the package config again when a module comes twice in a '
        'row', () async {
      const older = 'int count(List<int> l) => l.fold(0, (_, __) => 1);\n';
      const newer = 'int count(List<int> l) => l.fold(0, (_, _) => 1);\n';
      List<String> request(String out, String version) => [
        for (final String arg in _moduleArgs('dep', out: out))
          if (arg == 'dep|dep|') '$arg$version' else arg,
      ];
      final _Worker worker = await _Worker.start();
      for (final (int i, (String version, String text)) in const [
        ('3.6', older),
        ('3.8', newer),
        ('3.6', older),
        ('3.6', newer),
        ('3.8', newer),
      ].indexed) {
        _write('dep/lib/dep.dart', text);
        final ProcessResult cold = _run(request('cold$i', version));
        final ({int exitCode, String output}) warm = await worker.request(
          request('warm', version),
        );
        final why = 'request $i: ${warm.output}';
        expect(cold.exitCode, i == 3 ? isNot(0) : 0, reason: why);
        expect(warm.exitCode, cold.exitCode, reason: why);
        if (cold.exitCode != 0) continue;
        for (final tree in ['dep.kmod', 'dep.koutline']) {
          expect(_sameTree('warm/$tree', 'cold$i/$tree'), isTrue, reason: why);
        }
      }
      expect(await worker.close(), 0);
    });

    // The package's own language version is too old for its source, which
    // fails, and is then corrected.
    for (final (String what, List<String> flags) in const [
      ('shared by modules', <String>[]),
      ('of one module', ['--keep-module-min-sources=1']),
    ]) {
      test('compiles a module that failed under another language version, in '
          'a state $what', () async {
        _write('dep/lib/dep.dart', '''
int first((int, int) pair) {
  final (int one, _) = pair;
  return one;
}
''');
        final _Worker worker = await _Worker.start(flags: flags);
        for (final (int i, String version) in const [
          '2.19',
          '3.4',
          '2.19',
          '2.19',
          '3.4',
          '3.4',
        ].indexed) {
          final List<String> request = [
            for (final String arg in _moduleArgs('dep', out: 'warm'))
              if (arg == 'dep|dep|') '$arg$version' else arg,
          ];
          final ({int exitCode, String output}) result = await worker.request(
            request,
          );
          final why = 'request $i, $version: ${result.output}';
          expect(result.exitCode, version == '3.4' ? 0 : 1, reason: why);
        }
        expect(await worker.close(), 0);
      });
    }

    // Every request reads the index of each module it depends on. A worker
    // parses one once per digest Bazel gives for it, and again when the
    // digest changes.
    test('reads a dependency index once per digest', () async {
      final _Worker worker = await _Worker.start();
      const index = 'x/plugin.koutline/index.json';
      Future<({int exitCode, String output})> request(
        String out,
        Uint8List digest,
      ) => worker.request(
        _moduleArgs(
          'platform',
          deps: ['plugin'],
          out: out,
          inputs: {'plugin': 'x/plugin.koutline'},
        ),
        inputs: {index: digest},
      );
      final Uint8List digest = _sent([index])[index]!;
      final ({int exitCode, String output}) first = await request('w0', digest);
      expect(first.exitCode, 0, reason: first.output);
      _write(index, '{');
      final ({int exitCode, String output}) same = await request('w1', digest);
      expect(same.exitCode, 0, reason: same.output);
      expect(_sameTree('w1/platform.kmod', 'x/platform.kmod'), isTrue);
      final ({int exitCode, String output}) changed = await request(
        'w2',
        _sent([index])[index]!,
      );
      expect(changed.exitCode, isNot(0));
      expect(await worker.close(), 0);
    });

    test('compiles a request again from a fresh state when the kept one '
        'throws, and says so in its log', () async {
      final _Worker worker = await _Worker.start();
      final ({int exitCode, String output}) poisoned = await worker.request(
        _moduleArgs(
          'platform',
          deps: ['plugin'],
          out: 'w0',
          inputs: {'plugin': 'x/plugin.koutline'},
          extra: ['--poison-state-for-test'],
        ),
      );
      expect(poisoned.exitCode, 0, reason: poisoned.output);
      final ({int exitCode, String output}) result = await worker.request(
        _moduleArgs(
          'platform',
          deps: ['plugin'],
          out: 'w1',
          inputs: {'plugin': 'x/plugin.koutline'},
        ),
      );
      expect(result.exitCode, 0, reason: result.output);
      // One line for whoever builds, without the trace.
      expect(
        result.output,
        'module_compiler: recovered from an internal front-end error in '
        'w1/platform.kmod by compiling it again from a fresh state; the '
        'details are in the DartKernel worker log (bazel-workers/ in the '
        'output base). Please report it.\n',
      );
      expect(_sameTree('w1/platform.kmod', 'x/platform.kmod'), isTrue);
      // The state the retry made is a good one: the next request uses it.
      final ({int exitCode, String output}) next = await worker.request(
        _moduleArgs(
          'platform',
          deps: ['plugin'],
          out: 'w2',
          inputs: {'plugin': 'x/plugin.koutline'},
        ),
      );
      expect(next.exitCode, 0, reason: next.output);
      expect(await worker.close(), 0);
      final String log = worker.log;
      expect(log, contains('an internal error of the front end'));
      expect(log, contains('poisoned by a test'));
      expect(log, contains('request: w1/platform.kmod'));
      expect(log, contains('served before: w0/platform.kmod'));
      expect(
        'an internal error of the front end'.allMatches(log),
        hasLength(1),
      );
    });

    test('fails a request that throws from a fresh state too, with both '
        'traces', () async {
      _write(
        'bad/plugin.koutline/index.json',
        '{"version": 2, "outline": "outline.dill", "excluded": []}\n',
      );
      _write('bad/plugin.koutline/outline.dill', 'not a kernel file');
      final _Worker worker = await _Worker.start();
      final ({int exitCode, String output}) result = await worker.request(
        _moduleArgs(
          'platform',
          deps: ['plugin'],
          out: 'w0',
          inputs: {'plugin': 'bad/plugin.koutline'},
        ),
      );
      expect(result.exitCode, 1);
      expect(
        result.output,
        contains('the same request from a fresh state failed too'),
      );
      expect(await worker.close(), 0);
      expect(worker.log, isNot(contains('an internal error of the front end')));
    });

    group('with --worker-timing', () {
      /// The request for `platform` against the outline of `plugin` in `x`,
      /// into [out], with the extra arguments [extra].
      List<String> platform(String out, [List<String> extra = const []]) =>
          _moduleArgs(
            'platform',
            deps: ['plugin'],
            out: out,
            inputs: {'plugin': 'x/plugin.koutline'},
            extra: extra,
          );

      /// The start of the line for a request into [out] that compiled, up to
      /// its facts.
      String phases(String out) =>
          'module_compiler: timing $out/platform.kmod '
          r'total=\d+ms read=\d+ms init=\d+ms compile=\d+ms check=\d+ms '
          r'write=\d+ms';
      const rss = r'rss=\d+MB';

      test('writes one line per request: the phases, and whether the state '
          'was kept or why it started over', () async {
        final _Worker worker = await _Worker.start(flags: ['--worker-timing']);
        // Two environments stay loaded; a third evicts the oldest.
        for (final (String out, List<String> extra) in [
          ('w0', const <String>[]),
          ('w1', const <String>[]),
          ('w2', ['-Da=1']),
          ('w3', ['-Db=1']),
          ('w4', const <String>[]),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            platform(out, extra),
          );
          expect(result.exitCode, 0, reason: '$out: ${result.output}');
        }
        expect(await worker.close(), 0);
        expect(const LineSplitter().convert(worker.log), [
          matches(
            RegExp(
              '^${phases('w0')} state=fresh outlines=1 passes=1 loaded=1 '
              'hashed=\\d+ exit=0 $rss '
              r'reason=cold-start: the first request of this worker$',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w1')} state=kept outlines=1 passes=1 loaded=0 '
              'hashed=\\d+ exit=0 $rss\$',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w2')} state=fresh outlines=1 passes=1 loaded=1 '
              'hashed=\\d+ exit=0 $rss reason=new: the first request for this target '
              r'and environment \(the worker keeps 2\)$',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w3')} state=fresh outlines=1 evicted=1 passes=1 '
              'loaded=1 hashed=\\d+ exit=0 $rss reason=new: ',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w4')} state=fresh outlines=1 evicted=1 passes=1 '
              'loaded=1 hashed=\\d+ exit=0 $rss reason=evicted: '
              'requests for 2 other targets or environments came since '
              r'\(the worker keeps 2\)$',
            ),
          ),
        ]);
      });

      test('names a retry from a fresh state, and a state the memory '
          'budget dropped', () async {
        final _Worker worker = await _Worker.start(
          flags: ['--worker-timing', '--max-rss-mb=1'],
        );
        for (final (String out, List<String> extra) in [
          ('w0', ['--poison-state-for-test']),
          ('w1', const <String>[]),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            platform(out, extra),
          );
          expect(result.exitCode, 0, reason: '$out: ${result.output}');
        }
        expect(await worker.close(), 0);
        final List<String> lines = [
          for (final String line in const LineSplitter().convert(worker.log))
            if (line.startsWith('module_compiler: timing ')) line,
        ];
        expect(lines, [
          matches(RegExp(' dropped=all exit=0 $rss reason=cold-start: ')),
          matches(
            RegExp(
              r' state=fresh .* reason=max-rss: the worker held \d+ MB '
              r'after a request, over --max-rss-mb=1$',
            ),
          ),
        ]);

        // Without the budget, the poisoned state is kept and the next
        // request compiles again from a fresh one.
        final _Worker again = await _Worker.start(flags: ['--worker-timing']);
        for (final (String out, List<String> extra) in [
          ('w2', ['--poison-state-for-test']),
          ('w3', const <String>[]),
        ]) {
          final ({int exitCode, String output}) result = await again.request(
            platform(out, extra),
          );
          expect(result.exitCode, 0, reason: '$out: ${result.output}');
        }
        expect(await again.close(), 0);
        expect(
          [
            for (final String line in const LineSplitter().convert(again.log))
              if (line.startsWith('module_compiler: timing ')) line,
          ].last,
          matches(
            RegExp(
              r'^module_compiler: timing w3/platform\.kmod total=\d+ms '
              r'read=\d+ms failed=\d+ms init=\d+ms .* state=fresh .* '
              'reason=retry: an internal front-end error, compiled again '
              'from a fresh state '
              r'\(Bad state: the front-end state was poisoned by a test\)$',
            ),
          ),
        );
      });

      test('over --evict-others-above-mb, as the rules pass it, drops the '
          'states of other environments and never the one in use, with the '
          'last one given', () async {
        final _Worker worker = await _Worker.start(
          flags: [
            '--worker-timing',
            '--evict-others-above-mb=1',
            '--evict-others-above-mb=100',
          ],
        );
        // Each request says what the worker holds after it, in MB.
        for (final (String out, List<String> extra) in [
          ('w0', ['--rss-mb-for-test', '50']),
          ('w1', ['-Da=1', '--rss-mb-for-test', '150']),
          ('w2', ['-Da=1', '--rss-mb-for-test', '150']),
          ('w3', ['-Da=1', '--rss-mb-for-test', '150']),
          ('w4', ['--rss-mb-for-test', '50']),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            platform(out, extra),
          );
          expect(result.exitCode, 0, reason: '$out: ${result.output}');
        }
        expect(await worker.close(), 0);
        expect(const LineSplitter().convert(worker.log), [
          matches(RegExp('^${phases('w0')} state=fresh .* exit=0 rss=50MB ')),
          // Over it with two states: the other environment's goes.
          matches(
            RegExp(
              '^${phases('w1')} state=fresh .* dropped=others exit=0 '
              'rss=150MB reason=new: ',
            ),
          ),
          // Over it with only the state in use: that one stays.
          matches(
            RegExp(
              '^${phases('w2')} state=kept .* loaded=0 '
              r'hashed=\d+ exit=0 rss=150MB$',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w3')} state=kept .* loaded=0 '
              r'hashed=\d+ exit=0 rss=150MB$',
            ),
          ),
          matches(
            RegExp(
              '^${phases('w4')} state=fresh .* reason=max-rss: the worker '
              'held 150 MB after a request, over '
              r'--evict-others-above-mb=100$',
            ),
          ),
        ]);
      });

      test('over an explicit --max-rss-mb, drops the states of other '
          'environments first, and the one in use only when it is alone, '
          'with the last one given, whatever --evict-others-above-mb '
          'says', () async {
        final _Worker worker = await _Worker.start(
          flags: [
            '--worker-timing',
            '--evict-others-above-mb=2048',
            '--max-rss-mb=1',
            '--max-rss-mb=100',
          ],
        );
        // Each request says what the worker holds after it, in MB.
        for (final (String out, List<String> extra) in [
          ('w0', ['--rss-mb-for-test', '50']),
          ('w1', ['-Da=1', '--rss-mb-for-test', '150']),
          ('w2', ['-Da=1', '--rss-mb-for-test', '50']),
          ('w3', ['--rss-mb-for-test', '150']),
          ('w4', ['--rss-mb-for-test', '150']),
          ('w5', ['--rss-mb-for-test', '50']),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            platform(out, extra),
          );
          expect(result.exitCode, 0, reason: '$out: ${result.output}');
        }
        expect(await worker.close(), 0);
        const dropped =
            'reason=max-rss: the worker held 150 MB after a request, over '
            r'--max-rss-mb=100$';
        expect(const LineSplitter().convert(worker.log), [
          // Within budget: the state stays.
          matches(RegExp('^${phases('w0')} state=fresh .* exit=0 rss=50MB ')),
          // Over it with two states: the other environment's goes.
          matches(
            RegExp(
              '^${phases('w1')} state=fresh .* dropped=others exit=0 '
              'rss=150MB reason=new: ',
            ),
          ),
          matches(RegExp('^${phases('w2')} state=kept ')),
          matches(RegExp('^${phases('w3')} state=fresh .* $dropped')),
          // Over it with only the state in use: that one goes too.
          matches(RegExp('^${phases('w4')} state=kept .* dropped=all ')),
          matches(RegExp('^${phases('w5')} state=fresh .* $dropped')),
        ]);
      });

      group('modules that are being edited', () {
        const cap = '--kept-rss-cap-mb=300';
        const off = '--kept-rss-cap-mb=0';
        const limits = [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--keep-edited-min-sources=1',
          '--evict-others-above-mb=100',
          '--max-rss-mb=200',
          '--alone-after-ms-for-test=600000',
        ];

        /// The timing line of each of [requests] to one worker: for the module
        /// `name`, after an edit of it, with `rss` megabytes left in the
        /// worker, and after the comma what a collection leaves. From the
        /// request [otherOption] on, an option differs too.
        Future<List<String>> edits(
          List<String> flags,
          List<(String name, String rss)> requests, {
          int? otherOption,
        }) async {
          final _Worker worker = await _Worker.start(
            flags: [...limits, ...flags],
          );
          for (final (int i, (String name, String rss)) in requests.indexed) {
            _write('$name/lib/a.dart', 'int a() {\n  return ${100 + i};\n}\n');
            final String more = switch (name) {
              'klarge' => '// More.\n' * 20,
              // Below a cap of 300 MB two of 5 MB fit, and two of 8 do not, nor one of 16.
              'khuge' => '// ${'x' * 1020}\n' * 16384,
              _ when name.startsWith('kbig') => '// ${'x' * 1020}\n' * 8192,
              _ when name.startsWith('kmid') => '// ${'x' * 1020}\n' * 5120,
              _ => '',
            };
            _write('$name/lib/b.dart', 'int b() => 0;\n$more');
            final ({int exitCode, String output}) result = await worker.request(
              _moduleArgs(
                name,
                out: 'turns',
                extra: [
                  '--rss-mb-for-test',
                  rss,
                  if (otherOption != null && i >= otherOption) '-Dother=1',
                ],
              ),
            );
            expect(result.exitCode, 0, reason: result.output);
          }
          expect(await worker.close(), 0);
          final List<String> lines = const LineSplitter().convert(worker.log);
          expect(lines, hasLength(requests.length), reason: worker.log);
          return lines;
        }

        String state(String line) =>
            RegExp(r' state=(\S+)').firstMatch(line)![1]!;
        bool collected(String line) => line.contains(' trim=');
        bool dropped(String line) => line.contains(' dropped=');
        bool freed(String line) => line.contains(' freed=');

        // Two modules that have states of their own, and no shared state.
        const two = [
          ('kone', '50'),
          ('ktwo', '50'),
          ('kone', '50'),
          ('ktwo', '150'),
        ];

        for (final (
              String what,
              String rss,
              List<String> flags,
              bool collects,
              bool stays,
            )
            in [
              ('go over the soft limit', '150', [off], false, false),
              ('go over the hard limit', '250', [off], false, false),
              ('stay below 3072 MB', '3071', const [], false, true),
              ('go from 3072 MB on', '3072,3072', const [], true, false),
              (
                'go over a soft limit that a build sets',
                '150',
                ['--evict-others-above-mb=120'],
                false,
                false,
              ),
              (
                'go over a hard limit that a build sets',
                '250',
                ['--max-rss-mb=220'],
                false,
                false,
              ),
              (
                'stay over the soft limit when a build sets a hard one of 3072 MB',
                '3071',
                ['--max-rss-mb=3072'],
                false,
                true,
              ),
              (
                'stay over the soft limit when a build sets no hard one',
                '3071',
                ['--max-rss-mb=0'],
                false,
                true,
              ),
              (
                'stay when a build sets a limit and the cap',
                '250',
                [cap, '--max-rss-mb=220'],
                false,
                true,
              ),
              ('stay over the soft limit', '150', [cap], false, true),
              ('stay over the hard limit', '299', [cap], false, true),
              ('go at the cap', '300,300', [cap], true, false),
              (
                'stay when a collection is enough',
                '400,299',
                [cap],
                true,
                true,
              ),
              (
                'stay without a hard limit',
                '299',
                ['--max-rss-mb=0', cap],
                false,
                true,
              ),
              (
                'stay when the limits come after the cap',
                '299',
                [cap, '--evict-others-above-mb=100', '--max-rss-mb=200'],
                false,
                true,
              ),
              ('go when the last cap is 0', '150', [cap, off], false, false),
            ]) {
          test(what, () async {
            final List<String> lines = await edits(flags, [
              ...two,
              ('kone', rss),
              ('ktwo', '50'),
            ]);
            expect(state(lines[4]), 'module-kept');
            expect(collected(lines[4]), collects, reason: lines[4]);
            expect(dropped(lines[4]), !stays, reason: lines[4]);
            // One collection is enough for a request.
            expect(freed(lines[4]), isFalse, reason: lines[4]);
            expect(state(lines[5]), switch ((stays, collects)) {
              (true, _) => 'module-kept',
              // Small ones fit below the cap, so it comes back at once.
              (false, true) => 'module-fresh',
              (false, false) => 'fresh',
            });
          });
        }

        test(
          'stay over the hard limit when a build sets a soft one of 3072 MB, '
          'and the shared state goes',
          () async {
            final List<String> lines = await edits(
              const ['--evict-others-above-mb=3072'],
              [...two, ('kone', '3071'), ('ktwo', '50')],
            );
            expect(lines.map(dropped), [
              false,
              false,
              false,
              false,
              true,
              false,
            ]);
            expect(lines[4], contains(' dropped=others '));
            expect(state(lines[5]), 'module-kept');
          },
        );

        test('are none with the flags of consumer_low_ram.bazelrc', () async {
          final List<String> lines = await edits(
            const [
              '--max-rss-mb=1536',
              '--evict-others-above-mb=1024',
              '--module-budget-mb=512',
              '--keep-edited-min-sources=0',
            ],
            [...two, ('kone', '1100,900'), ('ktwo', '1600,900')],
          );
          expect(lines.map(state), everyElement(isNot(contains('module'))));
          expect(lines.where(collected), isEmpty);
          expect(lines.last, contains(' dropped=all '));
        });

        test('go at the limits where a build keeps every module', () async {
          final List<String> lines = await edits(
            const ['--keep-module-min-sources=1'],
            [
              ('kone', '50'),
              ('kone', '50'),
              ('ktwo', '50'),
              ('ktwo', '150,50'),
              ('ktwo', '250,50'),
            ],
          );
          expect(lines[3], contains(' dropped=others '));
          expect(lines[4], contains(' dropped=all '));
          expect(
            lines.where((line) => collected(line) || freed(line)),
            isEmpty,
          );
        });

        test('stay one at a time over the hard limit', () async {
          final List<String> lines = await edits(
            [cap],
            [('kone', '50'), for (var i = 0; i < 4; i++) ('kone', '250')],
          );
          expect(lines.map(state), [
            'module-fresh',
            ...List.filled(4, 'module-kept'),
          ]);
          // Request 0 started on a module state, so no shared state exists.
          expect(lines.map(dropped), everyElement(isFalse));
        });

        test('an alone module is unconfirmed until edited again, and goes '
            'first at every limit', () async {
          final List<String> lines = await edits(
            [cap],
            [
              ('kone', '50'),
              // Over soft limit: unconfirmed `kone` goes without protection.
              ('ktwo', '150'),
              ('kone', '50'),
            ],
          );
          expect(lines[0], contains('state=module-fresh'));
          expect(lines[0], contains('reason=module-alone:'));
          expect(lines[1], contains('dropped=others'));
          expect(lines[1], isNot(contains('trim=')));
          expect(lines[2], contains('state=module-fresh'));
        });

        test('a worker holds at most one unconfirmed alone module, and drops '
            'it in use over the hard limit', () async {
          final List<String> lines = await edits(
            [cap, '--alone-after-ms-for-test=0'],
            [
              ('kone', '50'),
              ('ktwo', '50'),
              ('kone', '50'),
              // Confirm `kone`; unconfirmed `kthree` hits the hard limit.
              ('kone', '50'),
              ('kthree', '250'),
              ('kone', '50'),
              ('kthree', '50'),
            ],
          );
          expect(lines[0], contains('modules=1/'));
          expect(lines[1], contains('modules=1/'));
          expect(lines[2], contains('modules=2/'));
          expect(lines[3], contains('state=module-kept'));
          expect(lines[4], contains('state=module-fresh'));
          expect(lines[4], contains('dropped=others'));
          expect(lines[5], contains('state=module-kept'));
          expect(lines[6], contains('state=module-fresh'));
        });

        test('a small module resets the idle clock and does not make the next '
            'request alone', () async {
          _write('ksmall/lib/s.dart', 'int s() => 0;\n');
          _write('kbig/lib/a.dart', 'int a() => 1;\n');
          _write('kbig/lib/b.dart', 'int b() => 2;\n');
          final _Worker worker = await _Worker.start(
            flags: const [
              '--worker-timing',
              '--keep-module-min-sources=0',
              '--keep-edited-min-sources=2',
              '--alone-after-ms-for-test=600000',
            ],
          );
          expect((await worker.request(_moduleArgs('ksmall'))).exitCode, 0);
          expect((await worker.request(_moduleArgs('kbig'))).exitCode, 0);
          expect((await worker.request(_moduleArgs('kbig'))).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = const LineSplitter().convert(worker.log);
          expect(lines, hasLength(3));
          expect(state(lines[0]), 'fresh');
          expect(state(lines[1]), 'kept');
          expect(state(lines[2]), 'module-fresh');
        });

        test('stay after a request for another module', () async {
          final List<String> lines = await edits(
            [cap],
            [...two, ('kthree', '250'), ('kone', '50')],
          );
          expect(state(lines.last), 'module-kept');
        });

        test('are collected for only after an edit of one', () async {
          final List<String> lines = await edits(
            [cap],
            [...two, ('kthree', '400,50'), ('kone', '50')],
          );
          expect(lines.where(collected), isEmpty);
          expect(lines[4], contains(' dropped=others freed=400>50MB/'));
          expect(state(lines.last), 'module-fresh');
        });

        test('are collected once they went, the only one too', () async {
          final List<String> lines = await edits(
            [cap],
            [
              ('kone', '50'),
              ('kone', '150'),
              ('kone', '400,280'),
              ('kone', '310,50'),
              ('kone', '50'),
            ],
          );
          expect(lines[2], contains(' trim=400>280MB/'));
          expect(lines[3], contains(' dropped=all freed=310>50MB/'));
          expect(lines.where(freed), hasLength(1));
          expect(state(lines.last), 'module-fresh');
        });

        test('are collected for again only after the worker grew by an '
            'eighth', () async {
          final List<String> lines = await edits(
            [cap, '--max-rss-mb=1000'],
            [
              ...two,
              ('kone', '400,280'),
              ('ktwo', '314,50'),
              // `kone` went, and comes back with its second edit from here.
              ('kone', '50'),
              ('kone', '50'),
              ('ktwo', '314,50'),
              ('kone', '50'),
            ],
          );
          expect(lines.map(collected), [
            for (var i = 0; i < 10; i++) i == 4 || i == 8,
          ]);
          expect(lines.map(dropped).skip(4), [
            false,
            true,
            ...List.filled(4, false),
          ]);
          expect(state(lines.last), 'module-kept');
        });

        test('are collected for again after the worker held less', () async {
          final List<String> lines = await edits(
            [cap, '--max-rss-mb=1000'],
            [...two, ('kone', '400,280'), ('ktwo', '50'), ('kone', '314,50')],
          );
          expect(lines.map(collected).skip(4), [true, false, true]);
          expect(lines.skip(4).where(dropped), isEmpty);
        });

        test('are not collected for when nothing would go', () async {
          final List<String> lines = await edits(
            [cap, '--max-rss-mb=1000'],
            [('kone', '50'), ('kone', '150'), ('kone', '400,50')],
          );
          expect(state(lines.last), 'module-kept');
          expect(lines.where(collected), isEmpty);
        });

        test('are none in a clean build of large modules', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [
              ('kone', '50'),
              ('ktwo', '400,50'),
              ('kthree', '400,50'),
              // The first edit.
              ('kthree', '400,50'),
            ],
          );
          expect(lines.map(state), [
            ...List.filled(3, 'module-fresh'),
            'module-kept',
          ]);
          expect(lines.map(collected), [false, false, false, true]);
          expect(lines.map(dropped), [false, true, true, false]);
          expect(lines.where(freed), isEmpty);
        });

        test('are collected for once in 16 edits while none finds its module '
            'kept', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [
              for (var i = 0; i < 18; i++) ('kone', '400,300'),
              // It stays, and the next edit finds it.
              ('kone', '250'),
              ('kone', '50'),
              ('kone', '400,300'),
            ],
          );
          expect(lines.take(18).map(state), everyElement('module-fresh'));
          expect(
            [
              for (final (int i, String line) in lines.indexed)
                if (collected(line)) i,
            ],
            [1, 2, 17, 20],
          );
          expect(lines.where(freed), isEmpty);
        });

        test('are not collected for again and again to keep one that nobody '
            'edits any more', () async {
          final List<String> lines = await edits(
            [cap, '--max-rss-mb=1000'],
            [
              ...two,
              for (var i = 0; i < 4; i++) ('kone', '400,280'),
              ('ktwo', '50'),
            ],
          );
          expect(lines.skip(4).map(collected), [
            true,
            true,
            false,
            false,
            false,
          ]);
          expect(lines.skip(4).map(dropped), [
            false,
            false,
            true,
            false,
            false,
          ]);
          expect(lines.skip(4).take(4).map(state), everyElement('module-kept'));
          expect(state(lines.last), isNot('module-kept'));
        });

        test('are collected for as long as that keeps one below the '
            'limits', () async {
          final List<String> lines = await edits(
            [cap, '--evict-others-above-mb=400', '--max-rss-mb=1000'],
            [
              ('kone', '50'),
              ('ktwo', '50'),
              ('kone', '50'),
              ('ktwo', '450,50'),
              for (var i = 0; i < 2; i++) ...[
                ('kone', '450,350'),
                ('ktwo', '450,350'),
              ],
            ],
          );
          expect(lines.skip(4).map(collected), everyElement(isTrue));
          expect(lines.skip(4).map(state), everyElement('module-kept'));
        });

        test('are not collected for more often after one that went is '
            'back', () async {
          final List<String> lines = await edits(
            [cap, '--max-rss-mb=1000'],
            [
              ...two,
              for (var i = 0; i < 3; i++) ('kone', '400,280'),
              // Alone, it would stay over the soft limit anyway.
              ('kone', '150'),
              ('kone', '50'),
              // It gets a state of its own with the second edit.
              for (var i = 0; i < 3; i++) ('ktwo', '50'),
              ('kone', '400,280'),
            ],
          );
          expect(lines.skip(4).map(collected), [
            true,
            true,
            ...List.filled(7, false),
          ]);
          expect(state(lines[11]), 'module-kept');
        });

        test('are not collected for more often after the first edit of '
            'another', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1', '--max-rss-mb=1000'],
            [
              ('ktwo', '50'),
              ('kone', '50'),
              ('kone', '400,50'),
              ('kone', '400,50'),
              ('ktwo', '50'),
              ('kone', '400,50'),
            ],
          );
          expect(state(lines[4]), 'module-kept');
          expect(lines.map(collected), [
            for (var i = 0; i < 6; i++) i == 2 || i == 3,
          ]);
        });

        test('do not count as such before an edit', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [('kone', '250'), ('kone', '250'), ('kone', '250')],
          );
          expect(lines.map(state), [
            'module-fresh',
            'module-fresh',
            'module-kept',
          ]);
          expect(lines.map(dropped), [true, false, false]);
          expect(lines.where(freed), isEmpty);
        });

        test('do not count as such with other inputs', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [
              ('kone', '50'),
              ('kone', '250'),
              ('kone', '400,300'),
              ('kone', '250'),
            ],
            otherOption: 3,
          );
          expect(lines.map(dropped), [false, false, true, true]);
          expect(state(lines[1]), 'module-kept');
          expect(state(lines[3]), 'module-fresh');
        });

        test('stay in turn where a build keeps every module', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [
              ('kone', '50'),
              for (var i = 0; i < 3; i++) ...[('ktwo', '150'), ('kone', '150')],
            ],
          );
          expect(lines.map(state), [
            ...List.filled(4, 'module-fresh'),
            ...List.filled(3, 'module-kept'),
          ]);
          expect(lines.map(dropped), [
            for (var i = 0; i < 7; i++) i == 1 || i == 2,
          ]);
        });

        test('stay alone where a build keeps every module', () async {
          final List<String> lines = await edits(
            [cap, '--keep-module-min-sources=1'],
            [
              ('kone', '50'),
              // Nobody edited one yet.
              ('ktwo', '150'),
              ('ktwo', '50'),
              ('kthree', '50'),
              ('kone', '150'),
              ('ktwo', '50'),
              ('kthree', '50'),
            ],
          );
          expect(lines.map((line) => state(line) == 'module-kept'), [
            for (var i = 0; i < 7; i++) i == 2 || i == 5,
          ]);
          expect(lines.map(dropped), [
            for (var i = 0; i < 7; i++) i == 1 || i == 4,
          ]);
        });

        test('come back in turn after a request for another module took the '
            'worker over the cap', () async {
          final List<String> lines = await edits(
            [cap],
            [
              ...two,
              ('kthree', '400,50'),
              for (var i = 0; i < 4; i++) (i.isEven ? 'kone' : 'ktwo', '50'),
            ],
          );
          expect(lines[4], contains(' dropped=others freed='));
          expect(lines.skip(5).map(state), [
            'module-fresh',
            'module-fresh',
            'module-kept',
            'module-kept',
          ]);
        });

        group('and are large', () {
          bool madeRoom(String line) => line.contains(' room=');

          test('go before one is compiled that does not fit too', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kbiga', '50'),
                ('kbiga', '250'),
                // One that nobody edits yet, then edits in turn.
                ('kbigb', '50'),
                ('kbiga', '250'),
                ('kbigb', '250'),
                ('kbiga', '250'),
              ],
            );
            expect(lines.map(madeRoom), [
              false,
              false,
              true,
              false,
              true,
              true,
            ]);
            expect(state(lines[3]), 'module-fresh');
            expect(lines[3], contains('does not fit next to it'));
            // The shared state of `kbigb` goes, and nothing after that.
            expect(lines.skip(4).where(dropped), isEmpty);
          });

          test('stay when both fit', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmida', '250'),
                ('kmidb', '250'),
                ('kmidb', '250'),
                ('kmida', '250'),
              ],
            );
            // The shared state holds `kmidb` too, and goes.
            expect(lines.map(madeRoom), [false, false, false, true, false]);
            expect(state(lines.last), 'module-kept');
          });

          test('go least recently used first, and no more than need '
              'be', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('kmidc', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
              ],
            );
            expect(lines[4], contains(' room=1 '));
            expect(state(lines[5]), 'module-kept');
            expect(state(lines[6]), 'module-fresh');
          });

          test('go all when no fewer will do', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('khuge', '50'),
              ],
            );
            expect(lines.last, contains(' room=2 '));
          });

          test('stay when the shared state can go instead', () async {
            final List<String> lines = await edits(
              [cap],
              [
                for (final name in ['kmida', 'kmidb', 'kmidc', 'kmida'])
                  (name, '50'),
                // The shared state holds `kmidc`.
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kone', '50'),
              ],
            );
            expect(lines.map(madeRoom), [for (var i = 0; i < 7; i++) i == 4]);
            expect(state(lines[5]), 'module-kept');
            expect(state(lines[6]), 'fresh');
          });

          test('leave an idle shared state that fits too', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kone', '50'),
                ('kone', '50'),
                ('kmida', '50'),
                ('kmida', '50'),
                ('kmidb', '50'),
              ],
            );
            expect(lines.where(madeRoom), isEmpty);
            expect(state(lines.last), 'kept');
          });

          test('leave a shared state that is in use, and a small '
              'one', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kone', '50'),
                ('kmida', '50'),
                ('kmida', '50'),
                // On the shared state, which holds `kmida` too.
                ('kmidb', '50'),
              ],
            );
            expect(lines.where(madeRoom), isEmpty);
            expect(state(lines.last), 'kept');

            final List<String> small = await edits(
              [cap],
              [
                ('kbiga', '50'),
                ('kbiga', '50'),
                ('kbigb', '50'),
                ('kone', '50'),
                ('kbiga', '50'),
                // The shared state holds `kone`.
                ('kbigb', '50'),
                ('ktwo', '50'),
              ],
            );
            expect(small[5], contains(' room=1 '));
            expect(state(small.last), 'kept');
          });

          test('stay for a small one, and it for them', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('khuge', '50'),
                ('khuge', '250'),
                ('kone', '50'),
                ('kone', '50'),
                ('khuge', '50'),
                ('kone', '50'),
              ],
            );
            expect(lines.where(madeRoom), isEmpty);
            expect(lines.skip(4).map(state), ['module-kept', 'module-kept']);
          });

          test('come back only where they fit', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('kone', '400,50'),
                ('kmidc', '50'),
                ('kmidc', '50'),
                ('kmida', '50'),
                ('kmidb', '50'),
              ],
            );
            expect(lines[4], contains(' dropped=others freed='));
            expect(state(lines[7]), 'module-fresh');
            // On a shared state.
            expect(state(lines[8]), 'fresh');
          });

          test('go by what a collection found', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('kmida', '400,340'),
                ('kmidb', '250'),
              ],
            );
            expect(lines.map(madeRoom), [
              for (var i = 0; i < 6; i++) i == 3 || i == 5,
            ]);
          });

          test(
            'go when a collection found that they just do not fit',
            () async {
              final List<String> lines = await edits(
                [cap],
                [
                  ('kmida', '50'),
                  ('kmidb', '50'),
                  ('kmida', '50'),
                  ('kmidb', '150'),
                  // 29.99 bytes for each byte of source: at 29 both would fit.
                  ('kmida', '400,300'),
                  ('kmidb', '250'),
                ],
              );
              expect(lines.map(madeRoom), [
                for (var i = 0; i < 6; i++) i == 3 || i == 5,
              ]);
            },
          );

          test('go by the most that a collection found', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('kmida', '400,340'),
                ('khuge', '50'),
                ('khuge', '250'),
                // 19 bytes for each byte of source.
                ('khuge', '400,300'),
                for (var i = 0; i < 2; i++) ...[
                  ('kmida', '50'),
                  ('kmidb', '50'),
                ],
              ],
            );
            expect(lines.map(collected), [
              for (var i = 0; i < 12; i++) i == 4 || i == 7,
            ]);
            expect(lines.skip(8).where(madeRoom), isNotEmpty);
          });

          test('stay when a collection found that they fit', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                ('kmida', '400,299'),
                ('kmidb', '50'),
              ],
              otherOption: 5,
            );
            expect(lines[4], contains(' trim='));
            expect(lines.map(madeRoom), [for (var i = 0; i < 6; i++) i == 3]);
          });

          for (final left in ['50', '300']) {
            test('stay after a collection next to a small one left $left '
                'MB', () async {
              final List<String> lines = await edits(
                [cap],
                [
                  ('kone', '50'),
                  ('kone', '250'),
                  ('kone', '400,$left'),
                  for (final name in ['kmida', 'kmidb']) ...[
                    (name, '50'),
                    (name, '50'),
                  ],
                  ('kmida', '50'),
                ],
              );
              expect(lines[2], contains(' trim='));
              expect(state(lines.last), 'module-kept');
            });
          }

          test('stay when a collection found a shared state too', () async {
            final List<String> lines = await edits(
              [cap],
              [
                ('kmida', '50'),
                ('kmidb', '50'),
                ('kmida', '50'),
                ('kmidb', '150'),
                // On a shared state.
                ('kone', '50'),
                ('kmida', '400,310'),
                ('kmidb', '50'),
                ('kmida', '50'),
              ],
            );
            expect(lines.map(collected), [for (var i = 0; i < 8; i++) i == 5]);
            expect(lines.map(madeRoom), [for (var i = 0; i < 8; i++) i == 3]);
            expect(state(lines.last), 'module-kept');
          });

          for (final (String what, int soft, int hard) in [
            ('no limit is below the cap', 300, 400),
            ('there is no limit', 0, 0),
          ]) {
            test('stay when $what', () async {
              final List<String> lines = await edits(
                [cap, '--evict-others-above-mb=$soft', '--max-rss-mb=$hard'],
                [
                  ('kbiga', '50'),
                  for (var i = 0; i < 2; i++) ...[
                    ('kbiga', '50'),
                    ('kbigb', '50'),
                  ],
                  ('kbiga', '50'),
                ],
              );
              expect(lines.where(madeRoom), isEmpty);
              expect(state(lines.last), 'module-kept');
            });
          }

          for (final flag in ['--evict-others-above-mb', '--max-rss-mb']) {
            test('go before a compile without $flag', () async {
              final List<String> lines = await edits(
                [cap, '$flag=0'],
                const [('kbiga', '50'), ('kbiga', '50'), ('kbigb', '50')],
              );
              expect(lines.map(madeRoom), [false, false, true]);
            });
          }

          test('go at the limits without the cap', () async {
            final List<String> lines = await edits(const [], [
              ('kbiga', '50'),
              ('kbiga', '50'),
              ('kbigb', '50'),
              ('kbiga', '50'),
            ]);
            expect(lines.where(madeRoom), isEmpty);
            expect(state(lines.last), 'module-kept');
          });
        });

        group('and those kept from their first compile', () {
          const large = [
            cap,
            '--keep-large-from-first',
            '--group-from-mb=1e-4',
          ];

          test('that nobody edited go at the limits', () async {
            final List<String> lines = await edits(large, [('klarge', '250')]);
            expect(lines.single, contains(' dropped=all '));
          });

          test('that nobody edited go with an idle shared state', () async {
            final List<String> lines = await edits(
              large.sublist(1),
              const [
                ('kone', '50'),
                ('klarge', '50'),
                ('ktwo', '150'),
                ('klarge', '50'),
              ],
              // `ktwo` compiles on another shared state than `kone`.
              otherOption: 1,
            );
            expect(lines[2], contains(' dropped=others '));
            expect(state(lines[3]), 'module-fresh');
          });

          test('go before one that is being edited', () async {
            final List<String> lines = await edits(large, [
              ('kone', '50'),
              ('kone', '150'),
              ('klarge', '50'),
              ('kone', '250'),
              ('kone', '50'),
              ('klarge', '50'),
            ]);
            expect(lines[3], contains(' dropped=others '));
            expect(state(lines[4]), 'module-kept');
            expect(state(lines[5]), 'module-fresh');
          });
        });
      });

      test('is on in a compile by itself with $_timingEnv=1, and writes '
          'nothing without it', () {
        final ProcessResult on = _run(
          platform('w0'),
          environment: {_timingEnv: '1'},
        );
        expect(on.exitCode, 0, reason: '${on.stderr}');
        expect(
          on.stderr,
          matches(
            RegExp(
              '^${phases('w0')} state=fresh .* reason=cold-start: the first '
              r'request of this worker\n$',
            ),
          ),
        );
        final ProcessResult off = _run(
          platform('w1'),
          environment: {_timingEnv: ''},
        );
        expect(off.exitCode, 0, reason: '${off.stderr}');
        expect(off.stderr, isEmpty);
      });

      test('clears dummyTreeNodes parent pointers, dummy roots, and dropped '
          'components after each request', () async {
        final _Worker worker = await _Worker.start(
          flags: ['--max-rss-mb=1', '--worker-timing'],
        );
        final ({int exitCode, String output}) first = await worker.request(
          platform('w0', ['--check-dummy-parents-for-test']),
        );
        expect(first.exitCode, 0, reason: first.output);
        final ({int exitCode, String output}) second = await worker.request(
          platform('w1', [
            '-Da=1',
            '--track-widget-creation',
            '--check-dummy-parents-for-test',
          ]),
        );
        expect(second.exitCode, 0, reason: second.output);
        final ({int exitCode, String output}) third = await worker.request(
          platform('w2', ['-Da=2', '--check-dummy-parents-for-test']),
        );
        expect(third.exitCode, 0, reason: third.output);
        expect(await worker.close(), 0);
      });
    });
  });

  group('a worker that keeps a module', () {
    // `kbig` has enough sources for the worker to keep it (the flag sets the
    // bar at 4); `kdep`, its dependency, has too few, and compiles on the
    // shared state.
    const keep = '--keep-module-min-sources=4';

    setUp(() {
      _write('kdep/lib/kdep.dart', '''
export 'src/shape.dart';

const int depConst = 1;

int depFn(int x) {
  return x + 1;
}
''');
      _write('kdep/lib/src/shape.dart', '''
class Shape {
  const Shape() : tag = 'shape';

  final String tag;
}

class Square extends Shape {
  const Square();
}
''');
      _write('kbig/lib/kbig.dart', '''
export 'src/f0.dart';
export 'src/f1.dart';
export 'src/f2.dart';
export 'src/f3.dart';
export 'src/mixin.dart';
export 'src/use_se.dart';
export 'src/uses_mixin.dart';
''');
      for (var i = 0; i < 4; i++) {
        final calls = i > 0 ? 'fn${i - 1}(x) + api${i - 1}() + ' : '';
        _write('kbig/lib/src/f$i.dart', '''
import 'package:kdep/kdep.dart';
${i > 0 ? "import 'f${i - 1}.dart';" : ''}
${i == 2 ? "part 'p2.dart';" : ''}

class C$i extends Square {
  const C$i();

  int m(int x) {
    final list = <int>[for (var i = 0; i < x; i++) i * $i];
    return list.fold(depConst, (a, b) => a + b);
  }
}

const k$i = C$i();

int fn$i(int x) {
  return ${calls}depFn(x) + k$i.tag.length;
}

int api$i() => $i;
''');
      }
      _write('kbig/lib/src/p2.dart', '''
part of 'f2.dart';

int inPart() {
  return 7;
}
''');
      // A chain of const constructors over three libraries, used by a
      // fourth: an edit to the first changes the fourth's constant.
      _write('kbig/lib/src/sb.dart', '''
class SB {
  const SB() : v = 1;

  final int v;
}
''');
      _write('kbig/lib/src/sd.dart', '''
import 'sb.dart';

class SD extends SB {
  const SD();
}
''');
      _write('kbig/lib/src/se.dart', '''
import 'sd.dart';

class SE extends SD {
  const SE();
}
''');
      _write('kbig/lib/src/use_se.dart', '''
import 'se.dart';

const se = SE();

int useSe() {
  return se.v;
}
''');
      _write('kbig/lib/src/mixin.dart', '''
mixin M {
  int mm() {
    return 1;
  }
}
''');
      _write('kbig/lib/src/uses_mixin.dart', '''
import 'mixin.dart';

class UsesM with M {}
''');
      _compile(_digestArgs('kdep'));
    });

    /// The request for `kbig` into [out], against `out`'s `kdep`.
    List<String> big(
      String out, [
      List<String> extra = const [],
      String dep = 'out',
    ]) => [
      ..._moduleArgs(
        'kbig',
        deps: ['kdep'],
        out: out,
        inputs: {'kdep': '$dep/kdep.koutline'},
        extra: extra,
      ),
      '--output-library-digests',
      '$out/kbig.klib',
      '--output-texts',
      '$out/kbig.texts',
      '--name-shards',
      '8',
      for (final FileSystemEntity entity in Directory(
        '${_ws.path}/kbig/lib',
      ).listSync(recursive: true))
        if (entity.path.endsWith('.dart')) ...[
          '--library-digest',
          entity.path.substring('${_ws.path}/'.length),
        ],
      '--input-library-digests',
      '$dep/kdep.koutline',
      '$dep/kdep.klib',
    ];

    /// The outputs of `kbig` in `kept` that are not what `cold` has.
    List<String> outputDifferences() => [
      for (final tree in ['kbig.kmod', 'kbig.koutline', 'kbig.klib'])
        if (!_sameTree('cold/$tree', 'kept/$tree')) tree,
      for (final file in ['kbig.unused', 'kbig.excluded'])
        if (_text('kept/$file') != _text('cold/$file')) file,
      if (!_sameBytes(_read('kept/kbig.texts'), _read('cold/kbig.texts')))
        'kbig.texts',
    ];

    /// The timing lines of `kbig`'s requests into `kept` in [worker]'s log.
    List<String> bigLines(_Worker worker) => [
      for (final String line in const LineSplitter().convert(worker.log))
        if (line.startsWith('module_compiler: timing kept/kbig.kmod ')) line,
    ];

    test('compiles only what an edit changed, and writes what a compile from '
        'a fresh state writes, byte for byte', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', keep],
      );
      final expected = <Matcher>[];

      /// Compiles `kbig` by itself into `cold` and in the worker into
      /// `kept`, and compares every output; the worker's timing line for it
      /// must match [line]. With [between], the worker compiles `kdep` (on
      /// its shared state) first.
      Future<void> step(
        String name,
        Matcher line, {
        bool between = false,
      }) async {
        if (between) {
          final ({int exitCode, String output}) other = await worker.request(
            _moduleArgs('kdep', out: 'between'),
          );
          expect(other.exitCode, 0, reason: '$name: ${other.output}');
        }
        _compile(big('cold'));
        final ({int exitCode, String output}) result = await worker.request(
          big('kept'),
        );
        expect(result.exitCode, 0, reason: '$name: ${result.output}');
        for (final tree in ['kbig.kmod', 'kbig.koutline', 'kbig.klib']) {
          expect(
            _sameTree('cold/$tree', 'kept/$tree'),
            isTrue,
            reason: '$name: $tree',
          );
        }
        for (final file in ['kbig.unused', 'kbig.excluded']) {
          expect(_text('kept/$file'), _text('cold/$file'), reason: name);
        }
        expected.add(line);
      }

      // Eleven libraries: the barrel, f0 to f3, the const chain's four and
      // the mixin's two; the part is f2's. Each is a kernel of its own, and
      // the write serializes the kernel and the digest of each library the
      // compile did not reuse, and the outline when a digest changed.
      Matcher kept(
        int changed,
        int reused, {
        required bool outline,
        int libraries = 11,
      }) => matches(
        RegExp(
          ' state=module-kept .*changed=$changed .*reused=$reused '
          'kernels=${libraries - reused}/$libraries bundles=1 '
          'digests=${libraries - reused}/$libraries '
          'outline=${outline ? 'written' : 'kept'} ',
        ),
      );
      Matcher inputs() => matches(
        RegExp(
          ' state=module-fresh .* kernels=11/11 bundles=1 digests=11/11 '
          'outline=written '
          ".* reason=module-inputs: an input other than the module's own "
          'sources changed ',
        ),
      );

      await step(
        'first',
        matches(
          RegExp(
            ' state=module-fresh .* kernels=11/11 bundles=1 digests=11/11 '
            'outline=written .* reason=module-new: ',
          ),
        ),
      );
      // A body: that library alone, with another module's request between.
      _edit('kbig/lib/src/f3.dart', 'i * 3]', 'i * 33]');
      await step('body', kept(1, 10, outline: false), between: true);
      // An outline other libraries of the module use: those, and what
      // imports them, are compiled again.
      _edit('kbig/lib/src/f1.dart', 'int api1() => 1;', 'int api1() => 11;');
      await step('outline', kept(1, 7, outline: true));
      // A part file.
      _edit('kbig/lib/src/p2.dart', 'return 7;', 'return 77;');
      await step('part', kept(1, 10, outline: false));
      // The first constructor of a const chain: the constant at its end.
      _edit('kbig/lib/src/sb.dart', 'v = 1', 'v = 2');
      await step('const', kept(1, 6, outline: true));
      // A mixin's body: the class that mixes it in, and the barrel, too. A
      // library that declares a mixin keeps its bodies in its outline.
      _edit('kbig/lib/src/mixin.dart', 'return 1;', 'return 11;');
      await step('mixin', kept(1, 8, outline: true));
      // A file added is one that changed. When it goes, the module starts over.
      _write(
        'kbig/lib/src/added.dart',
        "import 'f0.dart';\n\nint added() => fn0(1);\n",
      );
      await step('added', kept(1, 11, outline: true, libraries: 12));
      File('${_ws.path}/kbig/lib/src/added.dart').deleteSync();
      await step('deleted', inputs());
      // A dependency's outline: the const its super class gives.
      _edit('kdep/lib/src/shape.dart', "tag = 'shape'", "tag = 'square'");
      _compile(_digestArgs('kdep'));
      await step('dependency', inputs());
      _edit('kbig/lib/src/f0.dart', 'i * 0]', 'i * 10]');
      await step('again', kept(1, 10, outline: false), between: true);
      expect(await worker.close(), 0);
      expect(bigLines(worker), expected);
    });

    /// Files that somebody saves while the worker compiles `kbig`, by name:
    /// after Bazel looked at them, and back again before the next request.
    /// Each returns how it puts them back.
    void Function() replace(Map<String, String?> texts) {
      final before = <String, Uint8List>{
        for (final String path in texts.keys)
          path: File('${_ws.path}/$path').readAsBytesSync(),
      };
      texts.forEach((path, text) {
        final file = File('${_ws.path}/$path');
        text == null ? file.deleteSync() : file.writeAsStringSync(text);
      });
      return () => before.forEach(
        (path, bytes) => File('${_ws.path}/$path').writeAsBytesSync(bytes),
      );
    }

    final saves = <String, void Function() Function(String dep)>{
      'a source': (_) => replace({
        'kbig/lib/src/f0.dart': _text('kbig/lib/src/f0.dart')
            .replaceFirst('i * 0]', 'i * 5]'),
      }),
      'a part': (_) => replace({
        'kbig/lib/src/p2.dart': _text('kbig/lib/src/p2.dart')
            .replaceFirst('return 7;', 'return 8;'),
      }),
      'a source that is gone for a moment': (_) =>
          replace({'kbig/lib/src/alone.dart': null}),
      'the outline of a dependency': (dep) {
        final void Function() back = replace({
          '$dep/kdep.koutline/outline.dill': '',
        });
        File('${_ws.path}/other/kdep.koutline/outline.dill')
            .copySync('${_ws.path}/$dep/kdep.koutline/outline.dill');
        return back;
      },
      'the index of a dependency': (dep) => replace({
        '$dep/kdep.koutline/index.json': _text('$dep/kdep.koutline/index.json')
            .replaceFirst('outline.dill', 'other.dill'),
      }),
    };
    for (final MapEntry(key: String name, value: save) in saves.entries) {
      for (final (bool own, String dep) in [
        (true, 'out'),
        (false, 'out'),
        if (name.contains('dependency')) ...[
          (true, 'bazel-out/bin'),
          (false, 'bazel-out/bin'),
        ],
      ]) {
        test(
          'keeps nothing of $name that was saved after Bazel looked, on '
          '${own ? 'a state of its own' : 'the shared state'}, in $dep',
          () async {
            if (dep != 'out') _compile(_digestArgs('kdep', out: dep));
            _write('kbig/lib/src/alone.dart', 'int alone() => 1;\n');
            // Another `kdep`, beside the one that Bazel knows.
            _edit('kdep/lib/src/shape.dart', "tag = 'shape'", "tag = 'other'");
            _compile(_digestArgs('kdep', out: 'other'));
            _edit('kdep/lib/src/shape.dart', "tag = 'other'", "tag = 'shape'");
            final _Worker worker = await _Worker.start(
              flags: ['--worker-timing', if (own) keep],
            );
            Map<String, Uint8List> sent() => _sent(['kbig', dep]);
            var edits = 0;
            void edit() => _write(
              'kbig/lib/src/f3.dart',
              _text('kbig/lib/src/f3.dart')
                  .replaceFirst(RegExp(r'i \* \d+\]'), 'i * ${100 + edits++}]'),
            );
            Future<void> compare(String why) async {
              _compile(big('cold', const [], dep));
              final ({int exitCode, String output}) result = await worker
                  .request(big('kept', const [], dep), inputs: sent());
              expect(result.exitCode, 0, reason: '$why: ${result.output}');
              expect(outputDifferences(), isEmpty, reason: why);
            }

            await compare('first');
            edit();
            await compare('edit');
            // The file has been edited too, so the worker reads it.
            for (final path in ['f0.dart', 'p2.dart', 'alone.dart']) {
              _write('kbig/lib/src/$path', '${_text('kbig/lib/src/$path')}\n');
            }
            if (name.contains('dependency')) {
              _edit('kdep/lib/src/shape.dart', "tag = 'shape'", "tag = 'new'");
              _compile(_digestArgs('kdep', out: dep));
              _write(
                '$dep/kdep.koutline/index.json',
                '${_text('$dep/kdep.koutline/index.json')}\n',
              );
              File('${_ws.path}/other/kdep.koutline/outline.dill')
                  .copySync('${_ws.path}/$dep/kdep.koutline/other.dill');
            }
            final Map<String, Uint8List> before = sent();
            final List<String> args = big('kept', const [], dep);
            final void Function() back = save(dep);
            if (dep != 'out') {
              // Long before the worker sees the request, as if it was held up.
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            await worker.request(args, inputs: before);
            back();
            for (final why in ['put back', 'and again']) {
              edit();
              await compare(why);
            }
            expect(await worker.close(), 0);
            final List<String> lines = bigLines(worker);
            final late = RegExp(r' late=\d+ ');
            // The shared state reads the sources of each request again.
            final bool matters = own || name.contains('dependency');
            expect(
              [for (final line in lines) late.hasMatch(line)],
              [
                for (var i = 0; i < lines.length - 3; i++) false,
                matters,
                false,
                false,
              ],
              reason: lines.join('\n'),
            );
            expect(
              lines[lines.length - 2],
              matters
                  ? contains(
                      ' reason=late: a file was saved after Bazel looked ',
                    )
                  : contains(' state=kept '),
            );
            expect(
              lines.last,
              contains(own ? ' state=module-kept ' : ' state=kept '),
            );
          },
        );
      }
    }

    test('hashes only what a request reads', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', keep],
      );
      Future<void> request() async {
        final ({int exitCode, String output}) result = await worker.request(
          big('kept'),
          inputs: _sent(['kbig', 'out/kdep.koutline', 'out/kdep.klib']),
        );
        expect(result.exitCode, 0, reason: result.output);
      }

      int size(String path) => File('${_ws.path}/$path').lengthSync();
      await request();
      await request();
      _edit('kbig/lib/src/f3.dart', 'i * 3]', 'i * 33]');
      await request();
      expect(await worker.close(), 0);
      final int sources = Directory('${_ws.path}/kbig/lib')
          .listSync(recursive: true)
          .whereType<File>()
          .fold(0, (sum, file) => sum + file.lengthSync());
      expect(
        [
          for (final String line in bigLines(worker))
            int.parse(RegExp(r' hashed=(\d+) ').firstMatch(line)![1]!),
        ],
        [
          // The package list too: the front end must have read the bytes that
          // name the module.
          sources -
              1 +
              size('out/kdep.koutline/outline.dill') +
              size('kept/kbig.package_config.json'),
          0,
          // The front end reads a changed file twice, to compare outlines.
          size('kbig/lib/src/f3.dart'),
        ],
      );
    });

    test('releases kept modules, outline Expandos, and dummy roots on '
        'eviction while keeping warm reuse byte-identical', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', '--max-rss-mb=100', keep],
      );
      final ({int exitCode, String output}) first = await worker.request(
        big('kept', [
          '--check-dummy-parents-for-test',
          '--rss-mb-for-test',
          '50',
        ]),
      );
      expect(first.exitCode, 0, reason: first.output);

      // Edit a body in `kbig` and recompile on the kept module: cleanup must
      // leave the kept module and outline caches intact and byte-identical.
      _write('kbig/lib/src/f0.dart', '''
import 'package:kdep/kdep.dart';

class C0 extends Square {
  const C0();

  int m(int x) {
    final list = <int>[for (var i = 0; i < x; i++) i * 2];
    return list.fold(depConst, (a, b) => a + b);
  }
}

const k0 = C0();

int fn0(int x) => depFn(x) + k0.tag.length;

int api0() => 42;
''');
      _compile(big('cold'));
      final ({int exitCode, String output}) warm = await worker.request(
        big('kept', [
          '--check-dummy-parents-for-test',
          '--rss-mb-for-test',
          '50',
        ]),
      );
      expect(warm.exitCode, 0, reason: warm.output);
      expect(outputDifferences(), isEmpty);

      // Compile with a simulated RSS spike over --max-rss-mb=100 so both the
      // shared state and kept module are dropped; the next request verifies no
      // dummy root or dropped outline/compiled Component stayed live.
      final ({int exitCode, String output}) evicted = await worker.request(
        big('kept', [
          '--check-dummy-parents-for-test',
          '--rss-mb-for-test',
          '200',
        ]),
      );
      expect(evicted.exitCode, 0, reason: evicted.output);

      final ({int exitCode, String output}) after = await worker.request(
        _moduleArgs(
          'kdep',
          out: 'after',
          extra: ['--check-dummy-parents-for-test'],
        ),
      );
      expect(after.exitCode, 0, reason: after.output);
      expect(await worker.close(), 0);
      expect(bigLines(worker)[1], contains(' state=module-kept '));
      expect(bigLines(worker)[2], contains(' dropped=all '));
    });

    test('resolves package:-URI part directives on warm compiles '
        'without pinning _fileOf across requests', () async {
      _write('kbig/lib/src/f2.dart', '''
import 'package:kdep/kdep.dart';
import 'f1.dart';
part 'package:kbig/src/p2.dart';

class C2 extends Square {
  const C2();

  int m(int x) {
    final list = <int>[for (var i = 0; i < x; i++) i * 2];
    return list.fold(depConst, (a, b) => a + b);
  }
}

const k2 = C2();

int fn2(int x) {
  return fn1(x) + api1() + depFn(x) + k2.tag.length + inPart();
}

int api2() => 2;
''');
      _write('kbig/lib/src/p2.dart', '''
part of 'package:kbig/src/f2.dart';

int inPart() {
  return 7;
}
''');
      _compile(_digestArgs('kdep'));

      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', keep],
      );
      _compile(big('cold'));
      final ({int exitCode, String output}) first = await worker.request(
        big('kept', ['--check-dummy-parents-for-test']),
      );
      expect(first.exitCode, 0, reason: first.output);
      expect(outputDifferences(), isEmpty);

      // Edit only the package:-URI part file while the module is kept:
      // `addChangedLibraryUris` must resolve `part 'package:kbig/src/p2.dart'`
      // to invalidate `f2.dart` rather than reusing stale bytes.
      _edit('kbig/lib/src/p2.dart', 'return 7;', 'return 19;');
      _compile(big('cold'));
      final ({int exitCode, String output}) warm = await worker.request(
        big('kept', ['--check-dummy-parents-for-test']),
      );
      expect(warm.exitCode, 0, reason: warm.output);
      expect(outputDifferences(), isEmpty);

      expect(await worker.close(), 0);
      expect(bigLines(worker)[1], contains(' state=module-kept '));
    });

    test('starts over after a request that fails, which fails as by '
        'itself', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', keep],
      );
      expect((await worker.request(big('kept'))).exitCode, 0);
      _edit('kbig/lib/src/f2.dart', 'i * 2]', 'i * nope]');
      final ProcessResult cold = _run(big('cold'));
      final ({int exitCode, String output}) failed = await worker.request(
        big('kept'),
      );
      expect(cold.exitCode, isNot(0));
      expect(failed.exitCode, cold.exitCode);
      expect(failed.output, contains('nope'));
      _edit('kbig/lib/src/f2.dart', 'i * nope]', 'i * 2]');
      _compile(big('cold'));
      expect((await worker.request(big('kept'))).exitCode, 0);
      expect(_sameTree('cold/kbig.kmod', 'kept/kbig.kmod'), isTrue);
      expect(await worker.close(), 0);
      expect(bigLines(worker), [
        matches(' state=module-fresh '),
        matches(RegExp(' state=module-kept .* exit=1 ')),
        matches(RegExp(' state=module-fresh .* exit=0 .* reason=module-new: ')),
      ]);
    });

    test('evicts idle kept modules on --evict-others-above-mb, and active '
        'module only on --max-rss-mb', () async {
      final _Worker softIdle = await _Worker.start(
        flags: ['--worker-timing', keep, '--evict-others-above-mb=100'],
      );
      final _Worker softActive = await _Worker.start(
        flags: [
          '--worker-timing',
          keep,
          '--evict-others-above-mb=100',
          '--max-rss-mb=200',
        ],
      );
      final _Worker hard = await _Worker.start(
        flags: ['--worker-timing', keep, '--max-rss-mb=100'],
      );
      for (final worker in [softIdle, hard]) {
        for (final List<String> args in [
          big('kept', ['--rss-mb-for-test', '50']),
          // Another module, after which the worker holds too much while `kept` is idle.
          _moduleArgs(
            'kdep',
            out: 'between',
            extra: ['--rss-mb-for-test', '150'],
          ),
          big('kept', ['--rss-mb-for-test', '50']),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            args,
          );
          expect(result.exitCode, 0, reason: result.output);
        }
        expect(await worker.close(), 0);
      }
      for (final List<String> args in [
        big('kept', ['--rss-mb-for-test', '150']),
        big('kept', ['--rss-mb-for-test', '50']),
      ]) {
        final ({int exitCode, String output}) result = await softActive.request(
          args,
        );
        expect(result.exitCode, 0, reason: result.output);
      }
      expect(await softActive.close(), 0);
      expect(bigLines(softIdle), [
        matches(' state=module-fresh '),
        matches(
          RegExp(
            ' state=module-fresh .* reason=max-rss: the worker held 150 MB '
            r'after a request, over --evict-others-above-mb=100$',
          ),
        ),
      ]);
      expect(bigLines(softActive), [
        matches(' state=module-fresh '),
        matches(' state=module-kept '),
      ]);
      expect(bigLines(hard), [
        matches(' state=module-fresh '),
        matches(
          RegExp(
            ' state=module-fresh .* reason=max-rss: the worker held 150 MB '
            r'after a request, over --max-rss-mb=100$',
          ),
        ),
      ]);
    });

    test('keeps several modules within --module-budget-mb, and one with 0, '
        'each answering for itself', () async {
      // `kdep` has two sources, so a bar of 2 keeps it too.
      const both = '--keep-module-min-sources=2';
      final _Worker several = await _Worker.start(
        flags: ['--worker-timing', both],
      );
      final _Worker single = await _Worker.start(
        flags: ['--worker-timing', both, '--module-budget-mb=0'],
      );
      _compile(big('cold'));
      _compile(_moduleArgs('kdep', out: 'cold'));
      for (final worker in [several, single]) {
        for (final List<String> args in [
          big('kept'),
          _moduleArgs('kdep', out: 'between'),
          big('kept'),
          _moduleArgs('kdep', out: 'between'),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            args,
          );
          expect(result.exitCode, 0, reason: result.output);
        }
        expect(await worker.close(), 0);
        expect(_sameTree('cold/kbig.kmod', 'kept/kbig.kmod'), isTrue);
        expect(_sameTree('cold/kdep.kmod', 'between/kdep.kmod'), isTrue);
      }
      expect(bigLines(several), [
        matches(' state=module-fresh '),
        matches(' state=module-kept '),
      ]);
      expect(bigLines(single), [
        matches(' state=module-fresh '),
        matches(
          RegExp(
            ' state=module-fresh .* reason=module-evicted: other kept '
            r'modules came since and the worker keeps up to 0 MB of modules$',
          ),
        ),
      ]);
    });

    test('rejects a --module-kb-per-source that is not positive, naming '
        'the flag', () async {
      for (final value in ['0', '-5']) {
        final ProcessResult result = await Process.run(_dartaotruntime, [
          _tool,
          '--module-kb-per-source=$value',
        ], workingDirectory: _ws.path);
        expect(result.exitCode, isNot(0), reason: value);
        expect(
          '${result.stderr}',
          contains('--module-kb-per-source must be a positive number'),
        );
      }
    });

    test('drops the oldest module once the modules cost more than the budget, '
        'and keeps both within it', () async {
      const both = '--keep-module-min-sources=2';
      // Every source costs 1 MB, so the two modules cost at least 3 MB or
      // more together (`kdep` has two sources, `kbig` more).
      final _Worker over = await _Worker.start(
        flags: [
          '--worker-timing',
          both,
          '--module-kb-per-source=1024',
          '--module-budget-mb=4',
        ],
      );
      final _Worker within = await _Worker.start(
        flags: [
          '--worker-timing',
          both,
          '--module-kb-per-source=1024',
          '--module-budget-mb=4096',
        ],
      );
      _compile(big('cold'));
      for (final worker in [over, within]) {
        for (final List<String> args in [
          big('kept'),
          _moduleArgs('kdep', out: 'between'),
          big('kept'),
        ]) {
          final ({int exitCode, String output}) result = await worker.request(
            args,
          );
          expect(result.exitCode, 0, reason: result.output);
        }
        expect(await worker.close(), 0);
        expect(_sameTree('cold/kbig.kmod', 'kept/kbig.kmod'), isTrue);
      }
      expect(bigLines(within), [
        matches(' state=module-fresh '),
        matches(' state=module-kept '),
      ]);
      expect(bigLines(over), [
        matches(' state=module-fresh '),
        matches(
          RegExp(
            ' state=module-fresh .* reason=module-evicted: other kept '
            r'modules came since and the worker keeps up to 4 MB of modules$',
          ),
        ),
      ]);
    });

    test('writes bundles of the same bytes from a module it keeps', () async {
      const both = '--keep-module-min-sources=2';
      final _Worker worker = await _Worker.start(
        flags: [both, '--bundle-min-kernels=2', '--bundle-kernels=3'],
      );
      _compile(big('cold'));
      for (final out in ['first', 'kept']) {
        final ({int exitCode, String output}) result = await worker.request(
          big(out),
        );
        expect(result.exitCode, 0, reason: result.output);
      }
      expect(await worker.close(), 0);
      final List<List<int>> cold = _kernelsOf('cold/kbig.kmod');
      expect(cold.length, greaterThan(3));
      for (final out in ['first', 'kept']) {
        expect(_kernelsOf('$out/kbig.kmod'), cold);
        expect(
          (jsonDecode(_text('$out/kbig.kmod/index.json'))
              as Map<String, dynamic>)['version'],
          2,
        );
      }
    });

    late List<int> passes;

    /// What the timing line of each of the compiles of `kseq` says of a fact.
    late List<String> Function(String fact) facts;

    /// How the worker's compiles of `kseq` went in groups (`--group-from-mb`):
    /// how many groups there were, how many files were kept for the last, and
    /// why the module was compiled whole after all, or null.
    late List<({int groups, int last, String? whole})> grouped;

    /// Whether each of the compiles of `kseq` began when a state had gone.
    late List<bool> dropsFirst;

    /// Compiles `kseq`, every file below `kseq/lib`, against [deps], and again
    /// after each of [edits]: in a worker that keeps it from the first compile,
    /// and from scratch. Expects the same outputs, or that both fail, and
    /// returns the state of each of the worker's requests, and leaves in
    /// [passes] how often each compiled and in [facts] what it says of itself. [options]
    /// gives the request's other
    /// options, for each compile anew, and [coldFlags] the flags of those from
    /// scratch.
    Future<List<String>> compareEdits(
      List<void Function()> edits, {
      List<String> deps = const [],
      List<String> digestDeps = const [],
      List<String> Function() options = _noOptions,
      List<String> flags = const ['--keep-module-min-sources=1'],
      List<String> coldFlags = const [],
      int Function() shards = _shards,
      bool afterOther = false,
    }) async {
      final _Worker worker = await _Worker.start(
        flags: [
          '--worker-timing',
          if (afterOther) '--alone-after-ms-for-test=600000',
          ...flags,
        ],
      );
      if (afterOther) {
        _write('kwarm/lib/w.dart', 'int w = 0;\n');
        final ({int exitCode, String output}) warm = await worker.request(
          _digestArgs('kwarm', out: 'warm'),
        );
        expect(warm.exitCode, 0, reason: warm.output);
      }
      List<String> request(String out) => [
        ..._digestArgs(
          'kseq',
          deps: deps,
          out: out,
          shards: shards(),
          inputs: {for (final dep in deps) dep: 'out/$dep.koutline'},
        ),
        for (final dep in digestDeps) ...[
          '--input-library-digests',
          'out/$dep.koutline',
          'out/$dep.klib',
        ],
        '--output-env-record',
        '$out/kseq.env',
        ...options(),
      ];
      for (var i = 0; i <= edits.length; i++) {
        if (i > 0) edits[i - 1]();
        // As Bazel does before it runs the action.
        for (final out in ['cold', 'kept']) {
          final directory = Directory('${_ws.path}/$out');
          if (directory.existsSync()) directory.deleteSync(recursive: true);
        }
        final ProcessResult cold = _run([...coldFlags, ...request('cold')]);
        final ({int exitCode, String output}) kept = await worker.request(
          request('kept'),
        );
        final why = 'after edit $i: ${cold.stderr}\n${kept.output}';
        expect(kept.exitCode, cold.exitCode, reason: why);
        expect(kept.output.trim(), '${cold.stderr}'.trim(), reason: why);
        if (cold.exitCode != 0) continue;
        for (final tree in ['kseq.kmod', 'kseq.koutline', 'kseq.klib']) {
          expect(
            _sameTree('cold/$tree', 'kept/$tree'),
            isTrue,
            reason: '$why: $tree',
          );
        }
        for (final file in ['kseq.env', 'kseq.excluded', 'kseq.unused']) {
          expect(_text('kept/$file'), _text('cold/$file'), reason: why);
        }
      }
      expect(await worker.close(), 0);
      passes = [
        for (final RegExpMatch match in RegExp(
          r'timing kept/kseq\.kmod .* passes=(\d+)',
        ).allMatches(worker.log))
          int.parse(match[1]!),
      ];
      facts = (fact) => [
        for (final RegExpMatch match in RegExp(
          'timing kept/kseq\\.kmod .* $fact=(\\S+)',
        ).allMatches(worker.log))
          match[1]!,
      ];
      grouped = [
        for (final RegExpMatch match in RegExp(
          r'timing kept/kseq\.kmod .* groups=(\d+) last=(\d+)(.*)',
        ).allMatches(worker.log))
          (
            groups: int.parse(match[1]!),
            last: int.parse(match[2]!),
            whole: RegExp('groups: ([^;]*)').firstMatch(match[3]!)?[1],
          ),
      ];
      dropsFirst = [
        for (final RegExpMatch match in RegExp(
          r'timing kept/kseq\.kmod (.*?) compile=',
        ).allMatches(worker.log))
          match[1]!.contains(' drop='),
      ];
      // Else a wrong error of the kept state would go by unseen.
      expect(worker.log, isNot(contains('Please report it')));
      return [
        for (final RegExpMatch match in RegExp(
          r'timing kept/kseq\.kmod .* state=(\S+)(.* seed=)?',
        ).allMatches(worker.log))
          if (match[2] != null) 'module-seeded' else match[1]!,
      ];
    }

    group('compiles a large package in groups', () {
      // Each file is a group, or a cycle of files.
      const flags = ['--group-from-mb=0.000001', '--group-kb=0'];
      const fresh = '--keep-module-min-sources=0';

      Future<void> compare({
        List<void Function()> edits = const [],
        List<String> also = const [fresh, '--keep-edited-min-sources=0'],
      }) async {
        await compareEdits(edits, flags: [...flags, ...also]);
      }

      setUp(() {
        _write('kseq/lib/base.dart', r'''
class Base {
  const Base(this.size);
  final int size;
  int twice() => size * 2;
}

mixin Loud on Base {
  String shout() => 'loud ${twice()}';
}

const Base unit = Base(1);
''');
        _write('kseq/lib/mid.dart', '''
import 'base.dart';

class Mid extends Base with Loud {
  const Mid([super.size = 3]);
}

const units = [unit, Mid()];
''');
        _write('kseq/lib/top.dart', '''
import 'package:kseq/mid.dart';

String top() => const Mid(4).shout() + units.map((u) => u.size).join();
''');
      });

      test('each after those it imports', () async {
        await compare();
        expect(grouped, [(groups: 3, last: 0, whole: null)]);
      });

      test('and never divides an import cycle or a library and its '
          'parts', () async {
        _write('kseq/lib/base.dart', '''
import 'top.dart' as next;

part 'src/base_part.dart';

${_text('kseq/lib/base.dart')}
String around() => next.top();
''');
        _write('kseq/lib/src/base_part.dart', '''
part of '../base.dart';

int fromPart() => unit.size;
''');
        _write('kseq/lib/far.dart', '''
import 'base.dart';

int far() => fromPart();
''');
        await compare();
        expect(grouped, [(groups: 2, last: 0, whole: null)]);
      });

      test('and writes a cycle in the order of its names', () async {
        for (final (String name, String next) in const [
          ('ring_1', 'ring_3'),
          ('ring_3', 'ring_2'),
          ('ring_2', 'ring_4'),
          ('ring_4', 'ring_1'),
        ]) {
          _write('kseq/lib/$name.dart', '''
import '$next.dart' as next;
import 'base.dart';

class In_$name extends Base {
  const In_$name() : super(${name.length});
  Object get next_ => const next.In_$next();
}
''');
        }
        await compare();
        expect(grouped.single.whole, isNull);
      });

      test('and takes the library that a condition picks', () async {
        _write('kseq/lib/cond.dart', '''
import 'none.dart'
    if (dart.library.js_interop) 'web.dart'
    if (dart.library.io) 'base.dart';
import 'mid.dart' if (FLAG) 'none.dart' as mid;

const picked = [unit, mid.Mid()];
''');
        _write('kseq/lib/none.dart', 'const unit = 0;\n');
        // No other file imports `zed`, which comes after this one by name.
        _write('kseq/lib/by_value.dart', '''
import 'none.dart' if (dart.library.io == 'true') 'zed.dart';

const value = unit;
''');
        _write('kseq/lib/zed.dart', 'const unit = 26;\n');
        await compareEdits(
          const [],
          flags: [...flags, fresh],
          options: () => ['-DFLAG=true'],
        );
        expect(grouped, [(groups: 7, last: 0, whole: null)]);
      });

      test('those that lack something last, with what imports them', () async {
        _write('kseq/lib/web.dart', "import 'dart:js_interop';\n");
        _write('kseq/lib/uses_web.dart', "import 'web.dart';\n");
        _write('kseq/lib/lacks.dart', "import 'absent.dart';\n");
        _write('kseq/lib/lacks_part.dart', "part 'absent.g.dart';\n");
        _write('kseq/lib/lost.dart', "part of 'nowhere.dart';\n");
        _write('kseq/lib/unknown.dart', "import 'package:none/none.dart';\n");
        await compare();
        expect(grouped, hasLength(1));
        expect(grouped.single.groups, 3);
        expect(grouped.single.last, 6);
        expect(grouped.single.whole, isNull);
      });

      test('with the messages of a compile at once for directives that cannot '
          'be told', () async {
        const broken = [
          "import 'base.dart' if (foo;",
          "import 'base.dart' if (foo);",
          "import 'base.dart' if (foo == ) 'mid.dart';",
          "import 'base.dart' if (foo) r;",
          "export 'base.dart' if (;",
          "import '::not a uri::';",
          "import '",
          'import r;',
          'import ;',
          "part ';",
          "part '::not a uri::';",
          'part;',
        ];
        await compare(
          edits: [
            for (final String directive in broken)
              () =>
                  _write('kseq/lib/broken.dart', '$directive\nint a() => 1;\n'),
          ],
        );
        expect(grouped, hasLength(1 + broken.length));
      });

      test('and all of it at once when it has an error', () async {
        await compare(
          edits: [
            () => _edit('kseq/lib/mid.dart', '= 3', "= 'three'"),
            () => _edit('kseq/lib/mid.dart', "= 'three'", '= 5'),
          ],
        );
        expect(grouped, hasLength(3));
        expect(grouped[1].whole, startsWith('an error ('));
        expect([grouped[0].whole, grouped[2].whole], [null, null]);
      });

      test('however far into a file its directives go', () async {
        // The first look at a file ends after 4096 bytes: in a word, a string,
        // a comment or a block, each in turn. No other file imports `use`, so
        // that a file whose import went unseen would come before it.
        const body = '''
@Deprecated('x')
library;

import 'dart:async' show Zone; /* é */
import 'use.dart' show used;

void main() { if (true) { used(Zone.current); } }
''';
        for (var i = 0; i <= body.length; i++) {
          final String before = '//'.padRight(4095 - i);
          _write('kseq/lib/cut/at$i.dart', '''
$before
${body.replaceAll("'use", "'use$i")}
class K { String m() => '}'; }
''');
          _write('kseq/lib/cut/use$i.dart', 'void used(Object o) {}\n');
        }
        await compare();
        expect(grouped, [
          (groups: 3 + 2 * (body.length + 1), last: 0, whole: null),
        ]);
      });

      // The tracker changes these classes after the types are inferred, which
      // a later group would see.
      test('but not one with classes that ask to be tracked', () async {
        _write('kseq/lib/tracked.dart', """
@pragma('track-creation-locations')
class Left {}

@pragma('track-creation-locations')
class Right {}
""");
        _write('kseq/lib/user.dart', """
import 'tracked.dart';

final both = [Left(), Right()];
void add() => both.add('neither');
""");
        await compareEdits(
          const [],
          flags: [...flags, fresh],
          options: () => ['--track-widget-creation'],
        );
        expect(
          grouped.single.whole,
          'package:kseq/tracked.dart cannot be kept',
        );
      });

      test('and takes over default values of a group before', () async {
        _write('kseq/lib/api.dart', '''
class Pad {
  const Pad(this.value);

  final int value;
}

class Api {
  Api([this.pad = const Pad(1)]);
  factory Api.other([Pad pad]) = Api;

  int call({Pad pad = const Pad(2)}) => pad.value;
  int get after => 1;
  final Pad pad;
  int before = 0;
}

mixin Marked {
  final pads = [const Pad(3)];
  Pad mark([Pad pad = const Pad(4)]) => pad;
}
''');
        _write('kseq/lib/user.dart', '''
import 'api.dart';

class Fake implements Api {
  noSuchMethod(Invocation invocation) => null;
}

class Sub extends Api with Marked {
  Sub([super.pad]);
}

class Mixed = Api with Marked;
typedef Alias<T> = Api;
final makers = [Api.new, Api.other, Mixed.new, Alias<int>.other];

int inUser() {
  return 0;
}
''');
        await compare();
        expect(grouped, [(groups: 5, last: 0, whole: null)]);
      });

      test('and mixes in what a group before lowered', () async {
        _write('kseq/lib/mixins.dart', '''
import 'dart:ffi';

int answer(int x) => x;

mixin Native {
  final callback = Pointer.fromFunction<Int32 Function(Int32)>(answer, 0);
}

class Fenced implements Finalizable {}

mixin Fences {
  int fence(Fenced fenced) => answer(1);
}

mixin Lowered<T> {
  int late1() {
    late final value = answer(1);
    return value;
  }

  T cast(T? value) => value as T;
  final first = (answer(1) as int?) as int;
}

mixin class Applied = Object with Lowered<int>;
''');
        _write('kseq/lib/old.dart', '''
// @dart=2.19
class Old {
  int cast(int? value) => value as int;
}
''');
        for (final (int i, String mixin) in const [
          'Native',
          'Fences',
          'Lowered<String>',
          'Applied',
        ].indexed) {
          _write(
            'kseq/lib/user$i.dart',
            "import 'mixins.dart';\n\nclass User with $mixin {}\n",
          );
        }
        _write(
          'kseq/lib/user_old.dart',
          "// @dart=2.19\nimport 'old.dart';\n\nclass User with Old {}\n",
        );
        await compare();
        expect(grouped, [(groups: 10, last: 0, whole: null)]);
      });

      test('and names what an early group alone used', () async {
        for (final name in ['khid', 'kdep', 'kfar', 'kidle']) {
          _write('$name/lib/$name.dart', '''
class In_$name {
  const In_$name(this.value);
  final int value;
}

const from_$name = In_$name(1);
''');
          _compile(_digestArgs(name));
        }
        // A constant in a body, of a class in a module that no import names.
        _write('kfar/lib/kfar.dart', '''
import 'package:khid/khid.dart' as hidden;

const from_kfar = hidden.from_khid;
''');
        _compile(_digestArgs('kfar', deps: ['khid']));
        // And one whose super class has its constructor in such a module.
        _write('ksup/lib/ksup.dart', '''
class In_ksup {
  const In_ksup();
  final int value = 42;
}
''');
        _compile(_digestArgs('ksup'));
        _write('kdep/lib/kdep.dart', '''
import 'package:ksup/ksup.dart';

class In_kdep extends In_ksup {
  const In_kdep();
}

const from_kdep = 1;
''');
        _compile(_digestArgs('kdep', deps: ['ksup']));
        _write('kseq/lib/base.dart', '''
import 'package:kdep/kdep.dart';
import 'package:kfar/kfar.dart' as far;

const from = [from_kdep, bool.fromEnvironment('FLAG')];
Object base() =>
    const [far.from_kfar, In_kdep(), String.fromEnvironment('NAME')];
class Base {
  const Base(this.size);
  final int size;
  int twice() => size * 2;
}

mixin Loud on Base {}

const Base unit = Base(1);
''');
        _write('kseq/lib/top.dart', '''
import 'mid.dart';

const top = [units, int.fromEnvironment('TOP')];
''');
        const deps = ['kdep', 'kfar', 'khid', 'ksup', 'kidle'];
        for (final (String keep, bool digests) in const [
          ('--keep-module-min-sources=1', false),
          (fresh, false),
          (fresh, true),
        ]) {
          await compareEdits(
            [
              () => _write('kseq/lib/more.dart', "import 'top.dart';\n"),
              () => _edit('kseq/lib/top.dart', '[units', '[1, units'),
            ],
            deps: deps,
            digestDeps: digests ? deps : const [],
            flags: [...flags, keep],
            options: () => ['-DFLAG=true', '-DNAME=x'],
          );
          expect(grouped, isNotEmpty);
          expect(grouped.map((e) => e.whole).toSet(), {null});
          expect(_text('cold/kseq.unused'), contains('kidle'));
          expect(_text('cold/kseq.env'), contains('NAME'));
          // Bazel would not compile again when what is unused changes.
          for (final used in ['khid', 'ksup']) {
            expect(
              _text('cold/kseq.unused'),
              isNot(contains(digests ? '$used.dart' : used)),
            );
          }
          expect(
            _text('cold/kseq.unused'),
            digests ? contains('.names') : isNot(contains('.names')),
          );
          _edit('kseq/lib/top.dart', '[1, units', '[units');
          File('${_ws.path}/kseq/lib/more.dart').deleteSync();
        }
      });

      test('and all of it at once when a class takes native members from a '
          'mixin', () async {
        _write('kseq/lib/native.dart', '''
import 'dart:ffi';

base mixin Sized {
  @Native<Int32 Function(Handle)>(symbol: 'size')
  external int size();
}
''');
        _write('kseq/lib/sized.dart', '''
import 'native.dart';

base class User with Sized {}
''');
        await compare();
        expect(grouped.single.whole, contains('native.dart cannot be kept'));
      });

      test('in a worker that compiled another package before', () async {
        final _Worker worker = await _Worker.start(
          flags: ['--worker-timing', ...flags, fresh],
        );
        _write('kdep/lib/kdep.dart', 'class Dep {}\n');
        for (final name in ['kdep', 'kseq']) {
          final ({int exitCode, String output}) result = await worker.request(
            _digestArgs(name),
          );
          expect(result.exitCode, 0, reason: result.output);
        }
        expect(await worker.close(), 0);
        expect(worker.log, contains(' groups=3 last=0'));
        _compile(_digestArgs('kseq', out: 'cold'));
        for (final tree in ['kseq.kmod', 'kseq.koutline', 'kseq.klib']) {
          expect(_sameTree('cold/$tree', 'out/$tree'), isTrue, reason: tree);
        }
      });

      test('and then keeps it for the edits', () async {
        final List<String> states = await compareEdits(
          [
            () => _edit('kseq/lib/base.dart', '* 2', '* 3'),
            () => _edit('kseq/lib/base.dart', 'Base(1)', 'Base(7)'),
            () => _edit('kseq/lib/mid.dart', '= 3', '= 4'),
            () => _write('kseq/lib/new.dart', "import 'top.dart';\n"),
          ],
          flags: [...flags, '--keep-module-min-sources=1'],
        );
        expect(states, [
          'module-fresh',
          for (var i = 0; i < 4; i++) 'module-kept',
        ]);
        expect(grouped, [(groups: 3, last: 0, whole: null)]);
      });

      test('and keeps the bodies that an edit in an import cycle '
          'needs', () async {
        _write('kseq/lib/ping.dart', '''
import 'pong.dart';

int ping(int n, [List<int>? seen]) {
  seen?.add(n);
  return n > 0 ? pong(n - 1, seen) : 1;
}
''');
        _write('kseq/lib/pong.dart', '''
import 'ping.dart';

int pong(int n, [List<int>? seen]) {
  seen?.add(n);
  return n > 0 ? ping(n - 1, seen) : 2;
}
''');
        // In the last group, whose bodies stay.
        _write('kseq/lib/uses_ping.dart', "import 'ping.dart';\n");
        final List<String> states = await compareEdits(
          [
            () => _edit('kseq/lib/ping.dart', ': 1', ': 3'),
            () => _edit('kseq/lib/ping.dart', ': 3', ': 4'),
            () => _edit('kseq/lib/pong.dart', ': 2', ': 5'),
          ],
          flags: [...flags, '--keep-module-min-sources=1'],
        );
        expect(states, [
          'module-fresh',
          for (var i = 0; i < 3; i++) 'module-kept',
        ]);
        expect(grouped, [(groups: 5, last: 0, whole: null)]);
      });

      test('and lets the shared state go before the first edit', () async {
        for (final (String size, Matcher drops) in [
          ('0.000001', contains(true)),
          ('50', isNot(contains(true))),
        ]) {
          await compareEdits(
            [
              () => _edit('kseq/lib/base.dart', 'size * 2', 'size * 3'),
              () => _edit('kseq/lib/base.dart', 'size * 3', 'size * 2'),
            ],
            flags: [
              '--group-from-mb=$size',
              fresh,
              '--keep-edited-min-sources=1',
            ],
            afterOther: true,
          );
          expect(dropsFirst, drops, reason: size);
        }
      });

      test('when an edit takes it over the limit, and whole when one takes it '
          'back', () async {
        final much = '// ${'much ' * 1000}\n';
        for (final (List<String> keep, List<int> groups) in const [
          ([fresh, '--keep-edited-min-sources=0'], [4, 4]),
          // The first edit gives the module a state of its own.
          ([fresh, '--keep-edited-min-sources=1'], [4]),
          (['--keep-module-min-sources=1'], []),
        ]) {
          await compareEdits(
            [
              () => _write('kseq/lib/more.dart', much),
              () => _edit('kseq/lib/base.dart', 'size * 2', 'size * 3'),
              () => File('${_ws.path}/kseq/lib/more.dart').deleteSync(),
              () => _edit('kseq/lib/base.dart', 'size * 3', 'size * 2'),
            ],
            flags: ['--group-from-mb=0.004', '--group-kb=0', ...keep],
            afterOther: true,
          );
          expect([for (final e in grouped) e.groups], groups, reason: '$keep');
        }
      });

      group('and first what is a part of a library of a dependency, or '
          'names one', () {
        setUp(() {
          _write('kpart/lib/whole.dart', '''
part 'whole_p.dart';

int whole() => piece();
''');
          _write('kpart/lib/whole_p.dart', '''
part of 'whole.dart';

int piece() => 7;
''');
          _compile(_digestArgs('kpart'));
          _write('kseq/lib/whole_user.dart', '''
import 'package:kpart/whole.dart';

int user() => whole();
''');
        });

        List<String> listsPart() => const [
          '--source',
          'package:kpart/whole_p.dart',
          '--input-source',
          'kpart/lib/whole_p.dart',
        ];
        const keepsNone = [fresh, '--keep-edited-min-sources=0'];
        // The rest goes in groups, each compiled once.
        void inGroups() {
          expect(facts('first'), hasLength(1));
          expect(facts('passes'), ['2']);
          expect(grouped, hasLength(1));
          expect(grouped.single.groups, greaterThan(1));
          expect(grouped.single.whole, isNull);
        }

        test('which the module leaves out', () async {
          await compareEdits(
            const [],
            deps: ['kpart'],
            options: listsPart,
            flags: [...flags, ...keepsNone],
          );
          inGroups();
          expect(
            _text('kept/kseq.excluded'),
            contains('kpart/lib/whole_p.dart\t'),
          );
        });

        for (final (directive, lists) in const [
          ('import', true),
          ('import', false),
          ('part', false),
        ]) {
          test('with each library that has it as $directive, '
              '${lists ? 'a source' : 'no source'}', () async {
            _write(
              'kseq/lib/piece_user.dart',
              "$directive 'package:kpart/whole_p.dart';\n"
                  'int user() => piece();\n',
            );
            await compareEdits(
              const [],
              deps: ['kpart'],
              options: lists ? listsPart : _noOptions,
              flags: [...flags, ...keepsNone],
            );
            inGroups();
            expect(
              _text('kept/kseq.excluded'),
              allOf(
                contains('package:kseq/piece_user.dart\t'),
                lists || directive == 'part'
                    ? contains('kpart/lib/whole_p.dart\t')
                    : isNot(contains('kpart/lib/whole_p.dart\t')),
              ),
            );
          });
        }

        test(
          'and writes the same when a library names a missing file too',
          () async {
            _write(
              'kseq/lib/piece_user.dart',
              "import 'package:kpart/whole_p.dart';\n"
                  "import 'missing.dart';\nint user() => nothing();\n",
            );
            await compareEdits(
              const [],
              deps: ['kpart'],
              options: listsPart,
              flags: [...flags, ...keepsNone],
            );
          },
        );

        // Each fault is in a library that is compiled first, as one that names the
        // part imports it, and in others. All are told, in the order of a compile
        // at once.
        for (final (what, directive, code) in const [
          ('an error', '', 'nothing()'),
          ('a refused import', "import 'package:kfar/far.dart';\n", 'far()'),
        ]) {
          test('and at once after $what', () async {
            _write('kfar/lib/far.dart', 'int far() => 1;\n');
            _compile(_digestArgs('kfar'));
            _write(
              'kseq/lib/b_user.dart',
              "import 'package:kpart/whole_p.dart';\n"
                  "import 'd_below.dart';\n$directive"
                  'int user() => piece() + $code;\n',
            );
            for (final name in ['a_other', 'c_other', 'd_below']) {
              _write(
                'kseq/lib/$name.dart',
                '${directive}int $name() => $code;\n',
              );
            }
            await compareEdits(
              const [],
              deps: ['kpart', 'kfar'],
              options: () => [
                ...listsPart(),
                '--check-imports',
                ...['--own-package', 'kseq'],
                ...['--direct-package', 'kpart'],
              ],
              flags: [...flags, ...keepsNone],
            );
          });
        }

        test('in the order of a compile at once', () async {
          for (final (name, other) in [('a', 'b'), ('b', 'c'), ('c', 'a')]) {
            _write(
              'kseq/lib/${name}_user.dart',
              "import 'package:kpart/whole_p.dart';\n"
                  "import '${other}_user.dart' as other;\n"
                  'int user(int n) => n > 0 ? other.user(n - 1) : piece();\n',
            );
          }
          await compareEdits(
            const [],
            deps: ['kpart'],
            options: listsPart,
            flags: [...flags, ...keepsNone],
          );
          inGroups();
        });

        test('so that a kept module over the limit or below it is what a '
            'compile from scratch with the same flags writes', () async {
          const limit = ['--group-from-mb=0.004', '--group-kb=0'];
          final much = '// ${'much ' * 1000}\n';
          final List<String> states = await compareEdits(
            [
              () => _edit('kseq/lib/base.dart', 'size * 2', 'size * 3'),
              () => _edit('kseq/lib/mid.dart', '= 3', '= 3 $much'),
              () => _edit('kseq/lib/base.dart', 'size * 3', 'size * 4'),
              () => _edit('kseq/lib/mid.dart', much, ''),
              () => _edit('kseq/lib/base.dart', 'size * 4', 'size * 5'),
            ],
            deps: ['kpart'],
            options: listsPart,
            flags: [...limit, '--keep-module-min-sources=1'],
            coldFlags: limit,
          );
          expect(states.skip(1), everyElement('module-kept'));
        });
      });

      test('but not with --group-from-mb=0', () async {
        await compareEdits(const [], flags: ['--group-from-mb=0', fresh]);
        expect(grouped, isEmpty);
      });

      test(
        'for a kept module from the default 50 MB, and not one byte below',
        () async {
          const int limit = 50 << 20;
          const first = 'int first() => 1;\n';
          const second = 'int second() => 2;\n';
          final String pad = ' ' * 1024;
          String padded(String code, int bytes) {
            final b = StringBuffer(code);
            int left = bytes - code.length;
            while (left >= 5) {
              final int chunk = left > pad.length + 4 ? pad.length : left - 4;
              b
                ..write('// ')
                ..write(pad.substring(0, chunk))
                ..write('\n');
              left -= chunk + 4;
            }
            if (left > 0) b.write(' ' * left);
            return b.toString();
          }

          final dir = Directory('${_ws.path}/kseq/lib');
          int totalBytes() => dir
              .listSync(recursive: true)
              .whereType<File>()
              .fold<int>(0, (s, f) => s + f.lengthSync());

          try {
            final int base = totalBytes();
            final int half = (limit - base) ~/ 2;
            _write('kseq/lib/pad_a.dart', padded(first, half));
            final int rem = limit - totalBytes();
            _write('kseq/lib/pad_b.dart', padded(second, rem));
            expect(totalBytes(), limit);
            await compareEdits(
              const [],
              flags: ['--keep-module-min-sources=1', '--group-kb=1024'],
            );
            expect(grouped, hasLength(1));
            expect(grouped.single.groups, greaterThan(1));

            _write('kseq/lib/pad_b.dart', padded(second, rem - 1));
            expect(totalBytes(), limit - 1);
            await compareEdits(
              const [],
              flags: ['--keep-module-min-sources=1', '--group-kb=1024'],
            );
            expect(grouped, isEmpty);
          } finally {
            for (final f in ['kseq/lib/pad_a.dart', 'kseq/lib/pad_b.dart']) {
              final file = File('${_ws.path}/$f');
              if (file.existsSync()) file.deleteSync();
            }
          }
        },
      );

      test('and keeps one that was edited when a dependency changes, from the '
          'limit on', () async {
        void dep(int extra) => _write('kdep/lib/kdep.dart', '''
int depVal() => 1;
int depExtra$extra() => 2;
''');
        const base = 'kseq/lib/base.dart';
        _write(
          base,
          "import 'package:kdep/kdep.dart';\n${_text(base)}"
          'int fromDep() => depVal();\n',
        );
        final String before = _text(base);
        var bytes = 0;
        for (final name in ['base', 'mid', 'top']) {
          bytes += File('${_ws.path}/kseq/lib/$name.dart').lengthSync();
        }
        // The limit, and one that is a byte more than the module has.
        for (final (int limit, List<String> after) in [
          (
            bytes,
            [
              'module-fresh',
              'module-kept',
              'module-fresh',
              'fresh',
              'module-fresh',
            ],
          ),
          (
            bytes + 1,
            [
              'module-fresh',
              'module-kept',
              'module-fresh',
              'fresh',
              'module-fresh',
            ],
          ),
        ]) {
          dep(0);
          _write(base, before);
          _compile(_digestArgs('kdep', out: 'kept'));
          final _Worker worker = await _Worker.start(
            flags: [
              '--worker-timing',
              '--group-from-mb=${limit / (1 << 20)}',
              '--group-kb=0',
              fresh,
              '--keep-edited-min-sources=1',
            ],
          );
          final List<String> args = _digestArgs(
            'kseq',
            deps: ['kdep'],
            out: 'kept',
          );
          var size = 0;
          Future<void> edit() async {
            _write(base, before.replaceFirst('* 2', '* ${++size}'));
            expect((await worker.request(args)).exitCode, 0);
          }

          Future<void> change(int extra) async {
            dep(extra);
            _compile(_digestArgs('kdep', out: 'kept'));
            expect((await worker.request(args)).exitCode, 0);
          }

          await edit();
          await edit();
          await change(11);
          await edit();
          _compile(_digestArgs('kdep', out: 'cold'));
          _compile(_digestArgs('kseq', deps: ['kdep'], out: 'cold'));
          for (final tree in ['kseq.kmod', 'kseq.koutline', 'kseq.klib']) {
            expect(_sameTree('cold/$tree', 'kept/$tree'), isTrue, reason: tree);
          }
          // The second change without an edit between keeps nothing.
          await change(22);
          await change(33);
          await edit();
          expect(await worker.close(), 0);
          final List<String> lines = [
            for (final String line in worker.log.split('\n'))
              if (line.contains('timing kept/kseq.kmod ')) line,
          ];
          final List<String> states = [
            for (final line in lines)
              RegExp(' state=([^ ]*)').firstMatch(line)![1]!,
          ];
          // The state for the old dependency goes before the new one is made.
          expect(lines[2].contains(' drop='), limit == bytes, reason: lines[2]);
          expect(states.take(2), [
            'module-fresh',
            'module-kept',
          ], reason: '$limit');
          expect(states.skip(2), after, reason: '$limit');
        }
      });

      test('and drops no other module that is being edited for an edit of a '
          'large one', () async {
        void write(String name, int files, int classes, int size) {
          for (var i = 0; i < files; i++) {
            final text = StringBuffer();
            for (var j = 0; j < classes; j++) {
              text.writeln('''
class C${i}_$j {
  int m(int x) => [x, $j].map((e) => e * $size).fold(0, (s, e) => s + e);
}''');
            }
            _write('$name/lib/f$i.dart', '$text');
          }
        }

        write('kone', 1, 1, 1);
        write('ktwo', 1, 1, 1);
        write('klarge', 24, 700, 1);
        final _Worker worker = await _Worker.start(
          flags: [
            '--worker-timing',
            '--group-from-mb=1',
            '--module-budget-mb=170',
            fresh,
            '--keep-edited-min-sources=1',
          ],
        );
        Future<void> request(String name) async =>
            expect((await worker.request(_moduleArgs(name))).exitCode, 0);
        for (final name in ['kone', 'ktwo', 'klarge']) {
          await request(name);
        }
        // The large module's own state takes the place of the shared one.
        for (final name in ['kone', 'ktwo', 'klarge']) {
          write(name, 1, 1, 2);
          await request(name);
        }
        write('kone', 1, 1, 3);
        await request('kone');
        expect(await worker.close(), 0);
        final List<String> lines = [
          for (final String line in worker.log.split('\n'))
            if (line.contains(' state=')) line,
        ];
        expect(lines[5], contains(' modules=3/'));
        expect(lines[5], isNot(contains(' evicted=')));
        expect(lines[6], contains(' state=module-kept '));
      }, testOn: 'linux'); // Elsewhere freed memory may stay with the process.

      group('keeps a large module from its first compile with '
          '--keep-large-from-first', () {
        const keepEdited = '--keep-edited-min-sources=1';
        const optIn = '--keep-large-from-first';

        List<String> timingLines(String log, String name) => [
          for (final String line in log.split('\n'))
            if (line.contains('timing kept/$name.kmod ')) line,
        ];

        void expectSameAsCold(String name, {List<String> deps = const []}) {
          _compile(_digestArgs(name, deps: deps, out: 'cold'));
          for (final tree in ['$name.kmod', '$name.koutline', '$name.klib']) {
            expect(_sameTree('cold/$tree', 'kept/$tree'), isTrue, reason: tree);
          }
        }

        test('first edit outside cycles compiles one library', () async {
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing', ...flags, fresh, keepEdited, optIn],
          );
          final List<String> args = _digestArgs('kseq', out: 'kept');
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          expect((await worker.request(args)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = timingLines(worker.log, 'kseq');
          expect(lines, hasLength(2));
          expect(lines[0], contains('state=module-fresh'));
          expect(lines[0], contains('groups=3'));
          expect(lines[1], contains('state=module-kept'));
          expect(lines[1], contains('outline-state=1'));
          expect(lines[1], contains('kernels=1/3'));
          expectSameAsCold('kseq');
        });

        test('edit in a cycle compiles that cycle', () async {
          _write('kseq/lib/ping.dart', '''
import 'pong.dart';

int ping(int n) => n > 0 ? pong(n - 1) : 1;
''');
          _write('kseq/lib/pong.dart', '''
import 'ping.dart';

int pong(int n) => n > 0 ? ping(n - 1) : 2;
''');
          _write('kseq/lib/uses_ping.dart', "import 'ping.dart';\n");
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing', ...flags, fresh, keepEdited, optIn],
          );
          final List<String> args = _digestArgs('kseq', out: 'kept');
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/ping.dart', ': 1', ': 3');
          expect((await worker.request(args)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = timingLines(worker.log, 'kseq');
          expect(lines, hasLength(2));
          expect(lines[0], contains('state=module-fresh'));
          expect(lines[1], contains('state=module-kept'));
          expect(lines[1], contains('outline-state=1'));
          expect(lines[1], contains('cycle-again=2'));
          expect(lines[1], contains('kernels=2/'));
          expectSameAsCold('kseq');
        });

        test('writing a library without bodies is refused and starts '
            'over', () async {
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing', ...flags, fresh, keepEdited, optIn],
          );
          final List<String> args = _digestArgs('kseq', out: 'kept');
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          final ({int exitCode, String output}) result = await worker.request([
            ...args,
            '--drop-written-for-test',
          ]);
          expect(result.exitCode, 0, reason: result.output);
          expect(await worker.close(), 0);
          expect(worker.log, contains('start-over=1'));
          expect(worker.log, contains('is to be written again'));
          expectSameAsCold('kseq');
        });

        test('an unedited state goes before the next large module', () async {
          _write('kdep/lib/kdep.dart', 'class Dep {}\n');
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing', ...flags, fresh, keepEdited, optIn],
          );
          final List<String> kseqArgs = _digestArgs('kseq', out: 'kept');
          final List<String> kdepArgs = _digestArgs('kdep', out: 'kept');
          expect((await worker.request(kseqArgs)).exitCode, 0);
          expect((await worker.request(kdepArgs)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          expect((await worker.request(kseqArgs)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> kseqLines = timingLines(worker.log, 'kseq');
          final List<String> kdepLines = timingLines(worker.log, 'kdep');
          expect(kseqLines[0], contains('state=module-fresh'));
          expect(kdepLines[0], contains('state=module-fresh'));
          expect(kdepLines[0], contains(' drop='));
          expect(kseqLines[1], contains('state=module-fresh'));
          expect(kseqLines[1], isNot(contains('outline-state=')));
        });

        test('a changed dependency starts fresh and keeps outline state '
            'again', () async {
          _write('kdep/lib/kdep.dart', 'int depVal() => 1;\n');
          _write(
            'kseq/lib/base.dart',
            "import 'package:kdep/kdep.dart';\n${_text('kseq/lib/base.dart')}"
                'int fromDep() => depVal();\n',
          );
          _compile(_digestArgs('kdep', out: 'kept'));
          final _Worker worker = await _Worker.start(
            flags: ['--worker-timing', ...flags, fresh, keepEdited, optIn],
          );
          final List<String> args = _digestArgs(
            'kseq',
            deps: ['kdep'],
            out: 'kept',
          );
          expect((await worker.request(args)).exitCode, 0);
          _write(
            'kdep/lib/kdep.dart',
            'int depVal() => 1;\nint depExtra() => 2;\n',
          );
          _compile(_digestArgs('kdep', out: 'kept'));
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          expect((await worker.request(args)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = timingLines(worker.log, 'kseq');
          expect(lines, hasLength(3));
          expect(lines[0], contains('state=module-fresh'));
          expect(lines[1], contains('state=module-fresh'));
          expect(lines[1], contains('reason=module-inputs:'));
          expect(lines[2], contains('state=module-kept'));
          expect(lines[2], contains('outline-state=1'));
          expect(lines[2], contains('kernels=1/3'));
        });

        test('without the flag nothing is kept from the first '
            'compile', () async {
          final _Worker worker = await _Worker.start(
            flags: [
              '--worker-timing',
              ...flags,
              fresh,
              keepEdited,
              '--alone-after-ms-for-test=600000',
            ],
          );
          _write('kwarm/lib/w.dart', 'int w = 0;\n');
          expect(
            (await worker.request(_digestArgs('kwarm', out: 'warm'))).exitCode,
            0,
          );
          final List<String> args = _digestArgs('kseq', out: 'kept');
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          expect((await worker.request(args)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = timingLines(worker.log, 'kseq');
          expect(lines, hasLength(2));
          expect(lines[0], contains('state=fresh'));
          expect(lines[1], contains('state=module-fresh'));
          expect(worker.log, isNot(contains('outline-state=')));
        });

        test('--keep-edited-min-sources=0 wins over the flag', () async {
          final _Worker worker = await _Worker.start(
            flags: [
              '--worker-timing',
              ...flags,
              fresh,
              '--keep-edited-min-sources=0',
              optIn,
            ],
          );
          final List<String> args = _digestArgs('kseq', out: 'kept');
          expect((await worker.request(args)).exitCode, 0);
          _edit('kseq/lib/top.dart', 'Mid(4)', 'Mid(5)');
          expect((await worker.request(args)).exitCode, 0);
          expect(await worker.close(), 0);
          final List<String> lines = timingLines(worker.log, 'kseq');
          expect(lines, hasLength(2));
          expect(lines[0], contains('state=fresh'));
          expect(lines[1], contains('state=kept'));
          expect(worker.log, isNot(contains('outline-state=')));
          expect(worker.log, isNot(contains('module-kept')));
        });
      });
    });

    // What the kept state says is wrong counts only when all of the module says
    // so too: what is overlooked in a library the front end reuses must not fail
    // a right program.
    group('compiles all of a module whose kept compile reports an error', () {
      for (final (String pool, List<String> flags, int firsts) in const [
        ('DartKernel', ['--keep-edited-min-sources=1'], 2),
        ('DartKernelBig', ['--keep-module-min-sources=1'], 1),
      ]) {
        Future<_Worker> start() => _Worker.start(
          flags: [
            '--worker-timing',
            if (firsts == 2) '--keep-module-min-sources=0',
            ...flags,
          ],
        );
        List<String> request(String out, [List<String> extra = const []]) => [
          ..._digestArgs('kseq', out: out),
          '--output-env-record',
          '$out/kseq.env',
          '--target-label',
          '//kseq:kseq',
          ...extra,
        ];
        void writeSources() {
          _write('kseq/lib/api.dart', "const secret = 'my source';\n");
          _write('kseq/lib/user.dart', """
import 'api.dart';

int user() {
  return secret.length;
}
""");
        }

        test('$pool: and the module compiles', () async {
          writeSources();
          final _Worker worker = await start();
          Future<void> build() async {
            _compile(request('cold'));
            final ({int exitCode, String output}) kept = await worker.request(
              request('kept', ['--fail-kept-for-test']),
            );
            expect(kept.exitCode, 0, reason: kept.output);
            expect(kept.output, isEmpty);
            for (final tree in ['kseq.kmod', 'kseq.koutline', 'kseq.klib']) {
              expect(_sameTree('cold/$tree', 'kept/$tree'), isTrue);
            }
            for (final file in ['kseq.env', 'kseq.excluded', 'kseq.unused']) {
              expect(_text('kept/$file'), _text('cold/$file'));
            }
          }

          for (var i = 0; i < firsts; i++) {
            await build();
          }
          _edit('kseq/lib/user.dart', 'secret.length', 'secret.length + 1');
          await build();
          expect(await worker.close(), 0);
          final List<String> lines = [
            for (final String line in worker.log.split('\n'))
              if (line.contains('Please report it')) line.trim(),
          ];
          expect(
            lines.single,
            'module_compiler: //kseq:kseq: the compile from the kept state '
            'failed (no code), and a compile of the whole module did not. '
            'Please report it.',
          );
          expect(' again=error '.allMatches(worker.log), hasLength(1));
        });

        test('$pool: and the module does not compile', () async {
          writeSources();
          final _Worker worker = await start();
          for (var i = 0; i < firsts; i++) {
            final ({int exitCode, String output}) result = await worker.request(
              request('kept'),
            );
            expect(result.exitCode, 0, reason: result.output);
          }
          _edit('kseq/lib/api.dart', "'my source'", '1');
          final ({int exitCode, String output}) kept = await worker.request(
            request('kept'),
          );
          final _Worker fresh = await start();
          final ({int exitCode, String output}) whole = await fresh.request(
            request('kept'),
          );
          expect(await fresh.close(), 0);
          expect(kept.exitCode, 1);
          expect(kept, whole);
          expect("The getter 'length'".allMatches(kept.output), hasLength(1));
          expect(await worker.close(), 0);
          expect(worker.log, contains(' again=error '));
          expect(worker.log, isNot(contains('Please report it')));
        });
      }
    });

    // `--track-widget-creation` gives a widget's constructors a parameter
    // after the types are inferred. A library that is compiled again must see
    // the reused ones without it, however it reaches them.
    test('a library that tears off the constructors of widgets it did not '
        'compile again', () async {
      _write('flutter/lib/src/widgets/framework.dart', '''
import 'widget_inspector.dart';

abstract class Widget {
  const Widget({this.key});

  final Object? key;
}
''');
      _write('flutter/lib/src/widgets/widget_inspector.dart', '''
abstract class _HasCreationLocation {
  _Location? get _location;
}

class _Location {
  const _Location({
    required this.file,
    required this.line,
    required this.column,
    this.name,
  });

  final String file;
  final int line;
  final int column;
  final String? name;
}

const widgetFactory = _WidgetFactory();

class _WidgetFactory {
  const _WidgetFactory();
}
''');
      _write('flutter/lib/widgets.dart', '''
export 'src/widgets/framework.dart';
export 'src/widgets/widget_inspector.dart';
''');
      _write('kseq/lib/box.dart', '''
import 'package:flutter/widgets.dart';

class Box extends Widget {
  const Box({super.key, this.child});
  const Box.around(this.child, {super.key});
  const Box.empty() : this();
  const factory Box.other({Object? key, Widget? child}) = Box;
  factory Box.made({int? size}) {
    return Box();
  }

  final Widget? child;
}

class Of<T> extends Widget {
  const Of({super.key, this.value});

  final T? value;
}

class Plain implements Widget {
  const Plain({this.key});

  final Object? key;
}

class Filled extends Widget {
  const Filled({super.key, this.child = const Box()});

  final Widget child;
}

mixin Marked {}

typedef BoxOf = Box;

extension Boxes on int {
  @widgetFactory
  Widget box({int? size}) {
    return Box();
  }
}

int inBox() {
  return 0;
}
''');
      const uses = {
        'added': '''
final makers = [Box.new];
void add() {
  makers.add(({Object? key, Widget? child}) => const Box());
}
''',
        'inferred': 'final maker = Box.new;',
        'named': 'final makers = [Box.around, Box.empty];',
        'factories': 'final makers = [Box.other, Box.made];',
        'typedef': 'final makers = [BoxOf.new, BoxOf.other];',
        'generic': 'final makers = [Of<int>.new]; final any = Of.new;',
        'constant': 'const makers = [Box.new, Box.empty];',
        'extension': '''
final makers = [1.box];
final others = [Boxes(2).box];
void add() {
  makers.add(({int? size}) => Box());
}
''',
        'subclass': '''
class Sub extends Box {
  const Sub({super.key, super.child});
  Sub.around(super.child) : super.around();
}
final makers = [Sub.new, Sub.around];
''',
        'mixed': '''
class Mixed = Box with Marked;
final makers = [Mixed.new, Mixed.around];
''',
        'implemented': 'final makers = [Plain.new, Plain().key];',
        'forwarded': '''
class Fake implements Plain {
  noSuchMethod(Invocation invocation) => null;
}
''',
        'default': '''
class SubFilled extends Filled {
  const SubFilled({super.child});
}
class MixedFilled = Filled with Marked;
final filled = [SubFilled(), MixedFilled()];
''',
      };
      uses.forEach((name, text) {
        _write('kseq/lib/$name.dart', '''
import 'package:flutter/widgets.dart';

import 'box.dart';

$text

int count() {
  return 0;
}
''');
      });
      const track = '--track-widget-creation';
      _compile([..._moduleArgs('flutter'), track]);
      void editUses(String from, String to) {
        for (final String name in uses.keys) {
          _edit('kseq/lib/$name.dart', from, to);
        }
      }

      final List<String> states = await compareEdits(
        [
          () => editUses('return 0', 'return 1'),
          () => _edit('kseq/lib/box.dart', 'return 0', 'return 1'),
          () => editUses('return 1', 'return 2'),
        ],
        deps: ['flutter'],
        options: () => [track],
      );
      expect(states, [
        'module-fresh',
        for (var i = 0; i < 3; i++) 'module-kept',
      ]);
    });

    // The tracker gives a class like these an interface and a field, which the
    // type of a list of both shows.
    test('a library with classes that ask to be tracked', () async {
      _write('kseq/lib/tracked.dart', '''
@pragma('track-creation-locations')
class Left {}

@pragma('track-creation-locations')
class Right {}
''');
      _write('kseq/lib/app.dart', '''
import 'tracked.dart';

final both = [Left(), Right()];
void add() {
  both.add('neither');
}

int inApp() {
  return 0;
}
''');
      await compareEdits([
        () => _edit('kseq/lib/app.dart', 'return 0', 'return 1'),
        () => _edit('kseq/lib/app.dart', 'return 1', 'return 2'),
      ], options: () => ['--track-widget-creation']);
    });

    // The target adds a static member for each, and the class that has a copy
    // calls its own.
    test('a library with a mixin that has native members', () async {
      _write('kseq/lib/native.dart', '''
import 'dart:ffi';

base mixin Sized {
  @Native<Int32 Function(Handle)>(symbol: 'size')
  external int size();
}
''');
      _write('kseq/lib/app.dart', '''
import 'native.dart';

base class User with Sized {}

int inApp() {
  return 0;
}
''');
      final List<String> states = await compareEdits([
        () => _edit('kseq/lib/app.dart', 'return 0', 'return 1'),
        () => _edit('kseq/lib/app.dart', 'return 1', 'return 2'),
        () => _edit('kseq/lib/app.dart', 'return 2', 'return 3'),
      ]);
      // The shared state, which the first request did not make.
      expect(states, ['module-fresh', 'fresh', 'kept', 'kept']);
      expect(_tree('cold/kseq.kmod'), isNotEmpty, reason: 'it compiles');
    });

    // The kernel names the constructors that a file's constants called, and the
    // front end lists them in the order it evaluated them.
    test('a library whose constants another library reads', () async {
      const constants = '''
enum Mode { on, off }

class Pad {
  const Pad(this.value);

  final int value;
}

class Style {
  static const pad = Pad(4);
}
''';
      _write('kseq/lib/style.dart', '''
part 'style_part.dart';

$constants
int inStyle() {
  return 0;
}
''');
      final String inPart = constants.replaceAllMapped(
        RegExp('Mode|Pad|Style'),
        (match) => 'Part${match[0]}',
      );
      _write('kseq/lib/style_part.dart', "part of 'style.dart';\n\n$inPart");
      // Before `style.dart` by name, so a compile of both evaluates `pad` first.
      _write('kseq/lib/app.dart', '''
import 'style.dart';

int inApp() {
  return Style.pad.value + PartStyle.pad.value;
}
''');
      final List<String> states = await compareEdits([
        () => _edit('kseq/lib/style.dart', 'return 0', 'return 1'),
      ]);
      expect(states, ['module-fresh', 'module-kept']);
    });

    // One short sequence for each thing a kept module needs to be right.
    group('writes what a compile from scratch writes after', () {
      test('an edit of a part only', () async {
        _write('kseq/lib/whole.dart', "part 'piece.dart';\n");
        _write('kseq/lib/piece.dart', '''
part of 'whole.dart';

int inPiece() {
  return 0;
}
''');
        _write('kseq/lib/user.dart', '''
import 'whole.dart';

final used = inPiece();
''');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/piece.dart', 'return 0', 'return 1'),
          () => _edit('kseq/lib/piece.dart', 'int inPiece', 'num inPiece'),
        ]);
        expect(states, ['module-fresh', 'module-kept', 'module-kept']);
      });

      // The front end copies default values and lists members of supertypes.
      test('an edit of a library that takes over members of another', () async {
        _write('kseq/lib/api.dart', '''
class Pad {
  const Pad(this.value);

  final int value;
}

class Api {
  Api([this.pad = const Pad(1)]);
  factory Api.other([Pad pad]) = Api;

  int call({Pad pad = const Pad(2)}) => pad.value;
  int get after => 1;
  final Pad pad;
  int before = 0;
}

mixin Marked {
  final pads = [const Pad(3)];
  Pad mark([Pad pad = const Pad(4)]) => pad;
}
''');
        _write('kseq/lib/user.dart', '''
import 'api.dart';

class Fake implements Api {
  noSuchMethod(Invocation invocation) => null;
}

class Sub extends Api with Marked {
  Sub([super.pad]);
}

class Mixed = Api with Marked;
typedef Alias<T> = Api;
final makers = [Api.new, Api.other, Mixed.new, Alias<int>.other];

int inUser() {
  return 0;
}
''');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/user.dart', 'return 0', 'return 1'),
          () => _edit('kseq/lib/api.dart', 'after => 1', 'after => 2'),
          () => _edit('kseq/lib/user.dart', 'return 1', 'return 2'),
        ]);
        expect(states, [
          'module-fresh',
          for (var i = 0; i < 3; i++) 'module-kept',
        ]);
      });

      // The target's transformations change the bodies of a mixin, and are not
      // to be repeated in the class that has a copy of them.
      test('an edit of a library that mixes in what is lowered', () async {
        _write('kseq/lib/mixins.dart', '''
import 'dart:ffi';

int answer(int x) => x;

mixin Native {
  final callback = Pointer.fromFunction<Int32 Function(Int32)>(answer, 0);
}

class Fenced implements Finalizable {}

mixin Fences {
  int fence(Fenced fenced) => answer(1);
}

mixin Lowered<T> {
  int late1() {
    late final value = answer(1);
    return value;
  }

  T cast(T? value) => value as T;
  final first = (answer(1) as int?) as int;
}

mixin class Applied = Object with Lowered<int>;
''');
        _write('kseq/lib/old.dart', '''
// @dart=2.19
class Old {
  int cast(int? value) => value as int;
}
''');
        const users = {
          'native': 'class User with Native {}',
          'fences': 'class User with Fences {}',
          'lowered': 'class User with Lowered<String> {}',
          'applied': 'class User with Applied {}',
        };
        void writeUser(String name, String text) => _write(
          'kseq/lib/$name.dart',
          '$text\n\nint inUser() {\n  return 0;\n}\n',
        );
        users.forEach((name, text) {
          writeUser(name, "import 'mixins.dart';\n\n$text");
        });
        writeUser(
          'old_user',
          "// @dart=2.19\nimport 'old.dart';\n\nclass User with Old {}",
        );
        void editUsers(String from, String to) {
          for (final String name in [...users.keys, 'old_user']) {
            _edit('kseq/lib/$name.dart', from, to);
          }
        }

        final List<String> states = await compareEdits([
          () => editUsers('return 0', 'return 1'),
          () => editUsers('return 1', 'return 2'),
          () => _edit('kseq/lib/mixins.dart', 'answer(1)', 'answer(2)'),
          () => editUsers('return 2', 'return 3'),
        ]);
        expect(states, [
          'module-fresh',
          for (var i = 0; i < 4; i++) 'module-kept',
        ]);
      });

      // Libraries that import each other are one kernel, written again with
      // the one that was not compiled. What the target's transformations
      // noted of its calls is not in its own tree.
      test('an edit of a class that applies a mixin, whose members another '
          'library names in another order', () async {
        _write('kseq/lib/face.dart', '''
abstract interface class Face<R> {
  R first(R it);
  R second(R it);
  R third(R it);
}
''');
        _write('kseq/lib/mix.dart', '''
import 'face.dart';

mixin Mix<R> implements Face<R> {
  R any(R it) => it;
  @override
  R first(R it) => any(it);
  @override
  R second(R it) => any(it);
  @override
  R third(R it) => any(it);
}
''');
        _write('kseq/lib/applied.dart', '''
import 'mix.dart';

class Applied<R> extends Object with Mix<R> {
  int body() {
    return 0;
  }
}
''');
        _write('kseq/lib/user.dart', '''
import 'applied.dart';

final asked = Applied<int>().third(0);
final next = Applied<int>().second(asked);
''');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/applied.dart', 'return 0', 'return 1'),
          () => _edit('kseq/lib/applied.dart', 'return 1', 'return 2'),
        ]);
        expect(states, ['module-fresh', 'module-kept', 'module-kept']);
      });

      test('an edit of one of two libraries that import each other', () async {
        for (final (String name, String other) in const [
          ('left', 'right'),
          ('right', 'left'),
        ]) {
          _write('kseq/lib/$name.dart', '''
import '$other.dart';

void $name(List<int> list) {
  list.add(0);
  if (list.length < 9) $other(list);
}
''');
        }
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/left.dart', 'add(0)', 'add(1)'),
          () => _edit('kseq/lib/right.dart', 'add(0)', 'add(2)'),
        ]);
        expect(states, ['module-fresh', 'module-kept', 'module-kept']);
      });

      test('an error and its correction', () async {
        _write('kseq/lib/api.dart', 'int api(int x) {\n  return x;\n}\n');
        _write('kseq/lib/user.dart', '''
import 'api.dart';

final used = api(0);
''');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/api.dart', 'return x', 'return nope'),
          () => _edit('kseq/lib/api.dart', 'return nope', 'return x'),
          () => _edit('kseq/lib/api.dart', 'int x', 'num x'),
          () => _edit('kseq/lib/api.dart', 'num x', 'int x'),
          () => _edit('kseq/lib/api.dart', 'return x', 'return x + 1'),
        ]);
        // No state is kept over an error.
        expect(states, [
          'module-fresh',
          'module-kept',
          'module-fresh',
          'module-kept',
          'module-fresh',
          'module-kept',
        ]);
      });

      test('a changed dependency, option or list of files', () async {
        _write('kseq/lib/user.dart', '''
import 'package:kdep/kdep.dart';

const fromDep = depConst;
const fromOption = String.fromEnvironment('NAME');
''');
        _write('kseq/lib/other.dart', 'int other() => 0;\n');
        var option = 'one';
        final List<String> states = await compareEdits(
          [
            () {
              _edit('kdep/lib/kdep.dart', 'depConst = 1', 'depConst = 2');
              _compile(_digestArgs('kdep'));
            },
            () => option = 'two',
            () => _write('kseq/lib/more.dart', 'int more() => 0;\n'),
            () => File('${_ws.path}/kseq/lib/more.dart').deleteSync(),
          ],
          deps: ['kdep'],
          options: () => ['-DNAME=$option'],
        );
        expect(states, [
          for (var i = 0; i < 3; i++) 'module-fresh',
          'module-kept',
          'module-fresh',
        ]);
      });

      group('a changed input of a small package that is being edited:', () {
        const kept = 'module-kept';
        const fresh = 'module-fresh';
        const kdep = 'kdep/lib/kdep.dart';
        const user = 'kseq/lib/user.dart';
        const flags = [
          '--keep-module-min-sources=0',
          '--keep-edited-min-sources=1',
        ];
        late List<String> deps;
        late List<String> options;
        late int edits;

        void compile() {
          for (final name in ['kdep', 'kother']) {
            _compile(_digestArgs(name));
          }
        }

        void change(String path, String from, String to) {
          _edit(path, from, to);
          compile();
        }

        void own() => _edit(user, 'own = $edits', 'own = ${++edits}');

        Future<List<String>> compare(
          List<void Function()> steps, {
          List<String> also = const [],
        }) => compareEdits(
          steps,
          deps: deps,
          options: () => options,
          flags: [...flags, ...also],
        );

        setUp(() {
          _write(kdep, '''
class Shape {
  const Shape([this.size = 1]);
  final int size;
  num area() => size;
}

mixin Named {
  String name() => 'dep';
}

const int depConst = 1;
''');
          _write('kother/lib/kother.dart', 'int other() => 1;\n');
          _write('kseq/lib/base.dart', '''
import 'package:kdep/kdep.dart';

class Base extends Shape with Named {
  const Base([super.size]);
}

const base = Base();
final area = base.area();
''');
          _write(user, '''
import 'package:kdep/kdep.dart';
import 'package:kother/kother.dart';
import 'base.dart';

class User extends Base {
  const User([super.size]);
}

const user = [User(), base, depConst];
final sum = area + other();

int own() {
  const own = 0;
  return own;
}
''');
          edits = 0;
          deps = ['kdep', 'kother'];
          options = const [];
          compile();
        });

        for (final (String what, void Function() edit) in [
          (
            'the value of a constant',
            () => change(kdep, 'depConst = 1', 'depConst = 2'),
          ),
          (
            'a default value that is taken over',
            () => change(kdep, 'size = 1', 'size = 2'),
          ),
          (
            'a member of a mixin',
            () => change(kdep, "'dep';", "'dep';\n  int more() => 1;"),
          ),
          (
            'a type that is inferred',
            () => change(kdep, 'num area', 'int area'),
          ),
          (
            'and a file of its own with it',
            () {
              change(kdep, 'depConst = 1', 'depConst = 2');
              own();
            },
          ),
          (
            'and a file more and one that is gone',
            () {
              change(kdep, 'depConst = 1', 'depConst = 2');
              _edit(user, "'base.dart'", "'moved.dart'");
              final base = File('${_ws.path}/kseq/lib/base.dart');
              base.renameSync('${_ws.path}/kseq/lib/moved.dart');
            },
          ),
        ]) {
          test('$what, compiled on what the front end has', () async {
            expect(await compare([own, own, edit, own]), [
              fresh,
              kept,
              kept,
              fresh,
              kept,
            ]);
            // The changed one of the two, not both as from nothing.
            expect(facts('loaded')[3], '1');
          });
        }

        test('after the old state is gone, from the size that '
            '--free-old-state-from-mb says', () async {
          final int bytes = [
            for (final name in ['base', 'user'])
              File('${_ws.path}/kseq/lib/$name.dart').lengthSync(),
          ].fold(0, (int sum, int size) => sum + size);
          // The size of the module, and a byte more.
          for (final (int from, bool first) in [
            (bytes, true),
            (bytes + 1, false),
          ]) {
            expect(
              await compare(
                [
                  own,
                  own,
                  () => change(kdep, 'depConst = 1', 'depConst = 2'),
                  own,
                  () => change(kdep, 'depConst = 2', 'depConst = 1'),
                ],
                also: ['--free-old-state-from-mb=${from / (1 << 20)}'],
              ),
              [fresh, kept, kept, fresh, kept, fresh],
              reason: '$from',
            );
            expect(
              [dropsFirst[3], dropsFirst[5]],
              [first, first],
              reason: '$from',
            );
            // Of the two dependencies, what the state it goes on from lacks.
            expect(facts('loaded')[3], first ? '2' : '1', reason: '$from');
          }
        });

        test('a dependency more, and one less', () async {
          _edit(user, 'area + other()', 'area');
          _edit(user, "import 'package:kother/kother.dart';\n", '');
          deps.remove('kother');
          expect(
            await compare([
              own,
              own,
              () => deps.add('kother'),
              own,
              () => deps.remove('kother'),
              own,
            ]),
            [fresh, kept, kept, fresh, kept, fresh, kept],
          );
        });

        test('one that starts and stops to define a source', () async {
          const file = 'kdep/lib/both.dart';
          const text = "String both() => 'both';\n";
          _edit(user, 'import', "import 'package:kdep/both.dart';\nimport");
          _edit(user, 'area + ', 'area + both().length + ');
          void define({required bool defined}) {
            if (defined) _write(file, text);
            compile();
            _write(file, text);
          }

          define(defined: false);
          options = const [
            '--source',
            'package:kdep/both.dart',
            '--input-source',
            file,
            '--library-digest',
            file,
          ];
          expect(
            await compare([
              own,
              own,
              () => define(defined: true),
              own,
              () {
                File('${_ws.path}/$file').deleteSync();
                define(defined: false);
              },
              own,
            ]),
            [fresh, kept, kept, fresh, kept, fresh, kept],
          );
        });

        // A part has no library from scratch, and a front end that has the other
        // dependency already would take its library.
        test('beside one that has a source as its part', () async {
          const part = 'kdep/lib/m_p.dart';
          const whole = 'kdep/lib/m.dart';
          _write(part, "part of 'm.dart';\n");
          _write(whole, "part 'm_p.dart';\n");
          compile();
          _edit(user, 'import', "import 'package:kdep/m.dart';\nimport");
          options = const [
            '--source',
            'package:kdep/m_p.dart',
            '--input-source',
            part,
            '--library-digest',
            part,
          ];
          expect(
            await compare([
              own,
              own,
              () => change('kother/lib/kother.dart', 'int other', 'num other'),
              own,
            ]),
            [fresh, kept, kept, fresh, kept],
          );
          expect(_text('kept/kseq.excluded'), contains('m_p.dart'));
        });

        test('that leaves a file out, or no longer', () async {
          _write(
            'kseq/lib/lacks.dart',
            "import 'package:kdep/more.dart';\nint lacks = more;\n",
          );
          expect(
            await compare([
              own,
              own,
              () {
                _write('kdep/lib/more.dart', 'int more = 0;\n');
                compile();
              },
              own,
              () {
                File('${_ws.path}/kdep/lib/more.dart').deleteSync();
                compile();
              },
              own,
            ]),
            [fresh, kept, kept, fresh, kept, fresh, kept],
          );
          expect(_text('kept/kseq.excluded'), contains('lacks.dart'));
        });

        test('one that makes an error, and its correction', () async {
          expect(
            await compare([
              own,
              own,
              () => change(kdep, 'num area()', 'num area2()'),
              () => change(kdep, 'num area2()', 'num area()'),
              own,
              own,
            ]),
            [fresh, kept, kept, fresh, 'fresh', fresh, kept],
          );
        });

        test('once, and not again without an edit between', () async {
          void next(int value) =>
              change(kdep, 'depConst = $value', 'depConst = ${value + 1}');
          expect(
            await compare([
              own,
              own,
              () => next(1),
              () => next(2),
              () => next(3),
              own,
              own,
            ]),
            [fresh, kept, kept, fresh, 'fresh', 'kept', fresh, kept],
          );
        });

        test('an option, which has a front end of its own', () async {
          expect(
            await compare([
              own,
              own,
              () => options = ['-DNAME=one'],
              () => options = const [],
              own,
            ]),
            [fresh, kept, kept, 'fresh', 'fresh', fresh],
          );
        });

        test('and a package that is no longer large, and is again', () async {
          final large = '// ${'large ' * 200}\n';
          final int small = Directory('${_ws.path}/kseq/lib')
              .listSync()
              .whereType<File>()
              .fold(0, (bytes, file) => bytes + file.lengthSync());
          _write(user, '$large${_text(user)}');
          expect(
            await compare(
              [
                own,
                own,
                () {
                  change(kdep, 'depConst = 1', 'depConst = 2');
                  _edit(user, large, '');
                },
                own,
                () {
                  change(kdep, 'depConst = 2', 'depConst = 3');
                  _write(user, '$large${_text(user)}');
                },
                own,
              ],
              also: [
                '--group-from-mb=${(small + 600) / (1 << 20)}',
                '--group-kb=0',
              ],
            ),
            [fresh, kept, kept, fresh, kept, fresh, kept],
          );
          // The large one starts from nothing.
          expect(facts('loaded')[3], '1');
          expect(facts('loaded')[5], '2');
        });

        test('and costs as much of the budget as before', () async {
          await compare([
            own,
            own,
            () => change(kdep, 'depConst = 1', 'depConst = 2'),
            own,
          ]);
          expect(facts('modules'), hasLength(5));
          expect(facts('modules').toSet(), hasLength(1));
        });

        test('nothing is kept with --keep-edited-min-sources=0', () async {
          expect(
            await compare(
              [own, () => change(kdep, 'depConst = 1', 'depConst = 2'), own],
              also: ['--keep-edited-min-sources=0'],
            ),
            ['fresh', 'kept', 'kept', 'kept'],
          );
        });
      });

      group('an edit that takes the last import of a dependency away', () {
        const kept = 'module-kept';

        void api(String text) => _write('kseq/lib/api.dart', text);

        Future<void> check(
          Map<String, String> deps,
          String first,
          List<(void Function(), Set<String>)> edits, {
          String user = "import 'api.dart';\n\nint user() => api();\n",
        }) async {
          for (final MapEntry(key: name, value: text) in deps.entries) {
            _write('$name/lib/$name.dart', text);
            _compile(
              _moduleArgs(
                name,
                deps: [
                  for (final dep in deps.keys)
                    if (text.contains('package:$dep/')) dep,
                ],
              ),
            );
          }
          final unused = <Set<String>>[];
          void note() => unused.add({
            for (final String line in _unused('kseq', out: 'kept'))
              if (line.endsWith('.koutline')) line.split(RegExp('[/.]'))[1],
          });
          for (final flags in const [
            ['--keep-module-min-sources=1'],
            [
              '--keep-module-min-sources=1',
              '--group-from-mb=0.000001',
              '--group-kb=0',
            ],
          ]) {
            unused.clear();
            api(first);
            _write('kseq/lib/user.dart', user);
            final List<String> states = await compareEdits(
              [
                for (final (int i, (void Function() edit, _)) in edits.indexed)
                  () {
                    if (i > 0) note();
                    edit();
                  },
              ],
              deps: deps.keys.toList(),
              flags: flags,
            );
            note();
            expect(unused, [for (final (_, Set<String> names) in edits) names]);
            expect(states.skip(1), everyElement(kept));
          }
        }

        test('or of one that nothing used', () async {
          await check(
            const {'d1': 'int d1() => 1;', 'd2': 'int d2() => 2;'},
            "import 'package:d1/d1.dart' as d;\n\nint api() => 1;\n",
            [
              (() => api('int api() => 2;\n'), {'d1', 'd2'}),
              (
                () => api("import 'package:d2/d2.dart';\n\nint api() => d2();"),
                {'d1'},
              ),
              (() => api('int api() => 3;\n'), {'d1', 'd2'}),
            ],
          );
        });

        test('but for what another still leads to', () async {
          await check(
            const {
              'd1': 'int d1() => 1;\n\nclass D1 {}\n',
              'd2': "export 'package:d1/d1.dart';\n",
              'd3': "import 'package:d1/d1.dart';\n\nclass D3 extends D1 {}\n",
            },
            "import 'package:d1/d1.dart';\n\nint api() => d1();\n",
            [
              (
                () => api("import 'package:d2/d2.dart';\n\nint api() => d1();"),
                {'d3'},
              ),
              (
                () => api(
                  "import 'package:d3/d3.dart';\n\n"
                  'int api() => D3().hashCode;',
                ),
                {'d2'},
              ),
              (() => api('int api() => 3;\n'), {'d1', 'd2', 'd3'}),
            ],
          );
        });

        for (final (String how, String text, String use) in const [
          ('exports', "export 'package:d1/d1.dart';\n", 'D1'),
          (
            'names',
            "import 'package:d1/d1.dart';\n\nclass D2 extends D1 {}\n",
            'D2',
          ),
        ]) {
          test('but for what one that is not compiled again uses through a '
              'library that $how it', () async {
            await check(
              {
                'd1': 'int d1() => 1;\n\nclass D1 {}\n',
                'd2': text,
                'd3': 'int d3() => 1;\n',
              },
              "import 'package:d1/d1.dart';\nimport 'package:d3/d3.dart';\n\n"
              'int api() => d1() + d3();\n',
              [
                (() => api('int api() => 2;\n'), {'d3'}),
              ],
              user:
                  "import 'package:d2/d2.dart';\n\n"
                  'class User extends $use {}\n',
            );
          });
        }
      });

      // The error is of the other library, which the front end reuses.
      test('an edit that takes the part of another library too', () async {
        const one = "library names;\n\npart 'shared.dart';\n";
        _write('kseq/lib/one.dart', one);
        _write('kseq/lib/two.dart', 'library names;\n');
        _write('kseq/lib/shared.dart', 'part of names;\n\nint x() => 1;\n');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/two.dart', 's;', "s;\n\npart 'shared.dart';"),
          () => _edit('kseq/lib/one.dart', "part 'shared.dart';", ''),
        ]);
        expect(states.last, 'module-fresh');
        expect(_text('kept/kseq.excluded'), startsWith('# 2 of 2'));
      });

      group('a new source', () {
        const kept = 'module-kept';
        const fresh = 'module-fresh';

        void delete(String path) => File('${_ws.path}/$path').deleteSync();

        setUp(() {
          _write('kseq/lib/api.dart', 'int api(int x) {\n  return x;\n}\n');
          _write('kseq/lib/user.dart', """
import 'api.dart';

int user() {
  return api(1);
}
""");
        });

        test('alone, used, gone and renamed', () async {
          final List<String> states = await compareEdits([
            () => _write('kseq/lib/a_new.dart', 'int more() => 0;\n'),
            () {
              _write('kseq/lib/z_new.dart', """
import 'a_new.dart';
import 'user.dart';

int last() => more() + user();
""");
              _edit('kseq/lib/api.dart', 'return x', 'return x + 1');
            },
            () {
              _edit('kseq/lib/user.dart', "import 'api", """
import 'a_new.dart';
import 'z_new.dart';
import 'api""");
              _edit('kseq/lib/user.dart', 'api(1)', 'api(more()) + last()');
            },
            // Nobody imports it.
            () => _write('kseq/lib/gone.dart', 'int gone() => 0;\n'),
            () => delete('kseq/lib/gone.dart'),
            // A new name with its users, and one without.
            () {
              _write('kseq/lib/b_new.dart', _text('kseq/lib/a_new.dart'));
              delete('kseq/lib/a_new.dart');
              for (final name in ['user', 'z_new']) {
                _edit('kseq/lib/$name.dart', 'a_new', 'b_new');
              }
            },
            () {
              _write('kseq/lib/c_new.dart', _text('kseq/lib/b_new.dart'));
              delete('kseq/lib/b_new.dart');
            },
            () => _write('kseq/lib/b_new.dart', _text('kseq/lib/c_new.dart')),
          ]);
          // The last but one leaves the users of the old name out.
          expect(states, [
            fresh, kept, kept, kept, kept, fresh, fresh, fresh, fresh, //
          ]);
        });

        test('that a library names before it is there', () async {
          final List<String> states = await compareEdits([
            () => _edit('kseq/lib/user.dart', "import 'api", """
import 'late.dart';
import 'api"""),
            () => _edit('kseq/lib/api.dart', 'return x', 'return x + 1'),
            () => _write('kseq/lib/late.dart', 'int late() => 0;\n'),
            () => _edit('kseq/lib/api.dart', 'x + 1', 'x + 2'),
            () => _edit('kseq/lib/api.dart', 'x + 2', 'x + 3'),
          ]);
          expect(states, [fresh, fresh, kept, fresh, kept, kept]);
          expect(passes, [1, 3, 1, 1, 1, 1]);
          expect(_text('kept/kseq.excluded'), startsWith('# 3 of 3'));
        });

        test('that goes and comes back while a library names it', () async {
          _write('kseq/lib/late.dart', 'int late() => 0;\n');
          _edit('kseq/lib/user.dart', "import 'api", """
import 'late.dart';
import 'api""");
          final List<String> states = await compareEdits([
            () => delete('kseq/lib/late.dart'),
            () => _edit('kseq/lib/api.dart', 'return x', 'return x + 1'),
            () => _write('kseq/lib/late.dart', 'int late() => 0;\n'),
            () => _edit('kseq/lib/api.dart', 'x + 1', 'x + 2'),
          ]);
          expect(states, [fresh, fresh, kept, fresh, kept]);
          expect(passes, [1, 2, 1, 1, 1]);
          expect(_text('kept/kseq.excluded'), startsWith('# 3 of 3'));
        });

        test('that a dependency defines too', () async {
          _write('kdep/lib/both.dart', "String both() => 'dependency';\n");
          _compile(_digestArgs('kdep'));
          _write('own/lib/both.dart', "String both() => 'own';\n");
          _edit('kseq/lib/user.dart', "import 'api", """
import 'package:kdep/both.dart';
import 'api""");
          _edit('kseq/lib/user.dart', 'api(1)', 'api(both().length)');
          var own = false;
          final List<String> states = await compareEdits(
            [
              () => own = true,
              () => _edit('own/lib/both.dart', 'own', 'mine'),
              () => _edit('kseq/lib/user.dart', 'length', 'length + 1'),
            ],
            deps: ['kdep'],
            options: () => [
              if (own) ...[
                '--source',
                'package:kdep/both.dart',
                '--input-source',
                'own/lib/both.dart',
                '--library-digest',
                'own/lib/both.dart',
              ],
            ],
          );
          expect(states, [fresh, kept, kept, kept]);
        });

        // Its library goes from the module to the dependency and back.
        test('that a dependency starts and stops to define', () async {
          const file = 'kdep/lib/both.dart';
          _write(file, "String both() {\n  return 'a';\n}\n");
          _edit('kseq/lib/user.dart', "import 'api", """
import 'package:kdep/both.dart';
import 'api""");
          _edit('kseq/lib/user.dart', 'api(1)', 'api(both().length)');
          void define(bool defined) {
            final String text = _text(file);
            if (!defined) delete(file);
            _compile(_digestArgs('kdep'));
            _write(file, text);
          }

          define(false);
          final List<String> states = await compareEdits(
            [
              () => _edit(file, "'a'", "'b'"),
              () => define(true),
              () => _edit(file, "'b'", "'c'"),
              () => define(false),
              () => _edit(file, "'c'", "'d'"),
            ],
            deps: ['kdep'],
            options: () => [
              '--source',
              'package:kdep/both.dart',
              '--input-source',
              file,
              '--library-digest',
              file,
            ],
          );
          expect(states, [fresh, kept, fresh, fresh, fresh, kept]);
        });

        // Two targets may list the same file: the module takes the library of
        // its dependency, and never reads the file.
        group('that a dependency lists too', () {
          setUp(() {
            _write('kdep/lib/m.dart', '''
part 'm_p.dart';

class K {
  final int a;
  final List<int> l;
  const K([this.a = 5]) : l = const [1];
}

const k = K(7);

int size() {
  return 1;
}
''');
            _write('kdep/lib/m_p.dart', """
part of 'm.dart';

int inPart() {
  return 1;
}
""");
            _compile(_digestArgs('kdep'));
            _write('kseq/lib/user.dart', '''
import 'package:kdep/m.dart';

const u = [K(), k];

enum E {
  x(K(2));

  const E(this.k);
  final K k;
}

int user() {
  return 1;
}
''');
          });

          var listed = <String>[];
          List<String> list() => [
            for (final file in listed) ...[
              '--source',
              'package:kdep/$file',
              '--input-source',
              'kdep/lib/$file',
              '--library-digest',
              'kdep/lib/$file',
            ],
          ];

          for (final (String name, List<String> before) in const [
            ('added', <String>[]),
            ('and its part added', ['m.dart']),
            ('part alone added', <String>[]),
          ]) {
            test(name, () async {
              listed = before;
              final List<String> states = await compareEdits(
                [
                  () => _edit('kseq/lib/user.dart', 'return 1', 'return 2'),
                  () => listed = switch (name) {
                    'added' => ['m.dart'],
                    'part alone added' => ['m_p.dart'],
                    _ => ['m.dart', 'm_p.dart'],
                  },
                  () => _edit('kseq/lib/user.dart', 'return 2', 'return 3'),
                  () => _edit('kseq/lib/user.dart', 'return 3', 'return 4'),
                ],
                deps: ['kdep'],
                options: list,
              );
              expect(states.first, fresh);
              if (name == 'added') {
                expect(states, [fresh, kept, fresh, kept, kept]);
              }
            });
          }

          // An outline has no bodies, so the key of the module stays.
          for (final (String file, List<String> all) in const [
            ('m.dart', ['m.dart']),
            ('m_p.dart', ['m.dart', 'm_p.dart']),
          ]) {
            test('and a body in $file edited', () async {
              listed = all;
              await compareEdits(
                [
                  () {
                    _edit('kdep/lib/$file', 'return 1', 'return 2');
                    _compile(_digestArgs('kdep'));
                  },
                  () => _edit('kseq/lib/user.dart', 'return 1', 'return 2'),
                  () {
                    _edit('kdep/lib/$file', 'return 2', 'return 3');
                    _edit('kseq/lib/user.dart', 'return 2', 'return 3');
                    _compile(_digestArgs('kdep'));
                  },
                ],
                deps: ['kdep'],
                options: list,
              );
            });
          }
        });

        // A module without a state of its own shares one with the others.
        test('that is a part of what a dependency defines, in a state that '
            'modules share', () async {
          _write('kdep/lib/m.dart', "part 'm_p.dart';\n");
          _write('kdep/lib/m_p.dart', "part of 'm.dart';\n");
          _compile(_digestArgs('kdep'));
          _edit('kseq/lib/user.dart', "import 'api", """
import 'package:kdep/m.dart';
import 'api""");
          await compareEdits(
            [
              for (var i = 1; i < 3; i++)
                () => _edit('kseq/lib/user.dart', 'api($i)', 'api(${i + 1})'),
            ],
            deps: ['kdep'],
            options: () => const [
              '--source',
              'package:kdep/m_p.dart',
              '--input-source',
              'kdep/lib/m_p.dart',
              '--library-digest',
              'kdep/lib/m_p.dart',
            ],
            flags: const [
              '--keep-module-min-sources=0',
              '--keep-edited-min-sources=0',
            ],
          );
          expect(_text('kept/kseq.excluded'), contains('m_p.dart'));
        });

        // The packages of its sources say which dependencies may define one:
        // an unused one is an input then.
        test('of the package of a dependency', () async {
          _write('gen/kdep/lib/extra.dart', 'int extra() => 0;\n');
          var own = false;
          String? unused;
          await compareEdits(
            [
              () {
                unused = _text('kept/kseq.unused');
                own = true;
              },
              () => expect(_text('kept/kseq.unused'), isNot(unused)),
            ],
            deps: ['kdep'],
            options: () => [
              for (final root in ['.', 'gen']) ...['--multi-root', root],
              if (own) ...[
                '--source',
                'package:kdep/extra.dart',
                '--input-source',
                'gen/kdep/lib/extra.dart',
                '--library-digest',
                'kdep/lib/extra.dart',
              ],
            ],
          );
          expect(unused, contains('kdep'));
          expect(_text('kept/kseq.klib/.extensions'), contains('kdep'));
        });

        test('that is a part', () async {
          final List<String> states = await compareEdits([
            () {
              _write('kseq/lib/api_p.dart', """
part of 'api.dart';

int inPart() {
  return 1;
}
""");
              _edit('kseq/lib/api.dart', 'int api', """
part 'api_p.dart';

int api""");
            },
            () => _edit('kseq/lib/api_p.dart', 'return 1', 'return 2'),
          ]);
          expect(states, [fresh, kept, kept]);
          expect(_text('kept/kseq.klib/.libraries'), contains('\tpart'));
        });

        // It is an error of the libraries that are there, which only the whole
        // module shows.
        test('that makes an error of what is there', () async {
          _write('kseq/lib/api_p.dart', 'part of names;\n\nint inPart() => 1;');
          _edit('kseq/lib/api.dart', 'int api', """
library names;

part 'api_p.dart';

int api""");
          await compareEdits([
            () => _write('kseq/lib/more.dart', """
library names;

part 'api_p.dart';
"""),
            () => delete('kseq/lib/more.dart'),
            () => _write('kseq/lib/more.dart', "import 'api_p.dart';\n"),
            () => delete('kseq/lib/more.dart'),
            () => _write('kseq/lib/more.dart', "part 'user.dart';\n"),
            () => delete('kseq/lib/more.dart'),
            () => _write('kseq/lib/more.dart', "part of 'user.dart';\n"),
            () => delete('kseq/lib/more.dart'),
            () => _write('kseq/lib/more.dart', "import 'nowhere.dart';\n"),
          ]);
        });

        test('that imports what the package may not', () async {
          var allowed = false;
          await compareEdits(
            [
              () => _write('kseq/lib/more.dart', """
import 'package:kdep/kdep.dart';

const more = depConst;
"""),
              () => allowed = true,
            ],
            deps: ['kdep'],
            options: () => [
              '--check-imports',
              '--target-label',
              '//kseq:kseq',
              '--own-package',
              'kseq',
              if (allowed) ...['--direct-package', 'kdep'],
            ],
          );
          expect(_text('kept/kseq.excluded'), startsWith('# 3 of 3'));
        });

        test('that takes the place of one of another root', () async {
          _write('gen/kseq/lib/shadow.dart', "String shadow() => 'gen';\n");
          _edit('kseq/lib/user.dart', "import 'api", """
import 'shadow.dart';
import 'api""");
          _edit('kseq/lib/user.dart', 'api(1)', 'api(shadow().length)');
          final List<String> states = await compareEdits(
            [
              () => _write(
                'kseq/lib/shadow.dart',
                "String shadow() => 'the first root';\n",
              ),
              () => delete('kseq/lib/shadow.dart'),
            ],
            options: () => [
              for (final root in ['.', 'gen']) ...['--multi-root', root],
              '--input-source',
              'gen/kseq/lib/shadow.dart',
              '--source',
              'package:kseq/shadow.dart',
              '--library-digest',
              'kseq/lib/shadow.dart',
            ],
          );
          expect(states, [fresh, kept, fresh]);
        });

        test('that is there under another name already', () async {
          _write('gen/kseq/lib/two.dart', 'int two() => 2;\n');
          var uri = 'package:kseq/two.dart';
          final List<String> states = await compareEdits(
            [() => uri = 'org-dartlang-root:///kseq/lib/two.dart'],
            options: () => [
              for (final root in ['.', 'gen']) ...['--multi-root', root],
              '--source',
              uri,
              '--input-source',
              'gen/kseq/lib/two.dart',
              '--library-digest',
              'kseq/lib/two.dart',
            ],
          );
          expect(states, [fresh, fresh]);
        });

        test('that makes more name shards', () async {
          var shards = 2;
          final List<String> states = await compareEdits([
            () {
              shards = 16;
              _write('kseq/lib/more.dart', 'int more() => 0;\n');
            },
          ], shards: () => shards);
          expect(states, [fresh, kept]);
          expect(
            _text('kept/kseq.klib/.libraries'),
            startsWith('.shards\t16\n'),
          );
        });

        test('that makes the module one of those that are kept', () async {
          final List<String> states = await compareEdits(
            [
              () => _edit('kseq/lib/api.dart', 'return x', 'return x + 1'),
              () => _write('kseq/lib/more.dart', 'int more() => 0;\n'),
              () => _write('kseq/lib/most.dart', 'int most() => 0;\n'),
              () => _edit('kseq/lib/api.dart', 'x + 1', 'x + 2'),
              () => delete('kseq/lib/most.dart'),
              () => delete('kseq/lib/more.dart'),
              () => _write('kseq/lib/more.dart', 'int more() => 1;\n'),
            ],
            flags: [
              '--keep-module-min-sources=0',
              '--keep-edited-min-sources=3',
            ],
          );
          expect(states, [
            'fresh', 'kept', 'kept', fresh, kept, fresh, 'kept', kept, //
          ]);
        });
      });

      test('an edit beside a library that reads the environment', () async {
        _write(
          'kseq/lib/reader.dart',
          "const read = bool.fromEnvironment('FLAG');\n",
        );
        _write('kseq/lib/other.dart', 'int other() => 0;\n');
        final List<String> states = await compareEdits([
          () => _edit('kseq/lib/other.dart', '0', '1'),
        ], options: () => ['-DFLAG=true']);
        expect(states, ['module-fresh', 'module-kept']);
        expect(_text('kept/kseq.env'), contains('FLAG'));
      });

      test('an edit that ends a read of the environment and leaves its library '
          'out', () async {
        const reads = "const read = bool.fromEnvironment('FLAG');\n";
        _write('kseq/lib/reader.dart', reads);
        final List<String> states = await compareEdits([
          () => _write('kseq/lib/reader.dart', "import 'dart:js_interop';\n"),
          () => _write('kseq/lib/reader.dart', reads),
        ], options: () => ['-DFLAG=true']);
        expect(states, hasLength(3));
      });

      test('a dependency that only a new signature names, with a closed '
          'outline', () async {
        const closed = ['--write-closure'];
        _write('kdep/lib/kdep.dart', 'class Dep {}\n');
        _compile([..._digestArgs('kdep'), ...closed]);
        _write('kseq/lib/user.dart', """
import 'package:kdep/kdep.dart';

int user() => Dep().hashCode;
""");
        _write('kseq/lib/api.dart', 'void api() {}\n');
        final List<String> states = await compareEdits(
          [
            () => _write('kseq/lib/api.dart', """
import 'package:kdep/kdep.dart';

void api([Dep? dep]) {}
"""),
            () => _write('kseq/lib/api.dart', 'void api() {}\n'),
            () => _write(
              'kseq/lib/api.dart',
              "export 'package:kdep/kdep.dart';\n",
            ),
          ],
          deps: ['kdep'],
          options: () => closed,
        );
        expect(states, [
          'module-fresh',
          for (var i = 0; i < 3; i++) 'module-kept',
        ]);
      });

      test('an import of a library the target does not have', () async {
        _write('kseq/lib/api.dart', 'int api() => 0;\n');
        _write('kseq/lib/user.dart', '''
import 'api.dart';

final used = api();
''');
        const missing = "import 'dart:ui';\n";
        final List<String> states = await compareEdits([
          () => _write(
            'kseq/lib/user.dart',
            '$missing${_text('kseq/lib/user.dart')}',
          ),
          () => _edit('kseq/lib/api.dart', '=> 0', '=> 1'),
          () => _edit('kseq/lib/user.dart', missing, ''),
          () => _edit('kseq/lib/api.dart', '=> 1', '=> 2'),
          () => _edit('kseq/lib/api.dart', '=> 2', '=> 3'),
        ]);
        expect(states, [
          'module-fresh',
          'module-fresh',
          'module-kept',
          'module-fresh',
          'module-kept',
          'module-kept',
        ]);
      });

      group('an edit of a module that leaves libraries out', () {
        const kept = 'module-kept';
        const fresh = 'module-fresh';

        setUp(() {
          _write('kseq/lib/api.dart', 'int api() {\n  return 0;\n}\n');
          _write('kseq/lib/stub.dart', 'int where() => 0;\n');
          // The target takes the first.
          _write('kseq/lib/user.dart', """
import 'api.dart';
import 'stub.dart' if (dart.library.js_interop) 'web.dart';

int user() => api() + where();
""");
          // What it lacks, with a mistake that does not count.
          _write('kseq/lib/web.dart', """
import 'dart:js_interop';
import 'api.dart';

part 'web_part.dart';

const read = bool.fromEnvironment('WEB');
int where() => api() + nowhere;
""");
          _write('kseq/lib/web_part.dart', "part of 'web.dart';\n");
          _write('kseq/lib/uses_web.dart', "export 'web.dart';\n");
          _write('kseq/lib/lacks.dart', "import 'late.dart';\n");
          _write('kseq/lib/halves.dart', "part 'late_part.dart';\n");
          _write('kseq/lib/orphan.dart', "part of 'owner.dart';\n");
          _write('kseq/lib/stray.dart', "part of 'other.dart';\n");
          _write('kseq/lib/owner.dart', 'int owner() => 0;\n');
        });

        var bodies = 0;
        void body() => _edit(
          'kseq/lib/api.dart',
          RegExp(r'return (\d+);').firstMatch(_text('kseq/lib/api.dart'))![0]!,
          'return ${_text('kseq/lib/api.dart').length + ++bodies};',
        );

        /// The states and passes of [edits], each with an edit of a body after
        /// it.
        Future<List<String>> between(
          List<void Function()> edits, {
          List<String> deps = const [],
          List<String> flags = const ['--keep-module-min-sources=1'],
        }) async {
          final List<String> states = await compareEdits(
            [
              body,
              for (final edit in edits) ...[edit, body],
            ],
            deps: deps,
            options: () => ['-DWEB=true'],
            flags: flags,
          );
          return [
            for (final (int i, String state) in states.indexed)
              '$state ${passes[i]}',
          ];
        }

        test('compiles them once', () async {
          final List<String> states = await between([
            () =>
                _edit('kseq/lib/api.dart', 'int api', 'num more = 1;\nint api'),
            () => _write('kseq/lib/new.dart', "import 'api.dart';\n"),
          ]);
          expect(states, ['$fresh 2', for (var i = 0; i < 5; i++) '$kept 1']);
          expect(_text('kept/kseq.excluded'), startsWith('# 5 of 11'));
          expect(_text('kept/kseq.env'), contains('WEB'));
        });

        test('in a worker that keeps what is edited', () async {
          final List<String> states = await between(
            [body],
            flags: const [
              '--keep-module-min-sources=0',
              '--keep-edited-min-sources=1',
            ],
          );
          expect(states, ['$fresh 2', '$kept 1', '$kept 1', '$kept 1']);
        });

        for (final (String what, void Function() edit, int passes) in [
          (
            'a file of one',
            () => _edit('kseq/lib/web.dart', 'nowhere', 'elsewhere'),
            2,
          ),
          (
            'a part of one',
            () => _write(
              'kseq/lib/web_part.dart',
              "part of 'web.dart';\n\nint more = 0;\n",
            ),
            2,
          ),
          (
            'the import that the target lacks',
            () => _write('kseq/lib/web.dart', """
import 'api.dart';

part 'web_part.dart';

int where() => api();
"""),
            2,
          ),
          (
            'the file that one lacks',
            () => _write('kseq/lib/late.dart', 'int late = 0;\n'),
            2,
          ),
          (
            'the part that one lacks',
            () => _write('kseq/lib/late_part.dart', "part of 'halves.dart';\n"),
            2,
          ),
          (
            'the library of a part that had none',
            () => _write('kseq/lib/owner.dart', "part 'orphan.dart';\n"),
            3,
          ),
          (
            'a new library of a part that had none',
            () => _write('kseq/lib/other.dart', "part 'stray.dart';\n"),
            3,
          ),
          (
            'a library that imports one now',
            () => _write('kseq/lib/owner.dart', "import 'uses_web.dart';\n"),
            3,
          ),
          (
            'a library that imports what the target lacks now',
            () => _write('kseq/lib/owner.dart', "import 'dart:ui';\n"),
            3,
          ),
        ]) {
          test('starts over after an edit of $what', () async {
            expect(await between([edit]), [
              '$fresh 2',
              '$kept 1',
              '$fresh $passes',
              '$kept 1',
            ]);
          });
        }

        for (final (String what, String web) in [
          (
            'that names one as its part',
            "import 'dart:js_interop';\npart 'split.dart';\n",
          ),
          (
            'that lacks a file and names one as its part',
            "import 'late.dart';\npart 'split.dart';\n",
          ),
          (
            'that spells the file of one with two slashes',
            "import 'dart:js_interop';\nimport 'package:kseq//split.dart';\n",
          ),
        ]) {
          test('and keeps the others beside one $what', () async {
            _write('kseq/lib/split.dart', 'int split() => 0;\n');
            _write('kseq/lib/splits.dart', web);
            expect(await between([]), ['$fresh 2', '$kept 1']);
            expect(
              _text('kept/kseq.klib/.libraries'),
              contains('kseq/lib/split.dart\tlibrary'),
            );
          });
        }

        // By its name one comes before `web.dart`, the other after it.
        for (final name in ['names', 'xnames']) {
          test('and fails while $name.dart lists one as its part', () async {
            for (final flags in const [
              ['--keep-module-min-sources=1'],
              ['--group-from-mb=0.000001', '--group-kb=0'],
            ]) {
              final compiled = <bool>[];
              void write(String text) {
                compiled.add(File('${_ws.path}/cold/kseq.env').existsSync());
                _write('kseq/lib/$name.dart', text);
              }

              await compareEdits([
                () => write('int names() => 0;\n'),
                () => write("part 'web.dart';\n\nint names() => 0;\n"),
                () => write('int names() => 1;\n'),
                () => write('int names() => 2;\n'),
              ], flags: flags);
              expect(compiled, [true, true, false, true]);
              File('${_ws.path}/kseq/lib/$name.dart').deleteSync();
            }
          });
        }

        test('and compiles a part that becomes a library', () async {
          _write('kseq/lib/split.dart', "part of 'owner.dart';\n");
          _write('kseq/lib/owner.dart', "part 'split.dart';\n");
          final List<String> states = await between([
            () {
              _write('kseq/lib/split.dart', 'int split() => 0;\n');
              _write('kseq/lib/owner.dart', 'int owner() => 0;\n');
            },
          ]);
          expect(states, ['$fresh 2', for (var i = 0; i < 3; i++) '$kept 1']);
          expect(
            _text('kept/kseq.klib/.libraries'),
            contains('kseq/lib/split.dart\tlibrary'),
          );
        });

        // It is an error of a file that is in no library.
        test(
          'and compiles one that becomes a part of what is left out',
          () async {
            _write('kseq/lib/split.dart', 'int split() => 0;\n');
            _write('kseq/lib/web.dart', """
import 'dart:js_interop';
import 'split.dart';
""");
            final List<String> states = await between([
              () => _write('kseq/lib/split.dart', "part of 'web.dart';\n"),
            ]);
            expect(states, ['$fresh 2', '$kept 1', '$fresh 3', '$kept 1']);
          },
        );

        test('starts over when a dependency has what one lacks', () async {
          _write(
            'kseq/lib/lacks.dart',
            "import 'package:kdep/kdep.dart';\nimport 'package:kdep/more.dart';\n",
          );
          final List<String> states = await between(
            [
              () {
                _write('kdep/lib/more.dart', 'int more = 0;\n');
                _compile(_digestArgs('kdep'));
              },
            ],
            deps: ['kdep'],
          );
          expect(states, ['$fresh 2', '$kept 1', '$fresh 2', '$kept 1']);
          expect(_text('kept/kseq.excluded'), isNot(contains('lacks.dart')));
        });

        test('all of them', () async {
          for (final name in ['api', 'stub', 'user', 'owner']) {
            File('${_ws.path}/kseq/lib/$name.dart').deleteSync();
          }
          final List<String> states = await compareEdits([
            () => _write('kseq/lib/late.dart', "import 'dart:ui';\n"),
            () => _write('kseq/lib/late.dart', 'int late = 0;\n'),
            () => _write('kseq/lib/late.dart', 'int late = 1;\n'),
          ]);
          expect(states, [fresh, fresh, fresh, kept]);
        });

        // Such a module is not kept.
        test('with a mixin that has native members', () async {
          _write('kseq/lib/native.dart', '''
import 'dart:ffi';

base mixin Sized {
  @Native<Int32 Function(Handle)>(symbol: 'size')
  external int size();
}
''');
          _write('kseq/lib/owner.dart', '''
import 'native.dart';

base class User with Sized {}
''');
          expect(await between([]), ['$fresh 2', 'fresh 2']);
        });

        // Of all, what fails is said as a compile from scratch says it.
        test('that fails, and its correction', () async {
          final List<String> states = await between([
            () => _write('kseq/lib/owner.dart', "int owner() => 'no';\n"),
            () => _write('kseq/lib/owner.dart', 'int owner() => 1;\n'),
          ]);
          expect(states.last, '$kept 1');
        });

        test('that imports a package it does not list', () async {
          final states = <String>[];
          states.addAll(
            await compareEdits(
              [
                body,
                () => _write(
                  'kseq/lib/owner.dart',
                  "import 'package:kdep/kdep.dart';\n",
                ),
              ],
              deps: ['kdep'],
              options: () => ['--check-imports', '--own-package', 'kseq'],
            ),
          );
          expect(states.take(2), [fresh, kept]);
        });
      });
    });

    test('keeps no module with --keep-module-min-sources=0', () async {
      final _Worker worker = await _Worker.start(
        flags: [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--alone-after-ms-for-test=600000',
        ],
      );
      expect((await worker.request(big('kept'))).exitCode, 0);
      expect(await worker.close(), 0);
      expect(bigLines(worker), [matches(' state=fresh ')]);
    });

    test('compact source digests skip unchanged kernels and catch source '
        'changes identically to fresh compile', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', keep],
      );
      expect((await worker.request(big('kept'))).exitCode, 0);
      expect((await worker.request(big('kept'))).exitCode, 0);
      _edit('kbig/lib/src/f2.dart', 'i * 2]', 'i * 2 /* edit */]\n');
      _compile(big('cold'));
      expect((await worker.request(big('kept'))).exitCode, 0);
      expect(await worker.close(), 0);
      expect(_sameTree('cold/kbig.kmod', 'kept/kbig.kmod'), isTrue);
      expect(_sameTree('cold/kbig.koutline', 'kept/kbig.koutline'), isTrue);
      expect(bigLines(worker), [
        matches(' state=module-fresh '),
        matches(RegExp(' state=module-kept .* kernels=0/')),
        matches(RegExp(' state=module-kept .* kernels=1/')),
      ]);
    });
  });

  group('a web module', () {
    /// A package of 70 libraries: two files of JavaScript.
    void writeWide() {
      for (var i = 0; i < 70; i++) {
        final name = 'f${'$i'.padLeft(2, '0')}';
        _write('wide/lib/$name.dart', '''
${i == 0 ? '' : "import 'f${'${i - 1}'.padLeft(2, '0')}.dart';\n"}
mixin Mixed$i {
  int mixed() => ${i + 1};
}

class Box$i<T> with Mixed$i {
  final List<T> _kept = [];

  void _put(T value) {
    _kept.add(value);
  }

  void fill(T value) {
    _put(value);
  }
}

String at$i(Object box) {
  return 'mark$i \${box.hashCode}';
}
''');
      }
    }

    test('lists its files, and a map beside each leads to the sources', () {
      writeWide();
      _write('user/lib/user.dart', '''
import 'dart:async';
import 'package:wide/f69.dart';

Future<String> use() async => at69(Box69<int>());
''');
      _compile(_forWeb(_moduleArgs('wide')));
      _compile(_forWeb(_moduleArgs('user', deps: ['wide'])));
      final List<({String path, Map<String, List<String>> libraries})> wide =
          _webFiles('out/wide.kmod');
      expect(
        [for (final file in wide) ...file.libraries.keys],
        [
          for (var i = 0; i < 70; i++)
            'package:wide/f${'$i'.padLeft(2, '0')}.dart',
        ],
      );
      expect(wide, hasLength(2));
      expect(wide.first.libraries['package:wide/f00.dart'], isEmpty);
      expect(wide.last.libraries['package:wide/f64.dart'], [
        'package:wide/f63.dart',
      ]);
      expect(_webFiles('out/user.kmod').single.libraries, {
        'package:user/user.dart': ['package:wide/f69.dart'],
      });
      expect(_tree('out/wide.kmod').keys.toSet(), {
        'index.json',
        for (final file in wide) ...[file.path, '${file.path}.map'],
      });
      final marks = <String, String>{};
      for (final file in wide) {
        final String text = _text('out/wide.kmod/${file.path}');
        expect(
          RegExp(
            r'^dartDevEmbedder\.defineLibrary\("([^"]+)"',
            multiLine: true,
          ).allMatches(text).map((match) => match[1]),
          file.libraries.keys,
        );
        expect(text, isNot(contains(_ws.path)));
        expect(text, endsWith('//# sourceMappingURL=${file.path}.map\n'));
        marks.addAll(_marks('out/wide.kmod', file.path));
      }
      int lineOf(String path, String text) =>
          const LineSplitter()
              .convert(_text(path))
              .indexWhere((line) => line.contains(text)) +
          1;
      expect(marks, {
        for (var i = 0; i < 70; i++)
          'mark$i':
              'package:wide/f${'$i'.padLeft(2, '0')}.dart:'
              '${lineOf('wide/lib/f${'$i'.padLeft(2, '0')}.dart', 'mark$i')}',
      });
    });

    test('has the same bytes from a fresh process, from a worker, and after '
        'an edit that is taken back; the edit changes one file', () async {
      writeWide();
      final _Worker worker = await _Worker.start(
        flags: ['--worker-timing', '--keep-module-min-sources=1'],
      );
      Future<void> warm() async {
        final ({int exitCode, String output}) result = await worker.request(
          _forWeb(_moduleArgs('wide', out: 'warm')),
          inputs: _sent(['wide']),
        );
        expect(result.exitCode, 0, reason: result.output);
      }

      _compile(_forWeb(_moduleArgs('wide')));
      await warm();
      expect(_sameTree('out/wide.kmod', 'warm/wide.kmod'), isTrue);
      final Map<String, List<int>> before = _tree('out/wide.kmod');
      for (final edit in ['f03', 'f67']) {
        final path = 'wide/lib/$edit.dart';
        final String text = _text(path);
        _edit(path, 'box.hashCode', 'box.runtimeType');
        _compile(_forWeb(_moduleArgs('wide', out: 'edited')));
        await warm();
        expect(_sameTree('edited/wide.kmod', 'warm/wide.kmod'), isTrue);
        final Map<String, List<int>> after = _tree('edited/wide.kmod');
        expect(
          [
            for (final String file in after.keys)
              if (file.endsWith('.js') &&
                  !_sameBytes(after[file]!, before[file]!))
                file,
          ],
          [if (edit == 'f03') '0.js' else '1.js'],
        );
        _write(path, text);
        await warm();
        expect(_sameTree('out/wide.kmod', 'warm/wide.kmod'), isTrue);
      }
      expect(await worker.close(), 0);
      expect('state=module-kept'.allMatches(worker.log), hasLength(4));
      expect(worker.log, contains(' libraries=1/70 '));
    });

    test(
      'leaves its outline as it was after an edit of a body, also of a mixin '
      'and one that a private covariant member is called from among them',
      () async {
        writeWide();
        final _Worker worker = await _Worker.start(
          flags: ['--keep-module-min-sources=1'],
        );
        _compile(_forWeb(_moduleArgs('wide')));
        var edits = 0;
        for (final (String from, String to, bool changes) in const [
          ('int mixed() => 4;', 'int mixed() => 40;', false),
          // Called on another receiver, the member has to check its argument.
          (
            '    _put(value);',
            '    Box3<Object?> other = this;\n    other._put(value);',
            false,
          ),
          ('    other._put(value);', '    _put(value);', false),
          ('int mixed() => 40;', 'num mixed() => 40;', true),
        ]) {
          _edit('wide/lib/f03.dart', from, to);
          final cold = 'cold${++edits}';
          _compile(_forWeb(_moduleArgs('wide', out: cold)));
          final ({int exitCode, String output}) result = await worker.request(
            _forWeb(_moduleArgs('wide', out: 'warm')),
            inputs: _sent(['wide']),
          );
          expect(result.exitCode, 0, reason: result.output);
          for (final tree in ['wide.kmod', 'wide.koutline']) {
            expect(
              _sameTree('$cold/$tree', 'warm/$tree'),
              isTrue,
              reason: '$to $tree',
            );
          }
          expect(
            _sameTree('out/wide.koutline', '$cold/wide.koutline'),
            !changes,
            reason: to,
          );
          expect(_sameTree('out/wide.kmod', '$cold/wide.kmod'), isFalse);
        }
        expect(await worker.close(), 0);
      },
    );

    test('leaves out a library the web cannot have, and says why', () {
      _write(
        'native/lib/native.dart',
        "import 'dart:ffi';\nint size = sizeOf<Int8>();\n",
      );
      _write(
        'native/lib/user.dart',
        "import 'native.dart';\nint used = size;\n",
      );
      _write('native/lib/fine.dart', 'int fine = 1;\n');
      _compile(_forWeb(_moduleArgs('native')));
      expect(_webFiles('out/native.kmod').single.libraries.keys, [
        'package:native/fine.dart',
      ]);
      final String why = _text('out/native.excluded');
      expect(why, contains('native.dart'));
      expect(why, contains('dart:ffi'));
      expect(why, contains('user.dart'));
      // For the VM it is whole.
      _compile(_moduleArgs('native', out: 'vm'));
      expect(_text('vm/native.excluded'), isNot(contains('dart:ffi')));
    });

    test('leaves out a library with an integer JavaScript does not have', () {
      _write('wideint/lib/vm.dart', 'int seed = 0x428a2f98d728ae22;\n');
      _write('wideint/lib/web.dart', 'int seed = 0x428a2f98;\n');
      _write(
        'wideint/lib/hash.dart',
        "export 'vm.dart' if (dart.library.js_interop) 'web.dart';\n",
      );
      _compile(_forWeb(_moduleArgs('wideint')));
      expect(_webFiles('out/wideint.kmod').single.libraries.keys, [
        'package:wideint/hash.dart',
        'package:wideint/web.dart',
      ]);
      final String why = _text('out/wideint.excluded');
      expect(why, contains('vm.dart'));
      expect(why, contains('represented exactly in JavaScript'));
    });

    test('takes no native assets', () {
      _write('native/lib/fine.dart', 'int fine = 1;\n');
      _write('assets.yaml', '');
      final ProcessResult result = _run(
        _forWeb(
          _moduleArgs(
            'native',
            extra: ['--no-drop', '--native-assets', 'assets.yaml'],
          ),
        ),
      );
      expect(result.exitCode, isNot(0));
      expect('${result.stderr}', contains('no native assets'));
    });
  });

  group('a worker that keeps a module once it is edited', () {
    /// [args] with the language version of each package in [versions].
    List<String> versioned(List<String> args, Map<String, String> versions) => [
      for (final arg in args)
        if (arg.split('|') case [final String name, _, ''])
          '$arg${versions[name] ?? ''}'
        else
          arg,
    ];

    /// The request for `kedit` into [out], against `out`'s `kdep`.
    /// [records] asks for what the compile read of the environment.
    List<String> request(
      String out,
      Iterable<String> files, {
      bool? flag,
      bool records = false,
    }) {
      final List<String> sorted = files.toList()..sort();
      return [
        ..._common('$out/kedit.package_config.json', ['kedit', 'kdep']),
        '--multi-root',
        EditSeries.generatedRoot,
        if (flag ?? false) '-DFLAG=true',
        '--input-kmod',
        'out/kdep.koutline',
        for (final file in sorted) ...[
          '--source',
          file.replaceFirstMapped(
            RegExp('.*(kedit|kdep)/lib/'),
            (match) => 'package:${match[1]}/',
          ),
          '--input-source',
          file,
        ],
        for (final (String option, String suffix) in [
          ('--output', 'kmod'),
          ('--output-outline', 'koutline'),
          ('--excluded-output', 'excluded'),
          ('--unused-inputs-list', 'unused'),
          ('--output-library-digests', 'klib'),
          ('--output-texts', 'texts'),
          if (records) ('--output-env-record', 'env'),
        ]) ...[option, '$out/kedit.$suffix'],
        '--name-shards',
        // The rules double it: a number that a few files change.
        '${sorted.length ~/ 3 + 1}',
        for (final file in sorted) ...['--library-digest', file],
        '--input-library-digests',
        'out/kdep.koutline',
        'out/kdep.klib',
      ];
    }

    void writeAll(Map<String, String> files) => files.forEach(_write);

    /// What the timing line of each request for `kedit` says of its state.
    List<String> states(_Worker worker) => [
      for (final String line in const LineSplitter().convert(worker.log))
        if (line.startsWith('module_compiler: timing ') &&
            line.contains('/kedit.kmod '))
          RegExp(' state=([^ ]*)').firstMatch(line)![1]!,
    ];

    test('keeps 100 to 199 sources from the second edit in a row, 200 from the '
        'first, and 99 never', () async {
      writeAll(EditSeries(1, 1).dependency());
      _compile(_digestArgs('kdep'));
      final files = <String, String>{
        for (var i = 0; i < 200; i++) 'kedit/lib/f$i.dart': 'int f$i = $i;\n',
      };
      writeAll(files);
      var edit = 0;
      Future<void> ask(_Worker worker, String out, int count) async {
        _write('kedit/lib/f0.dart', 'int f0 = ${++edit};\n');
        final ({int exitCode, String output}) result = await worker.request(
          request(out, files.keys.take(count)),
        );
        expect(result.exitCode, 0, reason: result.output);
      }

      Future<List<String>> threeEditsAt(int count) async {
        final _Worker worker = await _Worker.start(
          flags: const [
            '--worker-timing',
            '--keep-module-min-sources=0',
            '--alone-after-ms-for-test=0',
          ],
        );
        for (var i = 0; i < 3; i++) {
          await ask(worker, 'kept', count);
        }
        expect(await worker.close(), 0);
        return states(worker);
      }

      expect(await threeEditsAt(99), ['fresh', 'kept', 'kept']);
      expect(await threeEditsAt(100), ['fresh', 'module-fresh', 'module-kept']);
      expect(await threeEditsAt(199), ['fresh', 'module-fresh', 'module-kept']);
      expect(await threeEditsAt(200), [
        'module-fresh',
        'module-kept',
        'module-kept',
      ]);

      // A batch compile primes nothing; another 100-source module edited in
      // between resets the streak, while a 99-source module does not.
      final _Worker turns = await _Worker.start(
        flags: const [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--alone-after-ms-for-test=600000',
        ],
      );
      await ask(turns, 'small', 99);
      await ask(turns, 'one', 100);
      await ask(turns, 'two', 100);
      await ask(turns, 'two', 100);
      await ask(turns, 'one', 100);
      await ask(turns, 'two', 100);
      await ask(turns, 'small', 99);
      await ask(turns, 'two', 100);
      await ask(turns, 'two', 100);
      expect(await turns.close(), 0);
      expect(states(turns), [
        'fresh',
        'kept',
        'kept',
        'kept',
        'kept',
        'kept',
        'kept',
        'module-fresh',
        'module-kept',
      ]);
    });

    test('keeps it from the second request that changes only its own '
        'sources, and lets go when another input changes', () async {
      final series = EditSeries(1, 170);
      writeAll(series.dependency());
      _compile(_digestArgs('kdep'));
      final Map<String, String> files = series.sources();
      writeAll(files);
      final _Worker worker = await _Worker.start(
        flags: [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--alone-after-ms-for-test=600000',
        ],
      );
      final _Worker off = await _Worker.start(
        flags: [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--keep-edited-min-sources=0',
        ],
      );
      Future<void> step(_Worker worker, {bool flag = false}) async {
        final ({int exitCode, String output}) result = await worker.request(
          request('kept', files.keys, flag: flag),
        );
        expect(result.exitCode, 0, reason: result.output);
      }

      for (var i = 0; i < 3; i++) {
        await step(worker);
        await step(off);
      }
      // Another option, and back: each a module compiled as every other is.
      await step(worker, flag: true);
      await step(worker);
      await step(worker);
      await step(worker);
      expect(await worker.close(), 0);
      expect(await off.close(), 0);
      expect(states(worker), [
        'module-fresh',
        'module-kept',
        'module-kept',
        'fresh',
        'fresh',
        'module-fresh',
        'module-kept',
      ]);
      expect(states(off), ['fresh', 'kept', 'kept']);
    });

    test('drops the shared states first when the process grows too big, and '
        'the other kept modules when it still is', () async {
      final series = EditSeries(1, 5);
      writeAll(series.dependency());
      _compile(_digestArgs('kdep'));
      final Map<String, String> files = series.sources();
      writeAll(files);
      final _Worker worker = await _Worker.start(
        flags: [
          '--worker-timing',
          '--keep-module-min-sources=0',
          '--keep-edited-min-sources=1',
          '--evict-others-above-mb=100',
          '--kept-rss-cap-mb=0',
          '--alone-after-ms-for-test=600000',
        ],
      );
      for (final (String out, String rss) in const [
        ('one', '50'),
        ('two', '50'),
        ('one', '50'),
        ('two', '50'),
        ('one', '150'),
        ('two', '50'),
        ('one', '150'),
        ('two', '50'),
      ]) {
        final ({int exitCode, String output}) result = await worker.request([
          ...request(out, files.keys),
          '--rss-mb-for-test',
          rss,
        ]);
        expect(result.exitCode, 0, reason: result.output);
      }
      expect(await worker.close(), 0);
      expect(states(worker), [
        'module-fresh',
        'fresh',
        'module-kept',
        'module-fresh',
        'module-kept',
        'module-kept',
        'module-kept',
        'fresh',
      ]);
    });

    int setting(String name, int otherwise) =>
        int.tryParse(Platform.environment[name] ?? '') ?? otherwise;

    Future<void> compareSeries(
      int seed, {
      bool inGroups = false,
      bool shares = true,
      int inputsEvery = 0,
      bool savesLate = false,
      bool tracks = false,
      bool web = false,
      int libraries = 60,
    }) async {
      List<String> forTarget(List<String> args) => web ? _forWeb(args) : args;
      // The library `dart:` names that the target lacks.
      String source(String text) => !web
          ? text
          : text
                .replaceAll('dart:js_interop', 'dart:ffi')
                .replaceAll('dart.library.js_interop', 'dart.library.ffi');
      final random = Random(seed);
      var late = 0;
      var inLast = 0;
      final int steps = setting('RDF_EDIT_STEPS', 16);
      final series = EditSeries(
        seed,
        setting('RDF_EDIT_LIBS', libraries),
        inputsEvery: inputsEvery,
        shares: shares,
      );
      final _Worker worker = await _Worker.start(
        flags: [
          '--worker-timing',
          if (inGroups) ...[
            '--group-from-mb=0.001',
            '--group-kb=8',
            '--keep-module-min-sources=0',
            '--keep-edited-min-sources=0',
          ] else ...[
            '--keep-module-min-sources=0',
            '--keep-edited-min-sources=1',
          ],
          ...?Platform.environment['RDF_EDIT_FLAGS']?.split(' '),
        ],
      );
      // Where the outline of `kdep` is that each request for `kedit` reads: the
      // tests that do not track widget creation, and the debug application.
      final turns = {
        'out': const <String>[],
        if (tracks) 'tracked': const ['--track-widget-creation'],
      };
      var before = <String, String>{};
      var dependency = '';
      var wasNew = false;
      final done = <String>[];
      // The kinds of the edits before each request for `kedit`, or null for one
      // that nothing is compared of.
      final edits = <Set<String>?>[];
      for (var i = 0; i <= steps; i++) {
        done.add(i == 0 ? 'first' : series.step());
        final why = 'seed $seed, step $i of: ${done.join(', ')}';
        // Such a file goes first or last, with all that import it.
        if (series.shared.isNotEmpty || series.importsPart) inLast++;
        final released = series.newDependency != wasNew;
        wasNew = series.newDependency;
        if ('${series.dependency()}' != dependency) {
          dependency = '${series.dependency()}';
          // Another release comes, goes back and comes again.
          for (final bool newer in [
            wasNew,
            if (released) ...[!wasNew, wasNew],
          ]) {
            series.newDependency = newer;
            writeAll({
              for (final MapEntry(:key, :value) in series.dependency().entries)
                key: tracks
                    ? value.replaceAll(
                        RegExp('^class Shape ', multiLine: true),
                        "@pragma('track-creation-locations')\nclass Shape ",
                      )
                    : value,
            });
            final Map<String, String> versions = {
              'kdep': series.dependencyVersion,
            };
            for (final MapEntry(key: out, value: also) in turns.entries) {
              List<String> into(String out) => forTarget(
                versioned([
                  ..._digestArgs('kdep', out: out),
                  ...also,
                ], versions),
              );
              _compile(into('cold'));
              final ({int exitCode, String output}) result = await worker
                  .request(into(out));
              expect(result.exitCode, 0, reason: '$why\n${result.output}');
              for (final tree in ['kdep.kmod', 'kdep.koutline', 'kdep.klib']) {
                expect(
                  _sameTree('cold/$tree', '$out/$tree'),
                  isTrue,
                  reason: '$why: $out $tree',
                );
              }
            }
          }
        }
        final Map<String, String> versions = {
          'kdep': series.dependencyVersion,
          'kedit': series.version,
        };
        final Map<String, String> files = series.sources().map(
          (path, text) => MapEntry(path, source(text)),
        );
        for (final String gone in before.keys) {
          if (!files.containsKey(gone)) File('${_ws.path}/$gone').deleteSync();
        }
        writeAll(files);
        before = files;
        final List<String> listed = [...files.keys, ...series.shared];
        for (final MapEntry(key: turn, value: also) in turns.entries) {
          // The worker knows a module by its output.
          final kept = 'kept_$turn';
          // As Bazel does before it runs the action.
          for (final out in ['cold', kept]) {
            final directory = Directory('${_ws.path}/$out');
            if (directory.existsSync()) directory.deleteSync(recursive: true);
          }
          // As Bazel sends them with each request.
          Map<String, Uint8List> sent() =>
              _sent([...listed, '$turn/kdep.koutline', '$turn/kdep.klib']);
          // With a record the unused inputs are told of more modules.
          List<String> into(String out) => forTarget(
            versioned([
              for (final String arg in request(
                out,
                listed,
                flag: series.flag,
                records: inputsEvery > 0,
              ))
                arg.replaceFirst(RegExp('^out/'), '$turn/'),
              ...also,
            ], versions),
          );
          if (savesLate && i > 0) {
            // The worker compiles the step first with some files saved after
            // Bazel looked, which are then put back or stay as they are.
            final Map<String, Uint8List> before = sent();
            final saved = <String, Uint8List>{};
            void save(String path, List<int> bytes) {
              final file = File('${_ws.path}/$path');
              saved[path] = file.readAsBytesSync();
              file.writeAsBytesSync(bytes);
            }

            for (int k = random.nextInt(3); k >= 0; k--) {
              final String path = listed[random.nextInt(listed.length)];
              if (saved.containsKey(path)) continue;
              save(
                path,
                utf8.encode(
                  _text(path).replaceAllMapped(
                    RegExp(r'\b\d+;'),
                    (match) => '1${match[0]}',
                  ),
                ),
              );
            }
            final stays = random.nextInt(3) == 0;
            if (!stays && random.nextInt(3) == 0) {
              final String text = _text('kdep/lib/kdep.dart');
              _write(
                'kdep/lib/kdep.dart',
                text.replaceAllMapped(
                  RegExp(r'\b\d+;'),
                  (match) => '1${match[0]}',
                ),
              );
              _compile(
                versioned(_digestArgs('kdep', out: 'late'), {
                  'kdep': series.dependencyVersion,
                }),
              );
              _write('kdep/lib/kdep.dart', text);
              for (final name in ['index.json', 'outline.dill']) {
                save(
                  'out/kdep.koutline/$name',
                  _read('late/kdep.koutline/$name'),
                );
              }
            }
            edits.add(null);
            await worker.request(into(kept), inputs: before);
            Directory('${_ws.path}/$kept').deleteSync(recursive: true);
            late++;
            if (!stays) {
              saved.forEach(
                (path, bytes) =>
                    File('${_ws.path}/$path').writeAsBytesSync(bytes),
              );
            }
          }
          final ProcessResult cold = _run(into('cold'));
          final ({int exitCode, String output}) warm = await worker.request(
            into(kept),
            inputs: sent(),
          );
          edits.add({...series.kinds});
          expect(
            cold.exitCode,
            series.broken ? isNot(0) : 0,
            reason: '$why\n${cold.stderr}',
          );
          expect(warm.exitCode, cold.exitCode, reason: '$why\n${warm.output}');
          expect(
            const LineSplitter().convert(warm.output),
            const LineSplitter().convert('${cold.stdout}${cold.stderr}'),
            reason: '$why: what it says',
          );
          if (cold.exitCode != 0) {
            expect(warm.output, contains('nope'), reason: why);
            continue;
          }
          expect(
            _sameBytes(_read('$kept/kedit.texts'), _read('cold/kedit.texts')),
            isTrue,
            reason: '$why: kedit.texts',
          );
          for (final tree in ['kedit.kmod', 'kedit.koutline', 'kedit.klib']) {
            expect(
              _sameTree('cold/$tree', '$kept/$tree'),
              isTrue,
              reason: '$why: $tree',
            );
          }
          for (final file in [
            'kedit.unused',
            'kedit.excluded',
            if (inputsEvery > 0) 'kedit.env',
          ]) {
            expect(
              _text('$kept/$file'),
              _text('cold/$file'),
              reason: '$why: $file',
            );
          }
          if (also.isNotEmpty) {
            expect(
              _sameTree('kept_out/kedit.kmod', '$kept/kedit.kmod'),
              isFalse,
              reason: '$why: widget tracking changes the kernels',
            );
          }
        }
      }
      expect(await worker.close(), 0);
      final List<String> all = states(worker);
      printOnFailure('$all');
      stderr.writeln(
        'edits seed=$seed steps=$steps compared, from a kept state: '
        '${all.where((state) => state == 'module-kept').length}',
      );
      expect(all, hasLength(edits.length));
      final came = <String, int>{};
      final met = <String, int>{};
      for (final (int i, Set<String>? kinds) in edits.indexed) {
        for (final String kind in kinds ?? const {}) {
          came[kind] = (came[kind] ?? 0) + 1;
          met[kind] = (met[kind] ?? 0) + (all[i] == 'module-kept' ? 1 : 0);
        }
      }
      stderr.writeln(
        'steps from a kept state, of each kind: '
        '${[for (final String kind in came.keys.toList()..sort()) '$kind ${met[kind]}/${came[kind]}'].join(', ')}',
      );
      if (tracks) {
        for (final first in const [0, 1]) {
          expect([
            for (var i = first; i < all.length; i += 2) all[i],
          ], contains('module-kept'));
        }
      }
      if (savesLate) {
        final int seen = RegExp(r' late=\d+ ').allMatches(worker.log).length;
        stderr.writeln('saved late: $late, noticed: $seen');
        expect(seen, greaterThan(steps ~/ 8));
      }
      if (inGroups) {
        final int whole = RegExp('reason=groups:')
            .allMatches(worker.log)
            .length;
        final int started = RegExp(r' groups=(?:[2-9]|\d\d+) ')
            .allMatches(worker.log)
            .length;
        stderr.writeln('in groups: $started, then whole: $whole');
        expect(' groups='.allMatches(worker.log).length, steps + 1);
        expect(started - whole, greaterThan((steps - inLast) ~/ 2));
      } else {
        expect(all, contains('module-kept'));
      }
      if (inputsEvery > 0) {
        final int goesOn = [
          for (var i = turns.length; i < all.length; i++)
            if (all[i] == 'module-fresh' &&
                all[i - turns.length] == 'module-kept')
              i,
        ].length;
        stderr.writeln('kept over another input: $goesOn');
        expect(goesOn, greaterThan(steps ~/ 16));
      }
    }

    final int only = setting('RDF_EDIT_SEED', 0);
    for (final seed in only > 0 ? [only] : const [1, 4]) {
      test(
        'writes what a compile from scratch writes, over a random series of '
        'edits, seed $seed (RDF_EDIT_SEED, RDF_EDIT_STEPS, '
        'RDF_EDIT_LIBS)',
        () => compareSeries(seed),
      );
      test(
        'and one whose other inputs change every third time, seed $seed',
        () => compareSeries(seed, inputsEvery: 3),
      );
      test(
        'and one whose files are saved while the worker compiles, seed $seed',
        () => compareSeries(seed, inputsEvery: 3, savesLate: true),
      );
      test(
        'and one that the tests and the debug application ask for in turn, '
        'without and with widget tracking, seed $seed',
        () => compareSeries(seed, inputsEvery: 3, tracks: true, libraries: 12),
      );
    }
    for (final seed in only > 0 ? [only] : const [1, 4]) {
      test(
        'and one that compiles the package in groups each time, seed $seed',
        () => compareSeries(seed, inGroups: true, shares: false),
      );
    }
    for (final seed in only > 0 ? [only] : const [1, 4]) {
      test(
        'and one for the web, seed $seed',
        () => compareSeries(seed, web: true, inputsEvery: 3),
      );
    }
    test(
      'and one for the web that compiles the package in groups each time',
      () => compareSeries(
        only > 0 ? only : 1,
        web: true,
        inGroups: true,
        shares: false,
      ),
    );
    // Lists a part of a library of its dependency, which a library imports.
    const sharing = 571;
    for (final seed in only > 0 ? [only] : const [sharing]) {
      test(
        'and one in groups that shares files with its dependency, seed $seed',
        () => compareSeries(seed, inGroups: true),
      );
    }
    test(
      'and seed $sharing lists the part of a dependency, and imports it',
      () {
        final series = EditSeries(sharing, 60);
        final reached = <String>{};
        for (var i = 0; i < 16; i++) {
          series.step();
          if (series.broken) continue;
          if (series.sharesPart) reached.add('listed');
          if (series.importsPart) reached.add('imported');
          if (series.sharesPart && series.importsPart) reached.add('both');
        }
        expect(reached, {'listed', 'imported', 'both'});
      },
    );
  });

  group('a module of many kernels', () {
    test(
      'rejects a --bundle-kernels that is not positive, naming the flag',
      () {
        for (final value in ['0', '-1']) {
          final ProcessResult result = Process.runSync(_dartaotruntime, [
            _tool,
            '--bundle-kernels=$value',
          ], workingDirectory: _ws.path);
          expect(result.exitCode, isNot(0), reason: value);
          expect(
            '${result.stderr}',
            contains('--bundle-kernels must be a positive number'),
          );
        }
      },
    );

    test(
      'rejects a --bundle-min-kernels that is negative, naming the flag',
      () {
        final ProcessResult result = Process.runSync(_dartaotruntime, [
          _tool,
          '--bundle-min-kernels=-1',
        ], workingDirectory: _ws.path);
        expect(result.exitCode, isNot(0));
        expect(
          '${result.stderr}',
          contains('--bundle-min-kernels must be 0 or more'),
        );
      },
    );

    test('bundles modules of two or more components by default, and keeps '
        'a single-component module as one .dill', () {
      _compile(_moduleArgs('leaf'));
      _compile(_moduleArgs('mid', deps: ['leaf']));
      final leafIndex =
          jsonDecode(_text('out/leaf.kmod/index.json')) as Map<String, dynamic>;
      final midIndex =
          jsonDecode(_text('out/mid.kmod/index.json')) as Map<String, dynamic>;
      expect(leafIndex['version'], 2);
      expect((leafIndex['sccs'] as List).length, greaterThanOrEqualTo(2));
      expect(_dills('out/leaf.kmod'), isEmpty);
      expect(_tree('out/leaf.kmod').keys, contains('k0.bin'));

      expect(midIndex['version'], 1);
      expect((midIndex['sccs'] as List).length, 1);
      expect(_dills('out/mid.kmod'), ['0.dill']);

      _compile([
        ..._moduleArgs(
          'mid',
          deps: ['leaf'],
          out: 'one',
          inputs: {'leaf': 'out/leaf.koutline'},
        ),
        '--bundle-min-kernels=1',
      ]);
      final oneIndex =
          jsonDecode(_text('one/mid.kmod/index.json')) as Map<String, dynamic>;
      expect(oneIndex['version'], 2);
      expect(_dills('one/mid.kmod'), isEmpty);
      expect(_kernelsOf('one/mid.kmod'), _kernelsOf('out/mid.kmod'));
    });

    test('is written in bundles of consecutive kernels, with the same bytes '
        'as one file per kernel', () {
      _compile([..._moduleArgs('leaf'), '--bundle-min-kernels=0']);
      _compile([..._moduleArgs('leaf', out: 'bundled'), '--bundle-kernels=2']);
      final index = jsonDecode(
        _text('bundled/leaf.kmod/index.json'),
      ) as Map<String, dynamic>;
      final List<Map<String, dynamic>> sccs = (index['sccs'] as List)
          .cast<Map<String, dynamic>>();
      expect(index['version'], 2);
      expect(sccs.length, greaterThan(2));
      expect(
        sccs.map((scc) => scc['bundle']).toSet().length,
        lessThan(sccs.length),
      );
      expect(_dills('bundled/leaf.kmod'), isEmpty);
      expect(_kernelsOf('bundled/leaf.kmod'), _kernelsOf('out/leaf.kmod'));
      // The index says the same of every kernel but where it is.
      final plain =
          jsonDecode(_text('out/leaf.kmod/index.json')) as Map<String, dynamic>;
      for (final (int i, Map<String, dynamic> scc) in sccs.indexed) {
        final Map<String, dynamic> was = ((plain['sccs'] as List)[i] as Map)
            .cast<String, dynamic>();
        for (final key in ['dill', 'defines', 'imports']) {
          expect(scc[key], was[key]);
        }
      }
      expect(_sameTree('out/leaf.koutline', 'bundled/leaf.koutline'), isTrue);
    });

    test('keeps one file per kernel below the threshold, and with 0', () {
      _compile([..._moduleArgs('leaf'), '--bundle-min-kernels=0']);
      for (final flag in [
        '--bundle-min-kernels=512',
        '--bundle-min-kernels=1000',
      ]) {
        _compile([..._moduleArgs('leaf', out: 'flag'), flag]);
        expect(_dills('flag/leaf.kmod'), _dills('out/leaf.kmod'));
        expect(_sameTree('out/leaf.kmod', 'flag/leaf.kmod'), isTrue);
      }
    });

    test('removes stale .dill and bundle files across warm worker rebuilds', () async {
      final _Worker worker = await _Worker.start(flags: ['--bundle-kernels=2']);
      Future<void> run(_Worker w, List<String> args) async {
        final ({int exitCode, String output}) result = await w.request(args);
        expect(result.exitCode, 0, reason: result.output);
      }

      // Start with 3 components (bundled -> k0.bin, k1.bin).
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {
        'index.json',
        'k0.bin',
        'k1.bin',
      });

      // Shrink to 1 component in the same output directory (unbundled -> 0.dill).
      File('${_ws.path}/leaf/lib/mixins.dart').deleteSync();
      File('${_ws.path}/leaf/lib/src/shapes.dart').deleteSync();
      _write('leaf/lib/leaf.dart', 'String greet(String name) => name;\n');
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {'index.json', '0.dill'});
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        1,
      );

      // Grow back to 2 components in the same output directory (bundled -> k0.bin).
      _write('leaf/lib/src/shapes.dart', _shapes);
      _write('leaf/lib/leaf.dart', "export 'src/shapes.dart';\n");
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {'index.json', 'k0.bin'});
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        2,
      );
      expect(await worker.close(), 0);

      // Switch threshold to 512 in the same output directory (0.dill, 1.dill).
      final _Worker unbundled = await _Worker.start(
        flags: ['--bundle-min-kernels=512'],
      );
      await run(unbundled, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {
        'index.json',
        '0.dill',
        '1.dill',
      });
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        1,
      );
      expect(await unbundled.close(), 0);
    });

    test('cleans up stale outputs when a warm worker grows from 1 component to bundled >=2 and back', () async {
      final _Worker worker = await _Worker.start(flags: ['--bundle-kernels=2']);
      Future<void> run(_Worker w, List<String> args) async {
        final ({int exitCode, String output}) result = await w.request(args);
        expect(result.exitCode, 0, reason: result.output);
      }

      // Start with 1 component (unbundled -> 0.dill, version 1).
      File('${_ws.path}/leaf/lib/mixins.dart').deleteSync();
      File('${_ws.path}/leaf/lib/src/shapes.dart').deleteSync();
      _write('leaf/lib/leaf.dart', 'String greet(String name) => name;\n');
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {'index.json', '0.dill'});
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        1,
      );
      final List<List<int>> oneKernel = _kernelsOf('out/leaf.kmod');
      expect(oneKernel, hasLength(1));

      // Grow to 3 independent components (bundled -> k0.bin, k1.bin, version 2),
      // removing stale 0.dill.
      _write('leaf/lib/src/shapes.dart', _shapes);
      _write('leaf/lib/mixins.dart', _mixins);
      _write('leaf/lib/leaf.dart', _leaf);
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {
        'index.json',
        'k0.bin',
        'k1.bin',
      });
      expect(_dills('out/leaf.kmod'), isEmpty);
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        2,
      );
      expect(_kernelsOf('out/leaf.kmod'), hasLength(3));

      // Shrink back to 1 component (unbundled -> 0.dill, version 1),
      // removing stale k0.bin and k1.bin.
      File('${_ws.path}/leaf/lib/mixins.dart').deleteSync();
      File('${_ws.path}/leaf/lib/src/shapes.dart').deleteSync();
      _write('leaf/lib/leaf.dart', 'String greet(String name) => name;\n');
      await run(worker, _moduleArgs('leaf'));
      expect(_tree('out/leaf.kmod').keys.toSet(), {'index.json', '0.dill'});
      expect(
        (jsonDecode(_text('out/leaf.kmod/index.json'))
            as Map<String, dynamic>)['version'],
        1,
      );
      expect(_kernelsOf('out/leaf.kmod'), oneKernel);
      expect(await worker.close(), 0);
    });
  });

  group('a library the target cannot compile', () {
    setUp(() {
      _write('leaf/lib/web.dart', '''
import 'dart:html';

String location() => window.location.href;
''');
      _write('leaf/lib/uses_web.dart', '''
import 'web.dart';

String where() => location();
''');
      _write('mid/lib/mid_web.dart', '''
import 'package:leaf/uses_web.dart';

String midWhere() => where();
''');
    });

    // What is kept brings back what was left out, in each pass again.
    const limit = Timeout(Duration(minutes: 2));
    for (final (String name, Map<String, String> files) in const [
      (
        'fails when it and a library that compiles name each other as parts',
        {
          'a': "part 'b.dart';\n\nint a() => 1;\n",
          'b': "import 'dart:js_interop';\npart 'a.dart';\n",
        },
      ),
      (
        'fails when a library that compiles names it as a part',
        {
          'a': "import 'dart:js_interop';\npart 'c.dart';\n",
          'b': "import 'dart:js_interop';\nimport 'a.dart';\n\nint f() => 1;\n",
          'c': "part 'b.dart';\n",
        },
      ),
    ]) {
      test(name, () async {
        files.forEach((file, text) => _write('ring/lib/$file.dart', text));
        Directory('${_ws.path}/out').createSync();
        final Process process = await Process.start(_dartaotruntime, [
          _tool,
          ..._moduleArgs('ring'),
        ], workingDirectory: _ws.path);
        addTearDown(() => process.kill(ProcessSignal.sigkill));
        final Future<String> stderr = process.stderr
            .transform(utf8.decoder)
            .join();
        expect(await process.exitCode, 1);
        expect(await stderr, contains('as a part, because it has no'));
        expect(await stderr, contains('cannot be compiled for the target'));
      }, timeout: limit);
    }

    // `n` lists `x` as its part. The files are read in the order of their names.
    for (final (String n, String x) in const [('a', 'b'), ('b', 'a')]) {
      for (final (String what, String text, String reason) in const [
        (
          'imports what the target lacks',
          "import 'dart:js_interop';\n\nint x() => 1;\n",
          "Dart library 'dart:js_interop' is not available",
        ),
        (
          'imports a library that does',
          "import 'web.dart';\n",
          'imports package:named/web.dart, which is left out',
        ),
        (
          'imports a file that is not there',
          "import 'absent.dart';\n",
          'named/lib/absent.dart, which is not an input',
        ),
      ]) {
        test('fails when a library that compiles, $n.dart, lists it as its '
            'part, $x.dart, which $what', () {
          _write('named/lib/$n.dart', "part '$x.dart';\n\nint n() => 1;\n");
          _write('named/lib/$x.dart', text);
          _write('named/lib/web.dart', "import 'dart:js_interop';\n");
          _write('named/lib/w.dart', 'int w() => 1;\n');
          final ProcessResult result = _run(_moduleArgs('named'));
          final stderr = '${result.stderr}';
          expect(result.exitCode, 1, reason: stderr);
          expect(stderr, contains("named/lib/$n.dart:1:6: Error: Can't use "));
          expect(
            stderr,
            contains(
              "named/lib/$x.dart' as a part, because it has no 'part of' "
              'declaration.',
            ),
          );
          final String why = stderr
              .split('\n')
              .singleWhere((l) => l.contains('cannot be compiled'));
          expect(why, contains('named/lib/$x.dart cannot be compiled for '));
          expect(why, contains(reason));
        });
      }

      test('is left out with $n.dart of another repository, which lists it as '
          'its part, $x.dart', () {
        for (final dir in ['hub', 'external/hub']) {
          _write('$dir/lib/$n.dart', "part '$x.dart';\n\nint n() => 1;\n");
          _write('$dir/lib/$x.dart', "import 'dart:js_interop';\n");
          _write(
            '$dir/lib/uses.dart',
            "import '$n.dart';\n\nint u() => n();\n",
          );
          _write('$dir/lib/w.dart', 'int w() => 1;\n');
        }
        // The same files, once of the repository itself and once of another.
        expect(_run(_moduleArgs('hub')).exitCode, 1);
        String moved(String arg) {
          if (arg == 'hub|hub|') return 'hub|external/hub|';
          return arg.startsWith('hub/lib/') ? 'external/$arg' : arg;
        }

        List<String> external(List<String> args) => args.map(moved).toList();
        _compile(external(_moduleArgs('hub')));
        final String excluded = _text('out/hub.excluded');
        expect(
          excluded,
          allOf(
            contains(
              'package:hub/$n.dart\tlists package:hub/$x.dart as its part, '
              'which is left out\n',
            ),
            contains('package:hub/$x.dart\tcompile error: '),
            contains('package:hub/uses.dart\timports package:hub/$n.dart, '),
            isNot(contains('w.dart')),
          ),
        );
        // A program that imports none of these builds, and one that does fails.
        _write(
          'app/good.dart',
          "import 'package:hub/w.dart';\nvoid main() => w();\n",
        );
        _compile(external(_entryArgs('app/good.dart', deps: ['hub'])));
        _write(
          'app/bad.dart',
          "import 'package:hub/$n.dart';\nvoid main() => n();\n",
        );
        final ProcessResult bad = _run(
          external(_entryArgs('app/bad.dart', deps: ['hub'])),
        );
        expect(bad.exitCode, 1);
        expect('${bad.stderr}', contains('as its part, which is left out'));
      });

      test('that only a web branch reaches is left out, $x.dart, and with it '
          '$n.dart, which is web-only and lists it as its part', () {
        _write('named/lib/api.dart', '''
export 'stub.dart' if (dart.library.js_interop) '$n.dart';
import 'stub.dart' if (dart.library.js_interop) '$x.dart';
''');
        _write('named/lib/stub.dart', 'int stub() => 1;\n');
        _write(
          'named/lib/$n.dart',
          "import 'dart:js_interop';\npart '$x.dart';\n",
        );
        _write('named/lib/$x.dart', "import 'dart:js_interop';\n");
        _compile(_moduleArgs('named'));
        final String excluded = _text('out/named.excluded');
        expect(excluded, contains('package:named/$n.dart\t'));
        expect(excluded, contains('package:named/$x.dart\t'));
        expect(excluded, isNot(contains('api.dart')));
      });

      test('is left out for its own reason when one that is left out too, '
          '$n.dart, lists it as its part, $x.dart', () {
        _write('named/lib/$n.dart', "import 'dart:html';\npart '$x.dart';\n");
        _write('named/lib/$x.dart', "import 'dart:js_interop';\n");
        _write('named/lib/w.dart', 'int w() => 1;\n');
        _compile(_digestArgs('named'));
        final Map<String, List<String>> lines = {
          for (final name in [n, x])
            name: [
              for (final String line in _text('out/named.excluded').split('\n'))
                if (line.startsWith('package:named/$name.dart\t')) line,
            ],
        };
        final index = jsonDecode(
          _text('out/named.koutline/index.json'),
        ) as Map<String, dynamic>;
        final reasons = index['reasons'] as Map<String, dynamic>;
        for (final (String name, String lacks) in [
          (n, "'dart:html'"),
          (x, "'dart:js_interop'"),
        ]) {
          expect(lines[name]!.single, contains(lacks));
          expect(reasons['named/lib/$name.dart'], contains(lacks));
          expect(_text('out/named.klib/named/lib/$name.dart'), contains(lacks));
        }
      });
    }

    test('is left out with its importers, and the rest is as if it were '
        'never listed', () {
      _compile(_moduleArgs('leaf'));
      final String sidecar = _text('out/leaf.excluded');
      expect(sidecar, contains('package:leaf/web.dart\tcompile error:'));
      expect(sidecar, contains("'dart:html' is not available"));
      expect(
        sidecar,
        contains('package:leaf/uses_web.dart\timports package:leaf/web.dart'),
      );
      final index =
          jsonDecode(_text('out/leaf.kmod/index.json')) as Map<String, dynamic>;
      final List<String> defined = [
        for (final Map<String, dynamic> scc
            in (index['sccs'] as List).cast<Map<String, dynamic>>())
          ...(scc['defines'] as List).cast<String>(),
      ];
      expect(defined, isNot(contains('leaf/lib/web.dart')));
      expect(defined, isNot(contains('leaf/lib/uses_web.dart')));
      expect(defined, contains('leaf/lib/leaf.dart'));

      // Without the two files, the same module.
      File('${_ws.path}/leaf/lib/web.dart').deleteSync();
      File('${_ws.path}/leaf/lib/uses_web.dart').deleteSync();
      _compile(_moduleArgs('leaf', out: 'clean'));
      expect(_sameTree('clean/leaf.kmod', 'out/leaf.kmod'), isTrue);
      expect(
        _read('clean/leaf.koutline/outline.dill'),
        _read('out/leaf.koutline/outline.dill'),
      );
    });

    test('leaves out a dependant library that imports it', () {
      _compile(_moduleArgs('leaf'));
      _compile(_moduleArgs('mid', deps: ['leaf']));
      expect(
        _text('out/mid.excluded'),
        contains(
          'package:mid/mid_web.dart\timports package:leaf/uses_web.dart',
        ),
      );
    });

    test("fails an entry that reaches it, with the front end's own error "
        'and the reason its module gave', () {
      _compile(_moduleArgs('leaf'));
      _write('app/main.dart', '''
import 'package:leaf/uses_web.dart';

void main() => print(where());
''');
      final ProcessResult result = _run(
        _entryArgs('app/main.dart', deps: ['leaf']),
      );
      expect(result.exitCode, 1);
      expect(result.stderr, contains("'dart:html' is not available"));
      expect(
        result.stderr,
        contains(
          'leaf/lib/web.dart is not in the module of out/leaf.koutline, which '
          'left it out: compile error:',
        ),
      );
    });

    test('names the reason in the outline, for the modules that import it', () {
      _compile(_moduleArgs('leaf'));
      final index = jsonDecode(
        _text('out/leaf.koutline/index.json'),
      ) as Map<String, dynamic>;
      expect(index['excluded'], [
        'leaf/lib/uses_web.dart',
        'leaf/lib/web.dart',
      ]);
      final reasons = index['reasons'] as Map<String, dynamic>;
      expect(reasons['leaf/lib/web.dart'], contains("'dart:html'"));
      _compile(_moduleArgs('mid', deps: ['leaf']));
      expect(
        _text('out/mid.excluded'),
        contains(
          'package:mid/mid_web.dart\timports package:leaf/uses_web.dart, '
          'which its module left out (imports package:leaf/web.dart',
        ),
      );
    });

    test('fails the module on an error of a library it would keep, naming '
        'that error alone', () {
      _write('leaf/lib/broken.dart', 'int broken( => 1;\n');
      _write('leaf/lib/uses_broken.dart', '''
import 'broken.dart';

int twice() => broken() * 2;
''');
      final ProcessResult result = _run(_moduleArgs('leaf'));
      expect(result.exitCode, 1);
      final stderr = result.stderr as String;
      expect(stderr, contains('leaf/lib/broken.dart:1:'));
      expect(stderr, contains('Error:'));
      // The library the target cannot compile is still only left out.
      expect(stderr, isNot(contains("'dart:html'")));
    });

    test('fails a dependency with a syntax error in its own module, not in '
        'the modules that import it', () {
      _write('leaf/lib/leaf.dart', '$_leaf\nint broken( => 1;\n');
      final ProcessResult result = _run(_moduleArgs('leaf'));
      expect(result.exitCode, 1);
      expect(result.stderr, contains('leaf/lib/leaf.dart:'));
      expect(Directory('${_ws.path}/out/leaf.koutline').existsSync(), isFalse);
    });
  });

  test('an entry with an error fails, and names it', () {
    _compile(_moduleArgs('leaf'));
    _write('app/main.dart', "int main() => 'not an int';\n");
    final ProcessResult result = _run(
      _entryArgs('app/main.dart', deps: ['leaf']),
    );
    expect(result.exitCode, 1);
    expect(result.stderr, contains("can't be returned"));
  });

  // The front end throws once it has said so, when the part is a source too.
  group('a part that does not belong to the library that lists it', () {
    for (final (String what, Map<String, String> files, String at, String error)
        in const [
          (
            'as it names another library',
            {
              'v': "part 'x.dart';\n\nint v() => 1;\n",
              'w': 'int w() => 1;\n',
              'x': "part of 'w.dart';\n\nint x() => 1;\n",
            },
            'v.dart:1:6',
            "but its 'part of' declaration says 'package:halves/w.dart'.",
          ),
          (
            'as it gives another name',
            {
              'v': "library v;\n\npart 'x.dart';\n",
              'w': 'library w;\n',
              'x': 'part of w;\n',
            },
            'v.dart:3:6',
            "as part of 'v' but its 'part of' declaration says 'w'.",
          ),
          (
            'as it gives a name and the library has none',
            {'v': "part 'x.dart';\n", 'w': 'library w;\n', 'x': 'part of w;\n'},
            'v.dart:1:6',
            "but its 'part of' declaration says 'w'.",
          ),
          (
            'but to a part of it',
            {
              'v': "part 'x.dart';\n",
              'x': "part of 'v.dart';\npart 'y.dart';\n",
              'y': "part of 'x.dart';\n",
            },
            'x.dart:2:6',
            "A file that's a part of a library can't have parts itself.",
          ),
        ]) {
      void writeFiles() =>
          files.forEach((name, text) => _write('halves/lib/$name.dart', text));
      void expectError(int exitCode, String output) {
        expect(exitCode, 1, reason: output);
        expect(output, contains('halves/lib/$at: Error: '));
        expect(output, contains(error));
        expect('Error: '.allMatches(output), hasLength(1), reason: output);
        expect(output, isNot(contains('Crash')));
        expect(output, isNot(contains('Please report it')));
      }

      test('$what, fails with the file and the line', () {
        writeFiles();
        final ProcessResult result = _run(_moduleArgs('halves'));
        expectError(result.exitCode, '${result.stderr}');
      });

      for (final flags in const [
        ['--keep-module-min-sources=0', '--keep-edited-min-sources=0'],
        ['--keep-module-min-sources=1'],
        [
          '--keep-module-min-sources=0',
          '--group-from-mb=0.000001',
          '--group-kb=0',
        ],
      ]) {
        test('$what, fails in a worker with ${flags.join(' ')}, which compiles '
            'the package once it is right', () async {
          final _Worker worker = await _Worker.start(flags: flags);
          Future<({int exitCode, String output})> build() =>
              worker.request(_moduleArgs('halves', out: 'kept'));
          void right() {
            for (final String name in files.keys) {
              _write('halves/lib/$name.dart', 'int $name() => 2;\n');
            }
          }

          for (var i = 0; i < 2; i++) {
            right();
            final ({int exitCode, String output}) before = await build();
            expect(before.exitCode, 0, reason: before.output);
            writeFiles();
            final ({int exitCode, String output}) wrong = await build();
            expectError(wrong.exitCode, wrong.output);
          }
          right();
          final ({int exitCode, String output}) after = await build();
          expect(after.exitCode, 0, reason: after.output);
          _compile(_moduleArgs('halves', out: 'cold'));
          expect(_sameTree('cold/halves.kmod', 'kept/halves.kmod'), isTrue);
          expect(await worker.close(), 0);
          expect(worker.log, isNot(contains('Please report it')));
        });
      }
    }
  });

  group('an import of a file the request does not declare', () {
    test('leaves the library out of a library module, naming the import, '
        'and fails an entry that reaches it', () {
      _write('leaf/lib/lost.dart', '''
import 'gone.dart';

String lost() => gone();
''');
      _compile(_moduleArgs('leaf'));
      expect(
        _text('out/leaf.excluded'),
        contains(
          "package:leaf/lost.dart\timport 'gone.dart' names "
          'leaf/lib/gone.dart, which is not an input of this compile.',
        ),
      );
      _write('app/main.dart', '''
import 'package:leaf/lost.dart';

void main() => print(lost());
''');
      final ProcessResult result = _run(
        _entryArgs('app/main.dart', deps: ['leaf']),
      );
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        allOf(
          contains(
            "cannot compile package:leaf/lost.dart: import 'gone.dart' names "
            'leaf/lib/gone.dart, which is not an input of this compile.',
          ),
          contains(
            'The module of out/leaf.koutline left it out; this program '
            'reaches it.',
          ),
        ),
      );
    });

    test('fails an entry once per missing file, however many libraries '
        'reach it', () {
      for (final name in ['lost', 'also_lost']) {
        _write('leaf/lib/$name.dart', '''
import 'gone.dart';

String $name() => gone();
''');
      }
      _compile(_moduleArgs('leaf'));
      _write('app/main.dart', '''
import 'package:leaf/also_lost.dart';
import 'package:leaf/lost.dart';

void main() => print(lost() + also_lost());
''');
      final ProcessResult result = _run(
        _entryArgs('app/main.dart', deps: ['leaf']),
      );
      expect(result.exitCode, 1);
      final stderr = result.stderr as String;
      expect(
        stderr,
        contains(
          "cannot compile package:leaf/also_lost.dart: import 'gone.dart' "
          'names leaf/lib/gone.dart, which is not an input of this compile.',
        ),
      );
      expect(
        stderr,
        contains('1 more library reaches leaf/lib/gone.dart the same way.'),
      );
      expect(stderr, isNot(contains('cannot compile package:leaf/lost.dart')));
      expect(
        stderr,
        contains('a directory with a BUILD file of its own is a package'),
      );
    });

    test("leaves out a library naming a file a dependency's package does "
        'not have', () {
      _compile(_moduleArgs('leaf'));
      _write('mid/lib/mid.dart', '''
import 'package:leaf/absent.dart';

String announce(String name) => name;
''');
      _compile(_moduleArgs('mid', deps: ['leaf']));
      expect(
        _text('out/mid.excluded'),
        contains(
          "package:mid/mid.dart\timport 'package:leaf/absent.dart' names "
          'leaf/lib/absent.dart, which is not an input of this compile.',
        ),
      );
    });

    test('fails an entry whose own source imports it, naming the source and '
        'the import', () {
      _compile(_moduleArgs('leaf'));
      _write('app/main.dart', '''
import 'package:leaf/absent.dart';

void main() {}
''');
      final ProcessResult result = _run(
        _entryArgs('app/main.dart', deps: ['leaf']),
      );
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'cannot compile org-dartlang-root:///app/main.dart: import '
          "'package:leaf/absent.dart' names leaf/lib/absent.dart, which is "
          'not an input of this compile.',
        ),
      );
    });

    test('fails the module when its package is not in the package config, '
        "with the front end's own error", () {
      _write('leaf/lib/stray.dart', '''
import 'package:nowhere/nowhere.dart';

String stray() => nowhere();
''');
      final ProcessResult result = _run(_moduleArgs('leaf'));
      expect(result.exitCode, 1);
      expect(result.stderr, contains("Couldn't resolve the package 'nowhere'"));
    });
  });

  group("an import that reaches a dependency's source by another URI", () {
    test('is refused in a library, naming the URI to use', () {
      _compile(_moduleArgs('leaf'));
      _write('mid/lib/mid.dart', '''
import 'org-dartlang-root:///leaf/lib/leaf.dart';

String announce(String name) => greet(name);
''');
      final ProcessResult result = _run(_moduleArgs('mid', deps: ['leaf']));
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'cannot compile package:mid/mid.dart: import '
          "'org-dartlang-root:///leaf/lib/leaf.dart' reaches a source its "
          "dependencies define under 'package:leaf/leaf.dart'; import that "
          'instead.',
        ),
      );
    });

    test('is refused in an entry, naming the URI as written', () {
      _compile(_moduleArgs('leaf'));
      _write('app/main.dart', '''
import '../leaf/lib/leaf.dart';

void main() => print(greet('entry'));
''');
      final ProcessResult result = _run(
        _entryArgs('app/main.dart', deps: ['leaf']),
      );
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'cannot compile org-dartlang-root:///app/main.dart: import '
          "'../leaf/lib/leaf.dart' reaches a source its dependencies define "
          "under 'package:leaf/leaf.dart'; import that instead.",
        ),
      );
    });
  });

  test('a define keeps its commas, from the request and from a file', () {
    _write('leaf/lib/leaf.dart', '''
const String fromRequest = String.fromEnvironment('greeting');
const String fromFile = String.fromEnvironment('farewell');
const String overridden = String.fromEnvironment('both');
''');
    _write('app/main.dart', r'''
import 'package:leaf/leaf.dart';

void main() => print('$fromRequest|$fromFile|$overridden');
''');
    _write('defines.txt', '-Dfarewell=bye, now\n-Dboth=file\n');
    const defines = [
      '--define-file',
      'defines.txt',
      '-Dgreeting=a,b=c, d',
      '-Dboth=request',
    ];
    _compile(_moduleArgs('leaf', extra: defines));
    _compile(_entryArgs('app/main.dart', deps: ['leaf'], extra: defines));
    final ProcessResult result = _runLinked('out/entry.kmod', [
      'out/leaf.kmod',
    ]);
    expect(_lines(result), 'a,b=c, d|bye, now|request\n');
  });

  test('a module that imports a package it does not depend on directly is '
      'refused under the layering check', () {
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    final ProcessResult result = _run(
      _moduleArgs(
        'top',
        deps: ['leaf', 'mid'],
        extra: [
          '--check-imports',
          '--target-label',
          '//top',
          '--own-package',
          'top',
          '--direct-package',
          'leaf',
        ],
      ),
    );
    expect(result.exitCode, 1);
    expect(
      result.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top",
      ),
    );
  });

  test('a closed outline names the missing dependency of an import no direct '
      'dependency provides', () {
    _compile(_moduleArgs('leaf', extra: ['--write-closure']));
    _compile(_moduleArgs('mid', deps: ['leaf'], extra: ['--write-closure']));
    // `top` imports `mid` but declares `leaf` only: under closed outlines a
    // transitive outline is no longer an input, so `mid` does not resolve.
    final List<String> args = _moduleArgs(
      'top',
      deps: ['leaf', 'mid'],
      extra: [
        '--write-closure',
        '--check-imports',
        '--target-label',
        '//top',
        '--own-package',
        'top',
        '--direct-package',
        'leaf',
      ],
    );
    // The package config lists `mid`, as Bazel's does for the whole closure,
    // but no outline of it is an input.
    final int at = args.indexOf('out/mid.koutline');
    args.removeRange(at - 1, at + 1);
    final ProcessResult result = _run(args);
    expect(result.exitCode, 1);
    expect(
      result.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top, only of something it "
        "depends on. Add the target that provides package 'mid' to //top's "
        'deps.',
      ),
    );
  });

  test('an undeclared transitive package omitted from --record emits a clear layering diagnostic', () {
    _compile(_moduleArgs('leaf', extra: ['--write-closure']));
    _compile(_moduleArgs('mid', deps: ['leaf'], extra: ['--write-closure']));

    List<String> directOnlyArgs() {
      final List<String> args = _moduleArgs(
        'top',
        deps: ['leaf'],
        extra: [
          '--write-closure',
          '--check-imports',
          '--target-label',
          '//top',
          '--own-package',
          'top',
          '--direct-package',
          'leaf',
        ],
      );
      // `direct_package_records(deps)` omits transitive package `mid` from
      // `--record` as well as from `--input-kmod`.
      expect(args, isNot(contains('mid|mid|')));
      return args;
    }

    final ProcessResult importResult = _run(directOnlyArgs());
    expect(importResult.exitCode, 1);
    expect(
      importResult.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top, only of something it "
        "depends on. Add the target that provides package 'mid' to //top's "
        'deps.',
      ),
    );
    expect(importResult.stderr, isNot(contains('Not found')));

    _write('top/lib/top.dart', "export 'package:mid/mid.dart';\n");
    final ProcessResult exportResult = _run(directOnlyArgs());
    expect(exportResult.exitCode, 1);
    expect(
      exportResult.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top",
      ),
    );
    expect(exportResult.stderr, isNot(contains('Not found')));

    _write(
      'top/lib/top.dart',
      "import 'package:leaf/leaf.dart'\n"
          "    if (dart.library.html) 'package:mid/mid.dart';\n"
          "String headline() => greet('top');\n",
    );
    final ProcessResult condResult = _run(directOnlyArgs());
    expect(condResult.exitCode, 1);
    expect(
      condResult.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top",
      ),
    );
    expect(condResult.stderr, isNot(contains('Not found')));
  });

  test('the layering check reads the branch of a conditional import the '
      'target does not take', () {
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:mid/mid.dart';

String headline() => greet('top');
''');
    final ProcessResult result = _run(
      _moduleArgs(
        'top',
        deps: ['leaf', 'mid'],
        extra: [
          '--check-imports',
          '--target-label',
          '//top',
          '--own-package',
          'top',
          '--direct-package',
          'leaf',
        ],
      ),
    );
    expect(result.exitCode, 1);
    expect(
      result.stderr,
      contains(
        "//top: top/lib/top.dart imports 'package:mid/mid.dart', but package "
        "'mid' is not a direct dependency of //top",
      ),
    );
    // With `mid` a direct dependency, the module compiles.
    _compile(
      _moduleArgs(
        'top',
        deps: ['leaf', 'mid'],
        out: 'allowed',
        inputs: {'leaf': 'out/leaf.koutline', 'mid': 'out/mid.koutline'},
        extra: [
          '--check-imports',
          '--target-label',
          '//top',
          '--own-package',
          'top',
          '--direct-package',
          'leaf',
          '--direct-package',
          'mid',
        ],
      ),
    );
  });

  test('a module whose own source imports a refused dart: library is '
      'refused under the layering check', () {
    _write('leaf/lib/reflect.dart', "import 'dart:mirrors';\n");
    final ProcessResult result = _run(
      _moduleArgs(
        'leaf',
        extra: [
          '--check-imports',
          '--target-label',
          '//leaf',
          '--own-package',
          'leaf',
          '--refused-library',
          'dart:mirrors',
        ],
      ),
    );
    expect(result.exitCode, 1);
    expect(
      result.stderr,
      contains(
        "//leaf: leaf/lib/reflect.dart imports 'dart:mirrors', which "
        '//dart:refused_dart_libraries refuses.',
      ),
    );
    // Without the setting the module compiles.
    _compile(
      _moduleArgs('leaf', extra: ['--check-imports', '--own-package', 'leaf']),
    );
  });

  test('a source directory compiles every file under it, named by its '
      'path under the URI prefix', () {
    final List<String> args = _moduleArgs('leaf');
    final request = <String>[
      for (var i = 0; i < args.length; i++)
        if (args[i] == '--source' || args[i] == '--input-source')
          ...[]
        else if (i > 0 &&
            (args[i - 1] == '--source' || args[i - 1] == '--input-source'))
          ...[]
        else
          args[i],
      '--source-dir',
      'package:leaf/',
      'leaf/lib',
    ];
    _compile(request);
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
    _compile(_entryArgs('app/main.dart', deps: ['leaf', 'mid', 'top']));
    final ProcessResult result = _runLinked('out/entry.kmod', [
      'out/leaf.kmod',
      'out/mid.kmod',
      'out/top.kmod',
    ]);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(
      const LineSplitter().convert(result.stdout as String).first,
      'HELLO TOP! 8 0 1',
    );
  });

  test('an entry embeds its native-assets mapping, which the linked program '
      'resolves an @Native function by', () {
    _write('app/main.dart', '''
import 'dart:ffi';

@Native<Int32 Function()>(symbol: '${Platform.isWindows ? '_getpid' : 'getpid'}', assetId: 'package:app/pid')
external int getpid();

void main() => print(getpid() > 0 ? 'resolved' : 'zero');
''');
    _write(
      'abi.dart',
      'import "dart:ffi";\nvoid main() => print(Abi.current());\n',
    );
    final String abi =
        (Process.runSync(_dart, ['abi.dart'], workingDirectory: _ws.path).stdout
                as String)
            .trim();
    // The asset names a library that is nowhere: the VM only looks for it
    // when the mapping is in the program. Without one it finds the symbol in
    // the process.
    final lost = '${_ws.path}/nowhere/libpid.so';
    _write('native_assets.yaml', '''
format-version: [1, 0, 0]
native-assets:
  $abi:
    'package:app/pid': [absolute, '$lost']
''');
    _compile(_moduleArgs('leaf'));
    _compile(_entryArgs('app/main.dart', deps: ['leaf']));
    final ProcessResult unmapped = _runLinked('out/entry.kmod', []);
    expect(unmapped.exitCode, 0, reason: '${unmapped.stderr}');
    expect(_lines(unmapped), 'resolved\n');
    _compile(_moduleArgs('leaf', out: 'mapped'));
    _compile(
      _entryArgs(
        'app/main.dart',
        deps: ['leaf'],
        out: 'mapped',
        extra: ['--native-assets', 'native_assets.yaml'],
      ),
    );
    final ProcessResult mapped = _runLinked('mapped/entry.kmod', []);
    expect(mapped.exitCode, isNot(0));
    expect(
      mapped.stderr,
      anyOf(contains(lost), contains(lost.replaceAll('/', r'\'))),
    );
  });

  test('a library module refuses a native-assets mapping', () {
    _write(
      'native_assets.yaml',
      'format-version: [1, 0, 0]\nnative-assets: {}\n',
    );
    final ProcessResult result = _run(
      _moduleArgs('leaf', extra: ['--native-assets', 'native_assets.yaml']),
    );
    expect(result.exitCode, 64);
    expect(result.stderr, contains('--native-assets is an entry option'));
  });

  test('the unused-inputs list names the dependencies the front end did '
      'not need', () {
    _write('top/lib/top.dart', "String headline() => 'alone';\n");
    _compile(_moduleArgs('leaf'));
    _compile(_moduleArgs('mid', deps: ['leaf']));
    _compile(_moduleArgs('top', deps: ['leaf', 'mid']));
    expect(_text('out/top.unused'), 'out/leaf.koutline\nout/mid.koutline\n');
    expect(_text('out/mid.unused'), '');
  });

  test('the unused-inputs list keeps the dependency whose super class const '
      'constructor a constant of the module ran', () {
    _write('base/lib/base.dart', '''
class Base {
  const Base();

  final int value = 42;
}
''');
    _write('tone/lib/tone.dart', '''
mixin Tone {}
''');
    _write('sub/lib/sub.dart', '''
import 'package:base/base.dart';
import 'package:tone/tone.dart';

class Sub extends Base with Tone {
  const Sub();
}
''');
    _write('user/lib/user.dart', '''
import 'package:sub/sub.dart';

const Object sub = Sub();
''');
    _compile(_moduleArgs('base'));
    _compile(_moduleArgs('tone'));
    _compile(_moduleArgs('sub', deps: ['base', 'tone']));
    _compile(_moduleArgs('user', deps: ['base', 'sub', 'tone']));
    expect(_text('out/user.unused'), '');
  });

  test('the unused-inputs list keeps the dependency whose super class const '
      'constructor a constant in a body or a non-const initializer ran', () {
    // The module's outline drops bodies and non-const initializers, and it
    // is written before the unused inputs are: the constants must be read
    // before.
    _write('base/lib/base.dart', '''
class Base {
  const Base();

  final int value = 42;
}
''');
    _write('sub/lib/sub.dart', '''
import 'package:base/base.dart';

class Sub extends Base {
  const Sub();
}
''');
    _write('body/lib/body.dart', '''
import 'package:sub/sub.dart';

Object sub() => const Sub();
''');
    _write('field/lib/field.dart', '''
import 'package:sub/sub.dart';

final Object sub = const Sub();
''');
    _compile(_moduleArgs('base'));
    _compile(_moduleArgs('sub', deps: ['base']));
    _compile(_moduleArgs('body', deps: ['base', 'sub']));
    _compile(_moduleArgs('field', deps: ['base', 'sub']));
    expect(_text('out/body.unused'), '');
    expect(_text('out/field.unused'), '');
  });

  group('library digests', () {
    // `core`'s libraries: `a.dart` (with a part) and `b.dart` name nothing
    // of each other; `c.dart` names `b.dart`'s class in a signature; the
    // barrel exports all three.
    setUp(() {
      _write('core/lib/a.dart', '''
part 'a_part.dart';

class A {
  const A();

  int get one => 1;
}

const int k = 1;
''');
      _write('core/lib/a_part.dart', '''
part of 'a.dart';

int partValue() => 3;
''');
      _write('core/lib/b.dart', '''
class B {
  int get two => 2;
}
''');
      _write('core/lib/c.dart', '''
import 'b.dart';

B makeB() => B();
''');
      _write('core/lib/core.dart', '''
export 'a.dart';
export 'b.dart';
export 'c.dart';
''');
      _write('direct/lib/direct.dart', '''
import 'package:core/a.dart';

int useA() => const A().one + k;
''');
      _write('barrel/lib/barrel.dart', '''
import 'package:core/core.dart';

int useA() => const A().one;
''');
      _write('reach/lib/reach.dart', '''
import 'package:core/c.dart';

Object useC() => makeB();
''');
    });

    test('name each file of the module, with what it is', () {
      _compile(_digestArgs('core'));
      expect(
        _text('out/core.klib/.libraries'),
        '.shards\t64\n'
        'core/lib/a.dart\tlibrary\n'
        'core/lib/a_part.dart\tpart\n'
        'core/lib/b.dart\tlibrary\n'
        'core/lib/c.dart\tlibrary\n'
        'core/lib/core.dart\tlibrary\n',
      );
      expect(
        _text('out/core.klib/core/lib/a_part.dart'),
        'part of core/lib/a.dart\n',
      );
      expect(
        _text('out/core.klib/core/lib/b.dart'),
        matches(r'^[0-9a-f]{64}\n$'),
      );
    });

    // Bazel names every path with `/`, on every host; a key given with
    // Windows' `\` is the same key, and the module writes and lists it,
    // and a dependant names its digest, with `/`.
    test('name each digest with `/` between segments, whatever the request '
        'used', () {
      // The request with Windows' separator in each digest path it names.
      List<String> windows(List<String> args) {
        const flags = {'--library-digest', '--output-library-digests'};
        final List<String> out = List.of(args);
        for (var i = 1; i < out.length; i++) {
          if (flags.contains(out[i - 1]) ||
              (i > 1 && out[i - 2] == '--input-library-digests')) {
            out[i] = out[i].replaceAll('/', r'\');
          }
        }
        return out;
      }

      _compile(windows(_digestArgs('core')));
      expect(
        _text('out/core.klib/.libraries'),
        '.shards\t64\n'
        'core/lib/a.dart\tlibrary\n'
        'core/lib/a_part.dart\tpart\n'
        'core/lib/b.dart\tlibrary\n'
        'core/lib/c.dart\tlibrary\n'
        'core/lib/core.dart\tlibrary\n',
      );
      expect(
        _text('out/core.klib/core/lib/b.dart'),
        matches(r'^[0-9a-f]{64}\n$'),
      );
      _compile(
        windows(_digestArgs('direct', deps: ['core'], digestDeps: ['core'])),
      );
      final Set<String> unused = _unused('direct');
      expect(unused, contains('out/core.koutline'));
      expect(unused.where((line) => line.contains(r'\')), isEmpty);
      expect(_unusedKeys('direct'), {
        'core/lib/a_part.dart',
        'core/lib/b.dart',
        'core/lib/c.dart',
        'core/lib/core.dart',
      });
    });

    test('write each exported name in the shard of its hash, with what it '
        'names and the library that exports it', () {
      _compile(_digestArgs('core'));
      final List<String> all = [
        for (var i = 0; i < 64; i++)
          ..._text('out/core.klib/.names/$i').split('\n'),
      ]..removeWhere((line) => line.isEmpty);
      expect(
        all.where((line) => line.startsWith('makeB\t')),
        unorderedEquals([
          'makeB\tfunction\tpackage:core/c.dart\tcore/lib/c.dart',
          'makeB\tfunction\tpackage:core/c.dart\tcore/lib/core.dart',
        ]),
      );
      expect(
        all.where((line) => line.startsWith('k\t')),
        unorderedEquals([
          'k\tconst\tpackage:core/a.dart\tcore/lib/a.dart',
          'k\tconst\tpackage:core/a.dart\tcore/lib/core.dart',
        ]),
      );
      expect(_text('out/core.klib/.extensions'), '.packages\tcore\n');
    });

    test('change for an edit to the outline of their library only', () {
      _compile(_digestArgs('core'));
      String digest(String out, String file) =>
          _text('$out/core.klib/core/lib/$file');
      final edits = <String, (String, String Function(String))>{
        'a body edit': ('a.dart', (s) => s.replaceFirst('=> 1;', '=> 2;')),
        'a body edit in a part': (
          'a_part.dart',
          (s) => s.replaceFirst('=> 3;', '=> 4;'),
        ),
        'a new getter': (
          'b.dart',
          (s) => s.replaceFirst(
            'int get two',
            'int get three => 3;\n  int get two',
          ),
        ),
        'a changed const value': (
          'a.dart',
          (s) => s.replaceFirst('k = 1', 'k = 2'),
        ),
        'a new function in a part': (
          'a_part.dart',
          (s) => '$s\nint added() => 1;\n',
        ),
      };
      final changes = <String, Set<String>>{
        'a body edit': {},
        'a body edit in a part': {},
        'a new getter': {'b.dart'},
        'a changed const value': {'a.dart'},
        // The part's own digest names its library; the library's changes.
        // The barrel's does not: what it exports is in the name shards.
        'a new function in a part': {'a.dart'},
      };
      final Map<String, String> original = {
        for (final String file in ['a.dart', 'a_part.dart', 'b.dart'])
          file: _text('core/lib/$file'),
      };
      for (final MapEntry(key: String name, value: (String file, edit))
          in edits.entries) {
        original.forEach((f, text) => _write('core/lib/$f', text));
        _write('core/lib/$file', edit(original[file]!));
        expect(_text('core/lib/$file'), isNot(original[file]), reason: name);
        _compile(_digestArgs('core', out: 'edited'));
        for (final f in [
          'a.dart',
          'a_part.dart',
          'b.dart',
          'c.dart',
          'core.dart',
        ]) {
          expect(
            digest('edited', f),
            changes[name]!.contains(f)
                ? isNot(digest('out', f))
                : digest('out', f),
            reason: '$name: $f',
          );
        }
        expect(
          _text('edited/core.klib/.libraries'),
          _text('out/core.klib/.libraries'),
        );
        // A new name changes its shard, and only that one.
        final changed = <int>{
          for (var i = 0; i < 64; i++)
            if (_text('edited/core.klib/.names/$i') !=
                _text('out/core.klib/.names/$i'))
              i,
        };
        expect(
          changed,
          name == 'a new function in a part' ? hasLength(1) : isEmpty,
          reason: name,
        );
      }
    });

    test('let the unused-inputs list name a module a dependant needs, with '
        'the digest of each library it did not use', () {
      _compile(_digestArgs('core'));
      _compile(_digestArgs('direct', deps: ['core'], digestDeps: ['core']));
      final Set<String> unused = _unused('direct');
      expect(unused, contains('out/core.koutline'));
      expect(_unusedKeys('direct'), {
        'core/lib/a_part.dart',
        'core/lib/b.dart',
        'core/lib/c.dart',
        'core/lib/core.dart',
      });
      expect(unused, contains('out/core.klib/.libraries'));
      expect(unused, isNot(contains('out/core.klib/.extensions')));
      // The shards of the names it looks up are used; the others are not.
      final Set<int> looked = {
        for (final String name in ['import', 'int', 'A', 'k'])
          _shardOf(name, 64),
      };
      expect(_unusedShards('direct'), {
        for (var i = 0; i < 64; i++)
          if (!looked.contains(i)) i,
      });
      // Without the digests as inputs, the module stands for them all.
      _compile(
        _moduleArgs(
          'direct',
          deps: ['core'],
          out: 'plain',
          inputs: {'core': 'out/core.koutline'},
        ),
      );
      expect(_text('plain/direct.unused'), '');
    });

    test(
      'keep the digest of a library an outline the dependant used names',
      () {
        _compile(_digestArgs('core'));
        _compile(_digestArgs('reach', deps: ['core'], digestDeps: ['core']));
        expect(_unused('reach'), contains('out/core.koutline'));
        expect(_unusedKeys('reach'), {
          'core/lib/a.dart',
          'core/lib/a_part.dart',
          'core/lib/core.dart',
        });
      },
    );

    // The front end marks every library a barrel exports as needed when it
    // builds the scope of the barrel's importer, whatever the importer uses.
    // The importer uses what it names and looks up, as any other does.
    test('keep only the digest of the library a dependant uses through a '
        'barrel', () {
      _compile(_digestArgs('core'));
      _compile(_digestArgs('barrel', deps: ['core'], digestDeps: ['core']));
      expect(_unused('barrel'), contains('out/core.koutline'));
      expect(_unusedKeys('barrel'), {
        'core/lib/a_part.dart',
        'core/lib/b.dart',
        'core/lib/c.dart',
        'core/lib/core.dart',
      });
    });

    test('keep the digest of the library whose super class const '
        'constructor a constant of the dependant ran', () {
      _write('core/lib/base.dart', '''
class Base {
  const Base();

  final int value = 42;
}
''');
      _write('core/lib/sub.dart', '''
import 'base.dart';

class Sub extends Base {
  const Sub();
}
''');
      _write('user/lib/user.dart', '''
import 'package:core/sub.dart';

Object sub() => const Sub();
''');
      _compile(_digestArgs('core'));
      _compile(_digestArgs('user', deps: ['core'], digestDeps: ['core']));
      expect(_unused('user'), contains('out/core.koutline'));
      expect(_unusedKeys('user'), isNot(contains('core/lib/base.dart')));
      expect(_unusedKeys('user'), isNot(contains('core/lib/sub.dart')));
      expect(_unusedKeys('user'), contains('core/lib/b.dart'));
      // And that digest follows the field initializer.
      final String before = _text('out/core.klib/core/lib/base.dart');
      _write(
        'core/lib/base.dart',
        _text('core/lib/base.dart').replaceFirst('42', '43'),
      );
      _compile(_digestArgs('core', out: 'edited'));
      expect(_text('edited/core.klib/core/lib/base.dart'), isNot(before));
    });

    test('a dependant compiled again after an edit to a library it did not '
        'use is byte-identical', () {
      _compile(_digestArgs('core'));
      _compile(_digestArgs('direct', deps: ['core'], digestDeps: ['core']));
      expect(_unusedKeys('direct'), contains('core/lib/b.dart'));
      _write(
        'core/lib/b.dart',
        _text('core/lib/b.dart')
            .replaceFirst('int get two', 'int get three => 3;\n  int get two'),
      );
      _compile(_digestArgs('core', out: 'edited'));
      expect(
        _text('edited/core.klib/core/lib/b.dart'),
        isNot(_text('out/core.klib/core/lib/b.dart')),
      );
      expect(
        _text('edited/core.klib/core/lib/a.dart'),
        _text('out/core.klib/core/lib/a.dart'),
      );
      expect(_recompile('direct'), _Recompiled.same);
    });

    test('a worker reaches what an edited library names, through a library '
        'it kept loaded', () async {
      // `user` uses `core`'s `d.dart`, and `link`, whose outline names
      // `core`'s `B`; after an edit, `B` names `E`. The worker keeps `link`'s
      // outline loaded across the edit.
      _write('core/lib/d.dart', 'int d() => 4;\n');
      _write('core/lib/e.dart', 'class E {}\n');
      _write('link/lib/link.dart', '''
import 'package:core/b.dart';

B makeB() => B();
''');
      _write('user/lib/user.dart', '''
import 'package:core/d.dart';
import 'package:link/link.dart';

int useD() => d();

Object useLink() => makeB();
''');
      final _Worker worker = await _Worker.start();
      Future<void> compile(List<String> args) async {
        final ({int exitCode, String output}) result = await worker.request(
          args,
        );
        expect(result.exitCode, 0, reason: result.output);
      }

      List<String> userArgs() =>
          _digestArgs('user', deps: ['core', 'link'], digestDeps: ['core']);
      await compile(_digestArgs('core'));
      await compile(_moduleArgs('link', deps: ['core']));
      await compile(userArgs());
      expect(_unused('user'), contains('out/core.koutline'));
      // `core/lib/c.dart` declares `makeB`, which `user` imports from
      // `package:link/link.dart`, so it is out of scope and unused.
      expect(_unusedKeys('user'), {
        'core/lib/a.dart',
        'core/lib/a_part.dart',
        'core/lib/c.dart',
        'core/lib/core.dart',
        'core/lib/e.dart',
      });
      _write('core/lib/b.dart', '''
import 'e.dart';

class B {
  E get e => E();
}
''');
      await compile(_digestArgs('core'));
      await compile(userArgs());
      expect(_unusedKeys('user'), {
        'core/lib/a.dart',
        'core/lib/a_part.dart',
        'core/lib/c.dart',
        'core/lib/core.dart',
      });
      expect(await worker.close(), 0);
    });

    // Each edit below changes what the dependant compiles to, or makes it
    // fail: Bazel must rerun it. The dependant imports `core`'s barrel and
    // reaches the edited library only through it, or not at all.
    group('rerun a dependant for', () {
      void expectRerun(
        String user,
        void Function() edit, {
        required _Recompiled expected,
        List<String> deps = const ['core'],
      }) {
        expect(
          _rerunsAfter(user, edit, deps: deps),
          isTrue,
          reason: 'Bazel would skip $user',
        );
        expect(_recompile(user, deps: deps), expected);
      }

      test('a changed signature of a function it calls', () {
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

Object useC() => makeB().two;
''');
        expectRerun(
          'user',
          () => _edit('core/lib/b.dart', 'int get two', 'num get two'),
          expected: _Recompiled.changed,
        );
      });

      test('a changed constant it folds', () {
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

const int twice = k * 2;

int useK() => twice;
''');
        expectRerun(
          'user',
          () => _edit('core/lib/a.dart', 'k = 1', 'k = 2'),
          expected: _Recompiled.changed,
        );
      });

      test("an edit to a super class's const constructor a constant of it "
          'ran', () {
        _write('core/lib/base.dart', '''
class Base {
  const Base();

  final int value = 42;
}
''');
        _write('core/lib/sub.dart', '''
import 'base.dart';

class Sub extends Base {
  const Sub();
}
''');
        _edit('core/lib/core.dart', "export 'c.dart';", '''
export 'c.dart';
export 'sub.dart';''');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

const Object sub = Sub();
''');
        expectRerun(
          'user',
          () => _edit('core/lib/base.dart', '42', '43'),
          expected: _Recompiled.changed,
        );
      });

      test('a new name that conflicts with one it imports from elsewhere', () {
        _write('other/lib/other.dart', 'int foo() => 1;\n');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';
import 'package:other/other.dart';

int useFoo() => foo();
''');
        expectRerun(
          'user',
          () => _append('core/lib/b.dart', 'int foo() => 2;\n'),
          deps: ['core', 'other'],
          expected: _Recompiled.fails,
        );
      });

      test('a new name that conflicts through an import prefix it shares, '
          'with a name it declares itself', () {
        _write('other/lib/other.dart', 'int foo() => 1;\n');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart' as p;
import 'package:other/other.dart' as p;

int foo() => 0;

int useFoo() => p.foo();
''');
        expectRerun(
          'user',
          () => _append('core/lib/b.dart', 'int foo() => 2;\n'),
          deps: ['core', 'other'],
          expected: _Recompiled.fails,
        );
      });

      test('a new name that shadows a dart:core one it uses', () {
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

bool same() => identical(1, 1);
''');
        expectRerun(
          'user',
          () => _append(
            'core/lib/b.dart',
            'bool identical(Object? a, Object? b) => false;\n',
          ),
          expected: _Recompiled.changed,
        );
      });

      test('a new name that an unqualified use of an inherited member now '
          'finds', () {
        _edit('core/lib/b.dart', 'int get two => 2;', '''
int get two => 2;

  int get size => 1;''');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

class MyB extends B {
  int twice() => size * 2;
}
''');
        expectRerun(
          'user',
          () => _append('core/lib/c.dart', 'int size = 7;\n'),
          expected: _Recompiled.changed,
        );
      });

      test('a new extension more specific than the one it uses', () {
        _append('core/lib/a.dart', '''
extension OnObject on Object {
  int tag() => 1;
}
''');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

int useTag() => 'x'.tag();
''');
        expectRerun(
          'user',
          () => _append('core/lib/b.dart', '''
extension OnString on String {
  int tag() => 2;
}
'''),
          expected: _Recompiled.changed,
        );
      });

      test('an edit to an extension it does not use that makes it apply', () {
        _append('core/lib/a.dart', '''
extension OnObject on Object {
  int tag() => 1;
}
''');
        _append('core/lib/b.dart', '''
extension OnInt on int {
  int tag() => 2;
}
''');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

int useTag() => 'x'.tag();
''');
        expectRerun(
          'user',
          () => _edit('core/lib/b.dart', 'on int', 'on String'),
          expected: _Recompiled.changed,
        );
      });

      // The type of `tagged` is in the module's outline, which its own
      // dependants read.
      test('a new super class that makes an extension apply, which a public '
          'variable takes its type from', () {
        _append('core/lib/a.dart', '''
extension OnFunction on Function {
  int tag() => 1;
}
''');
        _append('core/lib/c.dart', '''
class Sub {}
''');
        _append('core/lib/b.dart', """
extension OnSub on void Function(Sub) {
  String tag() => '2';
}
""");
        _write(
          'core/lib/b.dart',
          "import 'c.dart';\n\n${_text('core/lib/b.dart')}",
        );
        _write('user/lib/user.dart', """
import 'package:core/a.dart';
import 'package:core/b.dart';

final void Function(A) function = (_) {};

final tagged = function.tag();
""");
        _edit('core/lib/c.dart', "import 'b.dart';", """
import 'a.dart';
import 'b.dart';""");
        expectRerun(
          'user',
          () => _edit('core/lib/c.dart', 'class Sub', 'class Sub extends A'),
          expected: _Recompiled.changed,
        );
        expect(_sameTree('out/user.koutline', 'edited/user.koutline'), isFalse);
      });

      test('its barrel hiding an extension it uses', () {
        _append('core/lib/b.dart', '''
extension Doubled on int {
  int get doubled => this * 2;
}
''');
        _write('user/lib/user.dart', '''
import 'package:core/core.dart';

int two() => 1.doubled;
''');
        expectRerun(
          'user',
          () => _edit(
            'core/lib/core.dart',
            "export 'b.dart';",
            "export 'b.dart' hide Doubled;",
          ),
          expected: _Recompiled.fails,
        );
      });

      test('a new name in a library it re-exports', () {
        _write('user/lib/user.dart', '''
export 'package:core/core.dart';

int own() => 1;
''');
        expectRerun(
          'user',
          () => _append('core/lib/b.dart', 'int added() => 1;\n'),
          expected: _Recompiled.changed,
        );
      });
    });

    // A source `core` gains or loses is an input Bazel adds or drops, and no
    // dependant reads the list of them. The dependant is a library and then a
    // program's entry, which must not leave the library out.
    for (final entry in [false, true]) {
      group('${entry ? 'an entry' : 'a library'}, after', () {
        const deps = ['core', 'other'];

        List<String> args(String out) => entry
            ? [
                ..._entryArgs('user/lib/user.dart', deps: deps, out: out),
                '--input-library-digests',
                '$out/core.koutline',
                '$out/core.klib',
              ]
            : _digestArgs('user', deps: deps, digestDeps: ['core'], out: out);

        /// Whether Bazel compiles the dependant [text] again after [edit],
        /// which gives `core` [after] name shards in place of [before].
        /// When it does not, a compile must give the same bytes.
        bool reruns(
          String text,
          void Function() edit, {
          int before = 64,
          int after = 64,
          List<String> coreDeps = const [],
        }) {
          _write('user/lib/user.dart', text);
          _compile(_digestArgs('core', deps: coreDeps, shards: before));
          _compile(args('out'));
          edit();
          _compile(
            _digestArgs('core', deps: coreDeps, out: 'edited', shards: after),
          );
          final name = entry ? 'entry' : 'user';
          final bool rerun = _usedInputChanged(_unused(name), deps);
          final bool same =
              _run(args('edited')).exitCode == 0 &&
              _sameTree('out/$name.kmod', 'edited/$name.kmod');
          expect(rerun || same, isTrue, reason: 'Bazel would keep a stale one');
          expect(rerun, !same, reason: 'Bazel would rerun it for nothing');
          return rerun;
        }

        setUp(() {
          _write('other/lib/other.dart', 'int bar() => 1;\n');
          for (final out in ['out', 'edited']) {
            _compile(_moduleArgs('other', out: out));
          }
        });

        const usesA = '''
import 'package:core/core.dart';
import 'package:other/other.dart';

void main() => print(const A().one + bar());
''';

        test('a new file', () {
          expect(
            reruns(
              usesA,
              () => _write('core/lib/new.dart', 'int addedFunction() => 2;\n'),
            ),
            isFalse,
          );
        });

        test('a removed file', () {
          _write('core/lib/new.dart', 'int addedFunction() => 2;\n');
          expect(
            reruns(
              usesA,
              () => File('${_ws.path}/core/lib/new.dart').deleteSync(),
            ),
            isFalse,
          );
        });

        void export(String text) {
          _write('core/lib/new.dart', text);
          _append('core/lib/core.dart', "export 'new.dart';\n");
        }

        test('a new file its barrel exports', () {
          expect(
            reruns(usesA, () => export('int addedFunction() => 2;\n')),
            isFalse,
          );
        });

        test('a new file whose export makes a name ambiguous', () {
          expect(reruns(usesA, () => export('int bar() => 2;\n')), isTrue);
        });

        // `bar` is in shard 10 of 16 and 26 of 32, and none of the names
        // looked up in `core` changes its shard: only the number of shards
        // in shard 10 tells that `bar` is now in another.
        for (final (int before, int after) in [(16, 32), (32, 16), (1, 16)]) {
          test('$before name shards became $after', () {
            expect(
              reruns(
                usesA,
                () => export('int bar() => 2;\n'),
                before: before,
                after: after,
              ),
              isTrue,
            );
          });
        }

        const removals = {
          'uses': ('a.dart', 'const A().one'),
          'imports only': ('b.dart', '1'),
          'imports only, with no declaration': ('empty.dart', '1'),
          'uses through a barrel': ('core.dart', 'const A().one'),
        };
        removals.forEach((String how, (String, String) of) {
          final (String file, String value) = of;
          test('the removal of a file it $how', () {
            _write('core/lib/empty.dart', '');
            // Nothing in `core` needs it, so that `core` itself compiles.
            if (file != 'core.dart') {
              File('${_ws.path}/core/lib/core.dart').deleteSync();
              File('${_ws.path}/core/lib/c.dart').deleteSync();
            }
            expect(
              reruns("import 'package:core/$file';\n\n"
                  'void main() => print($value);\n', () {
                if (file == 'a.dart') {
                  File('${_ws.path}/core/lib/a_part.dart').deleteSync();
                }
                File('${_ws.path}/core/lib/$file').deleteSync();
              }),
              isTrue,
            );
          });
        });

        // `Outer`, of a module between, implements `Inner`, which nothing the
        // dependant uses names.
        for (final (String what, String value) in [
          ('it converts by', 'convert()'),
          (
            'it infers a type by',
            "[outer, '2' as Comparable<String>].runtimeType",
          ),
          (
            'it infers the type of a constant by',
            "const [folded, '2'].runtimeType",
          ),
        ]) {
          test('an extension type of a further module $what', () {
            void inner(String text) => _write(
              'other/lib/inner.dart',
              'extension type const Inner(Comparable<String> it) $text {}\n',
            );
            inner('implements Comparable<String>');
            _write('core/lib/outer.dart', """
import 'package:other/inner.dart';

extension type const Outer(Inner it) implements Inner {}

final Outer outer = Outer(Inner('1'));

const Outer folded = Outer(Inner('1'));
""");
            _compile(_moduleArgs('other'));
            expect(
              reruns(
                """
import 'package:core/outer.dart';

Comparable<String> convert() => ${value == 'convert()' ? 'outer' : "'1'"};

void main() => print($value);
""",
                () {
                  inner('');
                  _compile(_moduleArgs('other', out: 'edited'));
                },
                coreDeps: ['other'],
              ),
              isTrue,
            );
          });
        }

        // `sub.dart`'s `Sub` becomes a subclass of `Base`, and the function
        // `f` then has the type `OnSub` applies to. Nothing the dependant
        // names leads to `Sub`. Digits stand for the value of a member.
        group('a class becomes a subclass, and an extension', () {
          const onFunction = 'void Function(Sub)';

          void become() =>
              _edit('core/lib/sub.dart', 'Sub', 'Sub extends Base');

          void write(
            String member, {
            String on = onFunction,
            String bounds = '',
          }) {
            _write('core/lib/base.dart', 'class Base {}\n');
            _write('core/lib/sub.dart', "import 'base.dart';\nclass Sub {}\n");
            _write('core/lib/on_any.dart', '''
extension OnAny on Object {
  $member
}
''');
            _write('core/lib/on_sub.dart', """
import 'sub.dart';

extension OnSub$bounds on $on {
  ${member.replaceAll('1', '2')}
}
""");
          }

          String using(
            String value, {
            String imports = """
import 'package:core/on_any.dart';
import 'package:core/on_sub.dart';
""",
            String declarations = '',
          }) =>
              """
import 'package:core/base.dart';
$imports
typedef Fn = void Function(Base);
final Fn f = (_) {};
$declarations
void main() => print($value);
""";

          const members = {
            'a method': ('int tag() => 1;', 'f.tag()'),
            'a getter an object pattern reads': (
              'int get tag => 1;',
              'switch (f) { Fn(:final tag) => tag }',
            ),
            'an operator': ('int operator [](int i) => 1;', 'f[0]'),
            'an operator of a compound assignment': (
              'int operator [](int i) => 1;\n'
                  '  void operator []=(int i, int value) {}',
              'f[0] += 3',
            ),
            'the unary minus': ('int operator -() => 1;', '-f'),
            'an operator of a pattern': (
              'bool operator >(int i) => i < 1;',
              'switch (f) { > 1 => 3, _ => 4 }',
            ),
          };
          members.forEach((String what, (String, String) of) {
            test('applies: $what', () {
              write(of.$1);
              expect(reruns(using(of.$2), become), isTrue);
            });
          });

          test('applies: an implicit call', () {
            write('int call() => 1;', on: 'List<$onFunction>');
            expect(reruns(using('[f]()'), become), isTrue);
          });

          test('applies: by the bound of its type variable', () {
            write(
              'int tag() => 1;',
              bounds: '<T extends $onFunction>',
              on: 'List<T>',
            );
            expect(reruns(using('[f].tag()'), become), isTrue);
          });

          test('applies: by the argument of a supertype', () {
            write('int tag() => 1;', on: 'void Function(ListOfSub)');
            _write('core/lib/list.dart', """
import 'sub.dart';

abstract class ListOfSub implements List<Sub> {}
""");
            _edit(
              'core/lib/on_sub.dart',
              "import 'sub.dart';",
              "import 'list.dart';",
            );
            expect(
              reruns(
                using(
                  'g.tag()',
                  declarations: 'final void Function(List<Base>) g = (_) {};',
                ),
                become,
              ),
              isTrue,
            );
          });

          test('applies: through an import prefix and a barrel', () {
            write('int tag() => 1;');
            _write(
              'core/lib/barrel.dart',
              "export 'on_any.dart';\nexport 'on_sub.dart' show OnSub;\n",
            );
            expect(
              reruns(
                using(
                  'f.tag()',
                  imports: "import 'package:core/barrel.dart' as p;",
                ),
                become,
              ),
              isTrue,
            );
          });

          test('applies: the dependant declares the name of its member', () {
            write('int tag() => 1;');
            expect(
              reruns(
                using('f.tag() + tag()', declarations: 'int tag() => 3;'),
                become,
              ),
              isTrue,
            );
          });

          test('applies: the class is in a module nothing else needs', () {
            void sub(String text) => _write('other/lib/sub.dart', '$text {}\n');
            sub('abstract class Sub');
            write('int tag() => 1;');
            _edit('core/lib/on_sub.dart', 'sub.dart', 'package:other/sub.dart');
            _compile(_moduleArgs('other'));
            expect(
              reruns(
                using(
                  'g.tag()',
                  declarations:
                      'final void Function(Comparable<int>) g = (_) {};',
                ),
                () {
                  sub('abstract class Sub implements Comparable<int>');
                  _compile(_moduleArgs('other', out: 'edited'));
                },
                coreDeps: ['other'],
              ),
              isTrue,
            );
          });

          test('applies: an extension type of a further module', () {
            void inner(String text) => _write(
              'other/lib/inner.dart',
              'extension type Inner(Comparable<int> it) $text {}\n',
            );
            inner('');
            write('int tag() => 1;', on: 'void Function(Inner)');
            _edit(
              'core/lib/on_sub.dart',
              'sub.dart',
              'package:other/inner.dart',
            );
            _compile(_moduleArgs('other'));
            expect(
              reruns(
                using(
                  'g.tag()',
                  declarations:
                      'final void Function(Comparable<int>) g = (_) {};',
                ),
                () {
                  inner('implements Comparable<int>');
                  _compile(_moduleArgs('other', out: 'edited'));
                },
                coreDeps: ['other'],
              ),
              isTrue,
            );
          });

          test('applies as well, which makes the call ambiguous', () {
            write('int tag() => 1;');
            _write('core/lib/on_any.dart', """
import 'third.dart';

extension OnThird on void Function(Third) {
  int tag() => 3;
}
""");
            _write(
              'core/lib/third.dart',
              "import 'base.dart';\nclass Third extends Base {}\n",
            );
            expect(reruns(using('f.tag()'), become), isTrue);
          });

          test('that applied is no more the most specific', () {
            write('int tag() => 1;');
            _write('core/lib/on_any.dart', """
import 'third.dart';

extension OnThird on void Function(Third) {
  int tag() => 3;
}
""");
            _write('core/lib/third.dart', """
import 'base.dart';
import 'sub.dart';

class Third extends Sub implements Base {}
""");
            _write('core/lib/sub.dart', """
import 'base.dart';

class Sub extends Base {}
""");
            expect(
              reruns(
                using('f.tag()'),
                () => _edit('core/lib/third.dart', 'extends Sub ', ''),
              ),
              isTrue,
            );
          });

          test('applies no more', () {
            write('int tag() => 1;');
            become();
            expect(
              reruns(
                using('f.tag()'),
                () => _edit('core/lib/sub.dart', 'Sub extends Base', 'Sub'),
              ),
              isTrue,
            );
          });

          test('has no member of a name it calls', () {
            write('int tag() => 1;');
            expect(reruns(using('f.hashCode'), become), isFalse);
          });
        });

        test('its barrel hides an extension it uses', () {
          _append('core/lib/b.dart', '''
extension Doubled on int {
  int get doubled => this * 2;
}
''');
          expect(
            reruns(
              '''
import 'package:core/core.dart';

void main() => print(const A().one.doubled);
''',
              () => _edit(
                'core/lib/core.dart',
                "export 'b.dart';",
                "export 'b.dart' hide Doubled;",
              ),
            ),
            isTrue,
          );
        });
      });
    }

    // `low` and `high` are two libraries of one package, and `high` depends
    // on `low`: a file both list is compiled by `low` alone, so `high` must
    // run again when `low` gains or loses it, whatever it uses of `low`.
    group('a library runs again when a dependency', () {
      /// The request of `low` or `high`: the files [lib] of package `core`,
      /// against [deps], with the digests of those in [digestDeps].
      List<String> args(
        String name,
        List<String> lib,
        String out, {
        List<String> deps = const [],
        List<String> digestDeps = const [],
        List<String> extra = const [],
      }) => [
        ..._common('$out/$name.package_config.json', ['core', 'other']),
        for (final String dep in deps) ...[
          '--input-kmod',
          '$out/$dep.koutline',
        ],
        for (final String file in lib) ...[
          '--source',
          'package:core/$file',
          '--input-source',
          'core/lib/$file',
          '--library-digest',
          'core/lib/$file',
        ],
        '--output',
        '$out/$name.kmod',
        '--output-outline',
        '$out/$name.koutline',
        '--output-library-digests',
        '$out/$name.klib',
        '--name-shards',
        '64',
        '--excluded-output',
        '$out/$name.excluded',
        '--unused-inputs-list',
        '$out/$name.unused',
        for (final String dep in digestDeps) ...[
          '--input-library-digests',
          '$out/$dep.koutline',
          '$out/$dep.klib',
        ],
        ...extra,
      ];

      /// Whether an input of [name] that it does not name as unused changed:
      /// the outlines of [deps], and the digests of [digestDeps].
      bool reruns(String name, List<String> deps, List<String> digestDeps) {
        final Set<String> unused = _unused(name);
        bool changed(String input) =>
            !unused.contains('out/$input') &&
            !_sameTree('out/$input', 'edited/$input');
        bool changedFile(String root) {
          final Map<String, List<int>> after = _tree('edited/$root');
          return _tree('out/$root').entries.any((entry) {
            final List<int>? now = after[entry.key];
            return !unused.contains('out/$root/${entry.key}') &&
                (now == null || !_sameBytes(entry.value, now));
          });
        }

        return deps.any((dep) => changed('$dep.koutline')) ||
            digestDeps.any((dep) => changedFile('$dep.klib'));
      }

      setUp(() {
        _write('core/lib/shared.dart', 'int inBoth() => 1;\n');
        _write('core/lib/uses.dart', """
import 'a.dart';

int high() => const A().one;
""");
        _write('core/lib/alone.dart', 'int high() => 1;\n');
      });

      const some = ['a.dart', 'a_part.dart'];
      const both = [...some, 'shared.dart'];
      for (final digests in [true, false]) {
        for (final (String how, String file) in [
          ('it uses', 'uses.dart'),
          ('it does not use', 'alone.dart'),
        ]) {
          for (final (String what, List<String> before, List<String> after) in [
            ('loses', both, some),
            ('gains', some, both),
          ]) {
            test('$how $what a source both list'
                '${digests ? '' : ', with no library digests'}', () {
              final digestDeps = [if (digests) 'low'];
              List<String> high(String out) => args(
                'high',
                ['shared.dart', file],
                out,
                deps: ['low'],
                digestDeps: digestDeps,
              );
              _compile(args('low', before, 'out'));
              _compile(high('out'));
              _compile(args('low', after, 'edited'));
              expect(reruns('high', ['low'], digestDeps), isTrue);
              _compile(high('edited'));
              expect(_sameTree('out/high.kmod', 'edited/high.kmod'), isFalse);
            });
          }
        }
      }

      test('carried by the outline of another loses a source both list', () {
        _write('other/lib/other.dart', """
import 'package:core/a.dart';

A make() => const A();
""");
        const closed = ['--write-closure'];
        void compile(String out, List<String> low) {
          _compile(args('low', low, out, extra: closed));
          _compile(
            _moduleArgs('other', deps: ['low'], out: out, extra: closed),
          );
          _compile(
            args('high', ['shared.dart', 'alone.dart'], out, deps: ['other']),
          );
        }

        compile('out', both);
        compile('edited', some);
        expect(_sameTree('out/high.kmod', 'edited/high.kmod'), isFalse);
        expect(reruns('high', ['other'], []), isTrue);
      });

      test('whose outline it carries gains a file it does not use', () {
        // The outline of `user` holds a copy of the whole outline of `core`.
        _write('user/lib/user.dart', """
import 'package:core/a.dart';

A make() => const A();
""");
        List<String> user(String out) => [
          ..._digestArgs('user', deps: ['low'], digestDeps: ['low'], out: out),
          '--write-closure',
        ];
        const closed = ['--write-closure'];
        _compile(args('low', some, 'out', extra: closed));
        _compile(user('out'));
        _compile(args('low', both, 'edited', extra: closed));
        _compile(user('edited'));
        expect(_sameTree('out/user.koutline', 'edited/user.koutline'), isFalse);
        expect(reruns('user', ['low'], ['low']), isTrue);
      });

      // A merged import cycle is one module of several packages.
      group('of several packages', () {
        List<String> ofOther(List<String> files) => [
          for (final file in files) ...[
            '--source',
            'package:other/$file',
            '--input-source',
            'other/lib/$file',
            '--library-digest',
            'other/lib/$file',
          ],
        ];
        List<String> two(String out, List<String> other) => [
          ...args('low', some, out),
          ...ofOther(other),
        ];
        List<String> high(String out, String user) => [
          ...args('high', [], out, deps: ['low'], digestDeps: ['low']),
          ...ofOther(['other.dart', user]),
        ];

        setUp(() {
          _write('other/lib/own.dart', 'int own() => 1;\n');
          _write('other/lib/other.dart', 'int other() => 1;\n');
          _write('other/lib/user.dart', 'int user() => 1;\n');
          _write('other/lib/uses.dart', """
import 'package:core/a.dart';

int uses() => const A().one;
""");
        });

        test('gains a source both list', () {
          _compile(two('out', ['own.dart']));
          _compile(high('out', 'user.dart'));
          _compile(two('edited', ['own.dart', 'other.dart']));
          _compile(high('edited', 'user.dart'));
          expect(_sameTree('out/high.kmod', 'edited/high.kmod'), isFalse);
          expect(reruns('high', ['low'], ['low']), isTrue);
        });

        test('it uses gains its first file of a package, which both list', () {
          _compile(two('out', []));
          _compile(high('out', 'uses.dart'));
          expect(_text('out/low.klib/.extensions'), '.packages\tcore\n');
          _compile(two('edited', ['other.dart']));
          expect(
            _text('edited/low.klib/.extensions'),
            '.packages\tcore\tother\n',
          );
          _compile(high('edited', 'uses.dart'));
          expect(_sameTree('out/high.kmod', 'edited/high.kmod'), isFalse);
          expect(reruns('high', ['low'], ['low']), isTrue);
        });
      });

      // The point of the digests: another package's new file reruns nothing.
      test('of its own package gains a file, and of another does not', () {
        for (final name in ['low', 'user']) {
          _write('user/lib/user.dart', """
import 'package:core/a.dart';

int one() => const A().one;
""");
          List<String> dependant(String out) => name == 'user'
              ? _digestArgs(
                  'user',
                  deps: ['low'],
                  digestDeps: ['low'],
                  out: out,
                )
              : args(
                  'high',
                  ['uses.dart'],
                  out,
                  deps: ['low'],
                  digestDeps: ['low'],
                );
          _compile(args('low', some, 'out'));
          _compile(dependant('out'));
          _compile(args('low', both, 'edited'));
          expect(
            reruns(name == 'user' ? 'user' : 'high', ['low'], ['low']),
            name != 'user',
          );
        }
      });
    });

    test('an entry whose main a library re-exports sees it move', () {
      _write('core/lib/main1.dart', "void main() => print('one');\n");
      _write('core/lib/main2.dart', "void main() => print('two');\n");
      _write('core/lib/app.dart', "export 'mains.dart';\n");
      _write('core/lib/mains.dart', "export 'main1.dart';\n");
      List<String> args(String out) => [
        ..._common('$out/entry.package_config.json', ['core']),
        '--input-kmod',
        '$out/core.koutline',
        '--input-library-digests',
        '$out/core.koutline',
        '$out/core.klib',
        '--source',
        'package:core/app.dart',
        '--no-drop',
        '--output',
        '$out/entry.kmod',
        '--excluded-output',
        '$out/entry.excluded',
        '--unused-inputs-list',
        '$out/entry.unused',
      ];
      _compile(_digestArgs('core'));
      _compile(args('out'));
      _edit('core/lib/mains.dart', 'main1', 'main2');
      _compile(_digestArgs('core', out: 'edited'));
      _compile(args('edited'));
      expect(_sameTree('out/entry.kmod', 'edited/entry.kmod'), isFalse);
      expect(_usedInputChanged(_unused('entry'), ['core']), isTrue);
    });

    // The edits a barrel's importer that uses `a.dart` alone need not see.
    group('skip a dependant that reaches the edited library only through a '
        'barrel, for', () {
      void expectSkip(void Function() edit) {
        expect(
          _rerunsAfter('barrel', edit),
          isFalse,
          reason: 'Bazel would rerun barrel',
        );
        expect(_recompile('barrel'), _Recompiled.same);
      }

      test('a body edit', () {
        expectSkip(() => _edit('core/lib/b.dart', '=> 2;', '=> 3;'));
      });

      test('a getter added to a class', () {
        expectSkip(
          () => _edit(
            'core/lib/b.dart',
            'int get two',
            'int get three => 3;\n  int get two',
          ),
        );
      });

      test('a new top-level function', () {
        // `addedFunction`'s shard holds none of the names `barrel` looks
        // up, as the expectation below checks.
        expect({
          for (final String name in ['import', 'int', 'A']) _shardOf(name, 64),
        }, isNot(contains(_shardOf('addedFunction', 64))));
        expectSkip(
          () => _append('core/lib/b.dart', 'int addedFunction() => 1;\n'),
        );
      });
    });

    // Each rule and safeguard for scoping looked-up names to the exports of
    // the compile's own imports and exports.
    group('only for what its imports can show it', () {
      for (final entry in [false, true]) {
        test('${entry ? 'an entry' : 'a library'} skips when an unimported '
            'library declares a looked-up name', () {
          _write('core/lib/z.dart', '''
void main() {}
int a() => 1;
''');
          _write('user/lib/user.dart', '''
import 'package:core/a.dart';

void main() {
  final a = const A().one;
  print(a);
}
''');
          List<String> args(String out) => entry
              ? [
                  ..._entryArgs('user/lib/user.dart', deps: ['core'], out: out),
                  '--input-library-digests',
                  '$out/core.koutline',
                  '$out/core.klib',
                ]
              : _digestArgs(
                  'user',
                  deps: ['core'],
                  digestDeps: ['core'],
                  out: out,
                );
          final name = entry ? 'entry' : 'user';
          _compile(_digestArgs('core'));
          _compile(args('out'));
          _edit('core/lib/z.dart', 'int a()', 'num a()');
          _compile(_digestArgs('core', out: 'edited'));
          expect(_usedInputChanged(_unused(name), ['core']), isFalse);
          expect(_unusedKeys(name), contains('core/lib/z.dart'));
          _compile(args('edited'));
          expect(_sameTree('out/$name.kmod', 'edited/$name.kmod'), isTrue);
        });
      }

      test(
        'joins names and import targets over all own libraries (rule 1)',
        () {
          _write('core/lib/z.dart', '''
const int k = 99;
void main() {}
''');
          _write(
            'user/lib/reexport.dart',
            "export 'package:core/core.dart';\n",
          );
          _write('user/lib/user.dart', '''
import 'reexport.dart';

int useK() => k;
''');
          _compile(_digestArgs('core'));
          _compile(_digestArgs('user', deps: ['core'], digestDeps: ['core']));
          expect(_unusedKeys('user'), isNot(contains('core/lib/a.dart')));
          expect(_unusedKeys('user'), contains('core/lib/z.dart'));
          _edit('core/lib/a.dart', 'k = 1', 'k = 2');
          _compile(_digestArgs('core', out: 'edited'));
          expect(_usedInputChanged(_unused('user'), ['core']), isTrue);
          expect(_recompile('user'), _Recompiled.changed);
        },
      );

      test('counts everything as used when a declaring library is in no loaded '
          'outline (rule 2)', () {
        // `barmod` is built with a closed outline carrying `core`; `entry`
        // imports `barmod/m.dart` and reads `secret` through `barmod` while
        // only `barmod` is a direct dependency.
        _write('core/lib/d.dart', 'const int secret = 1;\n');
        _write('barmod/lib/m.dart', "export 'package:core/d.dart';\n");
        _write('barmod/lib/unused.dart', 'int idle() => 0;\n');
        _write('user/lib/user.dart', '''
import 'package:barmod/m.dart';

void main() => print(secret);
''');
        _compile([..._digestArgs('core'), '--write-closure']);
        _compile([
          ..._digestArgs('barmod', deps: ['core']),
          '--write-closure',
        ]);
        _compile([
          ..._entryArgs('user/lib/user.dart', deps: ['barmod']),
          '--input-library-digests',
          'out/barmod.koutline',
          'out/barmod.klib',
        ]);
        _edit('core/lib/d.dart', 'secret = 1', 'secret = 2');
        _compile([..._digestArgs('core', out: 'edited'), '--write-closure']);
        _compile([
          ..._digestArgs('barmod', deps: ['core'], out: 'edited'),
          '--write-closure',
        ]);
        expect(_usedInputChanged(_unused('entry'), ['barmod']), isTrue);
        expect(_unused('entry'), isNot(contains('out/barmod.koutline')));
        expect(_unused('entry'), contains('out/barmod.klib/.libraries'));
        expect(_unused('entry'), contains('out/barmod.klib/.extensions'));
      });

      test('keeps linkedMain and main when a linked entry re-exports main '
          '(rule 3)', () {
        _write('core/lib/main_impl.dart', 'void main() => print(1);\n');
        _write(
          'core/lib/entry_bar.dart',
          "export 'main_impl.dart' show main;\n",
        );
        _write('core/lib/z.dart', 'void other() {}\n');
        List<String> args(String out) => [
          ..._common('$out/entry.package_config.json', ['core']),
          '--input-kmod',
          '$out/core.koutline',
          '--input-library-digests',
          '$out/core.koutline',
          '$out/core.klib',
          '--source',
          'package:core/entry_bar.dart',
          '--no-drop',
          '--output',
          '$out/entry.kmod',
          '--excluded-output',
          '$out/entry.excluded',
          '--unused-inputs-list',
          '$out/entry.unused',
        ];
        _compile(_digestArgs('core'));
        _compile(args('out'));
        expect(
          _unusedKeys('entry'),
          isNot(contains('core/lib/main_impl.dart')),
        );
        expect(_unusedKeys('entry'), contains('core/lib/z.dart'));
        _edit(
          'core/lib/main_impl.dart',
          'void main()',
          'Future<void> main(List<String> args) async',
        );
        _compile(_digestArgs('core', out: 'edited'));
        expect(_usedInputChanged(_unused('entry'), ['core']), isTrue);
      });

      test('leaves out declaring libraries in dart:', () {
        _write('core/lib/re_dart.dart', "export 'dart:core' show Duration;\n");
        _write('core/lib/z.dart', 'int unrelated() => 1;\n');
        _write('user/lib/user.dart', '''
import 'package:core/re_dart.dart';

void main() {
  print(const Duration(seconds: 1));
}
''');
        _compile(_digestArgs('core'));
        _compile([
          ..._entryArgs('user/lib/user.dart', deps: ['core']),
          '--input-library-digests',
          'out/core.koutline',
          'out/core.klib',
        ]);
        final Set<String> unused = _unused('entry');
        expect(unused, contains('out/core.koutline'));
        expect(_unusedKeys('entry'), contains('core/lib/z.dart'));
        _edit('core/lib/z.dart', 'int unrelated()', 'num unrelated()');
        _compile(_digestArgs('core', out: 'edited'));
        expect(_usedInputChanged(unused, ['core']), isFalse);
      });

      // Note: `on StateError` around `exportedNames` (unbound export) is not
      // exercised via the CLI here because in Dart 3.14
      // `DillLibraryBuilder.finalizeExports` crashes with a `TypeError` on an
      // unbound export reference before unused-inputs calculation runs.

      test(
        'resolves import targets from current outlines in a kept worker',
        () async {
          _write('core/lib/b1.dart', 'const int v = 1;\n');
          _write('core/lib/b2.dart', 'const int v = 2;\n');
          _write('core/lib/bar.dart', "export 'b1.dart';\n");
          _write('core/lib/z.dart', 'const int v = 99;\nvoid main() {}\n');
          _write('user/lib/user.dart', '''
import 'package:core/bar.dart';

void main() => print(v);
''');
          final _Worker worker = await _Worker.start();
          Map<String, Uint8List> reqInputs(List<String> request) {
            final inputs = <String, Uint8List>{};
            void add(String path) {
              final file = File('${_ws.path}/$path');
              if (file.existsSync()) {
                inputs[path] = Uint8List.fromList(
                  sha256Of(file.readAsBytesSync()),
                );
              } else {
                final dir = Directory('${_ws.path}/$path');
                if (dir.existsSync()) {
                  for (final FileSystemEntity e in dir.listSync(
                    recursive: true,
                  )) {
                    if (e is File) {
                      final String rel = e.path
                          .substring(_ws.path.length + 1)
                          .replaceAll(r'\', '/');
                      inputs[rel] = Uint8List.fromList(
                        sha256Of(e.readAsBytesSync()),
                      );
                    }
                  }
                }
              }
            }

            for (var i = 1; i < request.length; i++) {
              switch (request[i - 1]) {
                case '--packages-file' || '--input-source' || '--input-kmod':
                  add(request[i]);
                case '--input-library-digests':
                  add(request[i]);
                  if (i + 1 < request.length) add(request[i + 1]);
              }
            }
            return inputs;
          }

          try {
            for (var step = 0; step < 3; step++) {
              if (step == 1) _edit('core/lib/bar.dart', 'b1.dart', 'b2.dart');
              if (step == 2) _edit('core/lib/bar.dart', 'b2.dart', 'b1.dart');
              final List<String> coreArgs = _digestArgs('core');
              final ({int exitCode, String output}) coreRes = await worker
                  .request(coreArgs, inputs: reqInputs(coreArgs));
              expect(coreRes.exitCode, 0, reason: coreRes.output);
              final List<String> entryArgs = [
                ..._entryArgs('user/lib/user.dart', deps: ['core']),
                '--input-library-digests',
                'out/core.koutline',
                'out/core.klib',
              ];
              final ({int exitCode, String output}) entryRes = await worker
                  .request(entryArgs, inputs: reqInputs(entryArgs));
              expect(entryRes.exitCode, 0, reason: entryRes.output);
              final Set<String> keptKeys = _unusedKeys('entry');
              final active = step == 1
                  ? 'core/lib/b2.dart'
                  : 'core/lib/b1.dart';
              final inactive = step == 1
                  ? 'core/lib/b1.dart'
                  : 'core/lib/b2.dart';
              expect(keptKeys, isNot(contains(active)));
              expect(keptKeys, contains(inactive));
              expect(keptKeys, contains('core/lib/z.dart'));

              _compile(_digestArgs('core', out: 'fresh'));
              _compile([
                ..._entryArgs(
                  'user/lib/user.dart',
                  deps: ['core'],
                  out: 'fresh',
                ),
                '--input-library-digests',
                'fresh/core.koutline',
                'fresh/core.klib',
              ]);
              expect(
                _sameTree('out/entry.kmod', 'fresh/entry.kmod'),
                isTrue,
                reason: 'step $step kernel differs from fresh compile',
              );
              expect(
                {
                  for (final String line in _unused('entry'))
                    line.replaceFirst('out/', ''),
                },
                equals({
                  for (final String line in _unused('entry', out: 'fresh'))
                    line.replaceFirst('fresh/', ''),
                }),
              );
            }
          } finally {
            await worker.close();
          }
        },
      );
    });

    group('single name shard', () {
      test('writes one shard and tracks unused inputs and linking', () {
        _write('idle/lib/idle.dart', 'int idleValue() => 9;\n');
        _write('app/main.dart', '''
import 'package:barrel/barrel.dart';

void main() => print(useA());
''');
        _compile(_digestArgs('core', shards: 1));
        expect(_text('out/core.klib/.libraries'), startsWith('.shards\t1\n'));
        expect(
          File('${_ws.path}/out/core.klib/.names/1').existsSync(),
          isFalse,
        );
        final List<String> names = _text('out/core.klib/.names/0').split('\n');
        expect(names.first, '.shards\t1');
        expect(
          names,
          contains('k\tconst\tpackage:core/a.dart\tcore/lib/a.dart'),
        );
        expect(
          names,
          contains('makeB\tfunction\tpackage:core/c.dart\tcore/lib/core.dart'),
        );

        _compile(_digestArgs('direct', deps: ['core'], digestDeps: ['core']));
        _compile(_digestArgs('idle', deps: ['core'], digestDeps: ['core']));
        expect(_unusedShards('direct'), isEmpty);
        expect(_unusedShards('idle'), {0});
        expect(_unusedKeys('direct'), {
          'core/lib/a_part.dart',
          'core/lib/b.dart',
          'core/lib/c.dart',
          'core/lib/core.dart',
        });

        // A body edit or a new member in an unused library still skips `barrel`.
        expect(
          _rerunsAfter(
            'barrel',
            () => _edit('core/lib/b.dart', '=> 2;', '=> 3;'),
            shards: 1,
          ),
          isFalse,
        );
        expect(_recompile('barrel'), _Recompiled.same);

        // Adding an exported name updates `.names/0`: `barrel` reruns, while
        // `idle` (which does not use `core`) still skips.
        expect(
          _rerunsAfter(
            'barrel',
            () => _append('core/lib/b.dart', 'int addedFunction() => 1;\n'),
            shards: 1,
          ),
          isTrue,
        );
        expect(
          _rerunsAfter(
            'idle',
            () => _append('core/lib/b.dart', 'int anotherFunction() => 2;\n'),
            shards: 1,
          ),
          isFalse,
        );

        // Linking and running the modular program against the 1-shard module.
        _compile(_digestArgs('core', shards: 1));
        _compile(_digestArgs('barrel', deps: ['core'], digestDeps: ['core']));
        _compile(_entryArgs('app/main.dart', deps: ['core', 'barrel']));
        expect(
          _lines(
            _runLinked('out/entry.kmod', ['out/core.kmod', 'out/barrel.kmod']),
          ),
          '1\n',
        );
      });
    });
  });
  group("a flavour's fix-up of a module compiled without its environment", () {
    // `reader` reads the environment; `user` folds one of `reader`'s
    // environment constants into its own; `bystander` uses a library of
    // `reader` that reads nothing.
    setUp(() {
      _write('reader/lib/reader.dart', '''
const String api = String.fromEnvironment('API', defaultValue: 'none');
const bool hasX = bool.hasEnvironment('X');
''');
      _write('reader/lib/tools.dart', '''
int twice(int x) => x * 2;
''');
      _write('user/lib/user.dart', r"""
import 'package:reader/reader.dart';

const String banner = 'api=$api x=$hasX';
""");
      _write('bystander/lib/bystander.dart', '''
import 'package:reader/tools.dart';

int four() => twice(2);
''');
      _write('app/main.dart', r"""
import 'package:bystander/bystander.dart';
import 'package:user/user.dart';

void main() => print('$banner ${four()}');
""");
    });

    const modules = {
      'reader': <String>[],
      'user': ['reader'],
      'bystander': ['reader'],
    };

    /// Whether the modules are for the web.
    var web = false;
    setUp(() => web = false);

    /// The request for [name] into [out] with [defines], its digests and
    /// its dependencies' digests.
    List<String> request(String name, String out, List<String> defines) {
      final List<String> args = _digestArgs(
        name,
        deps: modules[name]!,
        digestDeps: modules[name]!,
        out: out,
      );
      return [...web ? _forWeb(args) : args, ...defines];
    }

    /// The shared modules, compiled without the flavour's environment, each
    /// recording what it read.
    void shared() {
      for (final String name in modules.keys) {
        _compile([
          ...request(name, 'shared', []),
          '--output-env-record',
          'shared/$name.env',
        ]);
      }
    }

    /// Fixes each module up for [defines] into `flavour`, compiles it the
    /// way a build without sharing does into `direct`, and returns the
    /// marker of each fix-up after checking that both wrote the same bytes.
    Map<String, String> fixUp(List<String> defines) {
      final markers = <String, String>{};
      for (final String name in modules.keys) {
        _compile([
          ...request(name, 'flavour', defines),
          '--fixup-of',
          'shared/$name.kmod',
          'shared/$name.koutline',
          'shared/$name.excluded',
          'shared/$name.unused',
          'shared/$name.env',
          'shared/$name.klib',
          '--fixup-marker',
          'flavour/$name.fixup',
          for (final String dep in modules[name]!) ...[
            '--fixup-dep',
            'flavour/$dep.koutline',
            'flavour/$dep.fixup',
            'shared/$dep.koutline',
            '--fixup-dep-digests',
            'flavour/$dep.koutline',
            'shared/$dep.klib',
          ],
        ]);
        _compile(request(name, 'direct', defines));
        markers[name] = _text('flavour/$name.fixup').trim();
        for (final tree in ['kmod', 'koutline', 'klib']) {
          expect(
            _sameTree('flavour/$name.$tree', 'direct/$name.$tree'),
            isTrue,
            reason: '$name.$tree for $defines',
          );
        }
        expect(
          _text('flavour/$name.excluded'),
          _text('direct/$name.excluded'),
          reason: name,
        );
      }
      return markers;
    }

    /// What the program linked from `flavour`'s modules prints.
    String run(List<String> defines) {
      _compile([
        ..._entryArgs(
          'app/main.dart',
          deps: ['reader', 'user', 'bystander'],
          out: 'flavour',
        ),
        ...defines,
      ]);
      return _lines(
        _runLinked('flavour/entry.kmod', [
          for (final String name in ['reader', 'user', 'bystander'])
            'flavour/$name.kmod',
        ]),
      );
    }

    test('a compile records each key it reads, with the value it saw', () {
      shared();
      final reader =
          jsonDecode(_text('shared/reader.env')) as Map<String, dynamic>;
      expect(reader['all'], isFalse);
      expect(reader['read'], containsPair('API', null));
      expect(reader['read'], containsPair('X', null));
      for (final name in ['user', 'bystander']) {
        final record =
            jsonDecode(_text('shared/$name.env')) as Map<String, dynamic>;
        expect(record['all'], isFalse, reason: name);
        expect(
          (record['read'] as Map).keys,
          isNot(anyOf(contains('API'), contains('X'))),
          reason: name,
        );
      }
    });

    test('compiles again a module that reads a key the flavour sets, and '
        'one that folds its constant; copies the others', () {
      shared();
      expect(fixUp(['-DAPI=qa']), {
        'reader': 'compiled',
        'user': 'compiled',
        'bystander': 'copied',
      });
      expect(run(['-DAPI=qa']), 'api=qa x=false 4\n');
    });

    test('does the same for web modules', () {
      web = true;
      shared();
      final String none = _text('shared/user.kmod/0.js');
      expect(none, contains('api=none x=false'));
      expect(fixUp(['-DAPI=qa']), {
        'reader': 'compiled',
        'user': 'compiled',
        'bystander': 'copied',
      });
      expect(_text('flavour/user.kmod/0.js'), contains('api=qa x=false'));
      expect(fixUp(['-DAPI=none']), {
        'reader': 'compiled-same',
        'user': 'copied',
        'bystander': 'copied',
      });
      expect(_text('flavour/user.kmod/0.js'), none);
    });

    test('compiles again a module whose bool.hasEnvironment the flavour '
        'answers otherwise', () {
      shared();
      expect(fixUp(['-DX=']), {
        'reader': 'compiled',
        'user': 'compiled',
        'bystander': 'copied',
      });
      expect(run(['-DX=']), 'api=none x=true 4\n');
    });

    test('a module compiled again to the shared bytes leaves its dependants '
        'copied', () {
      shared();
      // `API`'s default, set: `reader` reads it, and compiles to the same.
      expect(fixUp(['-DAPI=none']), {
        'reader': 'compiled-same',
        'user': 'copied',
        'bystander': 'copied',
      });
      expect(run(['-DAPI=none']), 'api=none x=false 4\n');
    });

    test('copies every module when the flavour sets only keys no module '
        'reads, byte for byte what each compiles to', () {
      shared();
      expect(fixUp(['-DOTHER=1']), {
        'reader': 'copied',
        'user': 'copied',
        'bystander': 'copied',
      });
      expect(run(['-DOTHER=1']), 'api=none x=false 4\n');
    });

    test('a worker records what a compile reads on a state it reuses, and '
        'on a module it keeps', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=2'],
      );
      // `reader` (two sources) is a kept module, compiled twice, the second
      // time reusing every library; `bystander` (one source) starts the
      // shared state.
      for (final (int i, String name) in [
        'reader',
        'reader',
        'bystander',
      ].indexed) {
        final ({int exitCode, String output}) result = await worker.request([
          ...request(name, 'w', []),
          '--output-env-record',
          'w/$name.$i.env',
        ]);
        expect(result.exitCode, 0, reason: result.output);
      }
      for (final i in [0, 1]) {
        final record =
            jsonDecode(_text('w/reader.$i.env')) as Map<String, dynamic>;
        expect(record['all'], isFalse, reason: '$i');
        expect(record['read'], containsPair('API', null), reason: '$i');
      }
      // `user` (one source) compiles on the shared state `bystander`
      // started, which holds an equal environment: the front end reads the
      // map of that state.
      final ({int exitCode, String output}) user = await worker.request([
        ...request('user', 'w', []),
        '--output-env-record',
        'w/user.env',
      ]);
      expect(user.exitCode, 0, reason: user.output);
      expect(
        (jsonDecode(_text('w/user.env')) as Map<String, dynamic>)['all'],
        isFalse,
      );
      expect(await worker.close(), 0);
    });
  });

  group("a flavour's fix-up of modules without library digests", () {
    // `sdk` stands for `package:flutter`: a barrel, a library whose constant
    // reads the environment, one whose function reads it, and libraries that read nothing. No module writes
    // digests, as those of a lock do not. `through` re-exports the barrel.
    setUp(() {
      _write('sdk/lib/sdk.dart', """
export 'src/flavor.dart';
export 'src/hidden.dart';
export 'src/style.dart';
export 'src/widgets.dart';
""");
      _write('sdk/lib/src/flavor.dart', """
const String? appFlavor = bool.hasEnvironment('FLAVOR')
    ? String.fromEnvironment('FLAVOR')
    : null;
""");
      _write('sdk/lib/src/style.dart', r"""
import 'flavor.dart';

class Style {
  const Style() : name = appFlavor ?? 'plain';

  final String name;
}

mixin Named {
  String get named => 'named ${appFlavor ?? 'none'}';
}

class Titled {
  Titled({this.title = appFlavor ?? 'untitled'});

  final String title;
}
""");
      _write('sdk/lib/src/hidden.dart', """
int hidden() => const String.fromEnvironment('BODY').length;
""");
      _write('sdk/lib/src/widgets.dart', '''
class Widget {
  const Widget(this.size);

  final int size;
}
''');
      _write('through/lib/through.dart', """
export 'package:sdk/sdk.dart';

int own() => 1;
""");
      _write('pub/lib/pub.dart', r"""
import 'package:sdk/sdk.dart';

const String pubFlavor = 'pub $appFlavor';
""");
      _write('pub/lib/plain.dart', 'int plain() => 7;\n');
      _write('pub/lib/label.dart', r"""
import 'package:sdk/sdk.dart';

class Label {
  const Label() : text = 'label ${appFlavor ?? 'none'}';

  final String text;
}
""");
      _write('page/lib/page.dart', """
import 'package:sdk/sdk.dart';

const Widget page = Widget(3);
int hiddenSize() => hidden();
""");
      _write('far_page/lib/far_page.dart', """
import 'package:through/through.dart';

const Widget farPage = Widget(4);
""");
      _write('direct_reader/lib/direct_reader.dart', """
import 'package:sdk/sdk.dart';

String? direct() => appFlavor;
""");
      _write('far_reader/lib/far_reader.dart', """
import 'package:through/through.dart';

String? far() => appFlavor;
""");
      _write('styled/lib/styled.dart', """
import 'package:sdk/sdk.dart';

const style = Style();
""");
      _write('mixed/lib/mixed.dart', """
import 'package:sdk/sdk.dart';

class Mixed with Named {}
""");
      _write('defaults/lib/defaults.dart', """
import 'package:sdk/sdk.dart';

class SubTitled extends Titled {
  SubTitled({super.title});
}
""");
      _write('pub_label/lib/pub_label.dart', """
import 'package:pub/label.dart';

const label = Label();
""");
      _write('pub_reader/lib/pub_reader.dart', """
import 'package:pub/pub.dart';

const String folded = pubFlavor;
""");
      _write('pub_user/lib/pub_user.dart', """
import 'package:pub/plain.dart';

int eight() => plain() + 1;
""");
      _write('app/main.dart', r"""
import 'package:defaults/defaults.dart';
import 'package:direct_reader/direct_reader.dart';
import 'package:far_page/far_page.dart';
import 'package:far_reader/far_reader.dart';
import 'package:mixed/mixed.dart';
import 'package:page/page.dart';
import 'package:pub_label/pub_label.dart';
import 'package:pub_reader/pub_reader.dart';
import 'package:pub_user/pub_user.dart';
import 'package:styled/styled.dart';

void main() => print(
  '${direct()} ${far()} ${style.name} ${Mixed().named} $folded '
  '${label.text} ${SubTitled().title} '
  '${page.size} ${farPage.size} ${eight()} ${hiddenSize()}',
);
""");
    });

    const modules = {
      'sdk': <String>[],
      'through': ['sdk'],
      'pub': ['sdk'],
      'page': ['sdk'],
      'far_page': ['through', 'sdk'],
      'direct_reader': ['sdk'],
      'far_reader': ['through', 'sdk'],
      'styled': ['sdk'],
      'mixed': ['sdk'],
      'defaults': ['sdk'],
      'pub_label': ['pub', 'sdk'],
      'pub_reader': ['pub', 'sdk'],
      'pub_user': ['pub', 'sdk'],
    };

    void shared() {
      for (final String name in modules.keys) {
        _compile([
          ..._moduleArgs(name, deps: modules[name]!, out: 'shared'),
          '--output-env-record',
          'shared/$name.env',
        ]);
      }
    }

    /// Fixes each module up for [defines], checks that the outputs are those
    /// of a compile without sharing, and returns the modules compiled again.
    Set<String> compiledAgain(List<String> defines) {
      final again = <String>{};
      for (final String name in modules.keys) {
        _compile([
          ..._moduleArgs(name, deps: modules[name]!, out: 'flavour'),
          ...defines,
          '--fixup-of',
          'shared/$name.kmod',
          'shared/$name.koutline',
          'shared/$name.excluded',
          'shared/$name.unused',
          'shared/$name.env',
          '',
          '--fixup-marker',
          'flavour/$name.fixup',
          for (final String dep in modules[name]!) ...[
            '--fixup-dep',
            'flavour/$dep.koutline',
            'flavour/$dep.fixup',
            'shared/$dep.koutline',
          ],
        ]);
        _compile([
          ..._moduleArgs(name, deps: modules[name]!, out: 'direct'),
          ...defines,
        ]);
        if (_text('flavour/$name.fixup').trim() != 'copied') again.add(name);
        for (final tree in ['kmod', 'koutline']) {
          expect(
            _sameTree('flavour/$name.$tree', 'direct/$name.$tree'),
            isTrue,
            reason: '$name.$tree for $defines',
          );
        }
      }
      return again;
    }

    String run(List<String> defines) {
      _compile([
        ..._entryArgs(
          'app/main.dart',
          deps: modules.keys.toList(),
          out: 'flavour',
        ),
        ...defines,
      ]);
      return _lines(
        _runLinked('flavour/entry.kmod', [
          for (final String name in modules.keys) 'flavour/$name.kmod',
        ]),
      );
    }

    test('compiles again what reads the flavour, itself, through a '
        're-export, a constant, a mixin, a default value or a package in '
        'between, and copies what uses other libraries', () {
      shared();
      expect(compiledAgain(['-DFLAVOR=qa']), {
        'sdk',
        'pub',
        'direct_reader',
        'far_reader',
        'styled',
        'mixed',
        'defaults',
        'pub_label',
        'pub_reader',
      });
      expect(
        run(['-DFLAVOR=qa']),
        'qa qa qa named qa pub qa label qa qa 3 4 8 0\n',
      );
    });

    test('copies every dependant when only a body reads what the flavour '
        'sets', () {
      shared();
      expect(compiledAgain(['-DBODY=four']), {'sdk'});
      expect(
        run(['-DBODY=four']),
        'null null plain named none pub null label none untitled 3 4 8 4\n',
      );
    });

    test('a record or a marker that does not say more counts as the whole '
        'module, and so does a change that no library has', () {
      void changeRecord(
        String name,
        void Function(Map<String, dynamic> record) change,
      ) {
        final record =
            jsonDecode(_text('shared/$name.env')) as Map<String, dynamic>;
        change(record);
        _write('shared/$name.env', jsonEncode(record));
      }

      // `pub_user` has no other dependency compiled again that it uses.
      final Set<String> users = modules.keys.toSet().difference({'pub_user'});
      shared();
      final String record = _text('shared/sdk.env');
      changeRecord('sdk', (record) {
        record.remove('exports');
      });
      expect(compiledAgain(['-DFLAVOR=qa']), users);
      expect(_text('flavour/sdk.fixup'), 'compiled\n');

      _write('shared/sdk.env', record);
      changeRecord(
        'sdk',
        (record) => (record['exports'] as Map<String, dynamic>)[''] = 'other',
      );
      expect(compiledAgain(['-DFLAVOR=qa']), users);

      _write('shared/sdk.env', record);
      changeRecord('page', (record) {
        record.remove('uses');
      });
      expect(compiledAgain(['-DFLAVOR=qa']), contains('page'));
    });
  });

  group("a flavour's fix-up and what the record says", () {
    // `low` reads the flavour; `closed` carries its outline to `user`.
    setUp(() {
      _write('low/lib/low.dart', """
class K {
  const K([this.v = const String.fromEnvironment('FLAVOR')]);

  final String v;
}
""");
      _write('low/lib/plain.dart', 'int plain() => 1;\n');
      _write('mid/lib/mid.dart', """
import 'package:low/low.dart';

typedef Alias = K;
""");
      _write('user/lib/user.dart', """
import 'package:mid/mid.dart';

const folded = Alias();
""");
      _write('by/lib/by.dart', """
import 'package:low/plain.dart';

int two() => plain() + 1;
""");
    });

    /// The compile of [name] into [out], where the modules of [digests] write
    /// library digests.
    List<String> request(
      String name,
      List<String> deps,
      String out,
      List<String> extra,
      Set<String> digests,
    ) => [
      if (digests.contains(name))
        ..._digestArgs(name, deps: deps, out: out)
      else
        ..._moduleArgs(name, deps: deps, out: out),
      for (final String dep in deps.where(digests.contains)) ...[
        '--input-library-digests',
        '$out/$dep.koutline',
        '$out/$dep.klib',
      ],
      ...extra,
    ];

    void share(
      String name,
      List<String> deps, {
      List<String> extra = const [],
      Set<String> digests = const {},
    }) => _compile([
      ...request(name, deps, 'shared', extra, digests),
      '--output-env-record',
      'shared/$name.env',
    ]);

    /// The fix-up of [name], whose bytes have to be a direct compile's; the
    /// first line of its marker, and what it writes to the log.
    ({String marker, String log}) fixUp(
      String name,
      List<String> deps, {
      List<String> extra = const [],
      Set<String> digests = const {},
    }) {
      final ProcessResult result = _run([
        ...request(name, deps, 'flavour', extra, digests),
        '-DFLAVOR=qa',
        '--fixup-of',
        'shared/$name.kmod',
        'shared/$name.koutline',
        'shared/$name.excluded',
        'shared/$name.unused',
        'shared/$name.env',
        if (digests.contains(name)) 'shared/$name.klib' else '',
        '--fixup-marker',
        'flavour/$name.fixup',
        for (final String dep in deps) ...[
          '--fixup-dep',
          'flavour/$dep.koutline',
          'flavour/$dep.fixup',
          'shared/$dep.koutline',
          if (digests.contains(dep)) ...[
            '--fixup-dep-digests',
            'flavour/$dep.koutline',
            'shared/$dep.klib',
          ],
        ],
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      _compile([
        ...request(name, deps, 'direct', extra, digests),
        '-DFLAVOR=qa',
      ]);
      for (final tree in ['kmod', 'koutline']) {
        expect(
          _sameTree('flavour/$name.$tree', 'direct/$name.$tree'),
          isTrue,
          reason: '$name.$tree',
        );
      }
      return (
        marker: _text('flavour/$name.fixup').split('\n').first,
        log: '${result.stderr}',
      );
    }

    test('a module a declared one carries counts as all of that one', () {
      const closed = ['--write-closure'];
      share('low', [], extra: closed);
      share('mid', ['low'], extra: closed);
      share('user', ['mid'], extra: closed);
      fixUp('low', [], extra: closed);
      fixUp('mid', ['low'], extra: closed);
      // `mid`'s own library is the same: only the outline it carries is not.
      expect(_text('flavour/mid.fixup'), 'compiled\n[]\n');
      expect(fixUp('user', ['mid'], extra: closed).marker, 'compiled');
    });

    test('a library the module only imports counts, and so does every '
        'library when the text of a source is not known', () {
      // Stricter than it has to be: neither changes a byte.
      _write('by/lib/imports.dart', "import 'package:low/low.dart';\n");
      share('low', []);
      share('by', ['low']);
      fixUp('low', []);
      expect(fixUp('by', ['low']).marker, 'compiled-same');

      _write('by/lib/imports.dart', '');
      share('by', ['low']);
      expect(fixUp('by', ['low']).marker, 'compiled-same');

      _write('by/lib/imports.dart', '// Text.\n');
      share('by', ['low']);
      expect(fixUp('by', ['low']).marker, 'copied');
    });

    // What `ex` declares beside a library that exports the one the flavour
    // changes, and what becomes of it.
    const exporters = {
      'a chain of exports': (
        {'more.dart': "export 'exports.dart';\nint three() => 3;\n"},
        'copied',
      ),
      'a name the exporter declares itself': (
        {'exports.dart': "export 'package:low/low.dart';\nclass K {}\n"},
        'copied',
      ),
      'a name that is hidden': (
        {'exports.dart': "export 'package:low/low.dart' hide K;\n"},
        'compiled-same',
      ),
      'an import in the same library': (
        {
          'exports.dart':
              "import 'package:low/low.dart';\n"
              "export 'package:low/low.dart';\n",
        },
        'compiled-same',
      ),
      'an import in another library': (
        {'more.dart': "import 'package:low/low.dart' as low;\n"},
        'compiled-same',
      ),
      'a name looked up through the export': (
        {'more.dart': "import 'exports.dart';\nconst k = K();\n"},
        'compiled',
      ),
      'a constant looked up through the export': (
        {'more.dart': "import 'exports.dart';\nconst f = flavour;\n"},
        'compiled',
      ),
      'a class by another name': (
        {
          'more.dart':
              "import 'package:mid/mid.dart';\nconst folded = Alias();\n",
        },
        'compiled',
      ),
      'a default value of an inherited constructor': (
        {
          'more.dart':
              "import 'package:mid/sub.dart';\n"
              'class More extends Sub {\n  More([super.v]);\n}\n',
        },
        'compiled',
      ),
      'a signature that only an outline leads to': (
        {
          'more.dart':
              "import 'package:mid/quiet.dart';\n"
              'class More implements Quiet {\n'
              '  noSuchMethod(invocation) => 1;\n}\n',
        },
        'compiled',
      ),
      'an extension that no call here applies': (
        {'more.dart': "export 'package:low/joined.dart';\n"},
        'compiled-same',
      ),
      'an extension that applies without its name': (
        {
          'more.dart':
              "import 'package:low/joined.dart';\n"
              "import 'package:mid/sub.dart';\n"
              'Object joined(Sub a) => a + a;\n',
        },
        'compiled-same',
      ),
      "a type that only an extension's member leads to": (
        {
          'both.dart':
              "export 'package:low/wrapped.dart';\n"
              "export 'package:low/wraps.dart';\n",
          'more.dart':
              "import 'both.dart';\nbool one(int o) => o.wrap() == .one;\n",
        },
        'compiled',
      ),
    };
    for (final digests in const [
      <String>{},
      {'low', 'mid'},
    ]) {
      for (final MapEntry(key: what, value: (files, marker))
          in exporters.entries) {
        test('a library that is only exported ${marker == 'copied' ? 'does '
                      'not count' : 'counts'} beside $what'
            '${digests.isEmpty ? '' : ', with library digests'}', () {
          _write('low/lib/low.dart', """
const flavour = String.fromEnvironment('FLAVOR');

class K {
  const K([this.v = flavour]);

  final String v;
}

class Base {
  String text([String x = flavour]) => x;
}
""");
          _write('mid/lib/quiet.dart', """
import 'package:low/low.dart';

class Quiet extends Base {}
""");
          _write('low/lib/joined.dart', """
import 'low.dart';

extension Joined on K {
  K operator +(K other) => K(v + other.v);
}
""");
          _write('low/lib/wrapped.dart', """
extension type const Wrapped(int v) implements int {
  static const Wrapped one = Wrapped(
    const String.fromEnvironment('FLAVOR') == '' ? 0 : 1,
  );
}
""");
          _write('low/lib/wraps.dart', """
import 'wrapped.dart';

extension Wraps on int {
  Wrapped wrap() => Wrapped(this);
}
""");
          _write('mid/lib/mid.dart', """
import 'package:low/low.dart';

typedef Alias = K;
""");
          _write('mid/lib/sub.dart', """
import 'package:low/low.dart';

class Sub extends K {
  const Sub([super.v]);
}
""");
          _write('ex/lib/exports.dart', "export 'package:low/low.dart';\n");
          files.forEach((file, text) => _write('ex/lib/$file', text));
          share('low', [], digests: digests);
          share('mid', ['low'], digests: digests);
          share('ex', ['mid', 'low'], digests: digests);
          fixUp('low', [], digests: digests);
          fixUp('mid', ['low'], digests: digests);
          expect(fixUp('ex', ['mid', 'low'], digests: digests).marker, marker);
          // An edit can change what it exports, so the library stays an input.
          expect(
            _unused('ex', out: 'shared'),
            isNot(contains(startsWith('shared/low.klib/low/lib/low.dart'))),
          );
        });
      }
    }

    test('a constant that an extension adds to a class counts', () {
      // Off in every Dart version so far.
      const extra = ['--enable-experiment=static-extensions'];
      _write('low/lib/plain.dart', 'class Plain {}\n');
      _write('low/lib/adds.dart', """
import 'plain.dart';

extension Adds on Plain {
  static const added = String.fromEnvironment('FLAVOR');
}
""");
      _write('mid/lib/mid.dart', "export 'package:low/plain.dart';\n");
      _write('ex/lib/exports.dart', "export 'package:low/adds.dart';\n");
      _write('ex/lib/ex.dart', """
import 'package:mid/mid.dart';

import 'exports.dart';

const own = Plain.added;
""");
      _write('by/lib/by.dart', """
import 'package:ex/exports.dart';
import 'package:mid/mid.dart';

const other = Plain.added;
""");
      const modules = {
        'low': <String>[],
        'mid': ['low'],
        'ex': ['mid', 'low'],
        'by': ['ex', 'mid', 'low'],
      };
      for (final digests in [
        <String>{},
        {'low', 'mid', 'ex'},
      ]) {
        modules.forEach(
          (name, deps) => share(name, deps, extra: extra, digests: digests),
        );
        final Map<String, String> markers = {
          for (final MapEntry(key: name, value: deps) in modules.entries)
            name: fixUp(name, deps, extra: extra, digests: digests).marker,
        };
        expect(markers['ex'], 'compiled', reason: '$digests');
        expect(markers['by'], 'compiled', reason: '$digests');
        // The constant is folded, so an edit of it changes the module too.
        for (final name in ['ex', 'by']) {
          expect(
            _unused(name, out: 'shared'),
            isNot(contains(startsWith('shared/low.klib/low/lib/adds.dart'))),
            reason: name,
          );
        }
      }
    });

    test('a library beside one that is only exported counts', () {
      _write('low/lib/plain.dart', """
int plain([int x = const String.fromEnvironment('FLAVOR').length]) => x;
const size = String.fromEnvironment('FLAVOR') == '' ? 0 : 1;
""");
      _write('by/lib/exports.dart', "export 'package:low/low.dart';\n");
      _write('by/lib/by.dart', """
import 'package:low/plain.dart';

const two = size + 1;
""");
      for (final digests in const [
        <String>{},
        {'low'},
      ]) {
        share('low', [], digests: digests);
        share('by', ['low'], digests: digests);
        fixUp('low', [], digests: digests);
        expect(
          fixUp('by', ['low'], digests: digests).marker,
          'compiled',
          reason: '$digests',
        );
      }
    });

    test('a module that is carried counts when its library is only '
        'exported', () {
      const closed = ['--write-closure'];
      _write('ex/lib/ex.dart', "export 'package:low/low.dart';\n");
      share('low', [], extra: closed);
      share('mid', ['low'], extra: closed);
      share('ex', ['mid'], extra: closed);
      fixUp('low', [], extra: closed);
      fixUp('mid', ['low'], extra: closed);
      expect(fixUp('ex', ['mid'], extra: closed).marker, isNot('copied'));
    });

    test('a source that is left out for another reason counts for every '
        'dependant', () {
      _write('low/lib/unfit.dart', "import 'dart:js_interop';\n");
      share('low', []);
      share('by', ['low']);
      // No flavour does this.
      _write('low/lib/unfit.dart', "import 'dart:html';\n");
      fixUp('low', []);
      expect(_text('flavour/low.fixup'), contains('["",'));
      expect(fixUp('by', ['low']).marker, 'compiled-same');
    });

    test('a damaged record or marker, or one of another compiler, compiles '
        'and says so in the log', () {
      share('low', []);
      share('by', ['low']);
      expect(fixUp('low', []).marker, 'compiled');
      final ({String marker, String log}) fine = fixUp('by', ['low']);
      expect(fine.marker, 'copied');
      expect(fine.log, isNot(contains('damaged')));

      final String record = _text('shared/by.env');
      for (final String text in [
        '',
        '[]',
        record.substring(0, record.length ~/ 2),
        record.replaceFirst('"version":1', '"version":2'),
        record.replaceFirst('"version":1,', ''),
        record.replaceFirst('"uses":{', '"uses":"","was":{'),
      ]) {
        expect(text, isNot(record));
        _write('shared/by.env', text);
        final ({String marker, String log}) again = fixUp('by', ['low']);
        expect(again.marker, 'compiled-same', reason: text);
        expect(again.log, contains('shared/by.env is damaged'), reason: text);
      }
      _write('shared/by.env', record);

      final String marker = _text('flavour/low.fixup');
      for (final text in ['', 'compiled-v2\n', 'copied-v2\n']) {
        _write('flavour/low.fixup', text);
        final ({String marker, String log}) again = fixUp('by', ['low']);
        expect(again.marker, 'compiled-same', reason: text);
        expect(again.log, contains('low.fixup is damaged'), reason: text);
      }
      for (final String text in [
        marker.substring(0, marker.length - 4),
        'compiled\n',
        'compiled\n{}\n',
        'compiled\n[1]\n',
      ]) {
        _write('flavour/low.fixup', text);
        expect(fixUp('by', ['low']).marker, 'compiled-same', reason: text);
      }
      _write('flavour/low.fixup', marker);
      expect(fixUp('by', ['low']).marker, 'copied');

      // Its own record tells dependants what changed: without it, all did.
      _write('shared/low.env', '{}');
      expect(fixUp('low', []).marker, 'compiled');
      expect(_text('flavour/low.fixup'), 'compiled\n');
    });
  });

  group("a flavour's fix-up that writes notes", () {
    // `reader` reads the environment, and `user` folds it and a constant of
    // `plain`, which reads nothing. `bystander` uses a library of `reader` that
    // reads nothing. So `user` is compiled against a module that is a note and
    // one that is not, and `plain` comes before `reader`, where the shared
    // outline of `plain` comes after the flavour's of `reader`.
    const modules = {
      'plain': <String>[],
      'reader': <String>[],
      'user': ['plain', 'reader'],
      'bystander': ['reader'],
    };

    setUp(() {
      _write('plain/lib/plain.dart', "const String plain = 'plain';\n");
      _write('reader/lib/reader.dart', """
const String api = String.fromEnvironment('API', defaultValue: 'none');
const String flavor = String.fromEnvironment('FLUTTER_APP_FLAVOR');
""");
      _write('reader/lib/tools.dart', 'int twice(int x) => x * 2;\n');
      _write('user/lib/user.dart', r"""
import 'package:plain/plain.dart';
import 'package:reader/reader.dart';

const String banner = '$plain api=$api flavor=$flavor';
""");
      _write('bystander/lib/bystander.dart', """
import 'package:reader/tools.dart';

int four() => twice(2);
""");
      _write('app/main.dart', r"""
import 'package:bystander/bystander.dart';
import 'package:plain/plain.dart';
import 'package:user/user.dart';

const String shown = '$plain, $banner';

void main() => print('$shown ${four()}');
""");
    });

    List<String> request(String name, String out, {bool web = false}) {
      final List<String> args = _digestArgs(
        name,
        deps: modules[name]!,
        digestDeps: modules[name]!,
        out: out,
      );
      return web ? _forWeb(args) : args;
    }

    void share({bool web = false}) {
      for (final String name in modules.keys) {
        _compile([
          ...request(name, 'shared', web: web),
          '--output-env-record',
          'shared/$name.env',
        ]);
      }
    }

    /// The fix-up of [name] for [defines] into [out].
    List<String> fixUpArgs(
      String name,
      String out,
      List<String> defines, {
      bool note = true,
      bool web = false,
    }) => [
      ...request(name, out, web: web),
      ...defines,
      '--fixup-of',
      for (final output in const [
        'kmod',
        'koutline',
        'excluded',
        'unused',
        'env',
        'klib',
      ])
        'shared/$name.$output',
      '--fixup-marker',
      '$out/$name.fixup',
      if (note) '--fixup-note',
      for (final String dep in modules[name]!) ...[
        '--fixup-dep',
        '$out/$dep.koutline',
        '$out/$dep.fixup',
        'shared/$dep.koutline',
        '--fixup-dep-digests',
        '$out/$dep.koutline',
        'shared/$dep.klib',
      ],
    ];

    /// Fixes each module up for [defines] into `flavour`, with notes, and
    /// into `copies`, without, and returns the marker of each.
    Map<String, String> fixUp(List<String> defines, {bool web = false}) => {
      for (final String name in modules.keys)
        name: () {
          _compile(fixUpArgs(name, 'flavour', defines, web: web));
          _compile(fixUpArgs(name, 'copies', defines, note: false, web: web));
          expect(
            _text('flavour/$name.fixup'),
            _text('copies/$name.fixup'),
            reason: name,
          );
          return _text('flavour/$name.fixup').split('\n').first;
        }(),
    };

    /// The pairs of a flavour's outline and the shared one.
    List<String> sharedOutlines([Iterable<String>? names]) => [
      for (final String name in names ?? modules.keys) ...[
        '--shared-outline',
        'flavour/$name.koutline',
        'shared/$name.koutline',
      ],
    ];

    List<String> entry(String out, List<String> defines) => [
      ..._entryArgs('app/main.dart', deps: modules.keys.toList(), out: out),
      ...defines,
    ];

    /// Links [out]'s program with [cache], as a request of a worker when
    /// [digests], and returns its exit code and what it says.
    ({int code, String log}) link(
      String out, {
      KernelLinkCache? cache,
      bool notes = false,
      bool digests = false,
      Map<String, String> shared = const {},
    }) {
      final sink = StringBuffer();
      final int code = linkOne(
        [
          '${_ws.path}/$out.dill',
          '${_ws.path}/$out/entry.kmod',
          for (final String name in modules.keys) '${_ws.path}/$out/$name.kmod',
          if (notes)
            for (final String name in modules.keys) ...[
              '--shared-module',
              '${_ws.path}/$out/$name.kmod',
              '${_ws.path}/shared/${shared[name] ?? name}.kmod',
            ],
        ],
        cache: cache ?? KernelLinkCache(),
        inputs: digests
            ? {
                for (final MapEntry(:key, :value) in _sent([
                  out,
                  'shared',
                ]).entries)
                  '${_ws.path}/$key': value,
              }
            : null,
        errSink: sink,
      );
      return (code: code, log: '$sink');
    }

    /// Whether [dir] is a note and nothing else.
    bool isNote(String dir) => '${_tree(dir).keys}' == '($sameNoteName)';

    for (final (String app, List<String> defines, Set<String> again) in const [
      ('without defines', <String>[], <String>{}),
      (
        'with a define that one package reads',
        ['-DAPI=qa'],
        {'reader', 'user'},
      ),
      ('with a flavor', ['-DFLUTTER_APP_FLAVOR=dev'], {'reader', 'user'}),
    ]) {
      test('a program linked through them is byte for byte the one linked '
          'from copies, for an app $app', () {
        share();
        final Map<String, String> markers = fixUp(defines);
        expect({
          for (final MapEntry(:key, :value) in markers.entries)
            if (value == 'compiled') key,
        }, again);
        for (final String name in modules.keys) {
          for (final tree in ['kmod', 'koutline', 'klib']) {
            expect(
              isNote('flavour/$name.$tree'),
              !again.contains(name),
              reason: '$name.$tree',
            );
            expect(isNote('copies/$name.$tree'), isFalse);
            expect(
              _sameTree(
                isNote('flavour/$name.$tree')
                    ? 'shared/$name.$tree'
                    : 'flavour/$name.$tree',
                'copies/$name.$tree',
              ),
              isTrue,
              reason: '$name.$tree',
            );
          }
          expect(
            _text('flavour/$name.excluded'),
            _text('copies/$name.excluded'),
          );
        }

        _compile(entry('copies', defines));
        _compile([...entry('flavour', defines), ...sharedOutlines()]);
        expect(_sameTree('flavour/entry.kmod', 'copies/entry.kmod'), isTrue);
        expect(link('copies'), (code: 0, log: ''));
        final List<int> copies = _read('copies.dill');
        final cache = KernelLinkCache();
        for (final digests in [false, true, true]) {
          expect(link('flavour', cache: cache, notes: true, digests: digests), (
            code: 0,
            log: '',
          ));
          expect(_sameBytes(_read('flavour.dill'), copies), isTrue);
        }
      });
    }

    test('does the same for web modules', () {
      share(web: true);
      expect(fixUp(['-DAPI=qa'], web: true), {
        'plain': 'copied',
        'reader': 'compiled',
        'user': 'compiled',
        'bystander': 'copied',
      });
      for (final String name in modules.keys) {
        final bool copied = const {'plain', 'bystander'}.contains(name);
        for (final tree in ['kmod', 'koutline', 'klib']) {
          expect(isNote('flavour/$name.$tree'), copied, reason: '$name.$tree');
          expect(
            _sameTree(
              copied ? 'shared/$name.$tree' : 'flavour/$name.$tree',
              'copies/$name.$tree',
            ),
            isTrue,
            reason: '$name.$tree',
          );
        }
      }
    });

    test('a module compiled again to the shared bytes is a note, and what an '
        'action before left in its place is gone', () {
      share();
      expect(fixUp(['-DAPI=qa'])['reader'], 'compiled');
      expect(isNote('flavour/reader.kmod'), isFalse);
      // `API`'s default: `reader` reads it, and compiles to the same.
      expect(fixUp(['-DAPI=none'])['reader'], 'compiled-same');
      for (final tree in ['kmod', 'koutline', 'klib']) {
        expect(isNote('flavour/reader.$tree'), isTrue, reason: tree);
      }
      fixUp(['-DAPI=qa']);
      for (final tree in ['kmod', 'koutline', 'klib']) {
        expect(
          _sameTree('flavour/reader.$tree', 'copies/reader.$tree'),
          isTrue,
          reason: tree,
        );
      }
    });

    test('an edit that leaves the outline leaves its note', () {
      share();
      fixUp([]);
      final Map<String, String> before = {
        for (final tree in ['kmod', 'koutline'])
          tree: _text('flavour/bystander.$tree/$sameNoteName'),
      };
      _edit('bystander/lib/bystander.dart', 'twice(2)', 'twice(3)');
      share();
      fixUp([]);
      expect(
        _text('flavour/bystander.koutline/$sameNoteName'),
        before['koutline'],
      );
      expect(
        _text('flavour/bystander.kmod/$sameNoteName'),
        isNot(before['kmod']),
      );
    });

    test('the unused inputs name the shared outline with its note, and one '
        'that no note led to', () {
      share();
      fixUp(['-DAPI=qa']);
      _write('app/main.dart', r"""
import 'package:plain/plain.dart';
import 'package:user/user.dart';

void main() => print('$plain $banner');
""");
      _compile([
        ...entry('flavour', ['-DAPI=qa']),
        ...sharedOutlines(),
      ]);
      final Set<String> unused = _unused('entry', out: 'flavour');
      for (final (String name, :bool flavour, :bool shared) in const [
        // Read through its note.
        ('plain', flavour: false, shared: false),
        // Its own outline, compiled again.
        ('user', flavour: false, shared: true),
        // Not imported, and a note.
        ('bystander', flavour: true, shared: true),
      ]) {
        expect(
          unused.contains('flavour/$name.koutline'),
          flavour,
          reason: name,
        );
        expect(unused.contains('shared/$name.koutline'), shared, reason: name);
      }
    });

    test('a closure file names the shared outlines, whole or below a root', () {
      share();
      fixUp(['-DAPI=qa']);
      _compile(entry('copies', ['-DAPI=qa']));
      final List<String> args = entry('flavour', ['-DAPI=qa']);
      final inline = <String>[];
      for (var i = 0; i < args.length; i++) {
        if (args[i] == '--input-kmod') {
          i++;
        } else {
          inline.add(args[i]);
        }
      }
      String closure(String Function(String path) named) => [
        for (final String name in modules.keys) ...[
          '--input-kmod',
          named('flavour/$name.koutline'),
        ],
        for (final String name in modules.keys) ...[
          '--shared-outline',
          named('flavour/$name.koutline'),
          named('shared/$name.koutline'),
        ],
      ].map((line) => '$line\n').join();
      _write('flavour/entry.closure', closure((path) => path));
      _compile([...inline, '--closure-file', 'flavour/entry.closure']);
      expect(_sameTree('flavour/entry.kmod', 'copies/entry.kmod'), isTrue);

      // As in a sandbox with mapped paths: the closure names no output folder.
      const root = 'bazel-out/cfg/bin';
      for (final dir in ['flavour', 'shared']) {
        for (final MapEntry(key: file, value: bytes) in _tree(dir).entries) {
          File('${_ws.path}/$root/$dir/$file')
            ..parent.createSync(recursive: true)
            ..writeAsBytesSync(bytes);
        }
      }
      _write('$root/entry.closure', closure((path) => '=|bin|$path'));
      _compile([
        ...inline,
        '--closure-file',
        '$root/entry.closure',
        '--closure-root',
        root,
      ]);
      expect(_sameTree('flavour/entry.kmod', 'copies/entry.kmod'), isTrue);
    });

    test('a request without the arguments writes and reads none', () {
      share();
      _compile(fixUpArgs('plain', 'flavour', [], note: false));
      for (final tree in ['kmod', 'koutline', 'klib']) {
        expect(
          _sameTree('flavour/plain.$tree', 'shared/plain.$tree'),
          isTrue,
          reason: tree,
        );
      }
      final ProcessResult result = _run([
        ...request('plain', 'flavour'),
        '--fixup-note',
      ]);
      expect(result.exitCode, 64);
      expect('${result.stderr}', contains('--fixup-note'));
    });

    group('where the shared module is not the one it means, names both and '
        'writes nothing:', () {
      const defines = ['-DAPI=qa'];

      /// Each damage, by its name: what it does to the shared directory
      /// [shared] or to the [note], given the files in [shared].
      final faults = <String, void Function(String shared, String note)>{
        'it is missing': (shared, note) =>
            Directory('${_ws.path}/$shared').deleteSync(recursive: true),
        'a file of it is missing': (shared, note) => File(
          '${_ws.path}/$shared/${_tree(shared).keys.firstWhere((f) => f != 'index.json')}',
        ).deleteSync(),
        'a byte of it is another': (shared, note) {
          final String file = _tree(shared).keys
              .firstWhere((f) => f != 'index.json');
          final List<int> bytes = [..._read('$shared/$file')];
          bytes[bytes.length ~/ 2] ^= 1;
          File('${_ws.path}/$shared/$file').writeAsBytesSync(bytes);
        },
        'its index is cut short': (shared, note) => _write(
          '$shared/index.json',
          _text('$shared/index.json').trimRight(),
        ),
        'another compiler wrote it': (shared, note) {
          // Another SDK's kernels have another number in their header.
          for (final MapEntry(key: file, value: bytes) in _tree(
            shared,
          ).entries) {
            if (!file.endsWith('.dill')) continue;
            File('${_ws.path}/$shared/$file')
                .writeAsBytesSync([...bytes]..[7] ^= 1);
          }
        },
        'the note is cut short': (shared, note) => _write(
          '$note/$sameNoteName',
          _text('$note/$sameNoteName').substring(0, 20),
        ),
        'the note is of another version': (shared, note) =>
            _edit('$note/$sameNoteName', '"version":1', '"version":2'),
      };

      for (final MapEntry(key: fault, value: damage) in faults.entries) {
        test('$fault, in a compile', () async {
          share();
          fixUp(defines);
          damage('shared/plain.koutline', 'flavour/plain.koutline');
          final tops = ['flavour', 'shared', 'app', 'user'];
          final _Worker worker = await _Worker.start();
          for (final List<String> args in [
            [...entry('flavour', defines), ...sharedOutlines()],
            fixUpArgs('user', 'flavour', defines),
          ]) {
            final ProcessResult alone = _run(args);
            final ({int exitCode, String output}) asked = await worker.request(
              args,
              inputs: _sent(tops),
            );
            for (final (int code, String log) in [
              (alone.exitCode, '${alone.stderr}'),
              (asked.exitCode, asked.output),
            ]) {
              expect(code, isNot(0), reason: log);
              expect(log, contains('flavour/plain.koutline/$sameNoteName'));
              expect(log, contains('shared/plain.koutline'));
            }
          }
          expect(
            Directory('${_ws.path}/flavour/entry.kmod').existsSync(),
            isFalse,
          );
          await worker.close();
        });

        test('$fault, in a link', () {
          share();
          fixUp(defines);
          _compile([...entry('flavour', defines), ...sharedOutlines()]);
          // A worker that linked the program has all of it in memory.
          final cache = KernelLinkCache();
          expect(link('flavour', cache: cache, notes: true, digests: true), (
            code: 0,
            log: '',
          ));
          File('${_ws.path}/flavour.dill').deleteSync();
          damage('shared/plain.kmod', 'flavour/plain.kmod');
          for (final (KernelLinkCache? cache, bool digests) in [
            (null, false),
            (null, true),
            (cache, true),
          ]) {
            final ({int code, String log}) linked = link(
              'flavour',
              cache: cache,
              notes: true,
              digests: digests,
            );
            expect(linked.code, 1);
            expect(linked.log, contains('flavour/plain.kmod/$sameNoteName'));
            expect(linked.log, contains('shared/plain.kmod'));
            final program = File('${_ws.path}/flavour.dill');
            expect(program.existsSync() ? program.lengthSync() : 0, 0);
          }
        });
      }

      test('it is of another module', () {
        share();
        fixUp(defines);
        final ProcessResult compiled = _run([
          ...entry('flavour', defines),
          ...sharedOutlines(['user', 'reader', 'bystander']),
          '--shared-outline',
          'flavour/plain.koutline',
          'shared/bystander.koutline',
        ]);
        expect(compiled.exitCode, isNot(0));
        expect('${compiled.stderr}', contains('shared/bystander.koutline'));
        expect(
          '${compiled.stderr}',
          contains('flavour/plain.koutline/$sameNoteName'),
        );

        _compile([...entry('flavour', defines), ...sharedOutlines()]);
        final ({int code, String log}) linked = link(
          'flavour',
          notes: true,
          shared: {'plain': 'bystander'},
        );
        expect(linked.code, 1);
        expect(linked.log, contains('flavour/plain.kmod/$sameNoteName'));
        expect(linked.log, contains('shared/bystander.kmod'));
      });

      test('the request does not name it', () async {
        share();
        fixUp(defines);
        final List<String> args = entry('flavour', defines);
        final ProcessResult alone = _run(args);
        final _Worker worker = await _Worker.start();
        final ({int exitCode, String output}) asked = await worker.request(
          args,
          inputs: _sent(['flavour', 'app']),
        );
        await worker.close();
        for (final (int code, String log) in [
          (alone.exitCode, '${alone.stderr}'),
          (asked.exitCode, asked.output),
        ]) {
          expect(code, isNot(0), reason: log);
          expect(log, contains('flavour/plain.koutline/$sameNoteName'));
          expect(log, contains('does not name the shared one'));
        }

        _compile([...args, ...sharedOutlines()]);
        final ({int code, String log}) linked = link('flavour');
        expect(linked.code, 1);
        expect(linked.log, contains('flavour/plain.kmod/$sameNoteName'));
        expect(linked.log, contains('does not name the shared one'));
      });
    });
  });

  group("a flavour's fix-up in random programs", () {
    // Two flavours over one shared compile. Outputs stay between the edits,
    // and an action runs again only when Bazel would run it: when an input
    // changed that its unused-inputs list does not name. Each module then has
    // to be what a compile without sharing writes. Each flavour is built twice,
    // once with copies and once with notes, which then name the shared module
    // that has to be it; and the program that links from the notes has to be
    // the one that links from the modules compiled without sharing.
    const flavours = {
      'one': ['-DA=5'],
      'two': ['-DA=1', '-DB=7'],
    };

    String digestOf(String path) => [
      if (FileSystemEntity.isDirectorySync('${_ws.path}/$path'))
        for (final MapEntry(key: file, value: bytes) in _tree(path).entries)
          '$file ${sha256Of(Uint8List.fromList(bytes)).join()}'
      else
        sha256Of(_read(path)).join(),
    ].join(' ');

    test('the programs have exports of every kind', () {
      final found = <String, int>{};
      for (var seed = 0; seed < 40; seed++) {
        final series = FlavourSeries(seed);
        for (var step = 0; step < 8; step++) {
          series
            ..step()
            ..shapes.forEach(
              (shape, count) =>
                  found.update(shape, (n) => n + count, ifAbsent: () => count),
            );
        }
      }
      expect(found.keys, hasLength(9));
      expect(found.values, everyElement(greaterThan(20)), reason: '$found');
    });

    for (final (int seed, List<String> flags) in const [
      // Each of these notices when a library that is only exported never counts
      // as used; the first, when what declares a name that a module looks up
      // does not.
      (17, ['--keep-module-min-sources=1', '--keep-edited-min-sources=1']),
      (54, <String>[]),
      (86, ['--keep-module-min-sources=1', '--keep-edited-min-sources=1']),
    ]) {
      test('seed $seed copies no module a flavour changes, after edits too, '
          'in a worker${flags.isEmpty ? '' : ' that keeps modules'}', () async {
        final series = FlavourSeries(seed);
        final Set<String> digests = series.digests;
        final _Worker worker = await _Worker.start(flags: flags);
        final ran =
            <String, ({List<String> args, Map<String, String> inputs})>{};
        final markers = <String>[];
        final log = <String>[];

        /// The files of [module]'s digests in [out], one input each.
        Iterable<String> digestsOf(String out, String module) =>
            digests.contains(module)
            ? [
                for (final String file in _tree('$out/$module.klib').keys)
                  '$out/$module.klib/$file',
              ]
            : const [];

        // The links of a worker that lives as long.
        final links = KernelLinkCache();

        /// The directory that holds what [dir] is, which may be a note.
        String real(String dir, String shared) =>
            File('${_ws.path}/$dir/$sameNoteName').existsSync() ? shared : dir;

        Future<void> run(
          String name,
          List<String> args,
          Iterable<String> inputs, {
          String? unused,
          bool named = false,
        }) async {
          final Map<String, String> now = {
            for (final input in inputs) input: digestOf(input),
          };
          if (ran[name] case (args: final before, inputs: final read)
              when '$before' == '$args' &&
                  read.entries.every((e) => now[e.key] == e.value)) {
            return;
          }
          final ({int exitCode, String output}) result = await worker.request(
            args,
            inputs: named ? _sent(inputs.toList()) : const {},
          );
          expect(result.exitCode, 0, reason: '$name $log: ${result.output}');
          final Set<String> without = unused == null
              ? const {}
              : const LineSplitter().convert(_text(unused)).toSet();
          ran[name] = (
            args: args,
            inputs: {...now}..removeWhere((path, _) => without.contains(path)),
          );
        }

        List<String> request(String name, List<String> deps, String out) => [
          if (digests.contains(name))
            ..._digestArgs(
              name,
              deps: deps,
              digestDeps: deps.where(digests.contains).toList(),
              out: out,
            )
          else ...[
            ..._moduleArgs(name, deps: deps, out: out),
            for (final String dep in deps.where(digests.contains)) ...[
              '--input-library-digests',
              '$out/$dep.koutline',
              '$out/$dep.klib',
            ],
          ],
        ];

        Future<void> build(Iterable<String> built) async {
          final List<String> names = series.names;
          for (final (int i, String name) in names.indexed) {
            final List<String> deps = names.sublist(0, i);
            final List<String> sources = [
              for (final String file in series.files(name).keys)
                '$name/lib/$file',
            ];
            await run(
              'shared $name',
              [
                ...request(name, deps, 'shared'),
                '--output-env-record',
                'shared/$name.env',
              ],
              [
                ...sources,
                for (final String dep in deps) ...[
                  'shared/$dep.koutline',
                  ...digestsOf('shared', dep),
                ],
              ],
              unused: 'shared/$name.unused',
            );
          }
          for (final (String defined, :bool notes) in [
            for (final flavour in built)
              for (final notes in [false, true]) (flavour, notes: notes),
          ]) {
            final flavour = notes ? '$defined-notes' : defined;
            for (final (int i, String name) in names.indexed) {
              final List<String> deps = names.sublist(0, i);
              await run(
                '$flavour $name',
                [
                  ...request(name, deps, flavour),
                  ...flavours[defined]!,
                  if (notes) '--fixup-note',
                  '--fixup-of',
                  for (final String output in const [
                    'kmod',
                    'koutline',
                    'excluded',
                    'unused',
                    'env',
                  ])
                    'shared/$name.$output',
                  if (digests.contains(name)) 'shared/$name.klib' else '',
                  '--fixup-marker',
                  '$flavour/$name.fixup',
                  for (final String dep in deps) ...[
                    '--fixup-dep',
                    '$flavour/$dep.koutline',
                    '$flavour/$dep.fixup',
                    'shared/$dep.koutline',
                    if (digests.contains(dep)) ...[
                      '--fixup-dep-digests',
                      '$flavour/$dep.koutline',
                      'shared/$dep.klib',
                    ],
                  ],
                ],
                [
                  for (final String file in series.files(name).keys)
                    '$name/lib/$file',
                  for (final String output in const [
                    'kmod',
                    'koutline',
                    'excluded',
                    'unused',
                    'env',
                  ])
                    'shared/$name.$output',
                  ...digestsOf('shared', name),
                  for (final String dep in deps) ...[
                    '$flavour/$dep.koutline',
                    '$flavour/$dep.fixup',
                    if (notes) 'shared/$dep.koutline',
                    ...digestsOf('shared', dep),
                    ...digestsOf(flavour, dep),
                  ],
                ],
                named: notes,
              );
              final String marker = _text('$flavour/$name.fixup');
              markers.add(marker.split('\n').first);
              if (!notes) {
                _compile([
                  ...request(name, deps, 'direct'),
                  ...flavours[defined]!,
                ]);
              }
              expect(
                _tree('$flavour/$name.kmod').keys.contains(sameNoteName),
                notes &&
                    marker != 'compiled' &&
                    !marker.startsWith('compiled\n'),
                reason: '$flavour/$name $marker',
              );
              for (final tree in [
                'kmod',
                'koutline',
                if (digests.contains(name)) 'klib',
              ]) {
                expect(
                  _sameTree(
                    real('$flavour/$name.$tree', 'shared/$name.$tree'),
                    'direct/$name.$tree',
                  ),
                  isTrue,
                  reason: 'seed $seed, $flavour/$name.$tree, $marker, $log',
                );
              }
              expect(
                _text('$flavour/$name.excluded'),
                _text('direct/$name.excluded'),
                reason: 'seed $seed, $name, $log',
              );
            }
            if (!notes) continue;

            List<String> entry(String out) => [
              ..._entryArgs('app/all.dart', deps: names, out: out),
              ...flavours[defined]!,
            ];
            await run(
              '$flavour entry',
              [
                ...entry(flavour),
                for (final name in names) ...[
                  '--shared-outline',
                  '$flavour/$name.koutline',
                  'shared/$name.koutline',
                ],
              ],
              [
                'app/all.dart',
                for (final name in names) ...[
                  '$flavour/$name.koutline',
                  'shared/$name.koutline',
                ],
              ],
              unused: '$flavour/entry.unused',
              named: true,
            );
            _compile(entry('direct'));
            expect(
              _sameTree('$flavour/entry.kmod', 'direct/entry.kmod'),
              isTrue,
              reason: 'seed $seed, the entry of $flavour, $log',
            );
            for (final (String out, KernelLinkCache cache) in [
              ('direct', KernelLinkCache()),
              (flavour, links),
            ]) {
              final sink = StringBuffer();
              final int code = linkOne(
                [
                  '${_ws.path}/$out.dill',
                  '${_ws.path}/$out/entry.kmod',
                  for (final name in names) '${_ws.path}/$out/$name.kmod',
                  if (out == flavour)
                    for (final name in names) ...[
                      '--shared-module',
                      '${_ws.path}/$out/$name.kmod',
                      '${_ws.path}/shared/$name.kmod',
                    ],
                ],
                cache: cache,
                inputs: {
                  for (final MapEntry(:key, :value) in _sent([
                    for (final dir in [out, 'shared'])
                      for (final name in [...names, 'entry']) '$dir/$name.kmod',
                  ]).entries)
                    '${_ws.path}/$key': value,
                },
                errSink: sink,
              );
              expect(code, 0, reason: 'seed $seed, $out, $log: $sink');
            }
            expect(
              _sameBytes(_read('$flavour.dill'), _read('direct.dill')),
              isTrue,
              reason: 'seed $seed, the program of $flavour, $log',
            );
          }
        }

        void write() {
          for (final String name in series.names) {
            for (final MapEntry(key: file, value: text)
                in series.files(name).entries) {
              _write('$name/lib/$file', text);
            }
          }
          _write(
            'app/all.dart',
            [
              for (final String name in series.names)
                for (final MapEntry(key: file, value: text)
                    in series.files(name).entries)
                  if (!text.contains('dart:js_interop'))
                    "import 'package:$name/$file';\n",
              'void main() {}\n',
            ].join(),
          );
        }

        write();
        await build(flavours.keys);
        for (var step = 0; step < 8; step++) {
          log.add(series.step());
          write();
          // A flavour is often built some edits later.
          await build(switch (step % 4) {
            0 => ['one'],
            1 => const [],
            2 => ['two'],
            _ => flavours.keys,
          });
        }
        expect(await worker.close(), 0);
        expect(markers.toSet(), contains('copied'));
        expect(markers.toSet(), hasLength(greaterThan(1)));
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
  });

  group("a flavour's fix-up of modules that leave libraries out", () {
    // `conf` reads the flavour: a library, and the stub its facade takes where
    // there is no `dart:js_interop`. It leaves the web libraries out, as every
    // other module here leaves out its own; each comment says what is special.
    const modules = {
      'conf': <String>[],
      'apart': ['conf'],
      'bystander': ['conf'],
      'folds': ['conf'],
      'folds_stub': ['conf'],
      'own_stub': ['conf'],
      'imports_left_out': ['conf'],
      'above': ['bystander', 'conf'],
      'all_out': ['conf'],
      'style': ['conf'],
      'far_constant': ['style', 'conf'],
    };
    const again = {
      'conf',
      'folds',
      'folds_stub',
      'own_stub',
      'style',
      'far_constant',
    };

    setUp(() {
      _write('conf/lib/flavor.dart', """
const String flavor = String.fromEnvironment('FLAVOR', defaultValue: 'none');
""");
      _write('conf/lib/other.dart', 'int other() => 1;\n');
      _write('conf/lib/facade.dart', """
export 'src/stub.dart' if (dart.library.js_interop) 'src/web.dart';
""");
      _write('conf/lib/src/stub.dart', r"""
const String where = 'stub ${String.fromEnvironment('FLAVOR')}';
""");
      _write('conf/lib/src/web.dart', """
import 'dart:js_interop';

const String where = 'web';
JSString get text => where.toJS;
""");
      for (final String name in modules.keys.skip(1)) {
        _write('$name/lib/web.dart', r"""
import 'dart:js_interop';

import 'package:conf/flavor.dart';

const String web = 'web $flavor';
JSString get text => web.toJS;
""");
      }
      // Nothing of `all_out` is left.
      _write('all_out/lib/all_out.dart', r"""
import 'package:conf/flavor.dart';
import 'package:conf/src/web.dart';

String all() => '$flavor $where';
""");
      // Only what `apart` leaves out names `conf`.
      _write('apart/lib/apart.dart', 'int zero() => 0;\n');
      _write('bystander/lib/bystander.dart', """
import 'package:conf/other.dart';

int two() => other() + 1;
""");
      _write('folds/lib/folds.dart', r"""
import 'package:conf/flavor.dart';

const String folded = 'folds $flavor';
""");
      _write('folds_stub/lib/folds_stub.dart', r"""
import 'package:conf/facade.dart';

const String foldedStub = 'folds $where';
""");
      _write('own_stub/lib/own_stub.dart', """
export 'src/stub.dart' if (dart.library.js_interop) 'web.dart';
""");
      _write('own_stub/lib/src/stub.dart', r"""
const String web = 'no web ${String.fromEnvironment('FLAVOR')}';
""");
      // `through.dart` is left out for what `conf` leaves out.
      _write('imports_left_out/lib/imports_left_out.dart', """
import 'package:conf/other.dart';

int three() => other() + 2;
""");
      _write('imports_left_out/lib/through.dart', """
import 'package:conf/src/web.dart';

String through() => where;
""");
      _write('above/lib/above.dart', """
import 'package:bystander/bystander.dart';

int four() => two() + 2;
""");
      // `far_constant` folds the flavour and names nothing of `conf`.
      _write('style/lib/style.dart', """
import 'package:conf/flavor.dart';

class Style {
  const Style() : name = flavor;

  final String name;
}
""");
      _write('far_constant/lib/far_constant.dart', """
import 'package:style/style.dart';

String styled() {
  const style = Style();
  return style.name;
}
""");
      _write('app/main.dart', r"""
import 'package:above/above.dart';
import 'package:far_constant/far_constant.dart';
import 'package:folds/folds.dart';
import 'package:folds_stub/folds_stub.dart';
import 'package:imports_left_out/imports_left_out.dart';
import 'package:own_stub/own_stub.dart';

void main() => print('$folded, $foldedStub, $web, ${three()} ${four()} ${styled()}');
""");
    });

    /// The request for [name] into [out], where the modules of [digests]
    /// have library digests.
    List<String> request(
      String name,
      String out,
      Set<String> digests, [
      List<String> more = const [],
    ]) => [
      if (digests.contains(name))
        ..._digestArgs(
          name,
          deps: modules[name]!,
          digestDeps: modules[name]!.where(digests.contains).toList(),
          out: out,
        )
      else ...[
        ..._moduleArgs(name, deps: modules[name]!, out: out),
        for (final String dep in modules[name]!.where(digests.contains)) ...[
          '--input-library-digests',
          '$out/$dep.koutline',
          '$out/$dep.klib',
        ],
      ],
      ...more,
    ];

    List<String> sharedRequest(String name, Set<String> digests) => request(
      name,
      'shared',
      digests,
      ['--output-env-record', 'shared/$name.env'],
    );

    List<String> fixupRequest(String name, Set<String> digests) =>
        request(name, 'flavour', digests, [
          '-DFLAVOR=qa',
          '--fixup-of',
          'shared/$name.kmod',
          'shared/$name.koutline',
          'shared/$name.excluded',
          'shared/$name.unused',
          'shared/$name.env',
          if (digests.contains(name)) 'shared/$name.klib' else '',
          '--fixup-marker',
          'flavour/$name.fixup',
          for (final String dep in modules[name]!) ...[
            '--fixup-dep',
            'flavour/$dep.koutline',
            'flavour/$dep.fixup',
            'shared/$dep.koutline',
            if (digests.contains(dep)) ...[
              '--fixup-dep-digests',
              'flavour/$dep.koutline',
              'shared/$dep.klib',
            ],
          ],
        ]);

    bool isCopied(String name) =>
        _text('flavour/$name.fixup').trim() == 'copied';

    /// Checks each fix-up against a compile without sharing, and returns the
    /// modules compiled again.
    Set<String> checked(Set<String> digests) {
      for (final String name in modules.keys) {
        _compile(request(name, 'direct', digests, ['-DFLAVOR=qa']));
        for (final tree in [
          'kmod',
          'koutline',
          if (digests.contains(name)) 'klib',
        ]) {
          expect(
            _sameTree('flavour/$name.$tree', 'direct/$name.$tree'),
            isTrue,
            reason: '$name.$tree',
          );
        }
        expect(
          _text('flavour/$name.excluded'),
          _text('direct/$name.excluded'),
          reason: name,
        );
      }
      return {...modules.keys}..removeWhere(isCopied);
    }

    String run() {
      _compile([
        ..._entryArgs(
          'app/main.dart',
          deps: modules.keys.toList(),
          out: 'flavour',
        ),
        '-DFLAVOR=qa',
      ]);
      return _lines(
        _runLinked('flavour/entry.kmod', [
          for (final String name in modules.keys) 'flavour/$name.kmod',
        ]),
      );
    }

    for (final (String which, Set<String> digests) in [
      ('no module', <String>{}),
      ('every module', modules.keys.toSet()),
      (
        'every module but the one that reads the flavour',
        modules.keys.skip(1).toSet(),
      ),
    ]) {
      test('copies what uses nothing the flavour changes, with library '
          'digests of $which', () {
        for (final String name in modules.keys) {
          _compile(sharedRequest(name, digests));
          expect(_text('shared/$name.excluded'), contains('/web.dart'));
          // An edit of any input may still make a left-out library fit.
          expect(_unused(name, out: 'shared'), isEmpty, reason: name);
        }
        for (final String name in modules.keys) {
          _compile(fixupRequest(name, digests));
        }
        expect(checked(digests), again);
        expect(run(), 'folds qa, folds stub qa, no web qa, 3 4 qa\n');
      });

      test(
        'gives what a compile without sharing gives after each edit, in a '
        'worker that keeps modules, with library digests of $which',
        () async {
          final _Worker worker = await _Worker.start(
            flags: ['--keep-module-min-sources=1'],
          );
          Future<Set<String>> build() async {
            for (final String name in modules.keys) {
              for (final List<String> args in [
                sharedRequest(name, digests),
                fixupRequest(name, digests),
              ]) {
                final ({int exitCode, String output}) result = await worker
                    .request(args);
                expect(result.exitCode, 0, reason: '$name: ${result.output}');
              }
            }
            return checked(digests);
          }

          expect(await build(), again);
          // A body, and then a use of the flavour that was not there.
          _edit('bystander/lib/bystander.dart', '+ 1', '+ 2');
          expect(await build(), again);
          _write('bystander/lib/bystander.dart', """
import 'package:conf/flavor.dart';

int two() => flavor.length;
""");
          expect(await build(), {...again, 'bystander'});
          // The use goes again, and a library that was left out fits.
          _write('bystander/lib/bystander.dart', 'int two() => 2;\n');
          _write('bystander/lib/web.dart', """
import 'package:conf/facade.dart';

const String web = where;
""");
          expect(await build(), {...again, 'bystander'});
          // `conf` leaves its library out no more: what imports it compiles.
          _write('conf/lib/src/web.dart', r"""
import '../flavor.dart';

const String where = 'web $flavor';
""");
          expect(await build(), {
            ...again,
            'bystander',
            'imports_left_out',
            'all_out',
          });
          expect(await worker.close(), 0);
        },
      );
    }

    test('a dependency that leaves other libraries out counts, whatever was '
        'used of it', () {
      for (final Set<String> digests in [<String>{}, modules.keys.toSet()]) {
        for (final String name in modules.keys) {
          _compile(sharedRequest(name, digests));
        }
        _compile(fixupRequest('conf', digests));
        for (final name in ['apart', 'bystander', 'all_out']) {
          _compile(fixupRequest(name, digests));
          expect(isCopied(name), isTrue, reason: '$name $digests');
        }
        // No flavour does this: the front end reads no define in a directive.
        if (digests.isEmpty) {
          _write(
            'flavour/conf.fixup',
            'compiled\n["", "package:conf/x.dart"]\n',
          );
        } else {
          _edit('flavour/conf.klib/.libraries', 'left out', 'library');
        }
        for (final name in ['apart', 'bystander', 'all_out']) {
          _compile(fixupRequest(name, digests));
          expect(isCopied(name), isFalse, reason: '$name $digests');
        }
      }
    });
  });

  // https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1789. When the
  // first of these fails, the SDK keeps the value: the comments that name the
  // issue can go then.
  group('the default value of a signature taken from a signature', () {
    const library = {
      'a.dart': r'''
enum L { a, b }

mixin D {
  String describe({L minLevel = L.b}) => 'D $minLevel';
}

abstract class T with D {
  const T();
}
''',
      'w.dart': '''
import 'a.dart';

class X {
  const X();
  String describe() => 'X';
}

abstract class P extends X implements T {}
''',
      'o.dart': '''
import 'w.dart';

abstract class O extends X implements P {}
''',
    };
    const program = r'''
import 'o.dart';

class N implements O {
  @override
  dynamic noSuchMethod(Invocation i) => '${i.namedArguments.values}';
}

void main() => print((N() as O).describe());
''';

    setUp(() {
      for (final MapEntry(key: file, value: text) in library.entries) {
        _write('sig/lib/$file', text);
      }
      _write(
        'app/main.dart',
        program.replaceFirst("'o.dart'", "'package:sig/o.dart'"),
      );
    });

    String run([List<String> modules = const ['sig']]) {
      _compile(_entryArgs('app/main.dart', deps: modules));
      return _lines(
        _runLinked('out/entry.kmod', [
          for (final String name in modules) 'out/$name.kmod',
        ]),
      );
    }

    test('is lost in a compile of the whole, as in stock Dart', () {
      for (final MapEntry(key: file, value: text) in library.entries) {
        _write('stock/$file', text);
      }
      _write('stock/main.dart', program);
      expect(
        _lines(
          Process.runSync(_dart, [
            'stock/main.dart',
          ], workingDirectory: _ws.path),
        ),
        '(null)\n',
      );
      _compile(_moduleArgs('sig'));
      expect(run(), '(null)\n');
    });

    test('is there when the first signature comes from another module', () {
      File('${_ws.path}/sig/lib/o.dart').deleteSync();
      _write(
        'upper/lib/o.dart',
        library['o.dart']!.replaceFirst("'w.dart'", "'package:sig/w.dart'"),
      );
      _edit('app/main.dart', 'package:sig/', 'package:upper/');
      _compile(_moduleArgs('sig'));
      _compile(_moduleArgs('upper', deps: ['sig']));
      expect(run(['upper', 'sig']), '(L.b)\n');
    });

    test('is there in a module that compiles in groups', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--group-from-mb=0.000001', '--group-kb=0'],
      );
      expect((await worker.request(_moduleArgs('sig'))).exitCode, 0);
      expect(await worker.close(), 0);
      expect(run(), '(L.b)\n');
    });

    for (final file in ['w.dart', 'o.dart']) {
      test('is there after an edit of $file in a kept module', () async {
        final _Worker worker = await _Worker.start(
          flags: ['--keep-module-min-sources=1'],
        );
        expect((await worker.request(_moduleArgs('sig'))).exitCode, 0);
        expect(run(), '(null)\n');
        _write('sig/lib/$file', '${library[file]}\nint more() => 1;\n');
        expect((await worker.request(_moduleArgs('sig'))).exitCode, 0);
        expect(await worker.close(), 0);
        expect(run(), '(L.b)\n');
      });
    }
  });

  group('the product build of a module is the test build of every module that '
      'reads no `dart.vm.product`', () {
    // `reader` reads `dart.vm.product`; `user` folds it into its own
    // constant; `bystander` uses a library of `reader` that reads nothing;
    // `plain` imports none of them and asserts; `awaiter` has an `await for`,
    // the one construct the VM target lowers by `dart.vm.product`.
    setUp(() {
      _write('reader/lib/reader.dart', '''
const bool isProduct = bool.fromEnvironment('dart.vm.product');
''');
      _write('reader/lib/tools.dart', '''
int twice(int x) => x * 2;
''');
      _write('user/lib/user.dart', r"""
import 'package:reader/reader.dart';

const String banner = 'product=$isProduct';
""");
      _write('bystander/lib/bystander.dart', '''
import 'package:reader/tools.dart';

int four() => twice(2);
''');
      _write('plain/lib/plain.dart', '''
int checked(int x) {
  assert(x > 0, 'positive');
  return x;
}
''');
      _write('awaiter/lib/awaiter.dart', '''
Future<int> sum(Stream<int> values) async {
  var total = 0;
  await for (final int value in values) {
    total += value;
  }
  return total;
}
''');
      _write('app/main.dart', r"""
import 'package:awaiter/awaiter.dart';
import 'package:bystander/bystander.dart';
import 'package:plain/plain.dart';
import 'package:user/user.dart';

Future<void> main() async {
  final int total = await sum(Stream.fromIterable([1, 2]));
  print('$banner ${four()} ${checked(1)} $total');
}
""");
    });

    const modules = {
      'reader': <String>[],
      'user': ['reader'],
      'bystander': ['reader'],
      'plain': <String>[],
      'awaiter': <String>[],
    };

    List<String> request(String name, String out, bool product) => [
      ..._digestArgs(
        name,
        deps: modules[name]!,
        digestDeps: modules[name]!,
        out: out,
      ),
      '-Ddart.vm.product=$product',
    ];

    /// The binary configuration's modules (product), each with its record.
    void shared() {
      for (final String name in modules.keys) {
        _compile([
          ...request(name, 'shared', true),
          '--output-env-record',
          'shared/$name.env',
        ]);
      }
    }

    /// The test configuration's modules (not product), fixed up from the
    /// product ones into `flavour` and compiled directly into `direct`:
    /// each marker, after checking both wrote the same bytes.
    Map<String, String> fixUp() {
      final markers = <String, String>{};
      for (final String name in modules.keys) {
        _compile([
          ...request(name, 'flavour', false),
          '--fixup-of',
          'shared/$name.kmod',
          'shared/$name.koutline',
          'shared/$name.excluded',
          'shared/$name.unused',
          'shared/$name.env',
          'shared/$name.klib',
          '--fixup-marker',
          'flavour/$name.fixup',
          for (final String dep in modules[name]!) ...[
            '--fixup-dep',
            'flavour/$dep.koutline',
            'flavour/$dep.fixup',
            'shared/$dep.koutline',
            '--fixup-dep-digests',
            'flavour/$dep.koutline',
            'shared/$dep.klib',
          ],
        ]);
        _compile(request(name, 'direct', false));
        markers[name] = _text('flavour/$name.fixup').trim();
        for (final tree in ['kmod', 'koutline', 'klib']) {
          expect(
            _sameTree('flavour/$name.$tree', 'direct/$name.$tree'),
            isTrue,
            reason: '$name.$tree',
          );
        }
        expect(
          _text('flavour/$name.excluded'),
          _text('direct/$name.excluded'),
          reason: name,
        );
      }
      return markers;
    }

    test('a compile records the `dart.vm.product` it reads, and an `await '
        'for` as a read of it, and no other module does', () {
      shared();
      final reader =
          jsonDecode(_text('shared/reader.env')) as Map<String, dynamic>;
      expect(reader['all'], isFalse);
      expect(reader['read'], containsPair('dart.vm.product', 'true'));
      final awaiter =
          jsonDecode(_text('shared/awaiter.env')) as Map<String, dynamic>;
      expect(awaiter['all'], isFalse);
      expect(awaiter['read'], containsPair('dart.vm.product', 'true'));
      for (final name in ['user', 'bystander', 'plain']) {
        final record =
            jsonDecode(_text('shared/$name.env')) as Map<String, dynamic>;
        expect(record['all'], isFalse, reason: name);
        expect(
          (record['read'] as Map).keys,
          isNot(contains('dart.vm.product')),
          reason: name,
        );
      }
    });

    test('compiles again the module that reads it and the one that folds '
        'it or lowers an `await for`, and copies the others, byte for byte what a direct compile '
        'writes', () {
      shared();
      expect(fixUp(), {
        'reader': 'compiled',
        'user': 'compiled',
        'bystander': 'copied',
        'plain': 'copied',
        'awaiter': 'compiled',
      });
      _compile([
        ..._entryArgs(
          'app/main.dart',
          deps: ['reader', 'user', 'bystander', 'plain', 'awaiter'],
          out: 'flavour',
        ),
        '-Ddart.vm.product=false',
      ]);
      expect(
        _lines(
          _runLinked('flavour/entry.kmod', [
            for (final String name in modules.keys) 'flavour/$name.kmod',
          ]),
        ),
        'product=false 4 1 3\n',
      );
    });
  });

  group('file URI cache', () {
    test('reuses the exact same Uri instance while base is unchanged', () {
      expect(FileUriCache.defaultMaxEntries, 65536);
      final cache = FileUriCache();
      expect(cache.length, 0);
      expect(cache.base, isNull);

      final Uri first = cache.resolve('a/b.dart');
      final Uri? initialBase = cache.base;
      expect(initialBase, Uri.base);
      expect(cache.length, 1);

      final Uri second = cache.resolve('a/b.dart');
      expect(identical(first, second), isTrue);
      expect(identical(cache.base, initialBase), isTrue);

      final Uri third = cache.resolve('c/d.dart');
      expect(cache.length, 2);
      expect(identical(cache.resolve('a/b.dart'), first), isTrue);
      expect(identical(cache.resolve('c/d.dart'), third), isTrue);
      expect(identical(cache.base, initialBase), isTrue);
    });

    test('clears when Uri.base changes', () {
      final dirA = Directory('${_ws.path}/base_a')..createSync();
      final dirB = Directory('${_ws.path}/base_b')..createSync();
      final cache = FileUriCache();

      late Uri uriA;
      late Uri? baseA;
      IOOverrides.runZoned(() {
        uriA = cache.resolve('lib/x.dart');
        cache.resolve('lib/other.dart');
        baseA = cache.base;
        expect(baseA, dirA.uri);
        expect(uriA, dirA.uri.resolveUri(Uri.file('lib/x.dart')));
        expect(cache.length, 2);
        expect(identical(cache.resolve('lib/x.dart'), uriA), isTrue);
        expect(identical(cache.base, baseA), isTrue);
      }, getCurrentDirectory: () => dirA);

      IOOverrides.runZoned(() {
        final Uri uriB = cache.resolve('lib/x.dart');
        expect(cache.length, 1);
        expect(identical(uriA, uriB), isFalse);
        expect(uriB, dirB.uri.resolveUri(Uri.file('lib/x.dart')));
        expect(cache.base, dirB.uri);
      }, getCurrentDirectory: () => dirB);
    });

    test('clears when reaching capacity', () {
      final cache = FileUriCache(maxEntries: 3);
      final Uri p1 = cache.resolve('p1.dart');
      cache.resolve('p2.dart');
      cache.resolve('p3.dart');
      expect(cache.length, 3);
      expect(identical(cache.resolve('p1.dart'), p1), isTrue);

      final Uri p4 = cache.resolve('p4.dart');
      expect(cache.length, 1);
      expect(identical(cache.resolve('p4.dart'), p4), isTrue);

      final Uri p1After = cache.resolve('p1.dart');
      expect(identical(p1, p1After), isFalse);
      expect(cache.length, 2);
    });
  });

  group('dependency outline paths with spaces and percent-encoding', () {
    const depInputs = {
      'dep_space': 'deps/dir a/dep_space.koutline',
      'dep_bang': 'deps/dir!b/dep_bang.koutline',
      'dep_pct': 'deps/dir%20c/dep_pct.koutline',
    };

    setUp(() {
      _write('dep_space/lib/dep_space.dart', "String spaceTag() => 'space';");
      _write('dep_bang/lib/dep_bang.dart', "String bangTag() => 'bang';");
      _write('dep_pct/lib/dep_pct.dart', "String pctTag() => 'pct';");
      _write('user/lib/user.dart', r'''
import 'package:dep_bang/dep_bang.dart';
import 'package:dep_pct/dep_pct.dart';
import 'package:dep_space/dep_space.dart';

String allTags() => '${spaceTag()}-${bangTag()}-${pctTag()}';
''');
      _write('user/lib/extra.dart', r'''
import 'user.dart';

String wrappedTags() => '[${allTags()}]';
''');
      _write('app/main.dart', '''
import 'package:user/extra.dart';

void main() => print(wrappedTags());
''');
      _compile(_moduleArgs('dep_space', out: 'deps/dir a'));
      _compile(_moduleArgs('dep_bang', out: 'deps/dir!b'));
      _compile(_moduleArgs('dep_pct', out: 'deps/dir%20c'));
    });

    test('sort deterministically and stay byte-identical across warm worker '
        'requests', () async {
      _compile(
        _moduleArgs(
          'user',
          deps: ['dep_space', 'dep_bang', 'dep_pct'],
          out: 'ref',
          inputs: depInputs,
        ),
      );
      final _Worker worker = await _Worker.start();
      const orders = [
        ['dep_space', 'dep_bang', 'dep_pct'],
        ['dep_pct', 'dep_space', 'dep_bang'],
        ['dep_bang', 'dep_pct', 'dep_space'],
      ];
      for (final (int i, List<String> order) in orders.indexed) {
        final ({int exitCode, String output}) result = await worker.request(
          _moduleArgs('user', deps: order, out: 'w$i', inputs: depInputs),
        );
        expect(result.exitCode, 0, reason: 'request $i: ${result.output}');
        expect(_sameTree('ref/user.kmod', 'w$i/user.kmod'), isTrue);
        expect(_sameTree('ref/user.koutline', 'w$i/user.koutline'), isTrue);
        expect(_text('w$i/user.excluded'), _text('ref/user.excluded'));
        expect(_text('w$i/user.unused'), _text('ref/user.unused'));
      }

      List<String> entryWithDeps(String out, List<String> depDirs) => [
        ..._common('$out/entry.package_config.json', [
          'dep_space',
          'dep_bang',
          'dep_pct',
          'user',
        ]),
        for (final String dir in depDirs) ...['--input-kmod', dir],
        '--source',
        'org-dartlang-root:///app/main.dart',
        '--input-source',
        'app/main.dart',
        '--own-source-file',
        'app/main.dart',
        '--no-drop',
        '--output',
        '$out/entry.kmod',
        '--excluded-output',
        '$out/entry.excluded',
        '--unused-inputs-list',
        '$out/entry.unused',
      ];

      final ({int exitCode, String output}) e0 = await worker.request(
        entryWithDeps('e0', [
          'deps/dir a/dep_space.koutline',
          'deps/dir!b/dep_bang.koutline',
          'deps/dir%20c/dep_pct.koutline',
          'w0/user.koutline',
        ]),
      );
      expect(e0.exitCode, 0, reason: e0.output);
      final ({int exitCode, String output}) e1 = await worker.request(
        entryWithDeps('e1', [
          'w1/user.koutline',
          'deps/dir%20c/dep_pct.koutline',
          'deps/dir!b/dep_bang.koutline',
          'deps/dir a/dep_space.koutline',
        ]),
      );
      expect(e1.exitCode, 0, reason: e1.output);
      expect(await worker.close(), 0);
      expect(_sameTree('e0/entry.kmod', 'e1/entry.kmod'), isTrue);
      expect(_text('e0/entry.excluded'), _text('e1/entry.excluded'));
      expect(
        _lines(
          _runLinked('e0/entry.kmod', [
            'deps/dir a/dep_space.kmod',
            'deps/dir!b/dep_bang.kmod',
            'deps/dir%20c/dep_pct.kmod',
            'w0/user.kmod',
          ]),
        ),
        '[space-bang-pct]\n',
      );
    });

    test('kept modules with spaced and percent-encoded dep paths stay '
        'byte-identical across warm requests and edits', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1'],
      );
      final List<String> args = _moduleArgs(
        'user',
        deps: ['dep_space', 'dep_bang', 'dep_pct'],
        out: 'kept',
        inputs: depInputs,
      );
      final ({int exitCode, String output}) first = await worker.request(args);
      expect(first.exitCode, 0, reason: first.output);

      _edit(
        'user/lib/extra.dart',
        r"String wrappedTags() => '[${allTags()}]';",
        r"String wrappedTags() => '<${allTags()}>';",
      );
      final ({int exitCode, String output}) second = await worker.request(args);
      expect(second.exitCode, 0, reason: second.output);

      _compile(
        _moduleArgs(
          'user',
          deps: ['dep_space', 'dep_bang', 'dep_pct'],
          out: 'fresh',
          inputs: depInputs,
        ),
      );
      expect(_sameTree('kept/user.kmod', 'fresh/user.kmod'), isTrue);
      expect(_sameTree('kept/user.koutline', 'fresh/user.koutline'), isTrue);

      final ({int exitCode, String output}) third = await worker.request(
        _moduleArgs(
          'user',
          deps: ['dep_pct', 'dep_space', 'dep_bang'],
          out: 'kept_reordered',
          inputs: depInputs,
        ),
      );
      expect(third.exitCode, 0, reason: third.output);
      expect(await worker.close(), 0);

      expect(_sameTree('kept_reordered/user.kmod', 'fresh/user.kmod'), isTrue);
      expect(
        _sameTree('kept_reordered/user.koutline', 'fresh/user.koutline'),
        isTrue,
      );
    });
  });

  group('double-slash package URIs', () {
    setUp(() {
      _write('pkg/lib/dir/leaf.dart', '''
String leafValue() => 'leaf-v1';
''');
      _write('pkg/lib/pkg.dart', r'''
import 'package:pkg/dir//leaf.dart';

String greetPkg() => 'pkg:${leafValue()}';
''');
    });

    test('compiles cleanly as a library module with zero leftOut', () {
      _compile(_digestArgs('pkg'));
      expect(
        _text('out/pkg.excluded'),
        '# 3 of 3 libraries compile; the others are left out for the target.\n',
      );
      final index =
          jsonDecode(_text('out/pkg.kmod/index.json')) as Map<String, dynamic>;
      final List<Map<String, dynamic>> sccs = (index['sccs'] as List)
          .cast<Map<String, dynamic>>();
      final Set<String> defined = {
        for (final Map<String, dynamic> scc in sccs)
          ...(scc['defines'] as List).cast<String>(),
      };
      expect(defined, {
        'pkg/lib/dir/leaf.dart',
        'pkg/lib/dir//leaf.dart',
        'pkg/lib/pkg.dart',
      });
      final outlineIndex = jsonDecode(
        _text('out/pkg.koutline/index.json'),
      ) as Map<String, dynamic>;
      expect(outlineIndex['outline'], 'outline.dill');
      expect(outlineIndex['excluded'], isEmpty);
      expect(
        File('${_ws.path}/out/pkg.koutline/outline.dill').existsSync(),
        isTrue,
      );
      expect(
        _text('out/pkg.klib/.libraries'),
        allOf(
          contains('pkg/lib/dir/leaf.dart\tlibrary\n'),
          contains('pkg/lib/pkg.dart\tlibrary\n'),
          isNot(contains('\tnone\n')),
        ),
      );
    });

    test('compiles cleanly in an entry module and does not mark the '
        'double-slash source as unused', () {
      _compile(_moduleArgs('pkg'));
      _write('app/lib/dir/leaf.dart', '''
String appLeaf() => 'app-leaf';
''');
      _write('app/bin/main.dart', r'''
import 'package:app/dir//leaf.dart';
import 'package:pkg/pkg.dart';

void main() => print('${greetPkg()}|${appLeaf()}');
''');
      _compile([
        ..._common('out/entry.package_config.json', ['pkg', 'app']),
        '--input-kmod',
        'out/pkg.koutline',
        '--source',
        'org-dartlang-root:///app/bin/main.dart',
        '--input-source',
        'app/bin/main.dart',
        '--input-source',
        'app/lib/dir/leaf.dart',
        '--own-source-file',
        'app/bin/main.dart',
        '--no-drop',
        '--output',
        'out/entry.kmod',
        '--excluded-output',
        'out/entry.excluded',
        '--unused-inputs-list',
        'out/entry.unused',
      ]);
      expect(_unused('entry'), isNot(contains('app/lib/dir/leaf.dart')));
      expect(
        _lines(_runLinked('out/entry.kmod', ['out/pkg.kmod'])),
        'pkg:leaf-v1|app-leaf\n',
      );
    });

    test('recompiles cleanly in a kept persistent worker after editing the '
        'double-slash source', () async {
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1', '--worker-timing'],
      );
      final List<String> args = _moduleArgs('pkg', out: 'kept');
      final ({int exitCode, String output}) first = await worker.request(args);
      expect(first.exitCode, 0, reason: first.output);

      _edit(
        'pkg/lib/dir/leaf.dart',
        "String leafValue() => 'leaf-v1';",
        "String leafValue() => 'leaf-v2';",
      );
      final ({int exitCode, String output}) second = await worker.request(args);
      expect(second.exitCode, 0, reason: second.output);
      expect(await worker.close(), 0);
      final List<String> timingLines = const LineSplitter()
          .convert(worker.log)
          .where((l) => l.contains('module_compiler: timing '))
          .toList();
      expect(timingLines, hasLength(2));
      expect(timingLines[0], contains('state=module-fresh'));
      expect(timingLines[1], contains('state=module-kept'));
      expect(worker.log, isNot(contains('reused-wrong')));

      _write('app/main.dart', '''
import 'package:pkg/pkg.dart';

void main() => print(greetPkg());
''');
      _compile(_entryArgs('app/main.dart', deps: ['pkg'], out: 'kept'));
      expect(
        _lines(_runLinked('kept/entry.kmod', ['kept/pkg.kmod'])),
        'pkg:leaf-v2\n',
      );

      _compile(_moduleArgs('pkg', out: 'fresh'));
      expect(_sameTree('kept/pkg.kmod', 'fresh/pkg.kmod'), isTrue);
      expect(_sameTree('kept/pkg.koutline', 'fresh/pkg.koutline'), isTrue);
    });

    test('links and runs when libraries import both single-slash and '
        'double-slash URIs', () {
      _write('pkg/lib/canonical.dart', r'''
import 'package:pkg/dir/leaf.dart';

String greetCanonical() => 'canonical:${leafValue()}';
''');
      _compile(_moduleArgs('pkg'));
      _write('app/main.dart', r'''
import 'package:pkg/canonical.dart';
import 'package:pkg/dir/leaf.dart';
import 'package:pkg/pkg.dart';

void main() => print('${greetPkg()}|${greetCanonical()}|${leafValue()}');
''');
      _compile(_entryArgs('app/main.dart', deps: ['pkg']));
      expect(
        _lines(_runLinked('out/entry.kmod', ['out/pkg.kmod'])),
        'pkg:leaf-v1|canonical:leaf-v1|leaf-v1\n',
      );
    });
  });

  group('--output-texts', () {
    const root = 'org-dartlang-root:///';
    List<String> apart(
      String name,
      String out, [
      List<String> deps = const [],
    ]) => _moduleArgs(
      name,
      deps: deps,
      out: out,
      extra: ['--output-texts', '$out/$name.texts'],
    );
    Map<String, Uint8List> textsOf(String path) =>
        readKernelTexts(_read(path), path);

    // Text lengths on both sides of where the length takes another byte, a
    // file of no text, text that is not ASCII, both line ends and a part.
    void writeTexts() {
      for (final length in const [127, 128, 16383, 16384]) {
        final head = 'int of$length() => $length; //';
        _write(
          'leaf/lib/n$length.dart',
          '$head${'x' * (length - head.length)}',
        );
      }
      _write('leaf/lib/none.dart', '');
      _write(
        'leaf/lib/signs.dart',
        "part 'signs_part.dart';\r\n\r\nconst signs = 'пример ☃ 𝄞';\r\n",
      );
      _write(
        'leaf/lib/signs_part.dart',
        "part of 'signs.dart';\n\nString get sign => signs; // ☃\n",
      );
    }

    test('writes the texts --embed-sources puts into the kernels, and the '
        'kernels a test links', () {
      writeTexts();
      const modules = {
        'leaf': <String>[],
        'mid': ['leaf'],
        'top': ['leaf', 'mid'],
      };
      final texts = <String, Uint8List>{};
      modules.forEach((name, deps) {
        _compile(_moduleArgs(name, deps: deps));
        _compile(apart(name, 'apart', deps));
        _compile(
          _moduleArgs(
            name,
            deps: deps,
            out: 'embedded',
            extra: ['--embed-sources'],
          ),
        );
        for (final tree in ['$name.kmod', '$name.koutline']) {
          expect(_sameTree('apart/$tree', 'out/$tree'), isTrue, reason: tree);
        }
        texts.addAll(textsOf('apart/$name.texts'));
      });
      expect(utf8.decode(texts['${root}leaf/lib/leaf.dart']!), _leaf);
      expect(
        utf8.decode(texts['${root}leaf/lib/signs_part.dart']!),
        _text('leaf/lib/signs_part.dart'),
      );
      expect(texts, isNot(contains('${root}leaf/lib/none.dart')));
      var filled = 0;
      for (final String name in modules.keys) {
        final List<List<int>> bare = _kernelsOf('apart/$name.kmod');
        final List<List<int>> embedded = _kernelsOf('embedded/$name.kmod');
        expect(bare, hasLength(embedded.length));
        for (final (int i, List<int> kernel) in bare.indexed) {
          final whole = BytesBuilder();
          withKernelTexts(
            Uint8List.fromList(kernel),
            (uri) => texts[uri],
          ).forEach(whole.add);
          expect(
            _sameBytes(whole.takeBytes(), embedded[i]),
            isTrue,
            reason: '$name, kernel $i',
          );
          if (!_sameBytes(kernel, embedded[i])) filled++;
        }
      }
      expect(filled, greaterThan(modules.length));
    });

    test('a link with the texts is the link of kernels that embed them', () {
      ProcessResult link(String out, List<String> flags) {
        final sink = StringBuffer();
        final int code = linkOne(
          [
            for (final String flag in flags)
              if (flag.startsWith('--')) flag else '${_ws.path}/$flag',
            '${_ws.path}/$out.dill',
            for (final module in ['entry', 'leaf', 'mid', 'top'])
              '${_ws.path}/$out/$module.kmod',
          ],
          cache: _OneTextFile(),
          errSink: sink,
        );
        expect(code, 0, reason: '$sink');
        return Process.runSync(_dart, [
          '$out.dill',
        ], workingDirectory: _ws.path);
      }

      _write('leaf/lib/check.dart', '''
void check(int count) {
  assert(count > 0 && count.isEven, 'odd');
}
''');
      _write('app/asserts.dart', '''
import 'package:leaf/check.dart';
import 'package:leaf/leaf.dart';
import 'package:mid/mid.dart';
import 'package:top/top.dart';

void main() {
  try {
    check(3);
  } on AssertionError catch (e) {
    print(e);
  }
}
''');
      for (final (String out, List<String> Function(String) flags) in [
        ('apart', (String name) => ['--output-texts', 'apart/$name.texts']),
        ('embedded', (String name) => ['--embed-sources']),
      ]) {
        _compile(_moduleArgs('leaf', out: out, extra: flags('leaf')));
        _compile(
          _moduleArgs('mid', deps: ['leaf'], out: out, extra: flags('mid')),
        );
        _compile(
          _moduleArgs(
            'top',
            deps: ['leaf', 'mid'],
            out: out,
            extra: flags('top'),
          ),
        );
        _compile(
          _entryArgs(
            'app/asserts.dart',
            deps: ['leaf', 'mid', 'top'],
            out: out,
          ),
        );
      }
      final ProcessResult embedded = link('embedded', const []);
      final ProcessResult bare = link('apart', const []);
      expect(_sameBytes(_read('apart.dill'), _read('embedded.dill')), isFalse);
      expect(bare.exitCode, embedded.exitCode, reason: '${bare.stderr}');
      link('apart', [
        for (final name in ['leaf', 'mid', 'top']) ...[
          '--texts',
          'apart/$name.texts',
        ],
      ]);
      expect(_sameBytes(_read('apart.dill'), _read('embedded.dill')), isTrue);
    });

    for (final (String what, List<String> flags) in const [
      ('shared by modules', <String>[]),
      ('of one module', ['--keep-module-min-sources=1']),
    ]) {
      test('writes the text of each edit, in a state $what', () async {
        writeTexts();
        final _Worker worker = await _Worker.start(flags: flags);
        const leaf = 'leaf/lib/leaf.dart';
        const shapes = 'leaf/lib/src/shapes.dart';
        for (final (int i, (String file, String text)) in [
          (leaf, _leaf),
          (leaf, _leaf.replaceFirst('n * 2', 'n * 3')),
          // A comment that moves no line leaves every kernel as it was.
          (leaf, _leaf.replaceFirst('/// Greets', '/// Meets.')),
          (shapes, '$_shapes\nint added() => 1;\n'),
          (shapes, _shapes),
          (leaf, _leaf),
        ].indexed) {
          _write(file, text);
          final ({int exitCode, String output}) warm = await worker.request(
            apart('leaf', 'warm'),
          );
          expect(warm.exitCode, 0, reason: 'request $i: ${warm.output}');
          _compile(apart('leaf', 'cold$i'));
          expect(
            _sameBytes(_read('warm/leaf.texts'), _read('cold$i/leaf.texts')),
            isTrue,
            reason: 'request $i',
          );
          expect(
            utf8.decode(textsOf('warm/leaf.texts')['$root$file']!),
            text,
            reason: 'request $i',
          );
          expect(_sameTree('warm/leaf.kmod', 'cold$i/leaf.kmod'), isTrue);
        }
        expect(_sameTree('cold1/leaf.kmod', 'cold0/leaf.kmod'), isFalse);
        expect(
          _sameTree('cold2/leaf.kmod', 'cold0/leaf.kmod'),
          isTrue,
          reason: 'only the text tells a comment that moves no line',
        );
        expect(await worker.close(), 0);
      });

      test(
        'answers with and without the texts in turn, in a state $what',
        () async {
          final _Worker worker = await _Worker.start(flags: flags);
          for (var i = 0; i < 6; i++) {
            _write(
              'leaf/lib/leaf.dart',
              _leaf.replaceFirst('/// Greets', '/// Greet${i ~/ 2}'),
            );
            final bool asked = i.isEven;
            final ({int exitCode, String output}) warm = await worker.request(
              asked
                  ? apart('leaf', 'warm$i')
                  : _moduleArgs('leaf', out: 'warm$i'),
            );
            expect(warm.exitCode, 0, reason: 'request $i: ${warm.output}');
            _compile(apart('leaf', 'cold$i'));
            final texts = File('${_ws.path}/warm$i/leaf.texts');
            expect(texts.existsSync(), asked, reason: 'request $i');
            if (asked) {
              expect(
                _sameBytes(
                  _read('warm$i/leaf.texts'),
                  _read('cold$i/leaf.texts'),
                ),
                isTrue,
                reason: 'request $i',
              );
            }
            expect(
              _sameTree('warm$i/leaf.kmod', 'cold$i/leaf.kmod'),
              isTrue,
              reason: 'request $i',
            );
          }
          expect(await worker.close(), 0);
        },
      );
    }

    test('a kept link worker takes another text for the same kernels', () {
      final cache = KernelLinkCache();
      _write('app/greet.dart', """
import 'package:leaf/leaf.dart';

void main() => print(greet('you'));
""");
      final String meets = _leaf.replaceFirst('/// Greets', '/// Meets.');
      List<int>? kernels;
      for (final String text in [_leaf, meets, _leaf]) {
        _write('leaf/lib/leaf.dart', text);
        _compile(apart('leaf', 'kept'));
        _compile(_entryArgs('app/greet.dart', deps: ['leaf'], out: 'kept'));
        final errors = StringBuffer();
        final int code = linkOne(
          [
            '--texts',
            '${_ws.path}/kept/leaf.texts',
            '${_ws.path}/linked.dill',
            '${_ws.path}/kept/entry.kmod',
            '${_ws.path}/kept/leaf.kmod',
          ],
          cache: cache,
          inputs: {
            for (final MapEntry(:key, :value) in _sent(['kept']).entries)
              '${_ws.path}/$key': value,
          },
          errSink: errors,
        );
        expect(code, 0, reason: '$errors');
        final String linked = latin1.decode(_read('linked.dill'));
        expect(linked.contains(latin1.decode(utf8.encode(text))), isTrue);
        final List<int> now = [
          for (final kernel in _kernelsOf('kept/leaf.kmod')) ...kernel,
        ];
        expect(_sameBytes(kernels ??= now, now), isTrue);
      }
    });

    test('has the text of a library the module leaves out', () {
      const web = "import 'dart:html';\n\nString where() => window.origin!;\n";
      _write('leaf/lib/web.dart', web);
      _compile(apart('leaf', 'apart'));
      expect(_text('apart/leaf.excluded'), contains('leaf/web.dart'));
      expect(
        utf8.decode(textsOf('apart/leaf.texts')['${root}leaf/lib/web.dart']!),
        web,
      );
    });
  });

  group('--embed-sources', () {
    test('non-entry modules omit source text by default and keep it with '
        '--embed-sources', () {
      _compile(_moduleArgs('leaf'));
      final Map<String, ({Uint8List text, List<int> lineStarts})> textless =
          _moduleSourceEntries('out/leaf.kmod');
      expect(
        textless['package:leaf/leaf.dart']?.text,
        isEmpty,
        reason: 'default non-entry module omits own source text',
      );
      expect(
        textless['package:leaf/leaf.dart']?.lineStarts,
        isNotEmpty,
        reason: 'default non-entry module retains line starts',
      );

      _compile(
        _moduleArgs('leaf', out: 'embedded', extra: ['--embed-sources']),
      );
      final Map<String, ({Uint8List text, List<int> lineStarts})> embedded =
          _moduleSourceEntries('embedded/leaf.kmod');
      expect(
        utf8.decode(embedded['package:leaf/leaf.dart']!.text),
        _leaf,
        reason: '--embed-sources preserves own source text',
      );
      expect(
        utf8.decode(embedded['package:leaf/mixins.dart']!.text),
        _mixins,
        reason: '--embed-sources preserves mixin source text',
      );

      _write('leaf_app/main.dart', '''
import 'package:leaf/leaf.dart';

void main() => print(greet('world'));
''');
      _compile(
        _entryArgs('leaf_app/main.dart', deps: ['leaf'], out: 'embedded'),
      );
      final Map<String, ({Uint8List text, List<int> lineStarts})> entry =
          _moduleSourceEntries('embedded/entry.kmod');
      final String entryUri = entry.keys.singleWhere(
        (u) => u.endsWith('leaf_app/main.dart'),
      );
      expect(
        entry[entryUri]?.text,
        isNotEmpty,
        reason: 'entry module always preserves its own source text',
      );
    });

    test('dependant modules and entry link cleanly against an '
        '--embed-sources mixin module without source disagreement', () {
      _compile(
        _moduleArgs('leaf', out: 'embedded', extra: ['--embed-sources']),
      );
      _compile(
        _moduleArgs(
          'mid',
          deps: ['leaf'],
          out: 'embedded',
          extra: ['--embed-sources'],
        ),
      );
      _compile(
        _moduleArgs(
          'top',
          deps: ['leaf', 'mid'],
          out: 'embedded',
          extra: ['--embed-sources'],
        ),
      );
      _compile(
        _entryArgs(
          'app/main.dart',
          deps: ['leaf', 'mid', 'top'],
          out: 'embedded',
        ),
      );
      final ProcessResult result = _runLinked('embedded/entry.kmod', [
        'embedded/leaf.kmod',
        'embedded/mid.kmod',
        'embedded/top.kmod',
      ]);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final List<String> lines = const LineSplitter().convert(
        result.stdout as String,
      );
      expect(lines[0], 'HELLO TOP! 8 0 1');
      expect(lines[2], contains('package:leaf/mixins.dart:3:23'));

      // Every non-placeholder source entry across all linked components must
      // agree in both text and line starts.
      final seen = <String, ({Uint8List text, List<int> lineStarts})>{};
      for (final module in [
        'embedded/entry.kmod',
        'embedded/leaf.kmod',
        'embedded/mid.kmod',
        'embedded/top.kmod',
      ]) {
        for (final MapEntry(key: String uri, value: entry)
            in _moduleSourceEntries(module).entries) {
          if (entry.text.isEmpty && entry.lineStarts.isEmpty) continue;
          final ({Uint8List text, List<int> lineStarts})? prev = seen[uri];
          if (prev == null) {
            seen[uri] = entry;
          } else {
            expect(
              _sameBytes(prev.text, entry.text),
              isTrue,
              reason: '$uri text differs across linked modules',
            );
            expect(
              _sameBytes(prev.lineStarts, entry.lineStarts),
              isTrue,
              reason: '$uri lineStarts differ across linked modules',
            );
          }
        }
      }
      expect(utf8.decode(seen['package:leaf/mixins.dart']!.text), _mixins);
      expect(utf8.decode(seen['package:mid/mid.dart']!.text), _mid);
    });

    test('body-only edits to non-mixin libraries still leave outline and '
        'library digests unchanged with --embed-sources', () {
      _compile([..._digestArgs('leaf'), '--embed-sources']);
      _write('leaf/lib/leaf.dart', _leaf.replaceFirst('n * 2', 'n * 3'));
      _compile([..._digestArgs('leaf', out: 'edited'), '--embed-sources']);
      expect(
        _read('out/leaf.koutline/outline.dill'),
        _read('edited/leaf.koutline/outline.dill'),
      );
      expect(
        _read('out/leaf.klib/leaf/lib/leaf.dart'),
        _read('edited/leaf.klib/leaf/lib/leaf.dart'),
      );
      expect(
        _differingKernels('out/leaf.kmod', 'edited/leaf.kmod'),
        isNotEmpty,
      );
    });
  });

  group('env_keys compile check', () {
    test('allows declared keys and await for lowering, and rejects undeclared keys', () {
      _write('checked_ok/lib/checked_ok.dart', '''
const String val = String.fromEnvironment('A', defaultValue: 'none');

Future<int> sum(Stream<int> s) async {
  var total = 0;
  await for (final v in s) {
    total += v;
  }
  return total;
}
''');
      _write('checked_bad/lib/checked_bad.dart', '''
const String val = String.fromEnvironment('B', defaultValue: 'none');
''');
      _write('checked_prod/lib/checked_prod.dart', '''
const bool prod = bool.fromEnvironment('dart.vm.product');
''');

      // Allowed key + `await for` (which lowers `dart.vm.product` via record)
      // passes even when `dart.vm.product` is not in `--env-key`.
      _compile([
        ..._moduleArgs('checked_ok'),
        '--check-env-keys',
        '--env-key',
        'A',
        '--target-label',
        '//pkg:checked_ok',
      ]);

      // Empty `--env-key` passes for `await for`, but direct read of
      // `dart.vm.product` in Dart code is rejected.
      final ProcessResult directProd = _run([
        ..._moduleArgs('checked_prod'),
        '--check-env-keys',
        '--target-label',
        '//pkg:checked_prod',
      ]);
      expect(directProd.exitCode, isNot(0));
      expect(
        '${directProd.stdout}\n${directProd.stderr}',
        allOf(contains('//pkg:checked_prod'), contains("'dart.vm.product'")),
      );

      // Undeclared key fails with an informative message.
      final ProcessResult undeclared = _run([
        ..._moduleArgs('checked_bad'),
        '--check-env-keys',
        '--env-key',
        'A',
        '--target-label',
        '//pkg:checked_bad',
      ]);
      expect(undeclared.exitCode, isNot(0));
      expect(
        '${undeclared.stdout}\n${undeclared.stderr}',
        allOf(contains('//pkg:checked_bad'), contains("'B'"), contains('[A]')),
      );

      // Without `--check-env-keys`, compiling succeeds as before.
      _compile(_moduleArgs('checked_bad'));
    });

    test(
      'kept module worker does not cache stale env reads after envKeysError',
      () async {
        for (var i = 0; i < 256; i++) {
          _write('kept_env/lib/f$i.dart', 'int fn$i() => $i;\n');
        }
        // Start with an undeclared read in one file of a >= 256-source module.
        _write('kept_env/lib/f0.dart', '''
const String bad = String.fromEnvironment('B', defaultValue: 'none');
int fn0() => 0;
''');

        final List<String> args = [
          ..._moduleArgs('kept_env'),
          '--check-env-keys',
          '--env-key',
          'A',
          '--target-label',
          '//pkg:kept_env',
        ];
        final _Worker worker = await _Worker.start();

        // 1. Initial compile fails envKeysError and must not poison _modules.
        final ({int exitCode, String output}) first = await worker.request(
          args,
        );
        expect(first.exitCode, isNot(0));
        expect(first.output, contains("'B'"));

        // 2. Removing the undeclared read without changing CLI args succeeds.
        _write('kept_env/lib/f0.dart', '''
const String ok = String.fromEnvironment('A', defaultValue: 'none');
int fn0() => 0;
''');
        final ({int exitCode, String output}) second = await worker.request(
          args,
        );
        expect(second.exitCode, 0, reason: second.output);

        // 3. Adding an undeclared read on an already-kept module fails and evicts it.
        _write('kept_env/lib/f0.dart', '''
const String ok = String.fromEnvironment('A', defaultValue: 'none');
const String bad = String.fromEnvironment('B', defaultValue: 'none');
int fn0() => 0;
''');
        final ({int exitCode, String output}) third = await worker.request(
          args,
        );
        expect(third.exitCode, isNot(0));
        expect(third.output, contains("'B'"));

        // 4. Removing it again succeeds cleanly.
        _write('kept_env/lib/f0.dart', '''
const String ok = String.fromEnvironment('A', defaultValue: 'none');
int fn0() => 0;
''');
        final ({int exitCode, String output}) fourth = await worker.request(
          args,
        );
        expect(fourth.exitCode, 0, reason: fourth.output);
        expect(await worker.close(), 0);
      },
    );
  });

  group('a module compiled in advance', () {
    // For the web: JavaScript, always built behind a transition.
    var web = false;
    var moved = false;
    var language = '';
    var defines = const <String>[];
    String home() => web || moved ? 'k8-fastbuild-ST-1' : 'k8-fastbuild';

    // The library package `pk`: a part, a ring, a dependency `dep` and a
    // library the VM target leaves out.
    void writePackages(Directory ws) {
      final Directory before = _ws;
      _ws = ws;
      _write('dep/lib/dep.dart', 'int depValue(int x) => x + 1;\n');
      _write('pk/lib/a.dart', '''
import 'package:dep/dep.dart';
import 'b.dart';

part 'a_part.dart';

class A {
  int run(int x) => depValue(x) + part() + (x > 0 ? B().run(x - 1) : 0);
}
''');
      _write('pk/lib/a_part.dart', "part of 'a.dart';\n\nint part() => 2;\n");
      _write(
        'pk/lib/b.dart',
        "import 'a.dart';\n\nclass B {\n  int run(int x) => A().run(x);\n}\n",
      );
      _write('pk/lib/web.dart', "import 'dart:html';\n\nElement? e;\n");
      _write(
        'use/lib/use.dart',
        "import 'package:pk/a.dart';\n\nint use() => A().run(3);\n",
      );
      File(web ? _webPlatform : _platform).copySync('${ws.path}/platform.dill');
      _ws = before;
    }

    String bin(String config) => 'bazel-out/$config/bin';

    /// The request of the one shape for the package [name], in [config].
    List<String> args(
      String name, {
      String? config,
      List<String> deps = const [],
      bool shared = false,
    }) {
      config ??= home();
      final int transition = config.indexOf('-ST-');
      final String suffix = transition < 0 ? '' : config.substring(transition);
      final out = '${bin(config)}/$name';
      final List<String> records = [
        for (final String package in [name, ...deps])
          '$package|$package|$language',
      ];
      _write(
        '$out.closure',
        [
          for (final String dep in deps)
            '--input-kmod\n=$suffix|bin|$dep.koutline',
          for (final define in defines) '-D$define',
          '',
        ].join('\n').trimRight(),
      );
      final List<String> files = [
        for (final FileSystemEntity entity in Directory(
          '${_ws.path}/$name/lib',
        ).listSync(recursive: true))
          if (entity is File) _relative(entity, '$name/lib'),
      ]..sort();
      return [
        '--target',
        if (web) 'dartdevc' else 'vm',
        '--dart-sdk-summary',
        'platform.dill',
        '--packages-file',
        '$out.package_config.json',
        for (final String record in records) ...['--record', record],
        '--multi-root',
        '.',
        '--multi-root-scheme',
        'org-dartlang-root',
        '--check-env-keys',
        for (final define in defines) ...['--env-key', define.split('=').first],
        '--target-label',
        '//$name',
        '--closure-file',
        '$out.closure',
        '--closure-root',
        bin(config),
        for (final String file in files)
          if (file != 'a_part.dart') ...['--source', 'package:$name/$file'],
        for (final String file in files) ...[
          '--input-source',
          '$name/lib/$file',
          '--own-source-file',
          '$name/lib/$file',
        ],
        '--output',
        '$out.kmod',
        '--output-outline',
        '$out.koutline',
        '--excluded-output',
        '$out.excluded',
        '--unused-inputs-list',
        '$out.unused',
        if (shared) ...[
          '--track-widget-creation',
          if (!web) ...['--output-texts', '$out.texts'],
          '--output-env-record', '$out.env', //
        ],
      ];
    }

    /// What Bazel sends for [request]: each file it names, and the files of
    /// the outlines the closure file names.
    Map<String, Uint8List> inputsOf(List<String> request) {
      final inputs = <String, Uint8List>{};
      void add(String path) {
        final file = File('${_ws.path}/$path');
        if (!file.existsSync()) return;
        inputs[path] = ascii.encode(
          [
            for (final int b in sha256Of(file.readAsBytesSync()))
              b.toRadixString(16).padLeft(2, '0'),
          ].join(),
        );
      }

      for (var i = 1; i < request.length; i++) {
        switch (request[i - 1]) {
          case '--dart-sdk-summary' || '--input-source' || '--prebuilt-module':
            add(request[i]);
          case '--closure-file':
            add(request[i]);
            final List<String> lines = _text(request[i]).split('\n');
            for (final line in lines) {
              if (!line.startsWith('=')) continue;
              final String root =
                  request[request.indexOf('--closure-root') + 1];
              final dir = '$root/${line.split('|').last}';
              add('$dir/index.json');
              add('$dir/outline.dill');
            }
        }
      }
      return inputs;
    }

    Future<({int exitCode, String output})> send(
      _Worker worker,
      List<String> request,
    ) => worker.request(request, inputs: inputsOf(request));

    Future<void> compile(_Worker worker, List<String> request) async {
      final ({int exitCode, String output}) result = await send(
        worker,
        request,
      );
      expect(result.exitCode, 0, reason: result.output);
    }

    Map<String, List<int>> outputs(String name, {String? config}) {
      final out = '${bin(config ?? home())}/$name';
      return {
        for (final String dir in ['kmod', 'koutline'])
          for (final MapEntry(:key, :value) in _tree('$out.$dir').entries)
            '$dir/$key': value,
        'excluded': _read('$out.excluded'),
        for (final file in ['texts', 'env'])
          if (File('${_ws.path}/$out.$file').existsSync())
            file: _read('$out.$file'),
      };
    }

    const flags = ['--worker-timing', '--keep-module-min-sources=1'];
    late _Worker worker;

    /// Compiles `dep`, fills `pk.pack` from `pk` and returns what a compile
    /// of `pk` without the pack writes.
    /// With [shared], `pk` is a module that a debug application shares.
    Future<Map<String, List<int>>> fill({
      List<String> started = flags,
      bool shared = false,
    }) async {
      await compile(worker, args('dep'));
      final _Worker plain = await _Worker.start(flags: started);
      await compile(plain, args('pk', deps: ['dep'], shared: shared));
      await plain.close();
      final Map<String, List<int>> compiled = outputs('pk');
      await compile(worker, [
        ...args('pk', deps: ['dep'], shared: shared),
        '--pack-output',
        'pk.pack',
      ]);
      expect(outputs('pk'), compiled);
      return compiled;
    }

    List<String> look({String? config, bool shared = false}) => [
      ...args('pk', config: config, deps: ['dep'], shared: shared),
      '--prebuilt-module',
      'pk.pack',
    ];

    /// Sends [request] and expects it to succeed, and to hit or to miss.
    Future<String> looks(List<String> request, {required bool hit}) async {
      final int from = worker.log.length;
      final ({int exitCode, String output}) result = await send(
        worker,
        request,
      );
      expect(result.exitCode, 0, reason: result.output);
      final said = 'prebuilt=${hit ? 'hit' : 'miss'}';
      // The timing line is written before the response, on another pipe.
      for (var i = 0; i < 400; i++) {
        if (worker.log.substring(from).contains('exit=')) break;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(worker.log.substring(from), contains(said));
      return result.output;
    }

    setUp(() async {
      writePackages(_ws);
      worker = await _Worker.start(flags: flags);
    });

    tearDown(() {
      web = moved = false;
      language = '';
      defines = const [];
      return worker.close();
    });

    for (final (shared, behind, forWeb) in [
      (false, false, false),
      (true, false, false),
      (true, true, false),
      (true, true, true),
    ]) {
      test('gives a hit the bytes of a compile, in another directory and '
          'configuration${shared ? ', with what an application needs' : ''}'
          '${behind ? ', both behind a transition' : ''}'
          '${forWeb ? ', for the web' : ''}', () async {
        moved = behind;
        web = forWeb;
        File(web ? _webPlatform : _platform)
            .copySync('${_ws.path}/platform.dill');
        final Map<String, List<int>> compiled = await fill(shared: shared);
        expect(compiled.containsKey('texts'), shared && !web);
        expect(compiled.containsKey('env'), shared);
        expect(
          compiled.keys,
          containsAll([
            'kmod/index.json',
            if (web) 'kmod/0.js' else 'koutline/sources/pk/lib/web.dart',
          ]),
        );
        await worker.close();
        final Directory filled = _ws;
        final Directory other = Directory.systemTemp.createTempSync('other_');
        addTearDown(() => filled.deleteSync(recursive: true));
        writePackages(other);
        _ws = other;
        File('${filled.path}/pk.pack').copySync('${other.path}/pk.pack');
        worker = await _Worker.start(flags: flags);
        final config = behind ? 'k8-opt-ST-2' : 'k8-opt';
        await compile(worker, args('dep', config: config));
        // Nothing old stays.
        _write('${bin(config)}/pk.kmod/k9.bin', 'old');
        _write('${bin(config)}/pk.koutline/sources/old.dart', 'old');
        await looks(look(config: config, shared: shared), hit: true);
        final Map<String, List<int>> taken = outputs('pk', config: config);
        if (shared) {
          // The record names dependencies by their path.
          final String own = utf8.decode(compiled['env']!);
          expect(own, contains('"${bin(home())}/dep.koutline"'));
          compiled['env'] = utf8.encode(own.replaceAll(home(), config));
          // The sources are no part of the pack.
          if (!web) {
            final String pack = latin1.decode(_read('pk.pack'));
            expect(pack, contains('org-dartlang-root:///pk/lib/a_part.dart'));
            expect(pack, isNot(contains('int part() => 2;')));
          }
        }
        expect(taken, compiled);
        expect(_read('${bin(config)}/pk.unused'), isEmpty);
        expect(
          _text('${bin(config)}/pk.package_config.json'),
          contains('"name": "dep"'),
        );
      });
    }

    test('fills the pack with the bundles the worker writes', () async {
      const unbundled = [...flags, '--bundle-min-kernels=0'];
      await worker.close();
      worker = await _Worker.start(flags: unbundled);
      final Map<String, List<int>> compiled = await fill(started: unbundled);
      expect(compiled.keys, isNot(contains('kmod/k0.bin')));
      await looks(look(), hit: true);
      expect(outputs('pk'), compiled);
    });

    test('does not take a module for a test alone in place of a shared one, '
        'nor the other way round', () async {
      for (final shared in [true, false]) {
        final Map<String, List<int>> compiled = await fill(shared: shared);
        await looks(look(shared: !shared), hit: false);
        await looks(look(shared: shared), hit: true);
        expect(
          {...outputs('pk')}..removeWhere((k, _) => !compiled.containsKey(k)),
          compiled,
        );
        for (final file in ['texts', 'env']) {
          File('${_ws.path}/${bin('k8-fastbuild')}/pk.$file').deleteSync();
        }
      }
    });

    test('does not take a module for the VM in place of one for the web, '
        'nor the other way round', () async {
      for (final filled in [true, false]) {
        for (final bool forWeb in [filled, !filled]) {
          web = forWeb;
          File(web ? _webPlatform : _platform)
              .copySync('${_ws.path}/platform.dill');
          if (forWeb == filled) {
            await fill();
          } else {
            await compile(worker, args('dep'));
          }
          await looks(look(), hit: forWeb == filled);
        }
      }
    });

    for (final forWeb in [false, true]) {
      test('compiles when a transition changed more than the name of the '
          'configuration${forWeb ? ', for the web' : ''}', () async {
        moved = true;
        web = forWeb;
        File(web ? _webPlatform : _platform)
            .copySync('${_ws.path}/platform.dill');
        _write('pk/lib/b.dart', '''
import 'a.dart';

const String mode = String.fromEnvironment('MODE');
const bool product = bool.fromEnvironment('dart.vm.product');

class B {
  int run(int x) => A().run(x) + mode.length + (product ? 1 : 0);
}
''');
        const config = 'k8-fastbuild-ST-2';
        const own = ['MODE=one', 'dart.vm.product=false'];
        void plain() {
          defines = own;
          language = '3.10';
        }

        plain();
        final Map<String, List<int>> compiled = await fill(shared: true);
        List<String> request({bool tracked = true, bool pack = true}) => [
          for (final String arg in args(
            'pk',
            config: config,
            deps: ['dep'],
            shared: true,
          ))
            if (tracked || arg != '--track-widget-creation') arg,
          if (pack) ...['--prebuilt-module', 'pk.pack'],
        ];
        await compile(worker, args('dep', config: config));
        await looks(request(), hit: true);
        for (final (String what, void Function() change, bool tracked)
            in <(String, void Function(), bool)>[
              ('a define', () => defines = ['MODE=other', own.last], true),
              (
                'product mode',
                () => defines = [own.first, 'dart.vm.product=true'],
                true,
              ),
              ('the language version', () => language = '3.9', true),
              ('creation tracking', () {}, false),
            ]) {
          plain();
          change();
          await compile(worker, args('dep', config: config));
          await looks(request(tracked: tracked), hit: false);
          final Map<String, List<int>> made = outputs('pk', config: config);
          // No widget is there to track.
          if (tracked) {
            expect(
              {...made}..remove('env'),
              isNot({...compiled}..remove('env')),
              reason: what,
            );
          }
          final _Worker fresh = await _Worker.start(flags: flags);
          await compile(fresh, request(tracked: tracked, pack: false));
          await fresh.close();
          expect(outputs('pk', config: config), made, reason: what);
        }
      });
    }

    test('compiles when a source was saved after Bazel read it', () async {
      await fill(shared: true);
      final List<String> request = look(shared: true);
      final Map<String, Uint8List> inputs = inputsOf(request);
      _edit('pk/lib/b.dart', 'A().run(x)', 'A().run(x) + 7');
      final ({int exitCode, String output}) result = await worker.request(
        request,
        inputs: inputs,
      );
      expect(result.exitCode, 0, reason: result.output);
      final Map<String, List<int>> made = outputs('pk');
      await worker.close();
      worker = await _Worker.start(flags: flags);
      await compile(worker, args('pk', deps: ['dep'], shared: true));
      expect(made, outputs('pk'));
      expect(latin1.decode(made['texts']!), contains('A().run(x) + 7'));
    });

    test('leaves the worker able to compile what comes next', () async {
      final Map<String, List<int>> compiled = await fill();
      // A hit after a compile of the module the worker keeps.
      await compile(worker, args('pk', deps: ['dep']));
      await looks(look(), hit: true);
      // A dependant, and an edit, against what the hit wrote.
      final List<String> use = args('use', deps: ['pk', 'dep']);
      await compile(worker, use);
      final Map<String, List<int>> used = outputs('use');
      _edit('pk/lib/b.dart', 'A().run(x)', 'A().run(x) + 7');
      await looks(look(), hit: false);
      final Map<String, List<int>> edited = outputs('pk');
      expect(edited, isNot(compiled));
      await worker.close();
      worker = await _Worker.start(flags: flags);
      await compile(worker, args('pk', deps: ['dep']));
      expect(outputs('pk'), edited);
      _edit('pk/lib/b.dart', 'A().run(x) + 7', 'A().run(x)');
      await compile(worker, args('pk', deps: ['dep']));
      expect(outputs('pk'), compiled);
      await compile(worker, args('use', deps: ['pk', 'dep']));
      expect(outputs('use'), used);
    });

    test('compiles on another start flag, on the budget variable and '
        'without digests', () async {
      final Map<String, List<int>> compiled = await fill();
      await worker.close();
      worker = await _Worker.start(flags: [...flags, '--bundle-kernels=3']);
      await looks(look(), hit: false);
      await worker.close();
      worker = await _Worker.start(
        flags: flags,
        environment: {'RULES_DART_MODULE_BUDGET_MB': '700'},
      );
      await looks(look(), hit: false);
      _compile(look());
      expect(outputs('pk'), compiled);
      final ProcessResult filling = _run([
        ...args('pk', deps: ['dep']),
        '--pack-output',
        'none.pack',
      ]);
      expect(filling.exitCode, isNot(0));
      expect('${filling.stderr}', contains('no pack: not an input'));
      expect(File('${_ws.path}/none.pack').existsSync(), isFalse);
    });

    test('compiles when the pack is damaged, and says so', () async {
      final Map<String, List<int>> compiled = await fill();
      final Uint8List bytes = _read('pk.pack');
      bytes[bytes.length - 1] ^= 1;
      File('${_ws.path}/pk.pack').writeAsBytesSync(bytes);
      final String said = await looks(look(), hit: false);
      expect(said, contains('pack of prebuilt modules is damaged'));
      expect(outputs('pk'), compiled);
      // Any other error fails the request.
      File('${_ws.path}/pk.pack').deleteSync();
      final ({int exitCode, String output}) gone = await worker.request(
        look(),
        inputs: {...inputsOf(look()), 'pk.pack': ascii.encode('0' * 64)},
      );
      expect(gone.exitCode, 1);
      expect(gone.output, contains('cannot take the module from the pack'));
    });

    test('fills no pack from a file that changed since its digest', () async {
      await compile(worker, args('dep'));
      final dir = '${bin('k8-fastbuild')}/dep.koutline';
      final List<String> request = [
        ...args('pk', deps: ['dep']),
        '--pack-output',
        'pk.pack',
      ];
      // A source, the closure file, the platform and a dependency's index
      // and outline: each changes after Bazel hashed it.
      for (final path in [
        'pk/lib/a_part.dart',
        '${bin('k8-fastbuild')}/pk.closure',
        'platform.dill',
        '$dir/index.json',
        '$dir/outline.dill',
      ]) {
        final Map<String, Uint8List> inputs = inputsOf(request);
        final Uint8List before = _read(path);
        final file = File('${_ws.path}/$path');
        // Bytes the compile does not mind: a line at the end of a text, and
        // another digest for a kernel.
        if (path.endsWith('.dill')) {
          inputs[path] = ascii.encode('0' * 64);
        } else {
          file.writeAsStringSync('\n', mode: FileMode.append);
        }
        final ({int exitCode, String output}) result = await worker.request(
          request,
          inputs: inputs,
        );
        file.writeAsBytesSync(before);
        expect(result.exitCode, 1, reason: '$path\n${result.output}');
        expect(result.output, contains('$path is not what Bazel sent'));
        expect(File('${_ws.path}/pk.pack').existsSync(), isFalse);
      }
      await compile(worker, request);
    });

    group('fills no pack from', () {
      // What `dep` compiles to, the same for every case.
      final built = <String, Uint8List>{};
      Future<void> compileDep() async {
        if (built.isEmpty) {
          await compile(worker, args('dep'));
          for (final dir in ['kmod', 'koutline']) {
            final out = '${bin('k8-fastbuild')}/dep.$dir';
            for (final String name in _tree(out).keys) {
              built['$out/$name'] = _read('$out/$name');
            }
          }
        }
        built.forEach(
          (path, bytes) => File('${_ws.path}/$path')
            ..createSync(recursive: true)
            ..writeAsBytesSync(bytes),
        );
      }

      // Each case changes the request so that a file without a digest, or
      // the directory or configuration, would decide what goes into it.
      Future<void> refused(
        String why, {
        FutureOr<void> Function()? edit,
        List<String> Function(List<String>)? change,
      }) async {
        await compileDep();
        await edit?.call();
        List<String> request = [
          ...args('pk', deps: ['dep']),
          '--pack-output',
          'pk.pack',
        ];
        final Map<String, Uint8List> inputs = inputsOf(request);
        request = change?.call(request) ?? request;
        _write('pk.pack', 'old');
        final ({int exitCode, String output}) result = await worker.request(
          request,
          inputs: inputs,
        );
        expect(result.exitCode, isNot(0), reason: result.output);
        expect(result.output, contains(why));
        expect(
          File('${_ws.path}/pk.pack').existsSync() && _text('pk.pack') != 'old',
          isFalse,
        );
      }

      void import(String uri) =>
          _write('pk/lib/bad.dart', "import '$uri';\n\nconst int bad = 1;\n");

      test(
        'an import of a file that is not there',
        () => refused('is no input', edit: () => import('gone.dart')),
      );

      test(
        'an import of a file that is there and is no input',
        () => refused(
          'is no input',
          edit: () {
            _write('pk/other.dart', 'int other = 1;\n');
            import('../other.dart');
          },
        ),
      );

      test(
        'a file: import of an absolute path of a source',
        () => refused(
          'a_part.dart is no input',
          edit: () => import('${_ws.uri}pk/lib/a_part.dart'),
        ),
      );

      test(
        'a file: import of an absolute path outside',
        () => refused(
          'is no input',
          edit: () => import('file:///nowhere/x.dart'),
        ),
      );

      // The package config is the one file that needs no digest. Its folder is
      // named as the compiler, which runs in it, sees it: macOS gives the
      // target of a link there, Windows keeps a short name (`RUNNER~1`).
      test('a file: import of an absolute path of the package config', () {
        final Directory before = Directory.current;
        Directory.current = _ws;
        final Uri real = Directory.current.uri;
        Directory.current = before;
        return refused(
          'names its directory or configuration',
          edit: () =>
              import('$real${bin('k8-fastbuild')}/pk.package_config.json'),
        );
      });

      test(
        'an output that names the configuration',
        () => refused(
          'names its directory or configuration',
          edit: () => _write(
            'pk/lib/bad.dart',
            "const String bad = 'bazel-out/k8-fastbuild/bin';\n",
          ),
        ),
      );

      void editIndex(void Function(Map<String, dynamic> index) change) {
        final path = '${bin('k8-fastbuild')}/dep.koutline/index.json';
        final index = jsonDecode(_text(path)) as Map<String, dynamic>;
        change(index);
        _write(path, jsonEncode(index));
      }

      test(
        'an index that names a kernel that is no input',
        () => refused(
          'other.dill is no input',
          edit: () {
            final dir = '${_ws.path}/${bin('k8-fastbuild')}/dep.koutline';
            File('$dir/outline.dill').copySync('$dir/other.dill');
            editIndex((index) => index['outline'] = 'other.dill');
          },
        ),
      );

      test('an index that names a carried module that is no input', () {
        final String id = 'ab' * 32;
        return refused(
          'closure/$id/index.json is no input',
          edit: () async {
            _write('other/lib/other.dart', 'int other = 1;\n');
            await compile(worker, args('other'));
            final dir = '${bin('k8-fastbuild')}/dep.koutline';
            for (final file in ['index.json', 'outline.dill']) {
              File('${_ws.path}/$dir/closure/$id/$file')
                ..createSync(recursive: true)
                ..writeAsBytesSync(
                  _read('${bin('k8-fastbuild')}/other.koutline/$file'),
                );
            }
            editIndex((index) => index['closure'] = [id]);
          },
        );
      });

      test(
        'a request of another shape',
        () => refused(
          'no pack: unknown argument',
          change: (request) => [...request, '--embed-sources'],
        ),
      );

      test(
        'a compile that fails',
        () => refused(
          "undeclared Dart environment key(s) 'C'",
          edit: () => _write(
            'pk/lib/bad.dart',
            "const String bad = String.fromEnvironment('C');\n",
          ),
        ),
      );
    });
  });

  group('--closure-file', () {
    setUp(() {
      _write('core/lib/core.dart', "String coreGreeting() => 'hi';\n");
      _write('user/lib/user.dart', '''
import 'package:core/core.dart';

String userGreeting() => coreGreeting();
''');
      _write('unused_dep/lib/unused_dep.dart', 'int extra() => 1;\n');
    });

    test('produces byte-identical outputs and marks --closure-file unused when nothing is left out', () {
      _compile(_moduleArgs('core'));
      _compile(_moduleArgs('unused_dep'));
      _compile(_moduleArgs('user', deps: ['core']));

      _write(
        'out/user_filed.kmod.closure',
        '--record\n'
            'core|core|\n'
            '--record\n'
            'unused_dep|unused_dep|\n'
            '--input-kmod\n'
            'out/core.koutline\n'
            '--input-kmod\n'
            'out/unused_dep.koutline\n',
      );
      _compile([
        ..._common('out/user_filed.package_config.json', ['user']),
        '--closure-file',
        'out/user_filed.kmod.closure',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'out/user_filed.kmod',
        '--output-outline',
        'out/user_filed.koutline',
        '--excluded-output',
        'out/user_filed.excluded',
        '--unused-inputs-list',
        'out/user_filed.unused',
      ]);

      expect(_sameTree('out/user.kmod', 'out/user_filed.kmod'), isTrue);
      expect(_sameTree('out/user.koutline', 'out/user_filed.koutline'), isTrue);
      expect(
        _unused('user_filed'),
        containsAll(['out/user_filed.kmod.closure', 'out/unused_dep.koutline']),
      );
      expect(_unused('user_filed'), isNot(contains('out/core.koutline')));
    });

    test('keeps --closure-file used when a source is left out', () {
      _compile(_moduleArgs('core'));
      _write('user/lib/bad.dart', "import 'dart:html';\nint bad() => 0;\n");
      _write(
        'out/user_drop.kmod.closure',
        '--record\n'
            'core|core|\n'
            '--input-kmod\n'
            'out/core.koutline\n',
      );
      _compile([
        ..._common('out/user_drop.package_config.json', ['user']),
        '--closure-file',
        'out/user_drop.kmod.closure',
        '--source',
        'package:user/bad.dart',
        '--input-source',
        'user/lib/bad.dart',
        '--own-source-file',
        'user/lib/bad.dart',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'out/user_drop.kmod',
        '--output-outline',
        'out/user_drop.koutline',
        '--excluded-output',
        'out/user_drop.excluded',
        '--unused-inputs-list',
        'out/user_drop.unused',
      ]);

      expect(_unused('user_drop'), isEmpty);
    });

    test('rejects removed --dep-edit-seed flags cleanly', () {
      for (final flag in [
        '--dep-edit-seed',
        '--verify-dep-edit',
        '--dep-edit-closure-percent=50',
        '--dep-edit-rule=used',
      ]) {
        for (final extra in [
          <String>[],
          <String>['--persistent_worker'],
        ]) {
          final ProcessResult result = Process.runSync(_dartaotruntime, [
            _tool,
            ...extra,
            flag,
          ], workingDirectory: _ws.path);
          expect(result.exitCode, 2, reason: '$extra $flag');
          expect(
            '${result.stderr}',
            contains('$flag was removed'),
            reason: '$extra $flag',
          );
        }
      }
    });

    test('works in a persistent worker', () async {
      _compile(_moduleArgs('core'));
      _write(
        'out/user_w.kmod.closure',
        '--record\n'
            'core|core|\n'
            '--input-kmod\n'
            'out/core.koutline\n',
      );
      final List<String> args = [
        ..._common('out/user_w.package_config.json', ['user']),
        '--closure-file',
        'out/user_w.kmod.closure',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'out/user_w.kmod',
        '--output-outline',
        'out/user_w.koutline',
        '--excluded-output',
        'out/user_w.excluded',
        '--unused-inputs-list',
        'out/user_w.unused',
      ];
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1'],
      );
      final ({int exitCode, String output}) r1 = await worker.request(args);
      expect(r1.exitCode, 0, reason: r1.output);
      _edit('user/lib/user.dart', 'coreGreeting()', "'edited'");
      final ({int exitCode, String output}) r2 = await worker.request(args);
      expect(r2.exitCode, 0, reason: r2.output);
      expect(await worker.close(), 0);
      expect(_unused('user_w'), contains('out/user_w.kmod.closure'));
    });

    test('resolves =<rel> --input-kmod entries against --closure-root', () {
      _compile(_moduleArgs('core'));
      _compile(_moduleArgs('unused_dep'));
      _compile(_moduleArgs('user', deps: ['core']));

      _write(
        'out/user_rel.kmod.closure',
        '--record\n'
            'core|core|\n'
            '--record\n'
            'unused_dep|unused_dep|\n'
            '--input-kmod\n'
            '=core.koutline\n'
            '--input-kmod\n'
            '=unused_dep.koutline\n',
      );
      _compile([
        ..._common('out/user_rel.package_config.json', ['user']),
        '--closure-file',
        'out/user_rel.kmod.closure',
        '--closure-root',
        'out',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'out/user_rel.kmod',
        '--output-outline',
        'out/user_rel.koutline',
        '--excluded-output',
        'out/user_rel.excluded',
        '--unused-inputs-list',
        'out/user_rel.unused',
      ]);

      expect(_sameTree('out/user.kmod', 'out/user_rel.kmod'), isTrue);
      expect(_sameTree('out/user.koutline', 'out/user_rel.koutline'), isTrue);
      expect(
        _unused('user_rel'),
        containsAll(['out/user_rel.kmod.closure', 'out/unused_dep.koutline']),
      );
      expect(_unused('user_rel'), isNot(contains('out/core.koutline')));
    });

    test('refuses =<rel> --input-kmod without --closure-root or bazel-out', () {
      _write('out/bad_rel.kmod.closure', '--input-kmod\n=core.koutline\n');
      final ProcessResult res = _run([
        ..._common('out/bad.package_config.json', ['user']),
        '--closure-file',
        'out/bad_rel.kmod.closure',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--output',
        'out/bad.kmod',
        '--excluded-output',
        'out/bad.excluded',
      ]);
      expect(res.exitCode, isNot(0));
      expect(res.stderr, contains('--closure-root'));
    });

    test('resolves =<st>|<kind>|<rel> across -ST- and stripped cfg roots', () {
      _compile([
        ..._common('bazel-out/k8-fastbuild/bin/core.package_config.json', [
          'core',
        ]),
        '--source',
        'package:core/core.dart',
        '--input-source',
        'core/lib/core.dart',
        '--output',
        'bazel-out/k8-fastbuild/bin/pkg/core.kmod',
        '--output-outline',
        'bazel-out/k8-fastbuild/bin/pkg/core.koutline',
        '--excluded-output',
        'bazel-out/k8-fastbuild/bin/pkg/core.excluded',
      ]);
      _write(
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.kmod.closure',
        '--record\ncore|core|\n--input-kmod\n=|bin|pkg/core.koutline\n',
      );
      _compile([
        ..._common(
          'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.package_config.json',
          ['user'],
        ),
        '--closure-file',
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.kmod.closure',
        '--closure-root',
        'bazel-out/k8-fastbuild-ST-999/bin',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.kmod',
        '--output-outline',
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.koutline',
        '--excluded-output',
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.excluded',
        '--unused-inputs-list',
        'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.unused',
      ]);

      _compile([
        ..._common('bazel-out/cfg/bin/core.package_config.json', ['core']),
        '--source',
        'package:core/core.dart',
        '--input-source',
        'core/lib/core.dart',
        '--output',
        'bazel-out/cfg/bin/pkg/core.kmod',
        '--output-outline',
        'bazel-out/cfg/bin/pkg/core.koutline',
        '--excluded-output',
        'bazel-out/cfg/bin/pkg/core.excluded',
      ]);
      _write(
        'bazel-out/cfg/bin/pkg/user_cfg.kmod.closure',
        '--record\ncore|core|\n--input-kmod\n=-ST-abc|bin|pkg/core.koutline\n',
      );
      _compile([
        ..._common('bazel-out/cfg/bin/pkg/user_cfg.package_config.json', [
          'user',
        ]),
        '--closure-file',
        'bazel-out/cfg/bin/pkg/user_cfg.kmod.closure',
        '--closure-root',
        'bazel-out/cfg/bin',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'bazel-out/cfg/bin/pkg/user_cfg.kmod',
        '--output-outline',
        'bazel-out/cfg/bin/pkg/user_cfg.koutline',
        '--excluded-output',
        'bazel-out/cfg/bin/pkg/user_cfg.excluded',
        '--unused-inputs-list',
        'bazel-out/cfg/bin/pkg/user_cfg.unused',
      ]);
      expect(
        _sameTree(
          'bazel-out/k8-fastbuild-ST-999/bin/pkg/user_st.kmod',
          'bazel-out/cfg/bin/pkg/user_cfg.kmod',
        ),
        isTrue,
      );
    });

    test('reads only a declared module where two output folders have the same short name', () async {
      // The same module of two builds: `k8-fastbuild` holds the older one.
      for (final (config, text) in [
        ('k8-fastbuild', 'old'),
        ('k8-dbg', 'new'),
      ]) {
        _write('core/lib/core.dart', "const coreText = '$text';\n");
        final out = 'bazel-out/$config/bin/pkg/core';
        _compile([
          ..._common('$out.package_config.json', ['core']),
          '--source', 'package:core/core.dart',
          '--input-source', 'core/lib/core.dart',
          '--output', '$out.kmod',
          '--output-outline', '$out.koutline',
          '--excluded-output', '$out.excluded', //
        ]);
      }
      _write(
        'user/lib/user.dart',
        "import 'package:core/core.dart';\n"
            "const userText = 'is \$coreText';\n"
            'String text() => userText;\n',
      );
      const out = 'bazel-out/k8-dbg/bin/pkg/user';
      _write(
        '$out.closure',
        '--record\ncore|core|\n--input-kmod\n=|bin|pkg/core.koutline\n',
      );
      List<String> args(List<String> roots) => [
        ..._common('$out.package_config.json', ['user']),
        '--closure-file', '$out.closure',
        for (final root in roots) ...['--closure-root', 'bazel-out/$root/bin'],
        '--source', 'package:user/user.dart',
        '--input-source', 'user/lib/user.dart',
        '--own-source-file', 'user/lib/user.dart',
        '--output', '$out.kmod',
        '--output-outline', '$out.koutline',
        '--excluded-output', '$out.excluded', //
      ];
      Uint8List digest(String path) => ascii.encode(
        sha256Of(File('${_ws.path}/$path').readAsBytesSync())
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(),
      );
      Map<String, Uint8List> declared(List<String> configs) => {
        for (final path in [
          'user/lib/user.dart',
          '$out.closure',
          for (final config in configs)
            for (final file in ['index.json', 'outline.dill'])
              'bazel-out/$config/bin/pkg/core.koutline/$file',
        ])
          path: digest(path),
      };
      const both = ['k8-fastbuild', 'k8-dbg'];
      final _Worker worker = await _Worker.start();
      Future<({int exitCode, String output})> ask(
        List<String> roots,
        List<String> configs,
      ) => worker.request(args(roots), inputs: declared(configs));

      final ({int exitCode, String output}) one = await ask(both, ['k8-dbg']);
      expect(one.exitCode, 0, reason: one.output);
      final kernel = String.fromCharCodes([
        for (final List<int> bytes in _tree('$out.kmod').values) ...bytes,
      ]);
      expect(kernel, contains('is new'));
      expect(kernel, isNot(contains('is old')));

      final ({int exitCode, String output}) two = await ask(both, both);
      expect(two.exitCode, isNot(0));
      expect(two.output, contains('two different builds of one library'));
      expect(two.output, contains('$out.kmod: its dependencies hold'));
      expect(two.output, contains('  //pkg:core'));
      expect(two.output, contains('bazel-out/k8-fastbuild/bin/pkg/core'));
      expect(two.output, contains('bazel-out/k8-dbg/bin/pkg/core'));
      // `args` passes no `--target-label`, so no guessed cquery line is
      // printed; `stArgs` below checks the cquery line with `--target-label`.
      expect(two.output, isNot(contains('bazel cquery')));
      expect(two.output, isNot(contains('Asked to load several summaries')));

      // The same outline in both modes: one of them.
      final olds = Directory(
        '${_ws.path}/bazel-out/k8-fastbuild/bin/pkg/core.koutline',
      );
      final Map<String, Uint8List> kept = {
        for (final File file in olds.listSync().whereType<File>())
          file.path: file.readAsBytesSync(),
      };
      for (final String path in kept.keys) {
        File(path.replaceFirst('k8-fastbuild', 'k8-dbg')).copySync(path);
      }
      final ({int exitCode, String output}) same = await ask(both, both);
      expect(same.exitCode, 0, reason: same.output);
      kept.forEach((path, bytes) => File(path).writeAsBytesSync(bytes));

      // A build setting transition (`-ST-<hash>`) beside the plain config:
      // equal outlines pass, different outlines stop with the same message.
      const stCfg = 'k8-dbg-ST-0123456789ab';
      _write(
        '$out.st.closure',
        '--record\ncore|core|\n'
            '--input-kmod\n=|bin|pkg/core.koutline\n'
            '--input-kmod\n=-ST-0123456789ab|bin|pkg/core.koutline\n',
      );
      final List<String> stArgs = [
        ..._common('$out.package_config.json', ['user']),
        '--target-label', '//pkg:user',
        '--closure-file', '$out.st.closure',
        '--closure-root', 'bazel-out/k8-dbg/bin',
        '--source', 'package:user/user.dart',
        '--input-source', 'user/lib/user.dart',
        '--own-source-file', 'user/lib/user.dart',
        '--output', '$out.kmod',
        '--output-outline', '$out.koutline',
        '--excluded-output', '$out.excluded', //
      ];
      Map<String, Uint8List> stDeclared() => {
        for (final path in [
          'user/lib/user.dart',
          '$out.st.closure',
          for (final config in ['k8-dbg', stCfg])
            for (final file in ['index.json', 'outline.dill'])
              'bazel-out/$config/bin/pkg/core.koutline/$file',
        ])
          path: digest(path),
      };
      for (final file in ['index.json', 'outline.dill']) {
        final target = File(
          '${_ws.path}/bazel-out/$stCfg/bin/pkg/core.koutline/$file',
        )..parent.createSync(recursive: true);
        File('${_ws.path}/bazel-out/k8-dbg/bin/pkg/core.koutline/$file')
            .copySync(target.path);
      }
      final ({int exitCode, String output}) stSame = await worker.request(
        stArgs,
        inputs: stDeclared(),
      );
      expect(stSame.exitCode, 0, reason: stSame.output);
      expect(stSame.output, isEmpty);

      for (final file in ['index.json', 'outline.dill']) {
        File(
          '${_ws.path}/bazel-out/k8-fastbuild/bin/pkg/core.koutline/$file',
        ).copySync('${_ws.path}/bazel-out/$stCfg/bin/pkg/core.koutline/$file');
      }
      final ({int exitCode, String output}) stTwo = await worker.request(
        stArgs,
        inputs: stDeclared(),
      );
      expect(stTwo.exitCode, isNot(0));
      expect(stTwo.output, contains('two different builds of one library'));
      expect(stTwo.output, contains('  //pkg:core'));
      expect(stTwo.output, contains('bazel-out/k8-dbg/bin/pkg/core.koutline'));
      expect(stTwo.output, contains('bazel-out/$stCfg/bin/pkg/core.koutline'));
      expect(
        stTwo.output,
        contains(
          'bazel cquery --noimplicit_deps '
          '"allpaths(//pkg:user, '
          "filter('//:?pkg.core\$', deps(//pkg:user)))\"",
        ),
      );
      expect(stTwo.output, isNot(contains('Asked to load several summaries')));

      // Equal `index.json` and `outline.dill` with differing excluded
      // `sources/<key>`: must refuse, never silently pick the first build.
      final stIndex = Map<String, Object?>.of(
        jsonDecode(
          File('${_ws.path}/bazel-out/k8-dbg/bin/pkg/core.koutline/index.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>,
      );
      final String excludedIndex = jsonEncode({
        ...stIndex,
        'excluded': ['pkg/core.dart'],
        'reasons': {'pkg/core.dart': 'left out'},
      });
      for (final (String config, String src) in [
        ('k8-dbg', 'main'),
        (stCfg, 'alt'),
      ]) {
        _write(
          'bazel-out/$config/bin/pkg/core.koutline/index.json',
          excludedIndex,
        );
        File(
          '${_ws.path}/bazel-out/$config/bin/pkg/core.koutline/outline.dill',
        ).writeAsBytesSync(
          File(
            '${_ws.path}/bazel-out/k8-dbg/bin/pkg/core.koutline/outline.dill',
          ).readAsBytesSync(),
        );
        _write(
          'bazel-out/$config/bin/pkg/core.koutline/sources/pkg/core.dart',
          "const coreText = '$src';\n",
        );
      }
      Map<String, Uint8List> stExtraDeclared(List<String> extra) => {
        ...stDeclared(),
        for (final path in extra) path: digest(path),
      };
      final srcFiles = [
        'bazel-out/k8-dbg/bin/pkg/core.koutline/sources/pkg/core.dart',
        'bazel-out/$stCfg/bin/pkg/core.koutline/sources/pkg/core.dart',
      ];
      final ({int exitCode, String output}) stSrcDiff = await worker.request(
        stArgs,
        inputs: stExtraDeclared(srcFiles),
      );
      expect(stSrcDiff.exitCode, isNot(0));
      expect(stSrcDiff.output, contains('two different builds of one library'));
      // Missing excluded source digest must also be treated as different.
      final ({int exitCode, String output}) stSrcMissing = await worker.request(
        stArgs,
        inputs: stExtraDeclared([srcFiles.first]),
      );
      expect(stSrcMissing.exitCode, isNot(0));
      expect(
        stSrcMissing.output,
        contains('two different builds of one library'),
      );
      // Identical excluded source passes silently.
      _write(srcFiles.last, "const coreText = 'main';\n");
      // Missing excluded source digest must still be treated as different even
      // when both files on disk match (no disk fallback in worker mode).
      final ({int exitCode, String output}) stSrcMissingEqualDisk = await worker
          .request(stArgs, inputs: stExtraDeclared([srcFiles.first]));
      expect(stSrcMissingEqualDisk.exitCode, isNot(0));
      expect(
        stSrcMissingEqualDisk.output,
        contains('two different builds of one library'),
      );
      final ({int exitCode, String output}) stSrcSame = await worker.request(
        stArgs,
        inputs: stExtraDeclared(srcFiles),
      );
      expect(stSrcSame.exitCode, 0, reason: stSrcSame.output);
      expect(stSrcSame.output, isEmpty);

      // Equal outer `index.json` and `outline.dill` with differing
      // `closure/<id>/index.json` or `closure/<id>/outline.dill`: must refuse.
      final String closureId = sha256Of(
        File('${_ws.path}/bazel-out/k8-dbg/bin/pkg/core.koutline/outline.dill')
            .readAsBytesSync(),
      ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
      final String closureIndex = jsonEncode({
        ...stIndex,
        'closure': [closureId],
      });
      final List<String> closureFiles = [
        for (final config in ['k8-dbg', stCfg]) ...[
          'bazel-out/$config/bin/pkg/core.koutline/closure/$closureId/index.json',
          'bazel-out/$config/bin/pkg/core.koutline/closure/$closureId/outline.dill',
        ],
      ];
      for (final (String config, String reason) in [
        ('k8-dbg', 'reasonA'),
        (stCfg, 'reasonB'),
      ]) {
        _write(
          'bazel-out/$config/bin/pkg/core.koutline/index.json',
          closureIndex,
        );
        _write(
          'bazel-out/$config/bin/pkg/core.koutline/closure/$closureId/index.json',
          jsonEncode({
            'version': 2,
            'outline': 'outline.dill',
            'excluded': <String>[],
            'reasons': {'x.dart': reason},
          }),
        );
        File(
          '${_ws.path}/bazel-out/$config/bin/pkg/core.koutline/closure/$closureId/outline.dill',
        ).writeAsBytesSync(
          File(
            '${_ws.path}/bazel-out/k8-dbg/bin/pkg/core.koutline/outline.dill',
          ).readAsBytesSync(),
        );
      }
      final ({int exitCode, String output}) stClosureIdxDiff = await worker
          .request(stArgs, inputs: stExtraDeclared(closureFiles));
      expect(stClosureIdxDiff.exitCode, isNot(0));
      expect(
        stClosureIdxDiff.output,
        contains('two different builds of one library'),
      );
      // Equal carried `index.json`, differing carried `outline.dill`.
      File('${_ws.path}/${closureFiles[2]}').writeAsStringSync(
        File('${_ws.path}/${closureFiles[0]}').readAsStringSync(),
      );
      File('${_ws.path}/${closureFiles[3]}').writeAsStringSync('other-outline');
      final ({int exitCode, String output}) stClosureDillDiff = await worker
          .request(stArgs, inputs: stExtraDeclared(closureFiles));
      expect(stClosureDillDiff.exitCode, isNot(0));
      expect(
        stClosureDillDiff.output,
        contains('two different builds of one library'),
      );
      // Equal carried `index.json` and `outline.dill` passes silently.
      File('${_ws.path}/${closureFiles[3]}').writeAsBytesSync(
        File('${_ws.path}/${closureFiles[1]}').readAsBytesSync(),
      );
      final ({int exitCode, String output}) stClosureSame = await worker
          .request(stArgs, inputs: stExtraDeclared(closureFiles));
      expect(stClosureSame.exitCode, 0, reason: stClosureSame.output);
      expect(stClosureSame.output, isEmpty);

      // A dependency that a transition builds in another mode: no root names
      // its folder, and the request does.
      final ({int exitCode, String output}) other = await ask(
        ['k8-fastbuild'],
        ['k8-dbg'],
      );
      expect(other.exitCode, 0, reason: other.output);

      // The old module lies there, and nothing says it is this build's.
      final ({int exitCode, String output}) none = await ask([
        'k8-fastbuild',
      ], const []);
      expect(none.exitCode, isNot(0));
      expect(none.output, contains('is no input of the request'));
      await worker.close();

      // One compile in its own process has no list of inputs to ask.
      final ProcessResult alone = _run(args(both));
      expect(alone.exitCode, isNot(0));
      expect(alone.stderr, contains('names more than one module'));
    });

    test('reads -D defines from --closure-file and marks it unused only when no env key is read', () {
      _compile(_moduleArgs('core'));
      _write('reader/lib/reader.dart', '''
const String mode = String.fromEnvironment('MODE', defaultValue: 'unset');
String readMode() => mode;
''');
      _write('checker/lib/checker.dart', '''
const bool hasMode = bool.hasEnvironment('MODE');
bool checkMode() => hasMode;
''');
      _write('awaiter/lib/awaiter.dart', '''
Future<int> sum(Stream<int> s) async {
  var total = 0;
  await for (final v in s) total += v;
  return total;
}
''');

      _compile([
        ..._moduleArgs('user', deps: ['core']),
        '-DMODE=prod',
      ]);
      _write(
        'out/user_def.kmod.closure',
        '--record\n'
            'core|core|\n'
            '--input-kmod\n'
            'out/core.koutline\n'
            '-DMODE=prod\n'
            '-DEXTRA=ignored\n',
      );
      _compile([
        ..._common('out/user_def.package_config.json', ['user']),
        '--closure-file',
        'out/user_def.kmod.closure',
        '--source',
        'package:user/user.dart',
        '--input-source',
        'user/lib/user.dart',
        '--own-source-file',
        'user/lib/user.dart',
        '--output',
        'out/user_def.kmod',
        '--output-outline',
        'out/user_def.koutline',
        '--excluded-output',
        'out/user_def.excluded',
        '--unused-inputs-list',
        'out/user_def.unused',
      ]);
      expect(_sameTree('out/user.kmod', 'out/user_def.kmod'), isTrue);
      expect(_unused('user_def'), contains('out/user_def.kmod.closure'));

      // A library that reads String.fromEnvironment keeps --closure-file used
      // and matches inline -D byte-for-byte.
      _compile([..._moduleArgs('reader'), '-DMODE=prod']);
      _write('out/reader_def.kmod.closure', '-DMODE=prod\n');
      _compile([
        ..._common('out/reader_def.package_config.json', ['reader']),
        '--closure-file',
        'out/reader_def.kmod.closure',
        '--source',
        'package:reader/reader.dart',
        '--input-source',
        'reader/lib/reader.dart',
        '--own-source-file',
        'reader/lib/reader.dart',
        '--output',
        'out/reader_def.kmod',
        '--output-outline',
        'out/reader_def.koutline',
        '--excluded-output',
        'out/reader_def.excluded',
        '--unused-inputs-list',
        'out/reader_def.unused',
      ]);
      expect(_sameTree('out/reader.kmod', 'out/reader_def.kmod'), isTrue);
      expect(
        _unused('reader_def'),
        isNot(contains('out/reader_def.kmod.closure')),
      );

      // bool.hasEnvironment also counts as an environment read.
      _write('out/checker_def.kmod.closure', '-DMODE=prod\n');
      _compile([
        ..._common('out/checker_def.package_config.json', ['checker']),
        '--closure-file',
        'out/checker_def.kmod.closure',
        '--source',
        'package:checker/checker.dart',
        '--input-source',
        'checker/lib/checker.dart',
        '--own-source-file',
        'checker/lib/checker.dart',
        '--output',
        'out/checker_def.kmod',
        '--output-outline',
        'out/checker_def.koutline',
        '--excluded-output',
        'out/checker_def.excluded',
        '--unused-inputs-list',
        'out/checker_def.unused',
      ]);
      expect(
        _unused('checker_def'),
        isNot(contains('out/checker_def.kmod.closure')),
      );

      // dart.vm.product override via --closure-file overrides inline
      // -Ddart.vm.product=false and keeps --closure-file used when lowered
      // (e.g. `await for`).
      _compile([..._moduleArgs('awaiter'), '-Ddart.vm.product=true']);
      _write('out/awaiter_def.kmod.closure', '-Ddart.vm.product=true\n');
      _compile([
        ..._common('out/awaiter_def.package_config.json', ['awaiter']),
        '--closure-file',
        'out/awaiter_def.kmod.closure',
        '--source',
        'package:awaiter/awaiter.dart',
        '--input-source',
        'awaiter/lib/awaiter.dart',
        '--own-source-file',
        'awaiter/lib/awaiter.dart',
        '--output',
        'out/awaiter_def.kmod',
        '--output-outline',
        'out/awaiter_def.koutline',
        '--excluded-output',
        'out/awaiter_def.excluded',
        '--unused-inputs-list',
        'out/awaiter_def.unused',
      ]);
      expect(_sameTree('out/awaiter.kmod', 'out/awaiter_def.kmod'), isTrue);
      expect(
        _unused('awaiter_def'),
        isNot(contains('out/awaiter_def.kmod.closure')),
      );
    });

    test(
      'worker recompiles with updated -D in --closure-file when env was read',
      () async {
        _write('reader/lib/reader.dart', '''
const String mode = String.fromEnvironment('MODE', defaultValue: 'unset');
String readMode() => mode;
''');
        _write('out/reader_w.kmod.closure', '-DMODE=first\n');
        final List<String> args = [
          ..._common('out/reader_w.package_config.json', ['reader']),
          '--closure-file',
          'out/reader_w.kmod.closure',
          '--source',
          'package:reader/reader.dart',
          '--input-source',
          'reader/lib/reader.dart',
          '--own-source-file',
          'reader/lib/reader.dart',
          '--output',
          'out/reader_w.kmod',
          '--output-outline',
          'out/reader_w.koutline',
          '--excluded-output',
          'out/reader_w.excluded',
          '--unused-inputs-list',
          'out/reader_w.unused',
        ];
        final _Worker worker = await _Worker.start();
        final ({int exitCode, String output}) r1 = await worker.request(args);
        expect(r1.exitCode, 0, reason: r1.output);
        expect(
          _unused('reader_w'),
          isNot(contains('out/reader_w.kmod.closure')),
        );

        _write('out/reader_w.kmod.closure', '-DMODE=second\n');
        final ({int exitCode, String output}) r2 = await worker.request(args);
        expect(r2.exitCode, 0, reason: r2.output);
        expect(await worker.close(), 0);
        expect(
          _unused('reader_w'),
          isNot(contains('out/reader_w.kmod.closure')),
        );

        _compile([
          ..._common('out/reader_ref.package_config.json', ['reader']),
          '-DMODE=second',
          '--source',
          'package:reader/reader.dart',
          '--input-source',
          'reader/lib/reader.dart',
          '--own-source-file',
          'reader/lib/reader.dart',
          '--output',
          'out/reader_ref.kmod',
          '--output-outline',
          'out/reader_ref.koutline',
          '--excluded-output',
          'out/reader_ref.excluded',
        ]);
        expect(_sameTree('out/reader_w.kmod', 'out/reader_ref.kmod'), isTrue);
      },
    );
  });

  group('kept-state fast paths', () {
    List<String> timingLinesOf(_Worker worker) => const LineSplitter()
        .convert(worker.log)
        .where((l) => l.contains('module_compiler: timing '))
        .toList();

    // The sources in [paths], and every outline compiled so far.
    Map<String, Uint8List> digestsOf(List<String> paths) => {
      for (final String p in [
        ...paths,
        for (final String module in ['leaf', 'mid'])
          if (Directory('${_ws.path}/out/$module.koutline').existsSync())
            for (final String file in _tree('out/$module.koutline').keys)
              'out/$module.koutline/$file',
      ])
        p: sha256Of(File('${_ws.path}/$p').readAsBytesSync()),
    };

    test('re-checks conditional imports when added, removed, or condition '
        'changes in a kept module', () async {
      _compile(_moduleArgs('leaf'));
      _compile(_moduleArgs('mid', deps: ['leaf']));
      _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart';

String headline() {
  return greet('top');
}
''');
      _write('top/lib/other.dart', '''
int otherValue() {
  return 1;
}
''');
      final sources = ['top/lib/top.dart', 'top/lib/other.dart'];
      final List<String> args = _moduleArgs(
        'top',
        deps: ['leaf', 'mid'],
        out: 'kept',
        inputs: {'leaf': 'out/leaf.koutline', 'mid': 'out/mid.koutline'},
        extra: [
          '--check-imports',
          '--target-label',
          '//top',
          '--own-package',
          'top',
          '--direct-package',
          'leaf',
        ],
      );
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1', '--worker-timing'],
      );
      try {
        // Initial compile: no conditional import; populates cached empty list.
        ({int exitCode, String output}) res = await worker.request(
          args,
          inputs: digestsOf(sources),
        );
        expect(res.exitCode, 0, reason: res.output);

        // Unrelated edit in other.dart: top.dart is reused from cache.
        _write('top/lib/other.dart', '''
int otherValue() {
  return 2;
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);
        expect(timingLinesOf(worker).last, contains('reused=1'));

        // Add conditional import of undeclared package: must fail layering.
        _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:mid/mid.dart';

String headline() {
  return greet('top');
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 1);
        expect(
          res.output,
          contains("imports 'package:mid/mid.dart', but package 'mid' is not"),
        );

        // Change condition only (still undeclared): must still fail.
        _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.io) 'package:mid/mid.dart';

String headline() {
  return greet('top');
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 1);
        expect(
          res.output,
          contains("imports 'package:mid/mid.dart', but package 'mid' is not"),
        );

        // Remove conditional import: must pass again and match fresh compile.
        _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart';

String headline() {
  return greet('top');
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);

        // Add allowed conditional import and change its condition: must pass
        // and match a fresh compile byte-for-byte.
        _write('top/lib/top.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:leaf/mixins.dart';

String headline() {
  return greet('top');
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);

        _write('top/lib/top.dart', '''
import 'package:leaf/mixins.dart'
    if (dart.library.io) 'package:leaf/leaf.dart';

String headline() {
  return greet('top');
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);
      } finally {
        expect(await worker.close(), 0);
      }

      _compile(
        _moduleArgs(
          'top',
          deps: ['leaf', 'mid'],
          out: 'fresh',
          inputs: {'leaf': 'out/leaf.koutline', 'mid': 'out/mid.koutline'},
          extra: [
            '--check-imports',
            '--target-label',
            '//top',
            '--own-package',
            'top',
            '--direct-package',
            'leaf',
          ],
        ),
      );
      expect(_sameTree('kept/top.kmod', 'fresh/top.kmod'), isTrue);
      expect(_sameTree('kept/top.koutline', 'fresh/top.koutline'), isTrue);
    });

    test('handles moving a file to another library as a part in a kept '
        'module with layering checks', () async {
      _compile(_moduleArgs('leaf'));
      _write('pm/lib/a.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:leaf/mixins.dart';
part 'p.dart';

String fromA() => greet(partValue());
''');
      _write('pm/lib/b.dart', '''
String fromB() {
  return 'b';
}
''');
      _write('pm/lib/p.dart', '''
part of 'a.dart';

String partValue() => 'from-p';
''');
      final sources = ['pm/lib/a.dart', 'pm/lib/b.dart', 'pm/lib/p.dart'];
      final List<String> args = _moduleArgs(
        'pm',
        deps: ['leaf'],
        out: 'kept',
        inputs: {'leaf': 'out/leaf.koutline'},
        extra: [
          '--check-imports',
          '--target-label',
          '//pm',
          '--own-package',
          'pm',
          '--direct-package',
          'leaf',
        ],
      );
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1', '--worker-timing'],
      );
      try {
        ({int exitCode, String output}) res = await worker.request(
          args,
          inputs: digestsOf(sources),
        );
        expect(res.exitCode, 0, reason: res.output);

        // Move p.dart from a.dart to b.dart.
        _write('pm/lib/a.dart', '''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:leaf/mixins.dart';

String fromA() => greet('a');
''');
        _write('pm/lib/b.dart', '''
part 'p.dart';

String fromB() {
  return partValue();
}
''');
        _write('pm/lib/p.dart', '''
part of 'b.dart';

String partValue() => 'moved-to-b';
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);
      } finally {
        expect(await worker.close(), 0);
      }

      _compile(
        _moduleArgs(
          'pm',
          deps: ['leaf'],
          out: 'fresh',
          inputs: {'leaf': 'out/leaf.koutline'},
          extra: [
            '--check-imports',
            '--target-label',
            '//pm',
            '--own-package',
            'pm',
            '--direct-package',
            'leaf',
          ],
        ),
      );
      expect(_sameTree('kept/pm.kmod', 'fresh/pm.kmod'), isTrue);
      expect(_sameTree('kept/pm.koutline', 'fresh/pm.koutline'), isTrue);
    });

    test('preserves updated text for --embed-sources edits with identical '
        'line starts in a kept module', () async {
      _write('em/lib/a.dart', '''
int valueOfA(int x) {
  return x + 1;
}
''');
      _write('em/lib/b.dart', '''
int valueOfB(int x) {
  return x + 9;
}
''');
      final sources = ['em/lib/a.dart', 'em/lib/b.dart'];
      final List<String> args = _moduleArgs(
        'em',
        out: 'kept',
        extra: ['--embed-sources'],
      );
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1', '--worker-timing'],
      );
      try {
        ({int exitCode, String output}) res = await worker.request(
          args,
          inputs: digestsOf(sources),
        );
        expect(res.exitCode, 0, reason: res.output);

        // Same line starts, different source text bytes.
        _write('em/lib/a.dart', '''
int valueOfA(int x) {
  return x + 2;
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);
        expect(timingLinesOf(worker).last, contains('reused=1'));
      } finally {
        expect(await worker.close(), 0);
      }

      final Map<String, ({Uint8List text, List<int> lineStarts})> entries =
          _moduleSourceEntries('kept/em.kmod');
      expect(utf8.decode(entries['package:em/a.dart']!.text), contains('+ 2'));
      expect(utf8.decode(entries['package:em/b.dart']!.text), contains('+ 9'));

      _compile(_moduleArgs('em', out: 'fresh', extra: ['--embed-sources']));
      expect(_sameTree('kept/em.kmod', 'fresh/em.kmod'), isTrue);
      expect(_sameTree('kept/em.koutline', 'fresh/em.koutline'), isTrue);
    });

    test('recompiles a dependent library whose sibling declaration changed '
        'without reusing stale layering or default-value state', () async {
      _compile(_moduleArgs('leaf'));
      _write('rc/lib/base.dart', '''
class Base {
  const Base();
  int tag() => 1;
}
''');
      _write('rc/lib/user.dart', r'''
import 'package:leaf/leaf.dart'
    if (dart.library.html) 'package:leaf/mixins.dart';
import 'base.dart';

String callBase({Base b = const Base()}) {
  return greet('${b.tag()}');
}
''');
      _write('rc/lib/alone.dart', '''
int alone() {
  return 7;
}
''');
      final sources = [
        'rc/lib/base.dart',
        'rc/lib/user.dart',
        'rc/lib/alone.dart',
      ];
      final List<String> args = _moduleArgs(
        'rc',
        deps: ['leaf'],
        out: 'kept',
        inputs: {'leaf': 'out/leaf.koutline'},
        extra: [
          '--check-imports',
          '--target-label',
          '//rc',
          '--own-package',
          'rc',
          '--direct-package',
          'leaf',
        ],
      );
      final _Worker worker = await _Worker.start(
        flags: ['--keep-module-min-sources=1', '--worker-timing'],
      );
      try {
        ({int exitCode, String output}) res = await worker.request(
          args,
          inputs: digestsOf(sources),
        );
        expect(res.exitCode, 0, reason: res.output);

        // Declaration change in base.dart forces user.dart to recompile while
        // alone.dart stays reused.
        _write('rc/lib/base.dart', '''
class Base {
  const Base();
  num tag() => 2;
  int extra() => 3;
}
''');
        res = await worker.request(args, inputs: digestsOf(sources));
        expect(res.exitCode, 0, reason: res.output);
        expect(timingLinesOf(worker).last, contains('reused=1'));
      } finally {
        expect(await worker.close(), 0);
      }

      _compile(
        _moduleArgs(
          'rc',
          deps: ['leaf'],
          out: 'fresh',
          inputs: {'leaf': 'out/leaf.koutline'},
          extra: [
            '--check-imports',
            '--target-label',
            '//rc',
            '--own-package',
            'rc',
            '--direct-package',
            'leaf',
          ],
        ),
      );
      expect(_sameTree('kept/rc.kmod', 'fresh/rc.kmod'), isTrue);
      expect(_sameTree('kept/rc.koutline', 'fresh/rc.koutline'), isTrue);
    });
  });
}

/// Reads non-placeholder source-table entries from every `.dill` in [dir].
Map<String, ({Uint8List text, List<int> lineStarts})> _moduleSourceEntries(
  String dir,
) {
  final out = <String, ({Uint8List text, List<int> lineStarts})>{};
  for (final List<int> kernel in _kernelsOf(dir)) {
    final bytes = Uint8List.fromList(kernel);
    final bd = ByteData.sublistView(bytes);
    final int libraries = bd.getUint32(bytes.length - 8);
    final int index = bytes.length - (libraries + 12) * 4;
    final int sources = bd.getUint32(index);
    final int constants = bd.getUint32(index + 4);
    final reader = _BinaryReader(bytes, sources + 4, constants);
    for (var i = 0; i < bd.getUint32(sources); i++) {
      final String uri = utf8.decode(reader.run());
      final Uint8List text = reader.run();
      final int count = reader.u30();
      final lineStarts = <int>[for (var j = 0; j < count; j++) reader.u30()];
      final String importUri = utf8.decode(reader.run());
      reader.skipRun();
      if (text.isEmpty && lineStarts.isEmpty) continue;
      out[importUri.isNotEmpty ? importUri : uri] = (
        text: text,
        lineStarts: lineStarts,
      );
    }
  }
  return out;
}

class _BinaryReader {
  _BinaryReader(this.bytes, this.pos, this.limit);

  final Uint8List bytes;
  final int limit;
  int pos;

  int _next() {
    if (pos >= limit) throw const FormatException('truncated source table');
    return bytes[pos++];
  }

  int u30() {
    final int b0 = _next();
    if (b0 & 0x80 == 0) return b0;
    if (b0 & 0x40 == 0) return ((b0 & 0x3f) << 8) | _next();
    final int b1 = _next();
    final int b2 = _next();
    return ((b0 & 0x3f) << 24) | (b1 << 16) | (b2 << 8) | _next();
  }

  Uint8List run() {
    final int n = u30();
    if (pos + n > limit) throw const FormatException('truncated string');
    final out = Uint8List.sublistView(bytes, pos, pos + n);
    pos += n;
    return out;
  }

  void skipRun() {
    final int n = u30();
    for (var i = 0; i < n; i++) {
      u30();
    }
  }
}

const _timingEnv = 'RULES_DART_WORKER_TIMING';
