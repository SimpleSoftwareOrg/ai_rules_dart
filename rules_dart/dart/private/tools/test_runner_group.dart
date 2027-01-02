/// The parts of the `dart_test` launcher that only a `dart_test_group` uses:
/// reading the list of suites the rule writes, and telling which files of a
/// run have no result.
library;

import 'dart:convert';
import 'dart:math' as math;

/// One member of a group: its target, and its files as runfiles paths.
typedef GroupSuite = ({
  String label,
  String path,
  String main,
  String dill,
  String baseDill,
  String part,
  String packageRoots,
});

/// What a `dart_test_group` runs.
///
/// With `browser` set, the `dill` of a suite is the list of its web modules.
typedef GroupSpec = ({int concurrency, bool browser, List<GroupSuite> suites});

/// Reads the `<name>.suites.json` a `dart_test_group` writes.
GroupSpec parseGroupSpec(String text) {
  final spec = jsonDecode(text) as Map<String, dynamic>;
  return (
    concurrency: spec['concurrency'] as int,
    browser: spec['browser'] == true,
    suites: [
      for (final Map<String, dynamic> suite
          in (spec['suites'] as List<dynamic>).cast<Map<String, dynamic>>())
        (
          label: suite['label'] as String,
          path: suite['path'] as String,
          main: suite['main'] as String,
          dill: suite['dill'] as String,
          baseDill: suite['baseDill'] as String,
          part: (suite['part'] as String?) ?? '',
          packageRoots: suite['packageRoots'] as String,
        ),
    ],
  );
}

/// The files among [files] that the events of a report do not show as complete.
///
/// A file is complete when it failed to load, or when as many of its tests
/// finished as its outermost group declares. `package:test` has no event for
/// the end of a file, so this is what a report that stops early can say.
List<String> filesWithoutResult(
  Iterable<Map<String, dynamic>> events,
  List<String> files,
) {
  final paths = <int, String>{};
  final suiteOf = <int, int>{};
  final declared = <int, int>{};
  final finished = <int, int>{};
  final loading = <int>{};
  final failedToLoad = <int>{};
  for (final event in events) {
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map<String, dynamic>;
        paths[suite['id'] as int] = '${suite['path']}'.replaceAll(r'\', '/');
      case 'group':
        final group = event['group'] as Map<String, dynamic>;
        if (group['parentID'] == null) {
          declared[group['suiteID'] as int] = group['testCount'] as int;
        }
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        final id = test['id'] as int;
        suiteOf[id] = test['suiteID'] as int;
        if ((test['groupIDs'] as List<dynamic>).isEmpty) loading.add(id);
      case 'testDone':
        final id = event['testID'] as int;
        final int? suite = suiteOf[id];
        if (suite == null) continue;
        if (event['hidden'] != true) {
          finished[suite] = (finished[suite] ?? 0) + 1;
        }
        if (loading.contains(id) && event['result'] != 'success') {
          failedToLoad.add(suite);
        }
    }
  }
  final complete = <String>{
    for (final MapEntry<int, String> suite in paths.entries)
      if (failedToLoad.contains(suite.key) ||
          (declared.containsKey(suite.key) &&
              (finished[suite.key] ?? 0) >= declared[suite.key]!))
        suite.value,
  };
  return [
    for (final file in files)
      if (!complete.contains(file)) file,
  ];
}

/// The files among [files] that a finished report does not account for: no
/// test of theirs is shown, those `package:test` hides (loading, set-up)
/// aside. A skipped test counts.
///
/// Where a filter is [selecting] the cases, a file may have none to
/// run. It is accounted for when the runner got as far as loading it and counted
/// no test in it.
List<String> filesWithoutTest(
  Iterable<Map<String, dynamic>> events,
  List<String> files, {
  required bool selecting,
}) {
  final paths = <int, String>{};
  final suiteOf = <int, int>{};
  final loaded = <String>{};
  final declared = <String>{};
  final reported = <String>{};
  for (final event in events) {
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map<String, dynamic>;
        paths[suite['id'] as int] = '${suite['path']}'.replaceAll(r'\', '/');
      case 'group':
        final group = event['group'] as Map<String, dynamic>;
        final String? path = paths[group['suiteID']];
        if (path != null &&
            group['parentID'] == null &&
            (group['testCount'] as int) > 0) {
          declared.add(path);
        }
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        suiteOf[test['id'] as int] = test['suiteID'] as int;
      case 'testDone':
        final String? path = paths[suiteOf[event['testID']]];
        if (path == null) continue;
        loaded.add(path);
        if (event['hidden'] != true) reported.add(path);
    }
  }
  return [
    for (final file in files)
      if (!reported.contains(file) &&
          !(selecting && loaded.contains(file) && !declared.contains(file)))
        file,
  ];
}

