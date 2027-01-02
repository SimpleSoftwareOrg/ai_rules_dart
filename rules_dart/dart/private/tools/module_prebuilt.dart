// Key and pack file for a module compiled in advance.
//
// `module_compiler.dart` takes modules from a pack and fills one. A wrong
// match puts another module in a user's build; a miss only costs the compile.
// So the key knows one shape of request, the one a hosted package's library
// module is compiled with, and every other request has no key. One that reads
// or writes library digests is another shape: a package from a lock has none.
// Three options may be there or not, as the module is for a test alone or for
// a debug application too ([_optional]).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lib/kernel_text.dart';
import 'lib/worker_protocol.dart' show sha256Of;
import 'module_env.dart' show longPath;

/// The option that names the pack. The key leaves out the option, its value
/// and the pack among the inputs.
const String prebuiltPackFlag = '--prebuilt-module';

/// The option that fills a pack. The key leaves it out, as it does the pack,
/// so the request that fills a pack has the key of the one that looks in it.
const String packOutputFlag = '--pack-output';

/// A request that has a key.
///
/// `root` is `bazel-out/<configuration>`. `outputs` are the files and
/// directories a pack holds for the request, relative to `root`. The compiler
/// writes two more itself: the package config, before it looks for a module,
/// and the list of unused inputs. That one names files with their
/// configuration, and is empty for a module from a pack: every input counted.
///
/// `envRecord` and `texts` are the two of the `outputs` a pack holds in another
/// form ([packedOutput]), or null.
typedef PrebuiltRequest = ({
  String key,
  String root,
  List<String> outputs,
  String? envRecord,
  String? texts,
});

/// What an option's value is, and so what the key asks of it.
enum _Value {
  /// Taken as it is.
  text,

  /// The URI of a source: `package:` only, as another one may depend on the
  /// working directory.
  uri,

  /// The working directory, `.`.
  here,

  /// A file that is an input, outside `bazel-out`.
  source,

  /// The configuration's `bin` directory.
  bin,

  /// The closure file: an input whose lines have to fit too.
  closure,

  /// An output a pack holds, and no input.
  output,

  /// An output the compiler always writes itself, and no input: a package
  /// config that is one was not written from the records.
  written,
}

const _envRecordFlag = '--output-env-record';
const _textsFlag = '--output-texts';

/// Every option of the one shape. Each is there once, but for [_repeated],
/// [_optional] and [_ofThePack].
const _options = <String, _Value?>{
  '--target': _Value.text,
  '--dart-sdk-summary': _Value.source,
  '--packages-file': _Value.written,
  '--record': _Value.text,
  '--multi-root': _Value.here,
  '--multi-root-scheme': _Value.text,
  '--check-env-keys': null,
  '--env-key': _Value.text,
  '--target-label': _Value.text,
  '--closure-file': _Value.closure,
  '--closure-root': _Value.bin,
  '--source': _Value.uri,
  '--input-source': _Value.source,
  '--own-source-file': _Value.source,
  '--output': _Value.output,
  '--output-outline': _Value.output,
  '--excluded-output': _Value.output,
  '--track-widget-creation': null,
  _envRecordFlag: _Value.output,
  _textsFlag: _Value.output,
  '--unused-inputs-list': _Value.written,
  prebuiltPackFlag: _Value.source,
  packOutputFlag: _Value.text,
};

const _repeated = {
  '--record',
  '--env-key',
  '--source',
  '--input-source',
  '--own-source-file',
};

/// What a module that a debug application shares is compiled with besides.
/// Each counts, so a module without them never gets the bytes of one with them.
const Set<String> _optional = {
  '--track-widget-creation',
  _envRecordFlag,
  _textsFlag,
};

const Set<String> _ofThePack = {prebuiltPackFlag, packOutputFlag};

