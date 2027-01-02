// Key and pack file for a module compiled in advance (`module_prebuilt.dart`).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'lib/kernel_text.dart' show kernelTextsOf;
import 'lib/worker_protocol.dart' show WorkerRequest, sha256Of;
import 'module_prebuilt.dart';

const _bin = 'bazel-out/k8-fastbuild/bin';
const _hub = 'external/ai_rules_flutter++flutter+deps__';
const _module = '$_bin/${_hub}flutter/flutter.flutter';
const _source = '${_hub}flutter/lib/material.dart';

Uint8List _utf8(String text) => utf8.encode(text);

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// The digest of a file that holds [text], as Bazel sends it.
Uint8List _digest(String text) => _utf8(_hex(sha256Of(_utf8(text))));

/// A worker request, and why it has no key.
final class _Request {
  _Request(this.start, this.arguments, this.closure, this.inputs);

  /// The request in [frame], and what the worker knew besides, in [rest].
  factory _Request.recorded(String frame, String rest) {
    final request = WorkerRequest.read(
      Uint8List.fromList(gzip.decode(File(frame).readAsBytesSync())),
    );
    final r = _Request([], request.arguments, [], request.inputs);
    for (final String line in File(rest).readAsLinesSync()) {
      final int space = line.indexOf(' ');
      final String value = line.substring(space + 1);
      switch (line.substring(0, space)) {
        case 'start':
          r.start.add(value);
        case 'closure':
          r.closure.add(value);
        case final String tool && ('compiler' || 'runtime'):
          final bytes = Uint8List.fromList([
            for (var i = 0; i < value.length; i += 2)
              int.parse(value.substring(i, i + 2), radix: 16),
          ]);
          tool == 'compiler' ? r.compiler = bytes : r.runtime = bytes;
      }
    }
    return r;
  }

  final List<String> start;
  final List<String> arguments;
  final List<String> closure;
  final Map<String, Uint8List> inputs;
  Uint8List compiler = Uint8List(0);
  Uint8List runtime = Uint8List(0);
  String? reason;

  /// The digest of the closure file when it is not that of its content.
  Uint8List? sent;

  /// This request with 6 of its sources, for what is done to each part.
  _Request cut() {
    final _Request r = copy();
    final Set<String> kept = inputs.keys
        .where((path) => path.startsWith('${_hub}flutter/lib/'))
        .take(6)
        .toSet();
    r.inputs.removeWhere(
      (path, _) =>
          path.startsWith('${_hub}flutter/lib/') && !kept.contains(path),
    );
    r.arguments.clear();
    for (var i = 0; i < arguments.length; i++) {
      final String option = arguments[i];
      final bool file = const {
        '--input-source',
        '--own-source-file',
      }.contains(option);
      if (file || option == '--source') {
        final String value = arguments[++i];
        final String path = value.replaceFirst(
          'package:flutter/',
          '${_hub}flutter/lib/',
        );
        if (kept.contains(path)) r.arguments.addAll([option, value]);
      } else {
        r.arguments.add(option);
      }
    }
    return r;
  }

  /// This request as one for a module that tests and a debug application
  /// share.
  _Request shared() => copy()
    ..arguments.addAll([
      '--track-widget-creation',
      '--output-texts',
      '$_module.texts',
      '--output-env-record',
      '$_module.env',
    ]);

  /// This request in a configuration that a transition made.
  _Request moved() => replaced(
    'k8-fastbuild',
    'k8-fastbuild-ST-1',
  ).replaced('=|bin|', '=-ST-1|bin|');

  _Request copy() =>
      _Request([...start], [...arguments], [...closure], {...inputs})
        ..compiler = compiler
        ..runtime = runtime;

  /// This request with [from] replaced by [to] in every text.
  _Request replaced(Pattern from, String to) =>
      _Request(
          [for (final s in start) s.replaceAll(from, to)],
          [for (final s in arguments) s.replaceAll(from, to)],
          [for (final s in closure) s.replaceAll(from, to)],
          {
            for (final MapEntry(:key, :value) in inputs.entries)
              key.replaceAll(from, to): value,
          },
        )
        ..compiler = compiler
        ..runtime = runtime;

  PrebuiltRequest? get prebuilt {
    // As Bazel does: the digest of the closure file is that of its content.
    for (final String path in inputs.keys) {
      if (path.endsWith('/flutter.flutter.kmod.closure')) {
        inputs[path] = sent ?? _digest('${closure.join('\n')}\n');
      }
    }
    reason = null;
    return prebuiltRequest(
      compilerDigest: compiler,
      runtimeDigest: runtime,
      startFlags: start,
      arguments: arguments,
      inputs: inputs,
      readLines: (path) => path.endsWith('.kmod.closure') ? closure : null,
      whyNot: (why) => reason = why,
    );
  }

  String? get key => prebuilt?.key;

