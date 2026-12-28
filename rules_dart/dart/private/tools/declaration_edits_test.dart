// For every form of declaration and every kind of edit: when a fresh run of what
// reads the library changes, a worker that kept or stored something must have
// noticed the edit.
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/src/dart/analysis/unlinked_api_signature.dart';
import 'package:analyzer/src/dart/ast/ast.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'api_signatures.dart';
import 'declaration_edits.dart';
import 'lib/worker_timing.dart';

/// Every form and case, and each kind on its own: at night. A test that runs
/// with every change has what [fewDeclarationEdits] gives.
final bool _all = Platform.environment['DECLARATION_EDITS'] == 'all';

/// How many steps a series has. The third is by a worker that starts from what
/// another stored.
final int _steps = _all ? 30 : 3;

const _version = '3.13';

final List<DeclarationEdit> _edits = _all
    ? declarationEdits()
    : fewDeclarationEdits();

final Map<String, List<DeclarationEdit>> _byKind = {
  for (final kind in {for (final edit in _edits) edit.kind})
    kind: [
      for (final edit in _edits)
        if (edit.kind == kind) edit,
    ],
};

void main() {
  setUpRequests(() => Directory.systemTemp.createTempSync('decl_edits'));

  group('the signature of a source', () {
    for (final MapEntry(key: kind, value: edits) in _byKind.entries) {
      test('changes with what is linked, $kind', () async {
        final Set<int> changed = await _linkedChanges(kind, edits);
        List<int> gaps(Uint8List Function(String) signature) => [
          for (final int i in changed)
            if (!_changes(edits[i], signature)) i,
        ];
        final int needless = [
          for (final (i, e) in edits.indexed)
            if (!changed.contains(i) && _changes(e, _signature)) i,
        ].length;
        // What it covers needlessly costs work and is no fault.
        printOnFailure('$needless signatures changed for nothing');
        expect(_named(edits, gaps(_signature)), isEmpty);
        // Without what we add, the check finds the analyzer's gap.
        if (kind == 'value') {
          expect(
            _named(edits, gaps(_analyzerSignature)),
            containsAll(formsWithMissedValue),
          );
        }
      }, timeout: longTest);

      test('lets a summary be written again, $kind', () async {
        expect(await _writtenAgain(kind, edits), isTrue);
      }, timeout: longTest);
    }

    test('is found to miss an edit when nothing is added to it', () async {
      completesSignatures = false;
      addTearDown(() => completesSignatures = true);
      expect(await _writtenAgain('value', _byKind['value']!), isFalse);
    }, timeout: longTest);
  });

  for (final own in [true, false]) {
    for (final fine in [false, if (_all) true]) {
      final where = own ? 'of the package' : 'of a dependency';
      group('lint after an edit $where, fine: $fine,', () {
        setUp(() => slotInstanceForTesting = 0);
        tearDown(() => slotInstanceForTesting = null);

        for (final MapEntry(key: kind, value: edits) in _byKind.entries) {
          // Every kind is in the series.
          if (!_all && !_alwaysAlone.contains(kind)) continue;
          test(kind, () async {
            final readers = _Readers(kind, edits, own: own, fine: fine);
            expect(await _missedInAnEdit(readers, kind), isEmpty);
          }, timeout: longTest);
        }

        test('a series', () async {
          expect(await _missedInASeries(own: own, fine: fine), isEmpty);
        }, timeout: _all ? Timeout.none : longTest);

        // The checks above find what a worker misses that compares too little:
        // the analyzer's own signatures, or a dependency's old digests.
        group('is found to be missed,', () {
          setUp(() => completesSignatures = false);
          tearDown(() => completesSignatures = true);

          for (final kind in ['value', if (own) 'moved']) {
            test(kind, () async {
              final readers = _Readers(
                'missed $kind',
                _byKind[kind]!,
                own: own,
                fine: fine,
              );
              final Map<String, Set<String>> missed = await _missedInAnEdit(
                readers,
                kind,
                faulty: true,
              );
              expect(missed.keys, ['edited', 'another worker']);
              for (final Set<String> forms in missed.values) {
                expect(
                  forms,
                  containsAll(
                    kind == 'value'
                        ? formsWithMissedValue
                        : formsWithMissedMove,
                  ),
                );
              }
            }, timeout: longTest);
          }

          if (!_all) return;
          test('a series', () async {
            expect(
              await _missedInASeries(own: own, fine: fine, faulty: true),
              isNotEmpty,
            );
          }, timeout: longTest);
        });
      }, skip: fine ? '#1718: it still misses edits' : false);
    }
  }
}

