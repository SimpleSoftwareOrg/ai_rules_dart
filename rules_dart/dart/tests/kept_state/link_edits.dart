/// Random links for `DartKernelLink`: modules with their indexes and kernels,
/// base keys and shared parts. The linker copies kernels and never looks into
/// one, so any text will do.
library;

import 'dart:convert' show json;
import 'dart:math' show Random, max;

import 'package:late_read_driver/kept_state.dart';

const _bin = 'bazel-out/cfg/bin';

final class _Kernel {
  _Kernel(this.defines, this.imports, this.text);

  /// The libraries that it defines and imports.
  final Set<String> defines;
  final Set<String> imports;
  String text;
}

/// The inputs of a link of modules `m0` to `m7`, each of which imports some of
/// those before it. The last two have an entry.
final class LinkEdits implements Edits {
  /// The first link for the first of [_seeds], then an edit for each other.
  ///
  /// With [large], the kernels of `m3` to `m5` are that many times longer.
  LinkEdits(this._seeds, {this.large = 1}) {
    final random = Random(_seeds.first);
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
    _seeds.skip(1).forEach((seed) => _edit(Random(seed)));
  }

  final List<int> _seeds;

  /// How many times longer than the others some kernels are.
  final int large;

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
  String _kind = 'program';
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
      final int length = text.length;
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
      files['$_bin/m$m/$file'] = (files['$_bin/m$m/$file'] ?? '') + text;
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
    final String part = _keys(_inPart, defines: false);
    final (String flags, Map<String, String> files) = switch (_kind) {
      'delta' => (
        '--base-keys $_bin/base.keys --append-base $_bin/base',
        {'base': _texts['base']!, 'base.keys': _keys(_inBase, defines: true)},
      ),
      'split' => (
        '--part $_bin/part --part-keys $_bin/part.keys '
            '--part-output $_bin/out.part',
        {
          'part': _texts['part']!,
          'part.keys': part.isEmpty ? '' : '${part.split('\n').first}\n$part',
        },
      ),
      'part' => (
        '--part-of $entry --part-keys-out $_bin/out.keys '
            '--part-skip $_bin/m0 --seed-module $entry',
        const <String, String>{},
      ),
      'base' => ('--seed-module $entry', const <String, String>{}),
      _ => ('--platform $_bin/platform', {'platform': _texts['platform']!}),
    };
    return (
      arguments: [
        ...flags.split(' '),
        if (_kind != 'part') ...['--write-keys', '$_bin/out.keys'],
        '$_bin/out.dill',
        for (int m = _target; m >= 0; m--) '$_bin/m$m',
      ],
      files: {
        for (var m = 0; m <= _target; m++) ..._files(m),
        for (final MapEntry(key: name, value: text) in files.entries)
          '$_bin/$name': text,
      },
      outputs: const ['$_bin/out.dill', '$_bin/out.keys', '$_bin/out.part'],
      unusedInputs: null,
    );
  }

  @override
  LinkEdits step(Random random) =>
      LinkEdits([..._seeds, random.nextInt(1 << 32)], large: large);

  void _edit(Random random) {
    final int m = random.nextInt(_target + 1);
    final Map<String, _Kernel> module = _modules[m];
    final String name = module.keys.elementAt(random.nextInt(module.length));
    final _Kernel kernel = module[name]!;
    // Else a link that lacks it fails for many steps.
    if (_imported != null && random.nextInt(3) == 0) {
      what = 'm$_target imports $_imported no longer';
      _imported = null;
      return;
    }
    switch (random.nextInt(12)) {
      case < 4:
        kernel.text = _text(random);
        what = 'm$m/$name has a new text';
      case 4 || 5:
        final library = 'm${random.nextInt(max(1, m))}/l0';
        _toggle(kernel.imports, library);
        what = 'm$m/$name imports $library, or no longer';
        if (random.nextInt(4) > 0) break;
        _imported = _imported == null ? 'm${random.nextInt(_target)}/l3' : null;
        what += ', and m$_target imports $_imported';
      case 6:
        final Iterable<_Kernel> owners = module.values.where(
          (kernel) => kernel.defines.contains('m$m/l3'),
        );
        _toggle((owners.firstOrNull ?? kernel).defines, 'm$m/l3');
        what = 'm$m defines an l3, or no longer';
      case 7 when m < 6:
        _toggle(_bundled, m);
        what = 'm$m is bundled, or no longer';
      case 8 || 9 when _kind == 'delta' || _kind == 'split':
        _toggle(_kind == 'delta' ? _inBase : _inPart, random.nextInt(4));
        what = 'base $_inBase, part $_inPart';
      // Their lengths decide what the part of a library holds.
      case 8 || 9 when _kind == 'part':
        final Map<String, _Kernel> own = _modules[_target];
        final String name = own.keys.elementAt(random.nextInt(own.length));
        own[name]!.text = _text(random);
        what = 'm$_target/$name has a new text';
      case 10 when const {'program', 'delta', 'split'}.contains(_kind):
        final String file =
            {'delta': 'base', 'split': 'part'}[_kind] ?? 'platform';
        _texts[file] = _text(random);
        what = '$file has a new text';
      default:
        _kind = const [
          'program',
          'delta',
          'split',
          'part',
          'base',
        ][random.nextInt(5)];
        final bool isLibrary = _kind == 'part' || _kind == 'base';
        _target = isLibrary ? 1 + random.nextInt(5) : 6 + random.nextInt(2);
        if (_kind == 'delta') _toggle(_inBase, random.nextInt(4));
        what = 'asks for the $_kind of m$_target';
    }
  }
}
