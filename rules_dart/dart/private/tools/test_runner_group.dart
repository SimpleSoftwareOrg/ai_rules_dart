/// The parts of the `dart_test` launcher that only a `dart_test_group` uses:
/// reading the list of suites the rule writes, and telling which files of a
/// run have no result.
library;

import 'dart:convert';

/// One member of a group: its target, and its files as runfiles paths.
typedef GroupSuite = ({
  String label,
  String path,
  String main,
  String dill,
  String baseDill,
  String part,
  String partRef,
  String packageRoots,
});

/// What a `dart_test_group` runs.
typedef GroupSpec = ({int concurrency, List<GroupSuite> suites});

/// Reads the `<name>.suites.json` a `dart_test_group` writes.
GroupSpec parseGroupSpec(String text) {
  final spec = jsonDecode(text) as Map<String, dynamic>;
  return (
    concurrency: spec['concurrency'] as int,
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
          partRef: (suite['partRef'] as String?) ?? '',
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
