import 'dart:convert';
import 'dart:io';

import 'package:perf/src/check.dart';
import 'package:perf/src/ledger.dart';
import 'package:test/test.dart';

Row _row(
  String id,
  List<double> runs, {
  bool noisy = false,
  Map<String, int> m = const {},
  String unit = 's',
  String status = 'ok',
  Map<String, Object?> extra = const {},
}) => Row(
  date: '2026-11-23T00:00:00+02:00',
  tool: 'rules_dart',
  sdk: 'x',
  corpus: 'c',
  flow: 'f',
  state: 's',
  id: id,
  unit: unit,
  runs: runs,
  notes: '',
  noisy: noisy,
  status: status,
  mnemonics: m,
  extra: extra,
);

Map<String, Object?> _mem({
  List<num?> peak = const [1000, 1100],
  List<num?> steady = const [800, 820],
  List<num?> heap = const [200, 210],
  List<Map<String, Object?>> roles = const [
    {
      'bazel_server': {'peak_pss_mb': 600, 'steady_pss_mb': 500},
      'DartKernel': {'peak_pss_mb': 400, 'steady_pss_mb': 300},
    },
    {
      'bazel_server': {'peak_pss_mb': 650, 'steady_pss_mb': 520},
      'DartKernel': {'peak_pss_mb': 380, 'steady_pss_mb': 310},
    },
  ],
  num? setupPeak = 3000,
}) => {
  'peak_pss_mb': peak,
  'steady_pss_mb': steady,
  'server_heap_used_after_gc_mb': heap,
  'memory_by_role': roles,
  'setup_peak_pss_mb': [setupPeak, null],
};