/// The start flags the key leaves out, by name: they say how much a worker
/// keeps between requests and when it lets go, which changes no byte of a
/// module. So a project that gives its workers more or less memory still takes
/// what a worker with the default flags filled in. Every other start flag
/// counts, one that nobody thought of here too.
const _memoryFlags = {
  '--max-rss-mb',
  '--evict-others-above-mb',
  '--kept-rss-cap-mb',
  '--module-budget-mb',
  '--module-kb-per-source',
  '--keep-module-min-sources',
  '--keep-edited-min-sources',
  '--keep-large-from-first',
  '--free-old-state-from-mb',
};

final _plainText = RegExp(r'^[ -~]+$');
final _sha256Text = RegExp(r'^[0-9a-f]{64}$');

/// Why a request has no key.
final class _NoKey implements Exception {
  _NoKey(this.reason);
  final String reason;
}

/// The key of a worker request, or null, with the reason to [whyNot].
///
/// The key is the SHA-256 over the digests of the running compiler and
/// runtime, the worker's [startFlags] but for [_memoryFlags], every argument in
/// order, and the path and digest of every input. The configuration of `--output` counts as `CFG`
/// in the paths of the outputs, the closure file and the modules it names. A
/// request that names it anywhere else, or another one, has no key.
///
/// [arguments] are the request's own, with the `--record`s the compiler takes
/// out before it reads the rest. [inputs] are the digests as Bazel sends them:
/// 64 hexadecimal characters each, not 32 bytes. [compilerDigest] and
/// [runtimeDigest] are bytes, as [sha256Of] gives them. [readLines] returns the
/// lines of the closure file, or null.
PrebuiltRequest? prebuiltRequest({
  required Uint8List compilerDigest,
  required Uint8List runtimeDigest,
  required List<String> startFlags,
  required List<String> arguments,
  required Map<String, Uint8List> inputs,
  required List<String>? Function(String path) readLines,
  void Function(String reason)? whyNot,
}) {
  try {
    final List<String> tools = [_hex(compilerDigest), _hex(runtimeDigest)];
    return _request(tools, startFlags, _parse(arguments), inputs, readLines);
  } on _NoKey catch (e) {
    whyNot?.call(e.reason);
    return null;
  }
}

typedef _Argument = ({String option, String? value});

List<_Argument> _parse(List<String> arguments) {
  final parsed = <_Argument>[];
  final Set<String> missing = {..._options.keys}
    ..removeAll(_repeated)
    ..addAll(['--record', ..._ofThePack]);
  for (var i = 0; i < arguments.length; i++) {
    final String option = arguments[i];
    if (!_options.containsKey(option)) {
      throw _NoKey('unknown argument: $option');
    }
    if (!missing.remove(option) && !_repeated.contains(option)) {
      throw _NoKey('$option is there twice');
    }
    String? value;
    if (_options[option] != null) {
      value = ++i < arguments.length ? arguments[i] : '';
      // An option as a value: the compiler may read it as an option.
      if (value.isEmpty || value.startsWith('-')) {
        throw _NoKey('$option has no value');
      }
    }
    parsed.add((option: option, value: value));
  }
  missing
    ..removeAll(_optional)
    ..removeAll(_ofThePack);
  if (missing.isNotEmpty) throw _NoKey('without ${missing.join(' ')}');
  return parsed;
}

