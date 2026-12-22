import 'dart:io';

import 'package:perf/bench.dart';
import 'package:perf/src/flows/catalogue.dart';
import 'package:perf/src/flows/common.dart';
import 'package:perf/src/workspace.dart';
import 'package:test/test.dart';

/// A flow that logs what a paired run asks of it; [seconds] gives the time of
/// its n-th measured run.
final class _Fake extends Flow {
  _Fake(this.side, this.log, this.seconds, {this.mnemonics = const {'A': 1}});

  final String side;
  final List<String> log;
  final double Function(int n) seconds;
  final Map<String, int> mnemonics;
  var _n = 0;
  var _edit = 0;

  @override
  String get id => 'fake.flow.rules';
  @override
  String get tool => 'rules_dart';
  @override
  String get corpus => 'c';
  @override
  String get flow => 'f';
  @override
  String get state => 's';
  @override
  Set<String> get tags => const {};
  @override
  String describe(Ctx c) => 'fake';
  @override
  Future<void> setUp(Ctx c) async => log.add('setUp $side');
  @override
  Future<void> prepare(Ctx c, int run) async => _edit = c.fresh();
  @override
  Future<Measured> measure(Ctx c, int run) async {
    log.add('$side $run $_edit');
    return Measured(seconds(_n++), mnemonics: mnemonics);
  }

  @override
  Future<void> tearDown(Ctx c) async => log.add('tearDown $side');
}

Ctx _ctx() => Ctx(
  repo: '/r',
  scratch: '/s',
  bazel: const ['bazel'],
  stockEnv: const {},
  runs: 10,
  noisyLoad: 1,
);

List<double> _times(int slower, double ratio) => [
  for (var i = 0; i < 10; i++) i < slower ? ratio : 0.99,
];

PairTiming _timing(int slower, double ratio) =>
    PairTiming(List.filled(10, 1.0), _times(slower, ratio));

Future<PairResult> _measure(
  List<String> log, {
  double Function(int n)? head,
  Map<String, int> headMnemonics = const {'A': 1},
}) => measurePair(
  base: _Fake('base', log, (_) => 1),
  head: _Fake('head', log, head ?? (_) => 1, mnemonics: headMnemonics),
  baseCtx: _ctx(),
  headCtx: _ctx(),
  pairs: 10,
);

void main() {
  group('timing verdict', () {
    test('10 of 10 slower at 1.20 is red', () {
      expect(_timing(10, 1.2).red, isTrue);
    });
    test('10 of 10 slower at 1.05 is not', () {
      expect(_timing(10, 1.05).red, isFalse);
    });
    test('8 of 10 slower at 1.20 is not', () {
      expect(_timing(8, 1.2).red, isFalse);
    });
    test('9 of 10 slower at 1.20 is red', () {
      expect(_timing(9, 1.2).red, isTrue);
    });
    test('11 pairs need 10 slower', () {
      PairTiming of(int slower) => PairTiming(List.filled(11, 1.0), [
        for (var i = 0; i < 11; i++) i < slower ? 1.2 : 0.99,
      ]);
      expect(of(9).red, isFalse);
      expect(of(10).red, isTrue);
    });
  });

  group('counts', () {
    test('a new mnemonic is red', () async {
      final r = await _measure([], headMnemonics: const {'A': 1, 'B': 2});
      expect(r.counts, ['new mnemonic B (2)']);
      expect(r.red, isTrue);
    });
    test('a higher count is red, a lower one and cache hits are not', () {
      expect(
        countRegressions(
          [
            {'A': 2},
          ],
          [
            {'A': 3},
          ],
        ),
        ['A actions: 3, base ran 2'],
      );
      expect(
        countRegressions(
          [
            {'A': 2},
          ],
          [
            {'A': 1, 'B (cached)': 4},
          ],
        ),
        isEmpty,
      );
    });
  });

  group('paired run', () {
    test('alternates the order and gives a pair the same edit', () async {
      final log = <String>[];
      final r = await _measure(log);
      expect(r.verdict, 'PASS');
      expect(log.take(2), ['setUp base', 'setUp head']);
      expect(log.reversed.take(2), ['tearDown head', 'tearDown base']);
      final runs = [
        for (final line in log.sublist(2, log.length - 2)) line.split(' '),
      ];
      expect(runs, hasLength(20));
      final edits = <String>{};
      for (var i = 0; i < 10; i++) {
        final pair = runs.sublist(2 * i, 2 * i + 2);
        expect([
          for (final p in pair) p[0],
        ], i.isEven ? ['base', 'head'] : ['head', 'base']);
        expect([for (final p in pair) p[1]], ['$i', '$i']);
        expect(pair[0][2], pair[1][2]);
        edits.add(pair[0][2]);
      }
      expect(edits, hasLength(10));
    });

    test('red twice is red', () async {
      final r = await _measure([], head: (_) => 1.2);
      expect(r.attempts, hasLength(2));
      expect(r.verdict, 'RED');
    });

    test('red then clean is not red', () async {
      final r = await _measure([], head: (n) => n < 10 ? 1.2 : 1);
      expect(r.attempts, hasLength(2));
      expect(r.verdict, 'PASS');
      expect(
        pairReport([r], base: 'a', head: 'b'),
        contains('| fake.flow.rules | 2 | 1.000 (1.000-1.000, 0%) |'),
      );
    });

    test('a failing run is an error, not red', () async {
      final log = <String>[];
      final r = await _measure(log, head: (_) => throw StateError('boom'));
      expect(r.verdict, 'ERROR');
      expect(r.error, contains('boom'));
      expect(log, contains('tearDown base'));
    });
  });

  test('the widget test flows', () {
    final flows = selectFlows(catalogue(), 'flutter.test1.');
    expect(
      [for (final f in flows) f.id],
      ['flutter.test1.body.rules', 'flutter.test1.rerun.rules'],
    );
    final rerun = flows.last as BazelFlow;
    expect(rerun.command, ['test', '--nocache_test_results']);
    expect(rerun.edits, isEmpty);
  });

  test('every workspace gets its own output base', () {
    final c = Ctx(
      repo: '/r',
      scratch: '/s',
      bazel: const ['bazel'],
      stockEnv: const {},
      runs: 10,
      noisyLoad: 1,
      outputBases: '/s/ob',
    );
    expect(c.bazelFor('/s/ws/a'), ['bazel', '--output_base=/s/ob/a']);
  });

  test('a copied workspace keeps lib/build and drops build output', () {
    final tmp = Directory.systemTemp.createTempSync('pair');
    addTearDown(() => tmp.deleteSync(recursive: true));
    for (final f in ['p/lib/build/a.dart', 'p/build/b']) {
      File('${tmp.path}/from/$f').createSync(recursive: true);
    }
    copyTree('${tmp.path}/from', '${tmp.path}/to');
    expect(File('${tmp.path}/to/p/lib/build/a.dart').existsSync(), isTrue);
    expect(Directory('${tmp.path}/to/p/build').existsSync(), isFalse);
  });

  group('pair refuses', () {
    for (final args in [
      ['pair', '--pairs=9'],
      ['pair', '--pairs=ten'],
      ['pair', '--arm=a:'],
      ['pair', '--scratch=/s', '--base=/nowhere', '--head=/nowhere'],
    ]) {
      test(args.join(' '), () async => expect(await bench(args), 2));
    }
  });
}