  @override
  String toString() => jsonEncode([
    compiler,
    runtime,
    start,
    arguments,
    closure,
    for (final String path in inputs.keys.toList()..sort())
      [path, inputs[path]],
  ]);
}

/// Changes that a careless key would not see.
final _edits = <String, String Function(String)>{
  'a character more': (s) => '${s}x',
  'a character less': (s) => s.substring(0, s.length - 1),
  'upper case': (s) => s.toUpperCase(),
  'lower case': (s) => s.toLowerCase(),
  'a space before': (s) => ' $s',
  'a space after': (s) => '$s ',
  'another separator': (s) => s.replaceAll('/', r'\'),
  'a separator twice': (s) => s.replaceFirst('/', '//'),
  'a character in the middle': (s) => s.replaceRange(
    s.length ~/ 2,
    s.length ~/ 2 + 1,
    s[s.length ~/ 2] == 'q' ? 'r' : 'q',
  ),
};

/// The start flags that change no module, each with another value than the
/// recorded request has.
const _memory = [
  '--max-rss-mb=3072',
  '--evict-others-above-mb=2048',
  '--kept-rss-cap-mb=2048',
  '--module-budget-mb=512',
  '--module-kb-per-source=85',
  '--keep-module-min-sources=256',
  '--keep-edited-min-sources=0',
  '--free-old-state-from-mb=0',
  '--keep-large-from-first',
];

String _name(String flag) => flag.split('=').first;

void main(List<String> args) {
  final List<String> files = args.isNotEmpty
      ? args.map(Runfiles.create().rlocation).toList()
      : [
          for (final end in ['bin.gz', 'txt'])
            'testdata/module_prebuilt_request.$end',
        ];
  final whole = _Request.recorded(files.first, files.last);
  final _Request recorded = whole.cut();
  final String base = recorded.key!;

  /// [recorded] with start flags that all count.
  _Request counted() => recorded.copy()
    ..start.removeWhere((flag) => _memory.map(_name).contains(_name(flag)))
    ..start.addAll(['--group-kb=1024', '--new-flag']);

  group('prebuiltRequest', () {
    test('has a key for the request as Bazel sent it', () {
      expect(whole.arguments, hasLength(4233));
      expect(whole.inputs, hasLength(710));
      expect(whole.key, isNotNull, reason: whole.reason);
      expect(whole.key, isNot(base));
      // The tool and the arguments file are among the inputs.
      for (final file in ['aot', 'dartaotruntime', 'kmod-0.params']) {
        expect(whole.inputs.keys.where((p) => p.endsWith(file)), hasLength(1));
      }
    });

    test('names the outputs a pack holds, not those the compiler writes', () {
      expect(recorded.prebuilt!.root, 'bazel-out/k8-fastbuild');
      expect(recorded.prebuilt!.outputs, [
        for (final end in ['kmod', 'koutline', 'kmod.vm_excluded.txt'])
          'bin/${_hub}flutter/flutter.flutter.$end',
      ]);
      expect(base, matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('a module that a debug application shares has a key of its own', () {
      final _Request shared = recorded.shared();
      expect(shared.key, isNotNull, reason: shared.reason);
      expect(shared.key, isNot(base));
      final PrebuiltRequest request = shared.prebuilt!;
      expect(request.outputs, [
        ...recorded.prebuilt!.outputs,
        'bin/${_hub}flutter/flutter.flutter.texts',
        'bin/${_hub}flutter/flutter.flutter.env',
      ]);
      expect(request.texts, request.outputs[3]);
      expect(request.envRecord, request.outputs[4]);
      expect(recorded.prebuilt!.texts, isNull);
      expect(recorded.prebuilt!.envRecord, isNull);
      // Without one of the three it is another module.
      final Set<String?> keys = {base, shared.key};
      for (final (option, length) in const [
        ('--track-widget-creation', 1),
        ('--output-texts', 2),
        ('--output-env-record', 2),
      ]) {
        final _Request less = recorded.shared();
        final int at = less.arguments.indexOf(option);
        less.arguments.removeRange(at, at + length);
        expect(less.key, isNotNull, reason: less.reason);
        expect(keys.add(less.key), isTrue, reason: option);
        final _Request twice = recorded.shared()
          ..arguments.addAll(shared.arguments.sublist(at, at + length));
        expect(twice.key, isNull, reason: option);
      }
      final _Request elsewhere = shared.replaced('k8-fastbuild', 'cfg');
      expect(elsewhere.key, shared.key);
    });

    for (final (bool shared, bool moved) in [
      (false, false),
      (true, false),
      (true, true),
    ]) {
      test('any change gives another key or none'
          '${shared ? ', of a shared module too' : ''}'
          '${moved ? ', behind a transition' : ''}', () {
        final _Request plain = shared ? counted().shared() : counted();
        final _Request recorded = moved ? plain.moved() : plain;
        final String base = recorded.key!;
        final seen = <String, String>{base: '$recorded'};
        var keys = 0;
        void differs(String what, _Request changed) {
          final text = '$changed';
          if (text == '$recorded') return;
          final String? key = changed.key;
          if (key == null) return;
          keys++;
          expect(seen.putIfAbsent(key, () => text), text, reason: what);
        }

        final lists = <String, List<String> Function(_Request)>{
          'start': (r) => r.start,
          'argument': (r) => r.arguments,
          'closure': (r) => r.closure,
        };
        lists.forEach((name, of) {
          for (var i = 0; i < of(recorded).length; i++) {
            final String value = of(recorded)[i];
            void edit(String what, void Function(List<String>) change) {
              final _Request r = recorded.copy();
              change(of(r));
              differs('$name $i ($value): $what', r);
            }

            edit('dropped', (l) => l.removeAt(i));
            edit('twice', (l) => l.insert(i, value));
            if (i > 0) edit('moved', (l) => l.insert(i - 1, l.removeAt(i)));
            if (i > 1 && i + 1 < of(recorded).length) {
              edit('two moved', (l) {
                final List<String> two = l.sublist(i - 2, i);
                l
                  ..removeRange(i - 2, i)
                  ..insertAll(i, two);
              });
            }
            _edits.forEach((what, f) => edit(what, (l) => l[i] = f(value)));
          }
        });
        for (final MapEntry(key: path, value: digest)
            in recorded.inputs.entries) {
          final String text = utf8.decode(digest);
          final compiler = text == _hex(recorded.compiler);
          final runtime = text == _hex(recorded.runtime);
          final bool counted =
              !compiler && !runtime && !path.endsWith('.params');
          final _Request without = recorded.copy()..inputs.remove(path);
          if (!counted) {
            expect(without.key, base, reason: path);
            if (compiler || runtime) {
              // By content, wherever it is.
              without.inputs['external/elsewhere/tool'] = digest;
              expect(without.key, base, reason: path);
            }
          } else {
            differs('$path dropped', without);
          }
          if (counted) {
            _edits.forEach((what, f) {
              final _Request r = recorded.copy()..inputs.remove(path);
              differs('$path: $what', r..inputs[f(path)] = digest);
              // The file has the other name wherever the request names it.
              final _Request all = recorded.copy()..inputs.remove(path);
              all.inputs[f(path)] = digest;
              for (var i = 0; i < all.arguments.length; i++) {
                if (all.arguments[i] == path) all.arguments[i] = f(path);
              }
              differs('$path everywhere: $what', all);
            });
          }
          if (path.endsWith('.kmod.closure')) continue;
          for (final at in [0, 1, 31, 32, 62, 63]) {
            final other = Uint8List.fromList(digest);
            other[at] = other[at] == 0x30 ? 0x31 : 0x30;
            final _Request r = recorded.copy()..inputs[path] = other;
            if (compiler || runtime) {
              final Uint8List tool = compiler ? r.compiler : r.runtime;
              final changed = Uint8List.fromList(tool)..[at ~/ 2] ^= 1;
              r.inputs[path] = _utf8(_hex(changed));
              compiler ? r.compiler = changed : r.runtime = changed;
            } else if (!counted) {
              continue;
            }
            expect(r.key, isNot(base), reason: '$path: byte $at');
            differs('$path: byte $at', r);
          }
        }
        // Most changes leave the shape, and those have no key. The others show
        // that a key sees every part.
        expect(keys, greaterThan(400));
      });
    }

    test('the parts of the key do not run into each other', () {
      final _Request moved = recorded.copy();
      moved.start.add(moved.start.removeLast());
      expect(moved.key, base);
      moved.start
        ..removeLast()
        ..add('--persistent_worker1:x');
      final _Request two = recorded.copy()..start.add('x');
      expect(moved.key, isNot(two.key));
      expect(two.key, isNot(base));

      final _Request left = recorded.copy()..start.addAll(['a:b', 'c']);
      final _Request right = recorded.copy()..start.addAll(['a', 'b:c']);
      expect(left.key, isNot(right.key));

      // The same strings, with another end of the flags.
      final _Request flags = recorded.copy()..start.addAll(['--env-key', 'K']);
      final _Request arguments = recorded.copy()
        ..arguments.insertAll(0, ['--env-key', 'K']);
      expect(flags.key, isNotNull);
      expect(arguments.key, isNotNull);
      expect(flags.key, isNot(arguments.key));
    });

    test('how much a worker keeps in memory does not count', () {
      expect(recorded.start, hasLength(4));
      final _Request none = recorded.copy()
        ..start.removeWhere((flag) => _memory.map(_name).contains(_name(flag)));
      expect(none.start, ['--persistent_worker']);
      expect(none.key, base);
      for (final String flag in _memory) {
        expect((none.copy()..start.add(flag)).key, base, reason: flag);
        expect((recorded.copy()..start.insert(0, flag)).key, base);
      }
      expect((recorded.copy()..start.addAll(_memory)).key, base);
    });

    test('every other start flag counts, one of no known name too', () {
      final keys = {base};
      for (final String flag in [
        '--group-from-mb=0',
        '--group-from-mb=50',
        '--group-kb=0',
        '--bundle-min-kernels=0',
        '--bundle-kernels=1',
        '--persistent_worker',
        '--new-flag',
        // Names that only look like the ones that do not count.
        for (final String memory in _memory) ...[
          memory.replaceFirst('--', '-'),
          memory.replaceFirst('--', '--x-'),
          '${_name(memory)}s=1',
        ],
      ]) {
        final _Request r = recorded.copy()..start.add(flag);
        expect(r.key, isNotNull, reason: flag);
        expect(keys.add(r.key!), isTrue, reason: flag);
      }
      final _Request none = recorded.copy()..start.clear();
      expect(keys.add(none.key!), isTrue);
    });

    test('an option counts by its name, not only by its value', () {
      final _Request r = recorded.copy();
      r.arguments[r.arguments.indexOf('--input-source')] = '--own-source-file';
      expect(r.key, isNotNull);
      expect(r.key, isNot(base));
    });

    test('a file of a dependency counts, whatever its name and content', () {
      const outline = '$_bin/${_hub}meta/meta.flutter.koutline';
      final keys = {base};
      for (final (name, digest) in [
        ('sources/a.dart', _digest('')),
        ('sources/b.dart', _digest('')),
        ('sources/a.dart', _utf8(_hex(recorded.compiler))),
        ('sources/a.dart', _utf8(_hex(recorded.runtime))),
      ]) {
        final _Request r = recorded.copy()..inputs['$outline/$name'] = digest;
        expect(r.key, isNotNull);
        expect(keys.add(r.key!), isTrue, reason: '$name $digest');
      }
      for (final Uint8List tool in [recorded.compiler, recorded.runtime]) {
        final _Request r = recorded.copy()..inputs[_source] = _utf8(_hex(tool));
        expect(r.key, isNotNull);
        expect(keys.add(r.key!), isTrue);
      }
    });

    test('an output configuration of another name has the same key', () {
      for (final other in ['darwin_arm64-dbg', 'cfg', 'CFG']) {
        final _Request r = recorded.replaced('k8-fastbuild', other);
        expect(r.key, base, reason: other);
        expect(r.prebuilt!.root, 'bazel-out/$other');
      }
      final _Request tool = recorded.replaced('k8-opt-exec', 'k8-opt-ST-1');
      expect(tool.key, base);
    });

    test('an output that a transition moved has the same key, if the closure '
        'file names its configuration', () {
      final _Request moved = recorded.moved();
      expect(moved.key, base, reason: moved.reason);
      expect(moved.prebuilt!.root, 'bazel-out/k8-fastbuild-ST-1');
      for (final other in ['=|bin|', '=-ST-2|bin|', '=-ST-1|genfiles|']) {
        final _Request r = moved.replaced('=-ST-1|bin|', other);
        expect(r.key, isNull, reason: other);
        expect(r.reason, contains('flutter.kmod.closure: --input-kmod'));
      }
      moved.sent = _digest('saved after Bazel read it');
      expect(moved.key, isNull);
      expect(moved.reason, contains('not what Bazel sent'));
    });

    test('the target of the module counts', () {
      final _Request web = recorded.copy();
      web.arguments[web.arguments.indexOf('--target') + 1] = 'dartdevc';
      expect(web.key, isNotNull);
      expect(web.key, isNot(base));
    });

    test('the request that fills a pack has the key of one that looks', () {
      final _Request fills = recorded.copy()
        ..arguments.addAll([
          packOutputFlag,
          'bazel-out/k8-fastbuild/bin/flutter.pack',
        ]);
      final _Request looks = recorded.copy()
        ..arguments.addAll([prebuiltPackFlag, 'flutter.pack'])
        ..inputs['flutter.pack'] = _digest('a pack');
      expect(fills.key, base, reason: fills.reason);
      expect(looks.key, base, reason: looks.reason);
      for (final twice in [fills, looks]) {
        twice.arguments.add(twice.arguments[twice.arguments.length - 1]);
        expect(twice.key, isNull);
      }
    });

    test('the pack and the arguments file do not count', () {
      const pack = 'bazel-out/k8-opt-exec/bin/external/tools/flutter.pack';
      final _Request r = recorded.copy();
      r.arguments.addAll([prebuiltPackFlag, pack]);
      r.inputs[pack] = _digest('one');
      r.inputs['$_module.kmod-0.params'] = _digest('other');
      expect(r.key, base);
      r.inputs[pack] = _digest('two');
      expect(r.key, base);
      // The arguments file of another action is a file like any other.
      r.inputs['$_bin/${_hub}meta/meta.flutter.kmod-0.params'] = _digest('x');
      expect(r.key, isNot(base));
      expect(r.key, isNotNull);
    });

    // What an independent review got equal keys and different modules for.
    group('no key for', () {
      final cases = <String, (void Function(_Request), String)>{
        'a package config that names the configuration': (
          (r) => r.arguments[r.arguments.indexOf('--record') + 1] =
              'flutter|$_bin/p|3.11',
          'bazel-out or special characters',
        ),
        'a package config that is an input': (
          (r) => r.inputs['$_module.kmod.package_config.json'] = _digest('{}'),
          'not the written it should be',
        ),
        'records that are taken out already': (
          (r) {
            final int at = r.arguments.indexOf('--record');
            r.arguments.removeRange(at, at + 2);
          },
          'without --record',
        ),
        'a second root': (
          (r) => r.arguments.addAll(['--multi-root', 'bazel-out/k8-dbg/bin']),
          '--multi-root is there twice',
        ),
        'a root in a configuration': (
          (r) => r.arguments[r.arguments.indexOf('--multi-root') + 1] = _bin,
          'not the here it should be',
        ),
        'the pack option as a value': (
          (r) {
            final int at = r.arguments.indexOf('--target-label') + 1;
            r.arguments.replaceRange(at, at + 1, [prebuiltPackFlag, '-DK=1']);
          },
          '--target-label has no value',
        ),
        'the pack option with =': (
          (r) => r.arguments.add('$prebuiltPackFlag=$_source'),
          'unknown argument',
        ),
        'a source as the pack': (
          (r) => r.arguments.addAll([prebuiltPackFlag, _source]),
          'the pack is no input or is read',
        ),
        'a file of a dependency as the pack': (
          (r) => r.arguments.addAll([
            prebuiltPackFlag,
            '$_bin/${_hub}meta/meta.flutter.koutline/index.json',
          ]),
          'the pack is no input or is read',
        ),
        'a pack that is no input': (
          (r) => r.arguments.addAll([prebuiltPackFlag, 'external/p.pack']),
          'the pack is no input',
        ),
        'two packs': (
          (r) {
            r.inputs['external/p.pack'] = _digest('');
            r.arguments.addAll([
              for (var i = 0; i < 2; i++) ...[
                prebuiltPackFlag,
                'external/p.pack',
              ],
            ]);
          },
          'is there twice',
        ),
        'a generated source': (
          (r) {
            r.inputs['$_bin/p/x.dart'] = _digest('');
            r.arguments.addAll(['--input-source', '$_bin/p/x.dart']);
          },
          'bazel-out or special characters',
        ),
        'an input of another configuration': (
          (r) => r.inputs['bazel-out/k8-dbg/bin/p/x.dart'] = _digest(''),
          'bazel-out or special characters',
        ),
        'an output that climbs out of its configuration': (
          (r) => r.arguments[r.arguments.indexOf('--output-outline') + 1] =
              '$_bin/../../k8-dbg/bin/o',
          'not a plain path',
        ),
        'an output in another configuration': (
          (r) => r.arguments[r.arguments.indexOf('--output-outline') + 1] =
              'bazel-out/k8-dbg/bin/o',
          'not in bazel-out/k8-fastbuild/bin/',
        ),
        'a source outside the working directory': (
          (r) {
            r.inputs['../x.dart'] = _digest('');
            r.arguments.addAll(['--input-source', '../x.dart']);
          },
          'not a plain path',
        ),
        'a source by a file: URI': (
          (r) => r.arguments.addAll(['--source', 'file:x.dart']),
          'not the uri it should be',
        ),
        'a source that is no input': (
          (r) => r.arguments.addAll(['--input-source', 'external/x.dart']),
          'not an input',
        ),
        'an input without a digest': (
          (r) => r.inputs[_source] = Uint8List(0),
          'not a SHA-256',
        ),
        'a digest of 32 bytes': (
          (r) => r.inputs[_source] = sha256Of(_utf8('')),
          'not a SHA-256',
        ),
        'a digest in upper case': (
          (r) => r.inputs[_source] = _utf8('A' * 64),
          'not a SHA-256',
        ),
        'a digest of another length': (
          (r) => r.inputs[_source] = _utf8('a' * 96),
          'not a SHA-256',
        ),
        'a runtime without a digest': (
          (r) => r.runtime = Uint8List(0),
          'not a SHA-256',
        ),
        'no digests at all': ((r) => r.inputs.clear(), 'not an input'),
        'an outline without an index': (
          (r) => r.inputs.remove(
            '$_bin/${_hub}meta/meta.flutter.koutline/index.json',
          ),
          'not an input',
        ),
        'an outline without its kernel': (
          (r) => r.inputs.remove(
            '$_bin/${_hub}meta/meta.flutter.koutline/outline.dill',
          ),
          'not an input',
        ),
        'a closure of another configuration': (
          (r) => r.closure[11] = r.closure[11].replaceFirst('=|', '=-ST-1|'),
          'flutter.kmod.closure: --input-kmod',
        ),
        'a closure file that is no input': (
          (r) => r.inputs.remove('$_module.kmod.closure'),
          'not an input',
        ),
        'a module in the closure with a space after its name': (
          (r) => r.closure[11] = '${r.closure[11]} ',
          'not an input',
        ),
        'an option as the value of a record in the closure': (
          (r) => r.closure.insert(0, '--record'),
          'flutter.kmod.closure: --record --record',
        ),
        'a define that names a configuration': (
          (r) => r.closure.add('-DK=$_bin'),
          'bazel-out or special characters',
        ),
        'an unknown line in the closure': (
          (r) => r.closure.add('--define-file'),
          'flutter.kmod.closure: --define-file',
        ),
        'an output that is an input': (
          (r) => r.inputs['$_module.kmod'] = _digest(''),
          'not the output it should be',
        ),
        'bytes that are not UTF-8': (
          (r) => r.arguments[r.arguments.indexOf('--target-label') + 1] = utf8
              .decode([0x61, 0xff], allowMalformed: true),
          'special characters',
        ),
        for (final option in [
          '--no-drop',
          '--embed-sources',
          '--write-closure',
          '-DK=V',
          '--enable-experiment=x',
          '@x.params',
          '--source-dir',
          '--define-file',
          '--native-assets',
          '--fixup-of',
          '--input-kmod',
          '--library-digest',
          '--name-shards',
          '--input-library-digests',
          '--output-library-digests',
        ])
          option: ((r) => r.arguments.add(option), 'unknown argument: $option'),
      };
      cases.forEach((name, value) {
        final (void Function(_Request) change, String reason) = value;
        test(name, () {
          final _Request r = recorded.copy();
          change(r);
          expect(r.key, isNull);
          expect(r.reason, contains(reason));
        });
      });

      test('an output outside bazel-out', () {
        final _Request r = recorded.replaced('bazel-out/k8-fastbuild', 'out');
        expect(r.key, isNull);
        expect(r.reason, contains('the configuration of --output'));
      });

      test('a closure file that cannot be read', () {
        final _Request r = recorded.replaced('kmod.closure', 'kmod.cl');
        expect(r.key, isNull);
        expect(r.reason, contains('cannot read'));
      });
    });
  });

  group('PrebuiltPack', () {
    late Directory tmp;
    late String pack;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('module_prebuilt_');
      pack = '${tmp.path}/x.pack';
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    final PrebuiltRequest request = (
      key: 'a' * 64,
      root: 'bazel-out/c',
      outputs: ['bin/m', 'bin/z.txt'],
      envRecord: null,
      texts: null,
    );
    final PrebuiltRequest other = (
      key: 'b' * 64,
      root: 'bazel-out/c',
      outputs: ['bin/n'],
      envRecord: null,
      texts: null,
    );
    final files = <String, Uint8List>{
      'bin/m/0.dill': _utf8('same'),
      'bin/m/lib/1.dill': _utf8('one'),
      'bin/z.txt': _utf8(''),
    };

    void write([Map<String, Uint8List>? outputs]) =>
        writePrebuiltPack(pack, {request.key: outputs ?? files});
    void put(String path, String text) => File('${tmp.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    PrebuiltPack open() => PrebuiltPack.open(pack);
    bool extract([
      PrebuiltRequest? of,
      Map<String, Uint8List> inputs = const {},
    ]) => open().extract(of ?? request, inputs: inputs, into: tmp.path);

    /// Every file and link below `bazel-out`, with its text.
    Map<String, String> there() {
      final root = Directory('${tmp.path}/bazel-out');
      if (!root.existsSync()) return const {};
      return {
        for (final e in root.listSync(recursive: true, followLinks: false))
          if (e is! Directory)
            e.path.substring(root.path.length + 1).replaceAll(r'\', '/'):
                e is File ? e.readAsStringSync() : 'link',
      };
    }

    final written = {
      'c/bin/m/0.dill': 'same',
      'c/bin/m/lib/1.dill': 'one',
      'c/bin/z.txt': '',
    };

    test('gives back what was written, and nothing for another key', () {
      write();
      expect(extract(other), isFalse);
      expect(there(), isEmpty);
      expect(extract(), isTrue);
      expect(there(), written);
    });

    test('has the record of the environment without the configuration', () {
      PrebuiltRequest record(String root) => (
        key: request.key,
        root: root,
        outputs: ['bin/m.env', 'bin/m.txt'],
        envRecord: 'bin/m.env',
        texts: null,
      );
      String text(String root) => jsonEncode({
        'read': {'PATH': 'not $root/bin'},
        'uses': {'$root/bin/dep.koutline': <String>[]},
        'unused': ['$root/bin/dep.koutline/index.json', 'lib/a.dart'],
      });
      final PrebuiltRequest filled = record('bazel-out/one');
      Uint8List? packed(String name, String content) =>
          packedOutput(filled, name, _utf8(content));
      final String own = text('bazel-out/one');
      final Uint8List held = packed('bin/m.env', own)!;
      expect(utf8.decode(held), contains('"bazel-out/CFG/bin/dep.koutline"'));
      expect(utf8.decode(held), contains('not bazel-out/one/bin'));
      // Any other output is held as it is, and a record that names the
      // directory a pack puts there cannot be held.
      expect(packed('bin/m.txt', own), _utf8(own));
      expect(packed('bin/m.env', '["bazel-out/CFG/bin/x"]'), isNull);

      write({'bin/m.env': held, 'bin/m.txt': _utf8('"bazel-out/CFG/"')});
      expect(extract(record('bazel-out/other')), isTrue);
      final String there = File('${tmp.path}/bazel-out/other/bin/m.env')
          .readAsStringSync();
      expect(jsonDecode(there), {
        'read': {'PATH': 'not bazel-out/one/bin'},
        'uses': {'bazel-out/other/bin/dep.koutline': <Object>[]},
        'unused': ['bazel-out/other/bin/dep.koutline/index.json', 'lib/a.dart'],
      });
      expect(
        File('${tmp.path}/bazel-out/other/bin/m.txt').readAsStringSync(),
        '"bazel-out/CFG/"',
      );
    });

    test('has the names of the source texts, and takes the text from the '
        'sources', () {
      final PrebuiltRequest texts = (
        key: request.key,
        root: request.root,
        outputs: ['bin/m.texts'],
        envRecord: null,
        texts: 'bin/m.texts',
      );
      final Directory before = Directory.current;
      Directory.current = tmp;
      addTearDown(() => Directory.current = before);
      // In the order of the compile, not of the names.
      put('lib/b.dart', 'int b = 1; // ☃');
      put('lib/a b.dart', 'int a = 1;');
      Uint8List of(Map<String, String> content) => kernelTextsOf({
        for (final MapEntry(:key, :value) in content.entries)
          Uri.parse('org-dartlang-app:///$key'): _utf8(value),
      });
      final Uint8List whole = of({
        'lib/b.dart': 'int b = 1; // ☃',
        'lib/a%20b.dart': 'int a = 1;',
      });
      final Uint8List held = packedOutput(texts, 'bin/m.texts', whole)!;
      expect(held, of({'lib/b.dart': '', 'lib/a%20b.dart': ''}));
      write({'bin/m.texts': held});
      final Map<String, Uint8List> inputs = {
        'lib/b.dart': _digest('int b = 1; // ☃'),
        'lib/a b.dart': _digest('int a = 1;'),
      };
      expect(extract(texts, inputs), isTrue);
      expect(
        File('${tmp.path}/bazel-out/c/bin/m.texts').readAsBytesSync(),
        whole,
      );
      // Not held: another text than the file has, and a file that is not there.
      for (final other in [
        {'lib/b.dart': 'int b = 2;'},
        {'lib/c.dart': 'int c = 1;'},
      ]) {
        expect(packedOutput(texts, 'bin/m.texts', of(other)), isNull);
      }
      // A source saved since Bazel read it: the module in the pack is not made
      // of this text, so nothing is taken.
      put('lib/b.dart', 'int b = 2; // ☃');
      expect(extract(texts, inputs), isFalse);
      expect(
        File('${tmp.path}/bazel-out/c/bin/m.texts').readAsBytesSync(),
        whole,
      );
      // One that cannot be read fails the request, and nothing is written.
      File('lib/b.dart').deleteSync();
      expect(() => extract(texts, inputs), throwsA(isA<FileSystemException>()));
      expect(
        File('${tmp.path}/bazel-out/c/bin/m.texts').readAsBytesSync(),
        whole,
      );
    });

    test('has the same bytes in any order, and equal files once', () {
      final big = Uint8List(5000);
      writePrebuiltPack(pack, {
        request.key: {...files, 'bin/m/big': big},
        other.key: {'bin/n': Uint8List(5000)},
      });
      final Uint8List first = File(pack).readAsBytesSync();
      expect(first.length, inInclusiveRange(5000, 6500));
      writePrebuiltPack(pack, {
        other.key: {'bin/n': big},
        request.key: {
          for (final MapEntry(:key, :value) in {
            ...files,
            'bin/m/big': big,
          }.entries.toList().reversed)
            key: value,
        },
      });
      expect(File(pack).readAsBytesSync(), first);
      expect(extract(other), isTrue);
      expect(there().keys, ['c/bin/n']);
    });

    test('leaves nothing of an earlier run in the outputs', () {
      write();
      put('bazel-out/c/bin/m/9.dill', 'old');
      put('bazel-out/c/bin/m/old/9.dill', 'old');
      put('bazel-out/c/bin/z.txt', 'old and longer');
      put('bazel-out/c/bin/mine', 'another action');
      expect(extract(), isTrue);
      expect(there(), {...written, 'c/bin/mine': 'another action'});
    });

    test('replaces a link and does not write through it', () {
      write();
      put('kept/file', 'kept');
      Directory('${tmp.path}/bazel-out/c/bin/m').createSync(recursive: true);
      Link('${tmp.path}/bazel-out/c/bin/m/lib').createSync('${tmp.path}/kept');
      Link('${tmp.path}/bazel-out/c/bin/z.txt')
          .createSync('${tmp.path}/kept/file');
      expect(extract(), isTrue);
      expect(there(), written);
      expect(File('${tmp.path}/kept/file').readAsStringSync(), 'kept');
      expect(Directory('${tmp.path}/kept').listSync(), hasLength(1));

      // The output directory itself is a link.
      Directory('${tmp.path}/bazel-out/c/bin/m').deleteSync(recursive: true);
      Link('${tmp.path}/bazel-out/c/bin/m').createSync('${tmp.path}/kept');
      expect(extract(), isTrue);
      expect(there(), written);
      expect(Directory('${tmp.path}/kept').listSync(), hasLength(1));
    }, testOn: '!windows');

    test('leaves nothing after a write error, and passes it on', () {
      write();
      put('bazel-out/c/bin/m/9.dill', 'old');
      // Bazel never makes a directory where the output is a file.
      Directory('${tmp.path}/bazel-out/c/bin/z.txt').createSync();
      expect(extract, throwsA(isA<FileSystemException>()));
      expect(there(), isEmpty);
      expect(Directory('${tmp.path}/bazel-out/c/bin/m').existsSync(), isTrue);
    });

    test('writes nothing beside an old file it cannot remove', () {
      write();
      put('bazel-out/c/bin/m/old/9.dill', 'old');
      put('bazel-out/c/bin/m/8.dill', 'old');
      put('bazel-out/c/bin/z.txt', 'old');
      final locked = '${tmp.path}/bazel-out/c/bin/m/old';
      Process.runSync('chmod', ['a-w', locked]);
      addTearDown(() => Process.runSync('chmod', ['u+w', locked]));
      try {
        File('$locked/probe').createSync();
        markTestSkipped('this user may write anywhere');
        return;
      } on FileSystemException {
        // As it should be.
      }
      expect(extract, throwsA(isA<FileSystemException>()));
      expect(there(), {'c/bin/m/old/9.dill': 'old'});
    }, testOn: '!windows');

    test('changes no output when the pack is damaged', () {
      write();
      final Uint8List bytes = File(pack).readAsBytesSync();
      put('bazel-out/c/bin/m/0.dill', 'before');
      final before = {'c/bin/m/0.dill': 'before'};
      for (var i = 0; i < bytes.length; i++) {
        File(pack).writeAsBytesSync(Uint8List.fromList(bytes)..[i] ^= 1);
        expect(extract, throwsFormatException, reason: 'byte $i');
        expect(there(), before, reason: 'byte $i');
      }
      for (var length = 0; length < bytes.length; length++) {
        File(pack).writeAsBytesSync(bytes.sublist(0, length));
        expect(open, throwsFormatException, reason: '$length bytes');
      }
      File(pack).writeAsBytesSync([...bytes, 0]);
      expect(open, throwsFormatException);
      // Damaged after it was opened.
      File(pack).writeAsBytesSync(bytes);
      final PrebuiltPack opened = open();
      File(pack).writeAsBytesSync(bytes.sublist(0, bytes.length - 1));
      expect(
        () => opened.extract(request, inputs: {}, into: tmp.path),
        throwsFormatException,
      );
      expect(there(), before);
    });

    test('has all outputs of a request and no other file', () {
      write({...files}..remove('bin/z.txt'));
      expect(extract, throwsFormatException);
      write({...files, 'bin/m2': _utf8('')});
      expect(extract, throwsFormatException);
      expect(there(), isEmpty);
    });

    test('refuses an entry that cannot be right', () {
      expect(() => write({}), throwsFormatException);
      for (final bad in [
        '',
        '/bin/m',
        'bin//m',
        'bin/m/',
        'bin/./m',
        '../m',
        'bin/../m',
        r'bin\m',
        'C:/m',
        'bin/M/0.dill',
        'bin/m\u0000',
        'bin/\u00fc',
      ]) {
        expect(
          () => write({...files, bad: _utf8('')}),
          throwsFormatException,
          reason: bad,
        );
      }
      for (final String key in ['', 'a' * 63, 'A' * 64, 'a' * 65]) {
        expect(
          () => writePrebuiltPack(pack, {key: files}),
          throwsFormatException,
          reason: key,
        );
      }
      expect(File(pack).existsSync(), isFalse);
    });
  });
}