PrebuiltRequest _request(
  List<String> tools,
  List<String> startFlags,
  List<_Argument> arguments,
  Map<String, Uint8List> inputs,
  List<String>? Function(String path) readLines,
) {
  String valueOf(String option) =>
      arguments.firstWhere((a) => a.option == option).value!;

  final String output = valueOf('--output');
  final String? root = RegExp('^bazel-out/[^/]+(?=/bin/)').stringMatch(output);
  if (root == null) throw _NoKey('the configuration of --output: $output');
  final bin = '$root/bin/';
  // The closure file names a module's configuration by what a transition added
  // to its name: here only the one of the output counts.
  final int transition = root.indexOf('-ST-');
  final inClosure = '=${transition < 0 ? '' : root.substring(transition)}|bin|';

  // Bytes that are not UTF-8 all arrive as one character, so plain text only.
  String text(String value) =>
      _plainText.hasMatch(value) && !value.contains('bazel-out')
      ? value
      : throw _NoKey('bazel-out or special characters: $value');
  String path(String value) =>
      _isPlainPath(value) ? value : throw _NoKey('not a plain path: $value');
  String inBin(String value) => value.startsWith(bin)
      ? 'bazel-out/CFG/bin/${text(path(value).substring(bin.length))}'
      : throw _NoKey('not in $bin: $value');

  // What the compiler reads.
  final files = <String>{};
  final outlines = <String>{};
  String reads(String file) {
    if (!inputs.containsKey(file)) throw _NoKey('not an input: $file');
    files.add(file);
    return file;
  }

  final String closure = valueOf('--closure-file');
  final List<String>? lines = readLines(closure)?.map(text).toList();
  if (lines == null) throw _NoKey('cannot read $closure');
  final plainLines = <String>[];
  for (var i = 0; i < lines.length; i++) {
    plainLines.add(lines[i]);
    if (lines[i].startsWith('-D') && lines[i].indexOf('=') > 2) continue;
    final String option = lines[i++];
    final String value = i < lines.length ? lines[i] : '-';
    if (option == '--record' && !value.startsWith('-')) {
      plainLines.add(value);
      continue;
    }
    if (option != '--input-kmod' || !value.startsWith(inClosure)) {
      throw _NoKey('$closure: $option $value');
    }
    final String below = value.substring(inClosure.length);
    plainLines.add('=|bin|$below');
    final outline = '$bin$below';
    reads('$outline/index.json');
    reads('$outline/outline.dill');
    outlines.add(outline);
  }

  String canonical(_Value kind, String value) {
    switch (kind) {
      case _Value.text:
        return text(value);
      case _Value.uri when value.startsWith('package:'):
        return text(value);
      case _Value.here when value == '.':
        return value;
      case _Value.source:
        return text(path(reads(value)));
      case _Value.bin when '$value/' == bin:
        return 'bazel-out/CFG/bin';
      case _Value.closure:
        return inBin(reads(value));
      case _Value.output || _Value.written when !inputs.containsKey(value):
        return inBin(value);
      case _Value.uri ||
          _Value.here ||
          _Value.bin ||
          _Value.output ||
          _Value.written:
        throw _NoKey('not the ${kind.name} it should be: $value');
    }
  }

  final counted = <String>[];
  final outputs = <String>[];
  String? pack;
  String? envRecord;
  String? texts;
  for (final (:String option, :String? value) in arguments) {
    if (option == prebuiltPackFlag) {
      pack = value;
      continue;
    }
    if (_ofThePack.contains(option)) continue;
    counted.add(option);
    if (value == null) continue;
    final _Value kind = _options[option]!;
    counted.add(canonical(kind, value));
    if (kind != _Value.output) continue;
    outputs.add(value.substring(root.length + 1));
    if (option == _envRecordFlag) envRecord = outputs.last;
    if (option == _textsFlag) texts = outputs.last;
  }

  bool isRead(String file) =>
      files.contains(file) || outlines.any((d) => _isIn(file, d));
  if (pack != null && (!inputs.containsKey(pack) || isRead(pack))) {
    throw _NoKey('the pack is no input or is read as another one: $pack');
  }

  // Not read, and counted already: the pack, the file Bazel passes the
  // arguments in, and the tool, whose configuration is not the output's.
  final params = RegExp('^${RegExp.escape(output)}-[0-9]+[.]params\$');
  final digests = <String, String>{};
  inputs.forEach((name, bytes) {
    final digest = String.fromCharCodes(bytes);
    if (!isRead(name) &&
        (name == pack || params.hasMatch(name) || tools.contains(digest))) {
      return;
    }
    digests[name.startsWith(bin) ? inBin(name) : text(name)] = digest;
  });
  if (transition >= 0) {
    // The closure file counts as the one without a transition.
    final sent = String.fromCharCodes(inputs[closure]!);
    String digest(List<String> lines, String end) =>
        _hex(sha256Of(utf8.encode('${lines.join('\n')}$end')));
    final String end = const ['\n', ''].firstWhere(
      (end) => digest(lines, end) == sent,
      orElse: () => throw _NoKey('not what Bazel sent: $closure'),
    );
    digests[inBin(closure)] = digest(plainLines, end);
  }
  final List<String> sorted = digests.keys.toList()..sort();
  final List<String> contents = [
    ...tools,
    for (final name in sorted) digests[name]!,
  ];
  for (final digest in contents) {
    if (!_sha256Text.hasMatch(digest)) throw _NoKey('not a SHA-256: $digest');
  }

  final key = BytesBuilder();
  for (final List<String> part in [
    [
      for (final flag in startFlags)
        if (!_memoryFlags.contains(flag.split('=').first)) text(flag),
    ],
    counted,
    sorted,
    contents,
  ]) {
    key.add(utf8.encode('${part.length};'));
    for (final string in part) {
      key.add(utf8.encode('${string.length}:$string'));
    }
  }
  return (
    key: _hex(sha256Of(key.takeBytes())),
    root: root,
    outputs: outputs,
    envRecord: envRecord,
    texts: texts,
  );
}

