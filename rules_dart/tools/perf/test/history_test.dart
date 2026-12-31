import 'dart:io';

import 'package:perf/bench.dart';
import 'package:test/test.dart';

void main() {
  test('history entry round-trips counted and not-counted without zero', () {
    final dir = Directory.systemTemp.createTempSync('hist');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/history.jsonl';
    appendHistory(path, [
      const HistoryEntry(
        commit: 'abc123',
        flow: 'dart.body.small.rules',
        role: 'DartKernel',
        instructions: 1000000,
        peakPssMb: 42.5,
        actions: 2,
      ),
      const HistoryEntry(
        commit: 'def456',
        flow: 'dart.body.small.rules',
        role: 'total',
        instructions: null,
        instructionsReason: 'perf_event_paranoid=3',
        peakPssMb: 50.0,
        actions: 2,
      ),
    ]);
    final back = readHistory(path);
    expect(back, hasLength(2));
    expect(back[0].counted, isTrue);
    expect(back[0].instructions, 1000000);
    expect(back[0].peakPssMb, 42.5);
    expect(back[0].actions, 2);
    expect(back[1].counted, isFalse);
    expect(back[1].instructions, isNull);
    expect(back[1].toJson()['instructions_status'], 'not counted');
    expect(back[1].toJson()['instructions'], isNull);
  });

  test(
    'historyEntriesFromRow extracts total and roles with non-cached actions',
    () {
      final row = Row(
        date: '2026-12-31T10:00:00+00:00',
        tool: 'rules_dart',
        sdk: 'dart-3.14.0',
        corpus: 'c',
        flow: 'f',
        state: 's',
        id: 'dart.body.small.rules',
        unit: 's',
        runs: [0.5],
        commit: '112233445566',
        mnemonics: {'DartKernel': 1, 'DartKernelLink': 2, 'Other (cached)': 5},
        extra: {
          'instructions': [1500],
          'instructions_status': ['counted'],
          'instructions_by_role': [
            {'DartKernel': 1000, 'bazel_server': 500},
          ],
          'peak_pss_mb': [120.0],
          'memory_by_role': [
            {
              'DartKernel': {'peak_pss_mb': 80.0},
              'bazel_server': {'peak_pss_mb': 40.0},
            },
          ],
        },
        notes: '',
      );
      final entries = historyEntriesFromRow(row);
      expect(entries.map((e) => e.role), [
        'total',
        'DartKernel',
        'bazel_server',
      ]);
      expect(entries[0].instructions, 1500);
      expect(entries[0].peakPssMb, 120.0);
      expect(entries[0].actions, 3);
      expect(entries[1].instructions, 1000);
      expect(entries[1].peakPssMb, 80.0);
      expect(entries[2].instructions, 500);
      expect(entries[2].peakPssMb, 40.0);
    },
  );

  test('marks a step greater than the measured spread of prior entries', () {
    final entries = [
      for (final (sha, n) in [
        ('c1', 1000),
        ('c2', 1002),
        ('c3', 998),
        ('c4', 1001),
        ('c5', 1000),
        ('c6', 1050), // +50 > floor (10.0) -> STEP
        ('c7', 1001),
      ])
        HistoryEntry(
          commit: sha,
          flow: 'f',
          role: 'DartKernel',
          instructions: n,
          peakPssMb: 10.0,
          actions: 1,
        ),
      const HistoryEntry(
        commit: 'c8',
        flow: 'f',
        role: 'DartKernel',
        instructions: null,
        instructionsReason: 'macos',
        peakPssMb: 10.0,
        actions: 1,
      ),
    ];
    final steps = evaluateHistorySteps(entries);
    expect(steps[0].isStep, isFalse);
    expect(steps[1].isStep, isFalse);
    expect(steps[4].isStep, isFalse);
    expect(steps[5].isStep, isTrue);
    expect(steps[7].isStep, isFalse);

    final out = formatHistoryLast(entries, count: 10);
    expect(out, contains('c6 | f | DartKernel | 1,050 | 10.0 | 1 | STEP'));
    expect(out, contains('c8 | f | DartKernel | not counted (macos)'));
  });

  test(
    'does not mark +1 in 1,000 as a step (1% floor) and rejects partial rows',
    () {
      final flat = [
        for (final (sha, n) in [
          ('a', 1000),
          ('b', 1000),
          ('c', 1000),
          ('d', 1000),
          ('e', 1001),
        ])
          HistoryEntry(
            commit: sha,
            flow: 'f',
            role: 'total',
            instructions: n,
            peakPssMb: 1,
            actions: 1,
          ),
      ];
      expect(evaluateHistorySteps(flat).last.isStep, isFalse);

      final partial = Row(
        date: '',
        tool: 'rules_dart',
        sdk: '',
        corpus: '',
        flow: '',
        state: '',
        id: 'f',
        unit: 's',
        runs: [1, 2],
        notes: '',
        extra: {
          'instructions': [1000, null],
          'instructions_status': ['counted', null],
          'instructions_reason': [null, 'perf_event_paranoid=3'],
        },
      );
      final partialEntry = historyEntriesFromRow(partial).single;
      expect(partialEntry.instructions, isNull);
      expect(partialEntry.instructionsReason, 'perf_event_paranoid=3');

      final unreadConflict = Row(
        date: '',
        tool: 'rules_dart',
        sdk: '',
        corpus: '',
        flow: '',
        state: '',
        id: 'f',
        unit: 's',
        runs: [1, 2],
        notes: '',
        extra: {
          'instructions': [1000, 1000],
          'instructions_status': ['counted', 'counted'],
          'instructions_by_role': [
            {'DartKernel': 800},
            {'DartKernel': 700},
          ],
          'instructions_unread_roles': [
            {},
            {'DartKernel': 'errno 24'},
          ],
        },
      );
      expect(historyEntriesFromRow(unreadConflict).map((e) => e.role), [
        'total',
      ]);
    },
  );

  test('perKey keeps last count entries for each (flow, role)', () {
    final entries = [
      for (var i = 1; i <= 4; i++) ...[
        HistoryEntry(
          commit: 'a$i',
          flow: 'f1',
          role: 'total',
          instructions: 1000,
          peakPssMb: 1,
          actions: 1,
        ),
        HistoryEntry(
          commit: 'b$i',
          flow: 'f2',
          role: 'total',
          instructions: 1000,
          peakPssMb: 1,
          actions: 1,
        ),
      ],
    ];
    final out = formatHistoryLast(entries, count: 1, perKey: true);
    expect(out, contains('a4 | f1'));
    expect(out, contains('b4 | f2'));
    expect(out, isNot(contains('a3 |')));
  });

  test(
    'prints at most the last ten entries by default and respects filters',
    () {
      final entries = [
        for (var i = 1; i <= 15; i++)
          HistoryEntry(
            commit: 'c$i',
            flow: i.isEven ? 'even' : 'odd',
            role: 'total',
            instructions: 1000,
            peakPssMb: 1.0,
            actions: 1,
          ),
      ];
      final out = formatHistoryLast(entries);
      expect(out, isNot(contains('c5 |')));
      expect(out, contains('c6 |'));
      expect(out, contains('c15 |'));

      final filtered = formatHistoryLast(entries, count: 2, flow: 'even');
      expect(filtered, contains('c12 | even'));
      expect(filtered, contains('c14 | even'));
      expect(filtered, isNot(contains('odd')));
    },
  );

  test('bench history command runs on a JSONL file', () async {
    final dir = Directory.systemTemp.createTempSync('hist_cli');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/h.jsonl';
    appendHistory(path, [
      const HistoryEntry(
        commit: 'aaa',
        flow: 'f',
        role: 'total',
        instructions: 100,
        peakPssMb: 5,
        actions: 1,
      ),
    ]);
    expect(await bench(['history', '--file=$path']), 0);
    expect(await bench(['history', '--file=$path', '--last=0']), 2);
  });
}
