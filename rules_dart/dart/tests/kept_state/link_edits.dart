/// Random links for `DartKernelLink`: modules with their indexes and kernels,
/// base keys, shared parts and source texts. The linker looks into a kernel only
/// to put the text of its source in, so the kernels here are the least that has
/// a place for one.
library;

import 'dart:convert' show json;
import 'dart:math' show Random, max;
import 'dart:typed_data';

import 'package:late_read_driver/kept_state.dart';

const _bin = 'bazel-out/cfg/bin';

final class _Kernel {
  _Kernel(this.defines, this.imports, this.text);

  /// The libraries that it defines and imports.
  final Set<String> defines;
  final Set<String> imports;
  String text;

  /// The text of its source, which is not in the kernel.
  String source = 's;';
}

/// What a link makes. An app is a program with the text of its sources.
enum _Kind { program, app, delta, split, part, base }

/// The last six ask for another link.
enum _Edit {
  text,

  /// The text of a library that a part is made for: the lengths of its kernels
  /// decide what the part holds.
  own,
  imports,

  /// The last module imports a library that few modules define, or no longer.
  lost,
  defines,
  bundle,

  /// The keys of the base or of the part.
  keys,

  /// The text of the platform, of the base or of the part.
  whole,

  /// The text of a source, as an edit of a comment that moves no line: the
  /// kernel stays as it is.
  source,
  program,
  app,
  delta,
  split,
  part,
  base,
}

/// The inputs of a link of modules `m0` to `m7`, each of which imports some of
/// those before it. The last two have an entry.
final class LinkEdits implements Edits {
  /// The first link for [_seed], then an edit for each of [_steps].
  ///
  /// With [large], the kernels of `m3` to `m5` are that many times longer.
  LinkEdits(this._seed, {this.large = 1, this._steps = const []}) {
    final random = Random(_seed);
    for (var m = 0; m < 8; m++) {
      final int count = switch (m) {
        > 5 => 1,
        // All it needs beside is skipped in its part, so that only the lengths
        // of its own kernels decide which one the part is made for.
        1 => 3,
        // With one each of the large ones all would fit into a small cache, with
        // three each all would be thrown out of it before they are used again.
        > 2 when large > 1 => 2,
        _ => 1 + random.nextInt(3),
      };
      for (var k = 0; k < count; k++) {
        _modules[m]['k$k.dill'] = _Kernel(
          {'m$m/l$k'},
          {
            'dart:core',
            if (k + 1 < count) 'm$m/l${k + 1}',
            if (m > 0) 'm${m - 1}/l0',
            if (m > 0) 'm${random.nextInt(m)}/l0',
          },
          _text(random),
        );
      }
    }
    for (final (int seed, _Edit kind) in _steps) {
      _edit(Random(seed), kind);
    }
  }

  final int _seed;
  final List<(int, _Edit)> _steps;

  /// How many times longer than the others some kernels are.
  final int large;

  @override
  List<String> get edits => [
    for (final kind in [
      ..._Edit.values,
      _Edit.text,
      _Edit.text,
      _Edit.imports,
      _Edit.bundle,
      _Edit.own,
      _Edit.source,
    ])
      kind.name,
  ];

  @override
  List<String> get requests => [for (final kind in _Kind.values) kind.name];

  @override
  String get request => _kind.name;

  @override
  String get edit => _last.name;
  _Edit _last = _Edit.text;

  /// The kind that was not possible yet: the next edit is of it.
  _Edit? _owed;

  @override
  String what = 'start';

  /// The kernels of each module, by name.
  final List<Map<String, _Kernel>> _modules = [for (var m = 0; m < 8; m++) {}];

  /// The modules that have one file for all kernels, those whose keys the base
  /// has, and those whose keys the part has.
  final Set<int> _bundled = {2, 4};
  final Set<int> _inBase = {0, 1};
  final Set<int> _inPart = {2};

  /// What the last module imports beside: a library that few modules define, as
  /// one lost import is enough to fail a link.
  String? _imported;

  /// The files that belong to no module.
  final Map<String, String> _texts = {
    'platform': 'P;',
    'base': 'B;',
    'part': 'S;',
  };

  /// What is linked, and the module it is linked for: the entry's or, for a
  /// base and a shared part, the library's.
  _Kind _kind = _Kind.program;
  int _target = 7;