/// The configuration of a path in a pack's record of the environment.
const _anyRoot = 'bazel-out/CFG';

/// What a pack holds for the file [name], one of [request]'s outputs or in
/// one, that has the content [bytes]; null when [_unpacked] would not give
/// these bytes back.
///
/// The record of the environment names dependencies by path, with the
/// configuration: a pack has [_anyRoot] there. The source texts are inputs of
/// the request, so a pack has their names alone.
Uint8List? packedOutput(PrebuiltRequest request, String name, Uint8List bytes) {
  final Uint8List packed;
  if (name == request.envRecord) {
    packed = _withRoot(bytes, request.root, _anyRoot);
  } else if (name == request.texts) {
    packed = kernelTextsOf({
      for (final String uri in readKernelTexts(bytes, name).keys)
        Uri.parse(uri): Uint8List(0),
    });
  } else {
    return bytes;
  }
  try {
    return _sameBytes(_unpacked(request, name, packed)!, bytes) ? packed : null;
  } on FileSystemException {
    return null;
  }
}

/// The bytes of the output [name] of [request] that a pack holds as [packed];
/// null when a source no longer has the digest in [inputs].
Uint8List? _unpacked(
  PrebuiltRequest request,
  String name,
  Uint8List packed, [
  Map<String, Uint8List>? inputs,
]) {
  if (name == request.envRecord) {
    return _withRoot(packed, _anyRoot, request.root);
  }
  if (name != request.texts) return packed;
  final texts = <Uri, Uint8List>{};
  for (final Uri uri in readKernelTexts(packed, name).keys.map(Uri.parse)) {
    final String path = uri.pathSegments.join('/');
    final Uint8List text = File(longPath(path)).readAsBytesSync();
    if (inputs != null &&
        !_sameBytes(utf8.encode(_hex(sha256Of(text))), inputs[path] ?? [])) {
      return null;
    }
    texts[uri] = text;
  }
  return kernelTextsOf(texts);
}

/// The JSON [record] with the root [to] in every string that starts with the
/// directory [from].
Uint8List _withRoot(Uint8List record, String from, String to) =>
    utf8.encode(utf8.decode(record).replaceAll('"$from/', '"$to/'));

/// Whether [path] is [directory] or below it.
bool _isIn(String path, String directory) =>
    path == directory || path.startsWith('$directory/');

