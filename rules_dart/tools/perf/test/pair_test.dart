import 'dart:io';

import 'package:perf/bench.dart';
import 'package:perf/src/flows/catalogue.dart';
import 'package:perf/src/flows/common.dart';
import 'package:perf/src/workspace.dart';
import 'package:test/test.dart';

/// A flow that logs what a paired run asks of it; [values] gives the
/// instruction count (or wall seconds when [counted] is false) of its n-th run.
final class _Fake extends Flow {
  _Fake(
    this.side,
    this.log,
    this.values, {
    this.mnemonics = const {'A': 1},
    this.counted = true,
    this.unreadRoles,
  });

  final String side;
  final List<String> log;
  final double Function(int n) values;
  final Map<String, int> mnemonics;
  final bool counted;
  final Map<String, String> Function(int n)? unreadRoles;
  static const _reason = 'perf_event_paranoid=3';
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
    final idx = _n++;
    final v = values(idx);
    final unread = unreadRoles?.call(idx) ?? const {};
    return Measured(
      v,
      mnemonics: mnemonics,
      extra: counted
          ? {
              'instructions': v.round(),
              'instructions_status': 'counted',
              'instructions_by_role': {'DartKernel': v.round()},
              if (unread.isNotEmpty) 'instructions_unread_roles': unread,
            }
          : {
              'instructions': null,
              'instructions_status': 'not counted',
              'instructions_reason': _reason,
            },
    );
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
  countInstructions: false,
);

List<double> _times(int slower, double ratio) => [
  for (var i = 0; i < 10; i++) i < slower ? ratio : 0.99,
];

PairTiming _timing(int slower, double ratio) =>
    PairTiming(List.filled(10, 1.0), _times(slower, ratio));

Future<PairResult> _measure(
  List<String> log, {
  double Function(int n)? base,
  double Function(int n)? head,
  Map<String, int> headMnemonics = const {'A': 1},
  bool counted = true,
}) => measurePair(
  base: _Fake('base', log, base ?? (_) => 1000),
  head: _Fake(
    'head',
    log,
    head ?? (_) => 1000,
    mnemonics: headMnemonics,
    counted: counted,
  ),
  baseCtx: _ctx(),
  headCtx: _ctx(),
  pairs: 10,
);

