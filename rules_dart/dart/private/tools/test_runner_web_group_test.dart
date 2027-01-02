import 'package:test/test.dart';

import 'test_runner_group.dart';

/// Writes a report as `package:test` does for browser files that run one after
/// another.
class _Report {
  final List<Map<String, dynamic>> events = [];
  final Map<String, int> suites = {};
  var _next = 0;

  int load(String path, {String? error, bool ends = true}) {
    final int suite = suites[path] = _next++;
    events.add({
      'type': 'suite',
      'suite': {'id': suite, 'path': path},
    });
    final int id = _start(suite, 'loading $path', groups: const []);
    if (error != null) {
      events.add({'type': 'error', 'testID': id, 'error': error});
    }
    if (ends) _done(id, error == null ? 'success' : 'error', hidden: true);
    return suite;
  }

  int declare(String path, int tests) {
    final int id = _next++;
    events.add({
      'type': 'group',
      'group': {
        'id': id,
        'suiteID': suites[path],
        'parentID': null,
        'testCount': tests,
      },
    });
    return id;
  }

  /// A test with its `result`, or null for one that is not over.
  int test(String path, String name, {String? result = 'success'}) {
    final int id = _start(suites[path]!, name, groups: const [0]);
    if (result != null) _done(id, result);
    return id;
  }

  void whole(String path) {
    load(path);
    declare(path, 1);
    test(path, 'passes');
  }

  void closed(String path) => load(
    path,
    error:
        'Failed to load "$path": Connection closed before test suite loaded.',
  );

  void end() => events.add({'type': 'done', 'success': false});

  int _start(int suite, String name, {required List<int> groups}) {
    final int id = _next++;
    events.add({
      'type': 'testStart',
      'test': {'id': id, 'name': name, 'suiteID': suite, 'groupIDs': groups},
      'time': 0,
    });
    return id;
  }

  void _done(int id, String result, {bool hidden = false}) => events.add({
    'type': 'testDone',
    'testID': id,
    'result': result,
    'hidden': hidden && result == 'success',
    'time': 1,
  });
}

const _files = ['a.dart', 'b.dart', 'c.dart', 'd.dart'];

LostBrowser? _lost(_Report report, {bool selecting = false}) =>
    lostBrowser(report.events, _files, selecting: selecting);