/// What a report says about the files that shared a browser until it was lost.
///
/// The file `running` had it then: it loads or has tests without a result. It
/// is null where the report does not tell, and `doubtful` then lists the files
/// it can have been. The files `notStarted` came after it. The tests `cutOff`
/// ended with the browser: `package:test` gives them an error without a text.
typedef LostBrowser = ({
  String? running,
  List<String> doubtful,
  List<String> notStarted,
  List<int> cutOff,
});

/// What `package:test` says of a file it cannot load any more.
const _closedBeforeLoaded = 'Connection closed before test suite loaded';

/// Whether the browser was lost in the run of [files], one at a time, whose
/// report has these [events]; null when it was not.
///
/// `package:test` goes on without its browser: it ends the running tests with an
/// error that has no text, and fails to load every file after that. A report
/// without the `done` event is of a run that was stopped.
///
/// As the files run one after another, only one can have the browser: the last
/// one that loaded, or the one after it when that one has all its results. Where
/// a filter is [selecting] the cases, a file without any is as good as finished,
/// or it broke the browser while it was loading: then nobody knows.
LostBrowser? lostBrowser(
  Iterable<Map<String, dynamic>> events,
  List<String> files, {
  required bool selecting,
}) {
  final states = <int, _FileState>{};
  final suiteOf = <int, _FileState>{};
  final open = <int>{};
  final withError = <int>{};
  final cutOff = <int>[];
  var ended = false;
  var closed = false;
  for (final event in events) {
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'] as Map<String, dynamic>;
        states[suite['id'] as int] = _FileState(
          '${suite['path']}'.replaceAll(r'\', '/'),
        );
      case 'group':
        final group = event['group'] as Map<String, dynamic>;
        if (group['parentID'] == null) {
          states[group['suiteID']]?.declared = group['testCount'] as int;
        }
      case 'testStart':
        final test = event['test'] as Map<String, dynamic>;
        final id = test['id'] as int;
        final _FileState? file = states[test['suiteID']];
        if (file == null) continue;
        suiteOf[id] = file;
        open.add(id);
        if ((test['groupIDs'] as List<dynamic>).isEmpty) file.loadTest = id;
      case 'error':
        final id = event['testID'] as int;
        withError.add(id);
        final _FileState? file = suiteOf[id];
        if (file?.loadTest == id &&
            '${event['error']}'.contains(_closedBeforeLoaded)) {
          file!.closed = closed = true;
        }
      case 'testDone':
        final id = event['testID'] as int;
        open.remove(id);
        final _FileState? file = suiteOf[id];
        if (file == null) continue;
        final failed = event['result'] != 'success';
        if (failed && !withError.contains(id)) {
          cutOff.add(id);
        } else if (file.loadTest == id) {
          failed ? file.failedToLoad = true : file.loaded = true;
        } else if (event['hidden'] != true) {
          file.finished++;
        }
      case 'done':
        ended = true;
    }
  }
  if (ended && !closed && cutOff.isEmpty && open.isEmpty) return null;

  final started = <String, _FileState>{
    for (final file in states.values) file.path: file,
  };
  final order = <String>[
    for (final path in started.keys)
      if (files.contains(path)) path,
    for (final path in files)
      if (!started.containsKey(path)) path,
  ];
  bool hadBrowser(String path) {
    final _FileState? file = started[path];
    return file != null && (file.loaded || (file.failedToLoad && !file.closed));
  }

  final int last = order.lastIndexWhere(hadBrowser);
  final _FileState? file = last < 0 ? null : started[order[last]];
  final List<String> after = order.sublist(last + 1);
  if (file != null && !file.isComplete) {
    if (file.declared == 0 && selecting && after.isNotEmpty) {
      return (
        running: null,
        doubtful: [file.path, after.first],
        notStarted: after,
        cutOff: cutOff,
      );
    }
    return (
      running: file.path,
      doubtful: const [],
      notStarted: after,
      cutOff: cutOff,
    );
  }
  return (
    running: after.firstOrNull,
    doubtful: const [],
    notStarted: after.skip(1).toList(),
    cutOff: cutOff,
  );
}