void main() {
  final base = [
    _row(
      'a',
      [1.0, 1.1, 0.9, 1.0, 1.0],
      m: {'DartKernel': 1, 'DartKernelLink': 1},
    ),
    _row('n', [9, 9, 9, 9, 9], unit: 'actions'),
  ];

  test('an unchanged flow passes, a cache hit of a known action too', () {
    final v = compareRows([
      _row(
        'a',
        [1.05, 1.0, 1.1, 1.0, 1.0],
        m: {'DartKernel (cached)': 1, 'DartKernelLink': 1},
      ),
    ], base);
    expect(v.single.pass, isTrue, reason: v.single.failures.join());
  });

  test('a flow slower than the margin fails', () {
    final v = compareRows([
      _row('a', [1.4, 1.5, 1.4, 1.3, 1.6], m: {'DartKernel': 1}),
    ], base);
    expect(v.single.pass, isFalse);
    expect(v.single.failures.single, contains('slower'));
  });

  test('a slowdown under the floor in seconds passes', () {
    final v = compareRows(
      [
        _row('t', [0.13]),
      ],
      [
        _row('t', [0.1]),
      ],
    );
    expect(v.single.pass, isTrue);
  });

  test('a new mnemonic fails', () {
    final v = compareRows([
      _row('a', [1.0], m: {'DartKernel': 1, 'DartKernelLink': 1, 'Genrule': 1}),
    ], base);
    expect(v.single.failures.single, contains('Genrule'));
  });

  test('a count that grows fails', () {
    expect(
      compareRows([
        _row('n', [10], unit: 'actions'),
      ], base).single.pass,
      isFalse,
    );
    expect(
      compareRows([
        _row('n', [9], unit: 'actions'),
      ], base).single.pass,
      isTrue,
    );
  });

  test('a noisy row is never a baseline', () {
    final v = compareRows(
      [
        _row('a', [1.0]),
      ],
      [
        _row('a', [1.0], noisy: true),
      ],
    );
    expect(v.single.failures.single, contains('no baseline'));
  });

  test('a flow that failed fails the check', () {
    expect(
      compareRows([_row('a', [], status: 'failed')], base).single.pass,
      isFalse,
    );
  });

  group('memory', () {
    test('figures are the largest over the runs, set-up apart', () {
      final f = memoryFigures(_row('a', [1, 1], extra: _mem()));
      expect(f['peak_pss_mb'], 1100);
      expect(f['steady_pss_mb'], 820);
      expect(f['server_heap_used_after_gc_mb'], 210);
      expect(f['role.bazel_server.peak_pss_mb'], 650);
      expect(f['role.DartKernel.peak_pss_mb'], 400);
      expect(f['role.DartKernel.steady_pss_mb'], 310);
      expect(f['setup_peak_pss_mb'], 3000);
      expect(f.containsKey('setup_steady_pss_mb'), isFalse);
    });

    test('a role\'s steady PSS and the server\'s PSS are reported only', () {
      expect(budgeted('peak_pss_mb'), isTrue);
      expect(budgeted('setup_server_heap_used_after_gc_mb'), isTrue);
      expect(budgeted('role.DartKernel.peak_pss_mb'), isTrue);
      expect(budgeted('setup_role.DartKernel.peak_pss_mb'), isTrue);
      expect(budgeted('role.DartKernel.steady_pss_mb'), isFalse);
      expect(budgeted('role.bazel_server.peak_pss_mb'), isFalse);
      expect(budgeted('setup_role.dart_child.peak_pss_mb'), isFalse);
      expect(budgeted('role.other.peak_pss_mb'), isFalse);
    });

    test('budgets are the largest value over repeated rows', () {
      final b = deriveBudgets([
        _row('a', [1], extra: _mem()),
        _row('a', [1], extra: _mem(peak: [1200], setupPeak: 2900)),
        _row(
          'a',
          [1],
          status: 'failed',
          extra: _mem(peak: [9000]),
        ),
      ], margin: 0.1);
      expect(b.margin, 0.1);
      expect(b.flows['a']!['peak_pss_mb'], 1200);
      expect(b.flows['a']!['setup_peak_pss_mb'], 3000);
      expect(
        b.flows['a']!.containsKey('role.DartKernel.steady_pss_mb'),
        isFalse,
      );
      final back = MemoryBudgets.fromJson(
        (jsonDecode(jsonEncode(b.toJson())) as Map).cast<String, Object?>(),
      );
      expect(back.flows, b.flows);
      expect(back.margin, 0.1);
      expect(back.floorMb, 32);
    });

    final budgets = deriveBudgets([
      _row('a', [1], extra: _mem()),
    ], margin: 0.15);

    test('the same figures pass', () {
      final v = checkMemory([
        _row('a', [1], extra: _mem()),
      ], budgets);
      expect(v.single.pass, isTrue, reason: v.single.failures.join());
      expect(v.single.summary, contains('peak PSS 1100.0/1265.0 MB'));
    });

    test('a figure over its reference by more than the margin fails', () {
      final v = checkMemory([
        _row('a', [1], extra: _mem(heap: [200, 250])),
      ], budgets);
      expect(
        v.single.failures.single,
        startsWith('server_heap_used_after_gc_mb: 250.0 MB'),
      );
      final within = checkMemory([
        _row('a', [1], extra: _mem(heap: [200, 241])),
      ], budgets);
      expect(within.single.pass, isTrue);
    });

    group('with the earlier runs (2 of 3 fail)', () {
      List<Row> run(num heap) => [
        _row('a', [1], extra: _mem(heap: [200, heap])),
      ];

      test('a figure over in this run only passes, said in the summary', () {
        final v = checkMemory(run(250), budgets, history: [run(210), run(220)]);
        expect(v.single.pass, isTrue, reason: v.single.failures.join());
        expect(
          v.single.summary,
          endsWith(
            'over in this run only (2 of 3 fail): server_heap_used_after_gc_mb',
          ),
        );
      });

      test('a figure over in this run and an earlier one fails', () {
        final v = checkMemory(run(250), budgets, history: [run(210), run(260)]);
        expect(
          v.single.failures.single,
          allOf(
            startsWith('server_heap_used_after_gc_mb: 250.0 MB'),
            endsWith('also in 1 of 2 earlier runs'),
          ),
        );
      });

      test('earlier runs over do not fail a run within its budgets', () {
        final v = checkMemory(run(210), budgets, history: [run(260), run(260)]);
        expect(v.single.pass, isTrue, reason: v.single.failures.join());
      });

      test('an earlier run that failed or lacks the flow does not count', () {
        final failed = [
          _row(
            'a',
            [1],
            status: 'failed',
            extra: _mem(heap: [200, 260]),
          ),
        ];
        final other = [
          _row('b', [1], extra: _mem(heap: [200, 260])),
        ];
        final alone = checkMemory(run(250), budgets, history: [failed, other]);
        expect(
          alone.single.failures.single,
          endsWith('(reference 210.0 MB)'),
          reason: 'with no earlier ok row of the flow, this run alone decides',
        );
        final one = checkMemory(run(250), budgets, history: [failed, run(210)]);
        expect(one.single.pass, isTrue, reason: one.single.failures.join());
        final both = checkMemory(
          run(250),
          budgets,
          history: [failed, run(260)],
        );
        expect(
          both.single.failures.single,
          endsWith('also in 1 of 1 earlier runs'),
        );
      });

      test('a history file that does not parse is left out, said so', () {
        final dir = Directory.systemTemp.createTempSync('memory_history');
        addTearDown(() => dir.deleteSync(recursive: true));
        final good = File('${dir.path}/good.jsonl');
        appendRows(good.path, run(260));
        final bad = File('${dir.path}/bad.jsonl')
          ..writeAsStringSync('{"id": "a", "runs": \n{not json\n');
        final warnings = <String>[];
        final runs = readRowFiles([
          bad.path,
          good.path,
          '${dir.path}/missing.jsonl',
        ], warnings.add);
        expect(runs, hasLength(1));
        expect(runs.single.single.id, 'a');
        expect(warnings, hasLength(2));
        expect(warnings.first, startsWith('${bad.path}: left out'));
      });

      test('without earlier runs this run alone decides', () {
        final v = checkMemory(run(250), budgets);
        expect(v.single.failures.single, endsWith('(reference 210.0 MB)'));
      });

      test('a missing figure or a pool with no budget still fails at once', () {
        final v = checkMemory(
          [
            _row(
              'a',
              [1],
              extra: _mem(
                peak: [null],
                roles: [
                  {
                    'DartKernel': {'peak_pss_mb': 400},
                    'DartFormat': {'peak_pss_mb': 100},
                  },
                ],
              ),
            ),
          ],
          budgets,
          history: [run(210), run(210)],
        );
        expect(v.single.failures, hasLength(2));
      });
    });

    test('a small figure may grow by the floor', () {
      final small = deriveBudgets([
        _row('a', [1], extra: _mem(heap: [20])),
      ]);
      expect(
        checkMemory([
          _row('a', [1], extra: _mem(heap: [50])),
        ], small).single.pass,
        isTrue,
      );
      expect(
        checkMemory([
          _row('a', [1], extra: _mem(heap: [53])),
        ], small).single.pass,
        isFalse,
      );
    });

    test('a role over its budget fails, a role gone passes', () {
      final over = checkMemory([
        _row(
          'a',
          [1],
          extra: _mem(
            roles: [
              {
                'bazel_server': {'peak_pss_mb': 600},
                'DartKernel': {'peak_pss_mb': 500},
              },
            ],
          ),
        ),
      ], budgets);
      expect(
        over.single.failures.single,
        startsWith('role.DartKernel.peak_pss_mb: 500.0 MB'),
      );
      final two = deriveBudgets([
        _row(
          'a',
          [1],
          extra: _mem(
            roles: [
              {
                'DartKernel': {'peak_pss_mb': 400},
                'DartFormat': {'peak_pss_mb': 100},
              },
            ],
          ),
        ),
      ]);
      final gone = checkMemory([
        _row(
          'a',
          [1],
          extra: _mem(
            roles: [
              {
                'DartKernel': {'peak_pss_mb': 400},
              },
            ],
          ),
        ),
      ], two);
      expect(gone.single.pass, isTrue);
    });

    test('the server\'s PSS and a short-lived process do not gate', () {
      final v = checkMemory([
        _row(
          'a',
          [1],
          extra: _mem(
            roles: [
              {
                'bazel_server': {'peak_pss_mb': 1000},
                'DartKernel': {'peak_pss_mb': 400},
                'dart_child': {'peak_pss_mb': 700},
              },
            ],
          ),
        ),
      ], budgets);
      expect(v.single.pass, isTrue, reason: v.single.failures.join());
      expect(
        budgets.flows['a']!.keys,
        isNot(contains('role.bazel_server.peak_pss_mb')),
      );
    });

    test('no budgeted worker pool measured fails', () {
      final v = checkMemory([
        _row(
          'a',
          [1],
          extra: _mem(
            roles: [
              {
                'bazel_server': {'peak_pss_mb': 600},
                'other': {'peak_pss_mb': 20},
              },
            ],
          ),
        ),
      ], budgets);
      expect(
        v.single.failures.single,
        startsWith('no budgeted worker pool measured'),
      );
    });

    test('a new role above the floor fails, a tiny one passes', () {
      Row withRole(num mb) => _row(
        'a',
        [1],
        extra: _mem(
          roles: [
            {
              'bazel_server': {'peak_pss_mb': 600},
              'DartFormat': {'peak_pss_mb': mb},
            },
          ],
        ),
      );
      expect(
        checkMemory([withRole(120)], budgets).single.failures.single,
        contains('a role with no budget'),
      );
      expect(checkMemory([withRole(10)], budgets).single.pass, isTrue);
    });

    test(
      'a missing total, a failed flow, an unbudgeted or unmeasured flow fail',
      () {
        final noMemory = checkMemory([
          _row('a', [1]),
        ], budgets);
        expect(noMemory.single.failures, contains('peak_pss_mb: not measured'));
        expect(
          checkMemory([
            _row('a', [], status: 'failed', extra: _mem()),
          ], budgets).single.failures.single,
          startsWith('the flow did not run'),
        );
        final v = checkMemory([
          _row('b', [1], extra: _mem()),
        ], budgets);
        expect(v.map((x) => x.id), ['b', 'a']);
        expect(v.first.failures.single, contains('no memory budget'));
        expect(v.last.failures.single, 'budgeted but not measured');
      },
    );

    test('the idle sample budgets the server\'s PSS and reports its RSS', () {
      expect(budgeted('idle_server_pss_mb'), isTrue);
      expect(budgeted('idle_server_rss_mb'), isFalse);
      Map<String, Object?> idle({num? pss = 560}) => {
        ..._mem(peak: [900], steady: [850], heap: [180]),
        'idle_server_pss_mb': [pss],
        'idle_server_rss_mb': [600],
      };
      final f = memoryFigures(_row('i', [120], extra: idle()));
      expect(f['idle_server_pss_mb'], 560);
      expect(f['idle_server_rss_mb'], 600);
      final b = deriveBudgets([
        _row('a', [1], extra: _mem()),
        _row('i', [120], extra: idle()),
      ]);
      expect(b.flows['i']!['idle_server_pss_mb'], 560);
      expect(b.flows['i']!.containsKey('idle_server_rss_mb'), isFalse);
      expect(b.flows['a']!.containsKey('idle_server_pss_mb'), isFalse);
      expect(
        checkMemory([
          _row('a', [1], extra: _mem()),
          _row('i', [120], extra: idle()),
        ], b).every((v) => v.pass),
        isTrue,
      );
      expect(
        checkMemory([
          _row('i', [120], extra: idle(pss: 700)),
        ], b).first.failures.single,
        startsWith('idle_server_pss_mb: 700.0 MB, over the limit'),
      );
      expect(
        checkMemory([
          _row('i', [120], extra: idle(pss: null)),
        ], b).first.failures,
        ['idle_server_pss_mb: not measured'],
      );
      final noIdle = checkMemory([
        _row('a', [1], extra: _mem()),
      ], b);
      expect(noIdle.last.id, 'i');
      expect(noIdle.last.failures.single, 'budgeted but not measured');
    });

    test('the report lists every figure with its limit and mark', () {
      final md = memoryReport([
        _row('a', [1], extra: _mem(peak: [2000])),
      ], budgets);
      expect(md, contains('### a'));
      expect(md, contains('| peak_pss_mb | 2000.0 | 1100.0 | 1265.0 | OVER |'));
      expect(
        md,
        contains('| role.DartKernel.steady_pss_mb | 310.0 |  |  |  |'),
      );
      expect(md, contains('| steady_pss_mb | 820.0 | 820.0 | 943.0 | ok |'));
    });
  });
}