void main() {
  group('a whole report', () {
    test('has not lost the browser', () {
      final report = _Report();
      _files.forEach(report.whole);
      expect(_lost(report..end()), isNull);
    });

    test('has not lost it by failures, nor by a file that cannot load', () {
      final report = _Report()
        ..whole('a.dart')
        ..load('b.dart', error: 'Failed to load "b.dart": it throws')
        ..load('c.dart')
        ..declare('c.dart', 1);
      final int failed = report.test('c.dart', 'fails', result: null);
      report.events.add({'type': 'error', 'testID': failed, 'error': 'no'});
      report
        .._done(failed, 'failure')
        ..load('d.dart')
        ..end();
      expect(_lost(report), isNull);
    });
  });

  test('the file whose tests were cut off had the browser', () {
    final report = _Report()
      ..whole('a.dart')
      ..load('b.dart')
      ..declare('b.dart', 3)
      ..test('b.dart', 'before');
    final int breaks = report.test('b.dart', 'breaks', result: 'error');
    final int after = report.test('b.dart', 'after', result: 'error');
    report
      ..closed('c.dart')
      ..closed('d.dart')
      ..end();
    final LostBrowser lost = _lost(report)!;
    expect(lost.running, 'b.dart');
    expect(lost.notStarted, ['c.dart', 'd.dart']);
    expect(lost.cutOff, [breaks, after]);
    expect(
      lostBrowserMessage(lost, {for (final f in _files) f: '//:$f'}),
      allOf(
        contains('//:b.dart broke the browser'),
        endsWith('now:\n  //:c.dart\n  //:d.dart'),
      ),
    );
  });

  test('a file that was loading had the browser', () {
    final report = _Report()
      ..whole('a.dart')
      ..closed('b.dart')
      ..closed('c.dart')
      ..closed('d.dart')
      ..end();
    final LostBrowser lost = _lost(report)!;
    expect(lost.running, 'b.dart');
    expect(lost.notStarted, ['c.dart', 'd.dart']);
  });

  test('a file that loaded without a test had the browser', () {
    final report = _Report()
      ..whole('a.dart')
      ..load('b.dart')
      ..closed('c.dart')
      ..closed('d.dart')
      ..end();
    expect(_lost(report)!.running, 'b.dart');
    expect(_lost(report)!.notStarted, ['c.dart', 'd.dart']);
  });

  test('with a filter nobody knows whether that file had it', () {
    final report = _Report()
      ..whole('a.dart')
      ..load('b.dart')
      ..closed('c.dart')
      ..closed('d.dart')
      ..end();
    final LostBrowser lost = _lost(report, selecting: true)!;
    expect(lost.running, isNull);
    expect(lost.doubtful, ['b.dart', 'c.dart']);
    expect(lost.notStarted, ['c.dart', 'd.dart']);
    expect(
      lostBrowserMessage(lost, {for (final f in _files) f: '//:$f'}),
      contains('It can be:\n  //:b.dart\n  //:c.dart\n'),
    );
  });

  test('a run that was stopped names the running file and those to come', () {
    final report = _Report()
      ..whole('a.dart')
      ..load('b.dart')
      ..declare('b.dart', 2)
      ..test('b.dart', 'hangs', result: null);
    final LostBrowser lost = _lost(report)!;
    expect(lost.running, 'b.dart');
    expect(lost.notStarted, ['c.dart', 'd.dart']);
    expect(lost.cutOff, isEmpty);
    expect(
      stoppedGroupMessage(lost, {for (final f in _files) f: '//:$f'}),
      endsWith(
        'Running then:\n  //:b.dart\nNot started:\n  //:c.dart\n  //:d.dart',
      ),
    );
  });

  test('a run that was stopped while a file was loading names that file', () {
    final report = _Report()
      ..whole('a.dart')
      ..load('b.dart', ends: false);
    expect(_lost(report)!.running, 'b.dart');
  });

  test('a run that ends after every file names none', () {
    final report = _Report();
    _files.forEach(report.whole);
    final LostBrowser lost = _lost(report)!;
    expect(lost.running, isNull);
    expect(lost.doubtful, isEmpty);
    expect(lost.notStarted, isEmpty);
  });

  test('the order is the one in which the files ran', () {
    final report = _Report()
      ..whole('c.dart')
      ..closed('a.dart')
      ..end();
    final LostBrowser lost = _lost(report)!;
    expect(lost.running, 'a.dart');
    expect(lost.notStarted, ['b.dart', 'd.dart']);
  });

  group('joined reports', () {
    test('leave out a file and give the others ids of their own', () {
      final first = _Report()
        ..whole('a.dart')
        ..closed('b.dart')
        ..end();
      final alone = _Report()..whole('b.dart');
      final List<Map<String, dynamic>> joined = joinReports(
        first.events,
        without: ['b.dart'],
        more: [alone.events],
      );
      Iterable<Map<String, dynamic>> of(String key) =>
          joined.map((e) => e[key]).whereType<Map<String, dynamic>>();
      expect(of('suite').map((s) => s['path']), ['a.dart', 'b.dart']);
      final List<Object?> ids = [
        for (final key in ['suite', 'group', 'test'])
          ...of(key).map((entry) => entry['id']),
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(joined.where((event) => event['type'] == 'error'), isEmpty);
      // The second report still counts as one in which everything passed.
      expect(filesWithoutResult(joined, ['a.dart', 'b.dart', 'c.dart']), [
        'c.dart',
      ]);
    });

    test('keep the parent of a group that has none', () {
      final report = _Report()..whole('a.dart');
      final Map<String, dynamic> group = joinReports(
        const [],
        more: [report.events],
      ).firstWhere((event) => event['type'] == 'group');
      expect((group['group'] as Map<String, dynamic>)['parentID'], isNull);
    });
  });
}