/// Whether [path] is relative, with `/` separators and no `.` or `..`.
bool _isPlainPath(String path) =>
    _plainText.hasMatch(path) &&
    !path.contains(r'\') &&
    !path.contains(':') &&
    !path.split('/').any((part) => const {'', '.', '..'}.contains(part));

// A pack: the magic, the length and the SHA-256 of the index, the index, and
// each different file once. The index is JSON: the size and the SHA-256 of
// each file, and for each key its output paths with the number of the file.
final List<int> _magic = ascii.encode('RDMPACK1');
const _headerLength = 44;

typedef _File = ({int offset, int size, String sha256});

FormatException _fail(String pack, String message) =>
    FormatException('module_prebuilt: $pack: $message');

/// Fails unless [paths] can be the outputs of [key]: no two may be one file
/// where the case of a name does not count.
void _checkEntry(String pack, String key, Iterable<String> paths) {
  if (!_sha256Text.hasMatch(key)) {
    throw _fail(pack, 'not a key: $key');
  }
  if (paths.isEmpty) throw _fail(pack, 'no outputs for $key');
  final seen = <String>{};
  for (final path in paths) {
    if (!_isPlainPath(path) || !seen.add(path.toLowerCase())) {
      throw _fail(pack, 'not a path of its own: $path');
    }
  }
}

/// Writes the pack [path]: for each key, the bytes of each file
/// ([packedOutput]), by its path relative to the request's `root`. The same
/// [entries] give the same bytes.
void writePrebuiltPack(
  String path,
  Map<String, Map<String, Uint8List>> entries,
) {
  final contents = <String, Uint8List>{};
  final named = <String, Map<String, String>>{};
  for (final String key in entries.keys.toList()..sort()) {
    final Map<String, Uint8List> outputs = entries[key]!;
    _checkEntry(path, key, outputs.keys);
    final Map<String, String> files = named[key] = <String, String>{};
    for (final String name in outputs.keys.toList()..sort()) {
      final String digest = files[name] = _hex(sha256Of(outputs[name]!));
      contents[digest] = outputs[name]!;
    }
  }
  final List<String> digests = contents.keys.toList()..sort();
  final Map<String, int> numbers = {
    for (final (int i, String d) in digests.indexed) d: i,
  };
  final List<int> index = utf8.encode(
    jsonEncode({
      'files': [
        for (final d in digests) [contents[d]!.length, d],
      ],
      'entries': {
        for (final MapEntry(:key, :value) in named.entries)
          key: value.map((name, digest) => MapEntry(name, numbers[digest])),
      },
    }),
  );
  final bytes = BytesBuilder(copy: false)
    ..add(_magic)
    ..add((ByteData(4)..setUint32(0, index.length)).buffer.asUint8List())
    ..add(sha256Of(Uint8List.fromList(index)))
    ..add(index);
  for (final d in digests) {
    bytes.add(contents[d]!);
  }
  File(longPath(path)).writeAsBytesSync(bytes.takeBytes());
}

/// A pack, of which only the index is read until [extract].
final class PrebuiltPack {
  PrebuiltPack._(this._path, this._entries);

  /// Reads the index of the pack [path]. Throws a [FormatException] when the
  /// file is damaged, cut off or longer than its index says.
  factory PrebuiltPack.open(String path) {
    final RandomAccessFile file = File(longPath(path)).openSync();
    try {
      final int length = file.lengthSync();
      final Uint8List header = file.readSync(_headerLength);
      if (header.length != _headerLength ||
          !_sameBytes(header.sublist(0, _magic.length), _magic)) {
        throw _fail(path, 'not a pack of this version');
      }
      final int size = ByteData.sublistView(header).getUint32(_magic.length);
      if (size > length - _headerLength) throw _fail(path, 'cut off');
      final Uint8List index = file.readSync(size);
      if (!_sameBytes(sha256Of(index), header.sublist(_magic.length + 4))) {
        throw _fail(path, 'the index does not match its SHA-256');
      }
      final json = jsonDecode(utf8.decode(index)) as Map<String, dynamic>;
      final files = <_File>[];
      int offset = _headerLength + size;
      for (final [int size, String sha256] in json['files'] as List) {
        files.add((offset: offset, size: size, sha256: sha256));
        offset += size;
      }
      if (offset != length) {
        throw _fail(path, 'has $length bytes, its index says $offset');
      }
      final entries = <String, Map<String, _File>>{};
      for (final MapEntry(:String key, :value)
          in (json['entries'] as Map).entries) {
        final Map<String, int> outputs = (value as Map).cast<String, int>();
        _checkEntry(path, key, outputs.keys);
        entries[key] = outputs.map((name, i) => MapEntry(name, files[i]));
      }
      return PrebuiltPack._(path, entries);
    } finally {
      file.closeSync();
    }
  }

  final String _path;
  final Map<String, Map<String, _File>> _entries;

  /// Writes the outputs of [request], in the directory [into], and returns
  /// true, or returns false when the pack has none for it, or when a source
  /// whose text belongs to them has another digest than in [inputs], those the
  /// key was made of: it was changed since Bazel read it, and a compile takes
  /// module and text from one state.
  ///
  /// Every byte is checked before the first file changes: after false, a
  /// [FormatException] or a source that cannot be read the outputs are as they
  /// were. Otherwise they hold what the pack has and nothing older. After an
  /// error of a write they are empty, but for what cannot be removed. After any
  /// error but a [FormatException] the request has to fail.
  bool extract(
    PrebuiltRequest request, {
    required Map<String, Uint8List> inputs,
    String into = '.',
  }) {
    final Map<String, _File>? entry = _entries[request.key];
    if (entry == null) return false;
    for (final String output in request.outputs) {
      if (!entry.keys.any((name) => _isIn(name, output))) {
        throw _fail(_path, 'without the output $output');
      }
    }
    final contents = <String, Uint8List>{};
    final RandomAccessFile file = File(longPath(_path)).openSync();
    try {
      for (final MapEntry(key: name, value: at) in entry.entries) {
        if (!request.outputs.any((output) => _isIn(name, output))) {
          throw _fail(_path, 'not an output of the request: $name');
        }
        file.setPositionSync(at.offset);
        final Uint8List bytes = file.readSync(at.size);
        if (_hex(sha256Of(bytes)) != at.sha256) {
          throw _fail(_path, '$name does not match its SHA-256');
        }
        final Uint8List? unpacked = _unpacked(request, name, bytes, inputs);
        if (unpacked == null) return false;
        contents[name] = unpacked;
      }
    } finally {
      file.closeSync();
    }
    try {
      clearPrebuiltOutputs(request, into: into);
      contents.forEach((name, bytes) {
        File(longPath('$into/${request.root}/$name'))
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(bytes);
      });
    } on Object {
      try {
        clearPrebuiltOutputs(request, into: into);
      } on FileSystemException {
        // The first error says more.
      }
      rethrow;
    }
    return true;
  }
}

/// Removes what an earlier request left in the outputs of [request]. The
/// directories themselves stay, as Bazel makes them before the action. A link
/// is removed, not followed. Throws the first error, after all the rest.
void clearPrebuiltOutputs(PrebuiltRequest request, {String into = '.'}) {
  FileSystemException? error;
  void attempt(void Function() step) {
    try {
      step();
    } on FileSystemException catch (e) {
      error ??= e;
    }
  }

  void remove(FileSystemEntity entity) =>
      attempt(() => entity.deleteSync(recursive: true));

  for (final String output in request.outputs) {
    final String path = longPath('$into/${request.root}/$output');
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.directory) {
      attempt(
        () => Directory(path).listSync(followLinks: false).forEach(remove),
      );
    } else if (type != FileSystemEntityType.notFound) {
      remove(type == FileSystemEntityType.link ? Link(path) : File(path));
    }
  }
  if (error case final FileSystemException first) throw first;
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