  /// Of three lengths, so that some move what comes after them in a bundle, and
  /// so far apart that they decide which kernel a shared part is made for.
  String _text(Random random) => '${random.nextInt(1 << 32)};'.padRight(
    (large > 1 ? const [12, 16, 20] : const [12, 20, 300])[random.nextInt(3)],
    '.',
  );

  static void _toggle<T>(Set<T> set, T value) =>
      set.contains(value) ? set.remove(value) : set.add(value);

  Map<String, String> _files(int m) {
    var offset = 0;
    final rows = <Object>[];
    final files = <String, String>{};
    _modules[m].forEach((name, kernel) {
      final String text = m > 2 && m < 6
          ? kernel.text.padRight(kernel.text.length * large, '.')
          : kernel.text;
      final String bytes = _component(text, 'm$m/$name');
      final int length = bytes.length;
      rows.add({
        'dill': name,
        'defines': [...kernel.defines],
        'imports': [...kernel.imports, if (m == _target) ?_imported],
        if (_bundled.contains(m)) ...{
          'bundle': 'all.dill',
          'offset': offset,
          'length': length,
        },
      });
      offset += length;
      final file = _bundled.contains(m) ? 'all.dill' : name;
      files['$_bin/m$m/$file'] = (files['$_bin/m$m/$file'] ?? '') + bytes;
    });
    return {
      ...files,
      '$_bin/m$m/index.json': json.encode({'sccs': rows}),
    };
  }

  String _keys(Set<int> modules, {required bool defines}) => [
    for (final m in modules)
      for (final MapEntry(key: name, value: kernel) in _modules[m].entries) ...[
        '$_bin/m$m:$name',
        if (defines) ...kernel.defines,
      ],
  ].join('\n');

  @override
  Request get now {
    final entry = '$_bin/m$_target';
    // Of each link its own, as of each action.
    final out = '$_bin/${_kind.name}$_target';
    final String part = _keys(_inPart, defines: false);
    final (String flags, Map<String, String> files) = switch (_kind) {
      _Kind.delta => (
        '--base-keys $_bin/base.keys --append-base $_bin/base',
        {'base': _texts['base']!, 'base.keys': _keys(_inBase, defines: true)},
      ),
      _Kind.split => (
        '--part $_bin/part --part-keys $_bin/part.keys '
            '--part-output $out.part',
        {
          'part': _texts['part']!,
          'part.keys': part.isEmpty ? '' : '${part.split('\n').first}\n$part',
        },
      ),
      _Kind.part => (
        '--part-of $entry --part-keys-out $out.keys '
            '--part-skip $_bin/m0 --seed-module $entry',
        const <String, String>{},
      ),
      _Kind.base => ('--seed-module $entry', const <String, String>{}),
      _Kind.program || _Kind.app => (
        '--platform $_bin/platform',
        {'platform': _texts['platform']!},
      ),
    };
    return (
      arguments: [
        ...flags.split(' '),
        if (_kind != _Kind.part) ...['--write-keys', '$out.keys'],
        if (_kind == _Kind.app)
          for (var m = 0; m <= _target; m++) ...['--texts', '$_bin/m$m.texts'],
        '$out.dill',
        for (int m = _target; m >= 0; m--) '$_bin/m$m',
      ],
      files: {
        for (var m = 0; m <= _target; m++) ..._files(m),
        for (final MapEntry(key: name, value: text) in files.entries)
          '$_bin/$name': text,
        if (_kind == _Kind.app)
          for (var m = 0; m <= _target; m++)
            '$_bin/m$m.texts': _sources(_modules[m], 'm$m'),
      },
      outputs: {
        '$out.dill': false,
        '$out.keys': false,
        if (_kind == _Kind.split) '$out.part': false,
      },
      unusedInputs: null,
    );
  }

  @override
  LinkEdits step(Random random, String kind) => LinkEdits(
    _seed,
    large: large,
    steps: [..._steps, (random.nextInt(1 << 32), _Edit.values.byName(kind))],
  );