/// Whether a summary written again for all of [edits] that leave the
/// signatures alone is the one a fresh run writes. One changed signature stops
/// it, so it is asked for all of them at once.
Future<bool> _writtenAgain(String kind, List<DeclarationEdit> edits) async {
  final List<DeclarationEdit> kept = [
    for (final edit in edits)
      if (!_changes(edit, _signature)) edit,
  ];
  if (kept.isEmpty) return true;
  final AnalysisCache cache = newCache();
  Future<({String timing, List<int> sum})> ask(
    Map<String, String> files, [
    AnalysisCache? cache,
  ]) => _summarize('again_${kind.replaceAll(' ', '_')}', files, cache);
  await ask(_libraries(kept, edited: false), cache);
  final Map<String, String> after = _libraries(kept, edited: true);
  final ({List<int> sum, String timing}) now = await ask(after, cache);
  // It was not summarized but written again.
  expect(now.timing, contains('replay=hit'));
  expect(timingCount(now.timing, 'changed'), kept.length);
  return base64.encode(now.sum) == base64.encode((await ask(after)).sum);
}

/// The steps after which a worker finds something else than a fresh run, with
/// the forms: an edit of all forms at once, and back, for a worker that kept
/// what it had and for one that finds what another stored. A [faulty] worker is
/// told the digests of before the edit.
Future<Map<String, Set<String>>> _missedInAnEdit(
  _Readers readers,
  String kind, {
  bool faulty = false,
}) async {
  await readers.write(edited: false);
  final _Findings before = await readers.ask(null);
  final Map<String, Uint8List> old = faulty && !readers.own
      ? readers.digests()
      : const {};
  await readers.write(edited: true);
  final _Findings after = await readers.ask(null);
  final List<String> seen = readers.differences(before, after);
  if (_unseen.contains(kind) ||
      !readers.own && _unseenFromOutside.contains(kind)) {
    expect(seen, isEmpty);
  } else {
    expect(seen, isNotEmpty);
  }
  final missed = <String, Set<String>>{};
  Future<_Findings> check(
    AnalysisCache cache,
    String step, {
    required bool edited,
  }) async {
    await readers.write(edited: edited);
    final _Findings now = await readers.ask(cache, digests: old);
    final List<String> wrong = readers.differences(
      now,
      edited ? after : before,
    );
    if (wrong.isNotEmpty) {
      missed[step] = {for (final what in wrong) what.split(': ').first};
      printOnFailure('$step: $wrong\n${now.timing}');
    }
    return now;
  }

  final AnalysisCache kept = readers.worker();
  await check(kept, 'first', edited: false);
  final _Findings now = await check(kept, 'edited', edited: true);
  if (!faulty) expect(now.timing, contains(readers.keeps));
  await check(kept, 'undone', edited: false);
  await _close(kept);

  final AnalysisCache first = readers.worker(stores: true);
  await check(first, 'stored', edited: false);
  await _close(first);
  final AnalysisCache second = readers.worker(stores: true);
  await check(second, 'another worker', edited: true);
  await check(second, 'another worker, undone', edited: false);
  await _close(second);
  // One more, with nothing new to it, shows that a worker finds what others
  // stored: it would not if its files were elsewhere, say.
  final AnalysisCache third = readers.worker(stores: true);
  final _Findings found = await check(third, 'a third worker', edited: false);
  expect(
    timingCount(found.timing, 'misses'),
    lessThanOrEqualTo(1),
    reason: found.timing,
  );
  await _close(third);
  return missed;
}

/// Ends [worker] when all it stores is written: Windows deletes no open file.
Future<void> _close(AnalysisCache worker) async {
  await worker.store.disk?.flush();
  await worker.clear();
}

/// The kinds that a run without [_all] also tries on their own.
const _alwaysAlone = {'value', 'moved'};

/// The kinds that change no finding, and those that change none of a library
/// that reads a dependency. In a package, moved lines change some: where a
/// constant fails is told by an offset in the library with the initializer.
const _unseen = {'body', 'comment'};
const _unseenFromOutside = {'language version', 'moved', 'order'};