void main() {
  group('spread-based instruction verdict', () {
    test('10 of 10 higher at 1.20 is red', () {
      expect(_timing(10, 1.2).red, isTrue);
    });
    test('10 of 10 higher at 1.05 with zero base spread is red', () {
      final t = _timing(10, 1.05);
      expect(t.baseSpread, 0);
      expect(t.limit, closeTo(1.01, 1e-9));
      expect(t.red, isTrue);
    });
    test('noisy consistent regression (1.20/1.50 vs 1.00) is red', () {
      final t = PairTiming(List.filled(10, 1000.0), [
        1200,
        1500,
        1200,
        1500,
        1200,
        1500,
        1200,
        1500,
        1200,
        1500,
      ]);
      expect(t.red, isTrue);
    });
    test('9/10 noisy regression against tight base uses baseSpread', () {
      // One round at 1.00 disables allWorse2Pct; noisy head inflates
      // robustSigma(ratios) while baseSpread stays 0 -> must still be RED.
      final t = PairTiming(List.filled(10, 1000.0), [
        1000,
        1200,
        1500,
        1200,
        1500,
        1200,
        1500,
        1200,
        1500,
        1200,
      ]);
      expect(t.allWorse2Pct, isFalse);
      expect(t.baseSpread, 0);
      expect(t.red, isTrue);
    });
    test('+1 instruction in 1e9 is NOT red', () {
      final t = PairTiming(List.filled(10, 1e9), List.filled(10, 1e9 + 1));
      expect(t.red, isFalse);
    });
    test('all rounds worse by >2% is red even with wide base spread', () {
      final base = <double>[
        800,
        1200,
        850,
        1150,
        900,
        1100,
        800,
        1200,
        850,
        1150,
      ];
      final head = [for (final b in base) b * 1.03];
      expect(PairTiming(base, head).red, isTrue);
    });
    test('mixed rounds within wide base spread are not red', () {
      final base = <double>[
        800,
        1200,
        850,
        1150,
        900,
        1100,
        800,
        1200,
        850,
        1150,
      ];
      final head = <double>[
        810,
        1180,
        880,
        1120,
        920,
        1090,
        830,
        1170,
        870,
        1140,
      ];
      expect(PairTiming(base, head).red, isFalse);
    });
    test('empty ratios do not throw', () {
      final t = PairTiming(const [], const []);
      expect(t.ratio.isNaN, isTrue);
      expect(t.red, isFalse);
    });
    test('8 of 10 higher at 1.20 is not red', () {
      expect(_timing(8, 1.2).red, isFalse);
    });
    test('9 of 10 higher at 1.20 is red', () {
      expect(_timing(9, 1.2).red, isTrue);
    });
    test('11 pairs need 10 higher', () {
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

    test(
      'red twice is red and pairRows slices distinct roles per pass',
      () async {
        final r = await _measure([], head: (n) => n < 10 ? 1200 : 2200);
        expect(r.attempts, hasLength(2));
        expect(r.verdict, 'RED');
        final rows = pairRows(
          r,
          _Fake('base', [], (_) => 1000),
          _ctx(),
          _ctx(),
        );
        expect(rows, hasLength(4));
        final p1Head = rows[1].extra['instructions_by_role'] as List;
        final p2Head = rows[3].extra['instructions_by_role'] as List;
        expect(p1Head, hasLength(10));
        expect(p2Head, hasLength(10));
        expect((p1Head.first as Map)['DartKernel'], 1200);
        expect((p2Head.first as Map)['DartKernel'], 2200);
        expect(pairReport([r], base: 'a', head: 'b'), contains('roles cover'));
      },
    );

    test('pair propagates unreadRoles to pairRows and pairReport', () {
      final r = PairResult(
        'f.rules',
        attempts: [
          PairTiming(List.filled(10, 1000.0), List.filled(10, 1000.0)),
        ],
        baseInsnByRole: List.filled(10, const {'DartKernel': 970}),
        headInsnByRole: List.filled(10, const {'DartKernel': 970}),
        baseUnreadRoles: const {'bazel_server': 'errno 24'},
      );
      final report = pairReport([r], base: 'a', head: 'b');
      expect(report, contains('roles cover 97 %'));
      expect(report, contains('unread: bazel_server (errno 24)'));
      final rows = pairRows(r, _Fake('base', [], (_) => 1000), _ctx(), _ctx());
      expect(rows.first.extra['instructions_unread_roles'], {
        'bazel_server': 'errno 24',
      });
    });

    test('multi-pass pairReport computes coverage from last pass and strips unread', () {
      final r = PairResult(
        'f.rules',
        attempts: [
          PairTiming(List.filled(10, 1000.0), List.filled(10, 1200.0)),
          PairTiming(List.filled(10, 1000.0), List.filled(10, 2200.0)),
        ],
        baseInsnByRole: [
          ...List.filled(10, const {'DartKernel': 900, 'DartKernelLink': 100}),
          ...List.filled(10, const {'DartKernel': 700, 'bazel_server': 300}),
        ],
        headInsnByRole: [
          ...List.filled(10, const {'DartKernel': 1100, 'DartKernelLink': 100}),
          ...List.filled(10, const {'DartKernel': 1900, 'DartKernelLink': 300}),
        ],
        baseUnreadByRun: [
          ...List.filled(10, const {'DartKernel': 'errno 24'}),
          ...List.filled(10, const {'bazel_server': 'errno 24'}),
        ],
        headUnreadByRun: [
          ...List.filled(10, const {'DartKernelLink': 'errno 24'}),
          ...List.filled(10, const {'DartKernel': 'errno 23'}),
        ],
      );
      final report = pairReport([r], base: 'a', head: 'b');
      // Last pass base: pass-1 DartKernel unread must NOT leak; pass-2
      // bazel_server unread MUST be stripped.
      expect(
        report,
        contains(
          'base: DartKernel 700 (roles cover 70 %); unread: bazel_server (errno 24)',
        ),
      );
      expect(report, isNot(contains('bazel_server 300')));
      expect(report, isNot(contains('DartKernel 900')));
      expect(report, isNot(contains('DartKernelLink 100')));
      // Last pass head: pass-1 DartKernelLink unread must NOT leak; pass-2
      // DartKernel unread MUST be stripped.
      expect(
        report,
        contains(
          'head: DartKernelLink 300 (roles cover 14 %); unread: DartKernel (errno 23)',
        ),
      );
      expect(report, isNot(contains('DartKernel 1,900')));
      expect(report, isNot(contains('DartKernelLink (errno 24)')));
      final rows = pairRows(r, _Fake('base', [], (_) => 1000), _ctx(), _ctx());
      expect(rows[0].extra['instructions_unread_roles'], {
        'DartKernel': 'errno 24',
      });
      expect(rows[1].extra['instructions_unread_roles'], {
        'DartKernelLink': 'errno 24',
      });
      expect(rows[2].extra['instructions_unread_roles'], {
        'bazel_server': 'errno 24',
      });
      expect(rows[3].extra['instructions_unread_roles'], {
        'DartKernel': 'errno 23',
      });
    });

    test(
      'measurePair populates per-run unreadRoles into pairRows and pairReport',
      () async {
        final r = await measurePair(
          base: _Fake(
            'base',
            [],
            (_) => 1000,
            unreadRoles: (n) =>
                n < 10 ? const {'DartKernel': 'errno 24'} : const {},
          ),
          head: _Fake(
            'head',
            [],
            (n) => n < 10 ? 1200 : 2200,
            unreadRoles: (n) =>
                n >= 10 ? const {'DartKernel': 'errno 23'} : const {},
          ),
          baseCtx: _ctx(),
          headCtx: _ctx(),
          pairs: 10,
        );
        final rows = pairRows(
          r,
          _Fake('base', [], (_) => 1000),
          _ctx(),
          _ctx(),
        );
        expect(rows[0].extra['instructions_unread_roles'], {
          'DartKernel': 'errno 24',
        });
        expect(rows[2].extra.containsKey('instructions_unread_roles'), isFalse);
        expect(rows[1].extra.containsKey('instructions_unread_roles'), isFalse);
        expect(rows[3].extra['instructions_unread_roles'], {
          'DartKernel': 'errno 23',
        });
        final report = pairReport([r], base: 'a', head: 'b');
        expect(report, contains('base: DartKernel 1,000 (roles cover 100 %)'));
        expect(report, contains('head: -; unread: DartKernel (errno 23)'));
      },
    );

    test('red then clean is not red', () async {
      final r = await _measure([], head: (n) => n < 10 ? 1200 : 1000);
      expect(r.attempts, hasLength(2));
      expect(r.verdict, 'PASS');
      expect(
        pairReport([r], base: 'a', head: 'b'),
        contains('| fake.flow.rules | 2 | 1,000 (1,000-1,000, 0%) |'),
      );
      expect(
        pairReport([r], base: 'a', head: 'b'),
        contains('DartKernel 1,000'),
      );
    });

    test('not counted reports NOT COUNTED and never uses wall time', () async {
      final r = await _measure([], head: (_) => 5000, counted: false);
      expect(r.instructionsCounted, isFalse);
      expect(r.verdict, 'NOT COUNTED');
      final report = pairReport([r], base: 'a', head: 'b');
      expect(report, contains('not counted (perf_event_paranoid=3)'));
      expect(report, contains('| fake.flow.rules | - | not counted |'));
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