  void _edit(Random random, _Edit kind) {
    final isDelta = _kind == _Kind.delta;
    final isSplit = _kind == _Kind.split;
    final _Edit wanted = _owed ?? kind;
    _last = switch (wanted) {
      // Else a link that lacks it fails for many steps.
      _ when _imported != null && random.nextInt(3) == 0 => _Edit.lost,
      // It has none, so ask for a link that does first.
      _Edit.own when _kind != _Kind.part => _Edit.part,
      _Edit.keys when !isDelta && !isSplit =>
        random.nextBool() ? _Edit.delta : _Edit.split,
      _Edit.whole when _kind == _Kind.part || _kind == _Kind.base =>
        _Edit.program,
      _Edit.source when _kind != _Kind.app => _Edit.app,
      _ => wanted,
    };
    _owed = _last == wanted ? null : wanted;
    final int m = _last == _Edit.own ? _target : random.nextInt(_target + 1);
    final Map<String, _Kernel> module = _modules[m];
    final String name = module.keys.elementAt(random.nextInt(module.length));
    final _Kernel kernel = module[name]!;
    switch (_last) {
      case _Edit.text || _Edit.own:
        kernel.text = _text(random);
        what = 'm$m/$name has a new text';
      case _Edit.imports:
        final library = 'm${random.nextInt(max(1, m))}/l0';
        _toggle(kernel.imports, library);
        what = 'm$m/$name imports $library, or no longer';
      case _Edit.lost:
        _imported = _imported == null ? 'm${random.nextInt(_target)}/l3' : null;
        what = 'm$_target imports $_imported';
      case _Edit.defines:
        final Iterable<_Kernel> owners = module.values.where(
          (kernel) => kernel.defines.contains('m$m/l3'),
        );
        _toggle((owners.firstOrNull ?? kernel).defines, 'm$m/l3');
        what = 'm$m defines an l3, or no longer';
      case _Edit.bundle:
        final int bundled = random.nextInt(6);
        _toggle(_bundled, bundled);
        what = 'm$bundled is bundled, or no longer';
      case _Edit.keys:
        _toggle(isDelta ? _inBase : _inPart, random.nextInt(4));
        what = 'base $_inBase, part $_inPart';
      case _Edit.whole:
        final file = isDelta
            ? 'base'
            : isSplit
            ? 'part'
            : 'platform';
        _texts[file] = _text(random);
        what = '$file has a new text';
      case _Edit.source:
        kernel.source = _text(random);
        what = 'the source of m$m/$name has a new text';
      case _Edit.program:
        _ask(_Kind.program, random);
      case _Edit.app:
        _ask(_Kind.app, random);
      case _Edit.delta:
        _toggle(_inBase, random.nextInt(4));
        _ask(_Kind.delta, random);
      case _Edit.split:
        _ask(_Kind.split, random);
      case _Edit.part:
        _ask(_Kind.part, random);
      case _Edit.base:
        _ask(_Kind.base, random);
    }
  }

  void _ask(_Kind kind, Random random) {
    _kind = kind;
    _target = switch (kind) {
      // Its lengths alone decide: see the constructor.
      _Kind.part when random.nextBool() => 1,
      _Kind.part || _Kind.base => 1 + random.nextInt(5),
      _ => 6 + random.nextInt(2),
    };
    what = 'asks for the ${kind.name} of m$_target';
  }
}

/// The file with the texts of the two sources of each kernel of the module
/// [name].
String _sources(Map<String, _Kernel> module, String name) => [
  'RDT1',
  _u32(module.length * 2),
  for (final MapEntry(key: kernel, value: _Kernel(:source)) in module.entries)
    for (final text in [
      '$name/$kernel',
      source,
      '$name/$kernel.part',
      'part of $source',
    ]) ...[_u32(text.length), text],
].join();

/// A kernel that holds [text] and names two sources, [uri] and a part of it,
/// without their texts. See `lib/kernel_text.dart` of the linker.
String _component(String text, String uri) {
  // The length of the name, the name, no text, and the start of its one line.
  String source(String name) =>
      '${String.fromCharCode(name.length)}$name\x00\x01\x00';
  final String first = source(uri);
  final String second = source('$uri.part');
  final int at = 4 + text.length;
  final int table = at + first.length + second.length;
  // The count of sources and where they lie.
  final int constants = table + 12;
  final int payloads = (constants + 1 + 7) & ~7;
  const fields = 12;
  final int index = (payloads + fields * 4 + 7) & ~7;
  final int size = index + fields * 4;
  return [
    _u32(0x90ABCDEF),
    text,
    first,
    second,
    _u32(2),
    _u32(at),
    _u32(at + first.length),
    '\x00' * (index - constants),
    for (final field in [
      table,
      constants,
      constants,
      constants,
      payloads,
      payloads,
      payloads,
      index,
      0,
      0,
      0,
      size,
    ])
      _u32(field),
  ].join();
}

String _u32(int value) =>
    String.fromCharCodes(Uint8List(4)..buffer.asByteData().setUint32(0, value));