/// What workers that keep and store miss in steps that each give some forms any
/// of the texts they have in any edit; of the first step they miss anything
/// in. [faulty] ones are told the digests of the first.
Future<List<String>> _missedInASeries({
  required bool own,
  required bool fine,
  bool faulty = false,
}) async {
  final forms = <String, List<(DeclarationEdit, bool)>>{};
  for (final DeclarationEdit edit in _edits) {
    forms.putIfAbsent(edit.form, () => []).addAll([
      (edit, false),
      (edit, true),
    ]);
  }
  final List<List<(DeclarationEdit, bool)>> texts = forms.values.toList();
  final readers = _Readers(
    faulty ? 'faulty series' : 'series',
    [for (final t in texts) t.first.$1],
    own: own,
    fine: fine,
  );
  final random = Random(1);
  final List<(DeclarationEdit, bool)> now = [for (final t in texts) t.first];
  AnalysisCache worker = readers.worker(stores: true);
  Map<String, Uint8List> old = const {};
  for (var step = 0; step < _steps; step++) {
    if (step > 0) {
      for (final (i, t) in texts.indexed) {
        if (random.nextInt(4) == 0) now[i] = t[random.nextInt(t.length)];
      }
    }
    if (step % 3 == 2) {
      await _close(worker);
      worker = readers.worker(stores: true);
    }
    await readers.writeLibraries({
      for (final (i, (edit, edited)) in now.indexed)
        ...edit.files('f$i', edited: edited),
    });
    if (step == 0 && faulty && !own) old = readers.digests();
    final _Findings found = await readers.ask(worker, digests: old);
    final List<String> missed = readers.differences(
      found,
      await readers.ask(null),
    );
    if (missed.isNotEmpty) {
      printOnFailure('step $step: ${found.timing}');
      await _close(worker);
      return missed;
    }
    if (step > 0 && step % 3 != 2) {
      expect(found.timing, contains(readers.keeps));
    }
  }
  await _close(worker);
  return const [];
}

/// A package of [edits] and a library for each thing read of each, as an
/// `analyze` request reads them: the edited are the target's [own], or a
/// dependency's.
final class _Readers {
  _Readers(String name, this.edits, {required this.own, required this.fine})
    : id = '${name.replaceAll(' ', '_')}_${own ? 'own' : 'dep'}_$fine' {
    for (final (i, edit) in edits.indexed) {
      final Map<String, String> readers = edit.readers(
        own ? 'f$i.dart' : 'package:dep/f$i.dart',
      );
      for (final MapEntry(key: what, value: text) in readers.entries) {
        final file = 'r${_what.length}.dart';
        _what[file] = '${edit.form}: $what';
        _target.files[file] = own
            ? text
            : text.replaceFirst('help.dart', 'package:dep/help.dart');
      }
    }
    _target
      ..languageVersion = _version
      ..options =
          'linter:\n'
          '  rules:\n'
          '    - annotate_overrides\n'
          '    - avoid_redundant_argument_values\n'
          '    - overridden_fields\n';
    if (own) return;
    _dep.createSync(recursive: true);
    _target
      ..summaries.add(p.join(_dep.path, 'dep.sum'))
      ..digests.add(p.join(_dep.path, 'dep.digest'));
  }

  final List<DeclarationEdit> edits;
  final bool own;

  /// Whether the worker tracks fine-grained dependencies.
  final bool fine;

  /// What a worker says of a session it goes on with. After an edit of a
  /// dependency that changes its summary, it is another word than `hit`.
  late final keeps = RegExp(
    own
        ? r' session=hit( |$)'
        : fine
        ? r' session=(hit|swapped)( |$)'
        : r' session=(hit|relinked)( |$)',
  );

  final String id;
  final Map<String, String> _what = {};

  late final RequestTarget _target = target(id);
  late final _dep = Directory(p.join(tmp.path, 'dep_$id'));

  AnalysisCache worker({bool stores = false}) => AnalysisCache(
    maxBytes: 512 << 20,
    sessionMinFiles: 1,
    storeMinInputs: 0,
    fineDependencies: fine,
    disk: stores
        ? DiskTier(p.join(tmp.path, 'store_$id'), maxBytes: 1 << 30)
        : null,
  );

  Future<void> write({required bool edited}) =>
      writeLibraries(_libraries(edits, edited: edited));

  Future<void> writeLibraries(Map<String, String> libraries) async {
    final files = <String, String>{'help.dart': declarationHelp, ...libraries};
    if (own) {
      _target.files.addAll(files);
    } else {
      await summarizeLibraries(_dep, files, languageVersion: _version);
    }
  }

  /// The digests of what was written last, by path.
  Map<String, Uint8List> digests() => _target.write().digests;