/// What a report says about one file.
class _FileState {
  _FileState(this.path);

  final String path;

  /// The test as which `package:test` reports the loading of the file.
  int? loadTest;
  bool loaded = false;
  bool failedToLoad = false;

  /// Whether the browser was gone when the file was to be loaded.
  bool closed = false;

  /// How many tests the file has, and how many of them have a result.
  int declared = 0;
  int finished = 0;

  bool get isComplete =>
      failedToLoad || (loaded && declared > 0 && finished >= declared);
}

/// The events of a [report] without those of the files [without], followed by
/// the events of each report of [more], whose ids are made different.
List<Map<String, dynamic>> joinReports(
  Iterable<Map<String, dynamic>> report, {
  Iterable<String> without = const [],
  List<Iterable<Map<String, dynamic>>> more = const [],
}) {
  final left = <int>{};
  final joined = <Map<String, dynamic>>[];
  var highest = 0;
  void add(Map<String, dynamic> event, int shift) {
    int? shifted(Object? id) {
      if (id is! int) return null;
      highest = math.max(highest, id + shift);
      return id + shift;
    }

    Map<String, dynamic> entry(Object? of) {
      final map = Map<String, dynamic>.of(of! as Map<String, dynamic>);
      for (final key in const ['id', 'suiteID', 'parentID']) {
        if (map.containsKey(key)) map[key] = shifted(map[key]);
      }
      if (map['groupIDs'] case final List<dynamic> ids) {
        map['groupIDs'] = [for (final id in ids) shifted(id)];
      }
      return map;
    }

    joined.add({
      ...event,
      for (final key in const ['suite', 'group', 'test'])
        if (event.containsKey(key)) key: entry(event[key]),
      if (event.containsKey('testID')) 'testID': shifted(event['testID']),
    });
  }

  for (final event in report) {
    if (event['suite'] case {'id': final int id, 'path': final Object? path}
        when without.contains('$path'.replaceAll(r'\', '/'))) {
      left.add(id);
      continue;
    }
    if (event['group'] case {'suiteID': final int suite}
        when left.contains(suite)) {
      continue;
    }
    if (event['test'] case {'id': final int id, 'suiteID': final int suite}
        when left.contains(suite)) {
      left.add(id);
      continue;
    }
    if (left.contains(event['testID'])) continue;
    add(event, 0);
  }
  for (final events in more) {
    final int shift = highest + 1;
    for (final event in events) {
      add(event, shift);
    }
  }
  return joined;
}

/// The error of a file that took the browser from the others.
const brokeBrowserError = 'broke the browser that the group shares';

/// The error of a file that had the browser when its group had to end.
const stoppedGroupError = 'did not finish: the group was stopped';

/// What the launcher prints when a group lost its browser.
///
/// [labels] gives the target of each file.
String lostBrowserMessage(LostBrowser lost, Map<String, String> labels) {
  final String? running = lost.running;
  final String what;
  if (running != null) {
    what =
        '${labels[running]} broke the browser that the group shares: it '
        'crashed, or its page was left, while this file was running. The file '
        'counts as failed. Run its own target to see what it does alone.';
  } else if (lost.doubtful.isNotEmpty) {
    what =
        'the group lost the browser it shares, and its report does not tell '
        'which file had it. The group fails. It can be:'
        '${_targets(lost.doubtful, labels)}';
  } else {
    what =
        'the group lost the browser it shares after every file had reported '
        'its tests. The group fails.';
  }
  if (lost.notStarted.isEmpty) return what;
  return '$what\nEach file after it runs in a browser of its own now:'
      '${_targets(lost.notStarted, labels)}';
}

/// What the launcher prints when Bazel ends a group of browser tests.
String stoppedGroupMessage(LostBrowser lost, Map<String, String> labels) {
  final List<String> running = [?lost.running, ...lost.doubtful];
  final List<String> waiting = [
    for (final path in lost.notStarted)
      if (!running.contains(path)) path,
  ];
  return 'the group was stopped before its end, as Bazel does when the time of '
      'a test is over.'
      '${running.isEmpty ? '' : '\nRunning then:${_targets(running, labels)}'}'
      '${waiting.isEmpty ? '' : '\nNot started:${_targets(waiting, labels)}'}';
}

/// The targets of the files [paths], each on a line of its own.
String _targets(List<String> paths, Map<String, String> labels) =>
    paths.map((path) => '\n  ${labels[path]}').join();