  Future<_Findings> ask(
    AnalysisCache? cache, {
    Map<String, Uint8List> digests = const {},
  }) async {
    final RequestRun r = await run(_target, cache: cache, digests: digests);
    final byFile = <String, String>{};
    for (final String line in const LineSplitter().convert(r.printed)) {
      final String? file = RegExp(r'\br\d+\.dart').firstMatch(line)?[0];
      if (file == null) continue;
      byFile[file] = '${byFile[file] ?? ''}$line\n';
    }
    return (byFile: byFile, timing: r.timing);
  }

  /// The readers for which [a] and [b] are not the same.
  List<String> differences(_Findings a, _Findings b) => [
    for (final MapEntry(key: file, value: what) in _what.entries)
      if (a.byFile[file] != b.byFile[file]) what,
  ];
}

/// What a request reports of each reader.
typedef _Findings = ({Map<String, String> byFile, String timing});

/// The libraries of [edits] with `help.dart`.
Map<String, String> _libraries(
  List<DeclarationEdit> edits, {
  required bool edited,
}) => {
  'help.dart': declarationHelp,
  for (final (i, edit) in edits.indexed) ...edit.files('f$i', edited: edited),
};

List<String> _named(List<DeclarationEdit> edits, Iterable<int> which) => [
  for (final int i in which) edits[i].form,
];

/// Which of [edits] change what is linked of their library.
Future<Set<int>> _linkedChanges(
  String kind,
  List<DeclarationEdit> edits,
) async {
  final dep = Directory(p.join(tmp.path, 'sig_${kind.replaceAll(' ', '_')}'))
    ..createSync();
  Future<List<String>> digests({required bool edited}) async {
    await summarizeLibraries(
      dep,
      _libraries(edits, edited: edited),
      languageVersion: _version,
    );
    return File(p.join(dep.path, 'dep.digest')).readAsLinesSync();
  }

  final Set<String> before = (await digests(edited: false)).toSet();
  return {
    for (final String line in await digests(edited: true))
      if (!before.contains(line))
        int.parse(RegExp(r'/f(\d+)\.dart').firstMatch(line)![1]!),
  };
}

/// Whether [signature] is another for a file of [edit].
bool _changes(DeclarationEdit edit, Uint8List Function(String) signature) {
  final Map<String, String> after = edit.files('f', edited: true);
  return edit
      .files('f', edited: false)
      .entries
      .any(
        (file) =>
            base64.encode(signature(file.value)) !=
            base64.encode(signature(after[file.key]!)),
      );
}

Uint8List _analyzerSignature(String text) => computeUnlinkedApiSignature(
  parseString(
        content: text,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      ).unit
      as CompilationUnitImpl,
);

Uint8List _signature(String text) {
  final Uint8List signature = _analyzerSignature(text);
  return completeApiSignature(signature, text) ?? signature;
}

/// Summarizes the package [name] of [files] as the summary action does.
Future<({String timing, List<int> sum})> _summarize(
  String name,
  Map<String, String> files,
  AnalysisCache? cache,
) async {
  final String dir = p.join(tmp.path, name);
  final String stage = p.join(dir, 'stage');
  final inputs = <String>[
    sdkSummary.path,
    for (final MapEntry(key: name, value: text) in files.entries)
      (File(p.join(dir, 'in', name))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(text))
          .path,
  ];
  final timing = WorkerTiming('t');
  final err = StringBuffer();
  final int code = await runCachedRequest(
    [
      'summarize',
      ...['--sdk', sdkDir.path, '--sdk-summary', sdkSummary.path],
      ...['--stage-dir', stage, '--summary-root', stage],
      ...['--packages', p.join(stage, '$name.package_config.json')],
      ...['--out', p.join(dir, 'out.sum')],
      ...['--digest-out', p.join(dir, 'out.digest')],
      ...['--unused-inputs-out', p.join(dir, 'out.unused')],
      for (final String file in files.keys) ...[
        ...['--source', p.join(stage, 'lib', file)],
        ...['--stage-from', p.join(dir, 'in', file)],
        ...['--uri', 'package:$name/$file'],
      ],
      ...['--package-record', '$name\t\t$_version'],
      ...['--own-root', '$name\t$stage'],
    ],
    outSink: err,
    errSink: err,
    resourceProvider: PhysicalResourceProvider.INSTANCE,
    analysisCache: cache,
    inputDigests: {
      for (final path in inputs)
        p.normalize(path): Uint8List.fromList(
          sha256.convert(File(path).readAsBytesSync()).bytes,
        ),
    },
    timing: timing,
  );
  expect(code, 0, reason: '$err');
  return (
    timing: timing.line(),
    sum: File(p.join(dir, 'out.sum')).readAsBytesSync(),
  );
}
