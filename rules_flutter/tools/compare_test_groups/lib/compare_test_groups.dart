/// Compares the files of `flutter_test_group`s with their runs alone.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// The text printed for `--help` and argument errors.
const String compareTestGroupsUsage = '''
Usage: bazel run @rules_flutter//tools/compare_test_groups -- <events.json> [--known=<known.yaml>]

<events.json> is the --build_event_json_file of one `bazel test --keep_going` that ran the groups
and every flutter_test target in them. Fails when a test has another result in a group than alone,
unless known.yaml names it:

  passes_only_in_group:
    test/a_test.dart:
      why: why it is accepted
      tests:
        - name of the test
  differs_in_group:
    test/b_test.dart:
      why: why it is accepted
      tests:
        - name of the test

The second test of one name in a file is "name #2", as in the output.
''';

/// What one test did, the worst last.
enum TestStatus {
  /// It ran and passed.
  passed,

  /// It was skipped.
  skipped,

  /// It ran and failed.
  failed,
}

/// The status of each test of each file, by the file's path.
typedef FileResults = Map<String, Map<String, TestStatus>>;

/// How a test's result in a group is not the one of its run alone.
enum DifferenceKind {
  /// Passes in the group and not alone: the group hides a failure.
  passesOnlyInGroup('passes_only_in_group'),

  /// Any other difference, such as a file that only fails in the group.
  differsInGroup('differs_in_group');

  const DifferenceKind(this.key);

  /// The key of the known.yaml section that accepts it.
  final String key;
}

/// One test with another result in a group than alone; a null status means no result.
typedef Difference = ({
  DifferenceKind kind,
  String group,
  String file,
  String test,
  TestStatus? alone,
  TestStatus? grouped,
});

/// The accepted tests of known.yaml, by section and file.
typedef KnownDifferences = Map<DifferenceKind, Map<String, Set<String>>>;

/// The results of one `bazel test`.
typedef TestRun = ({FileResults alone, Map<String, FileResults> groups});

/// Something the user has to change before the comparison can run.
class CompareException implements Exception {
  /// Creates an exception with the [message] to print.
  const CompareException(this.message);

  /// The text for the user.
  final String message;

  @override
  String toString() => message;
}

/// Runs the tool and returns its exit code. Relative paths are in [folder].
int runCompareTestGroups(
  List<String> arguments, {
  required String folder,
  required StringSink out,
}) {
  try {
    final ArgResults options = _argParser().parse(arguments);
    if (options.flag('help')) {
      out.write(compareTestGroupsUsage);
      return 0;
    }
    if (options.rest.length != 1) {
      throw const FormatException('expected one build event file');
    }
    final String? knownPath = options.option('known');
    final KnownDifferences known = knownPath == null
        ? const {}
        : parseKnownDifferences(_read(p.join(folder, knownPath)));
    final TestRun run = readTestRun(
      _read(p.join(folder, options.rest.single)),
    );
    final List<String> problems = findProblems(run, known);
    problems.forEach(out.writeln);
    out.writeln(_summary(run, problems.length));
    return problems.isEmpty ? 0 : 1;
  } on FormatException catch (error) {
    out
      ..writeln('compare_test_groups: ${error.message}')
      ..write(compareTestGroupsUsage);
    return 2;
  } on CompareException catch (error) {
    out.writeln('compare_test_groups: $error');
    return 2;
  }
}

ArgParser _argParser() => ArgParser()
  ..addOption('known')
  ..addFlag('help', abbr: 'h', negatable: false);

String _read(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException catch (error) {
    throw CompareException('cannot read $path: ${error.message}');
  }
}

String _summary(TestRun run, int problems) {
  final int files = run.groups.values.fold(0, (sum, g) => sum + g.length);
  final verdict = problems == 0
      ? 'as alone or as known'
      : '$problems problem(s)';
  return 'compare_test_groups: $files file runs in ${run.groups.length} '
      'group(s): $verdict';
}

/// Reads known.yaml.
KnownDifferences parseKnownDifferences(String source) {
  final Object? sections = loadYaml(source);
  if (sections == null) return const {};
  if (sections is! YamlMap) throw const CompareException('known: not a map');
  final known = <DifferenceKind, Map<String, Set<String>>>{};
  for (final MapEntry<Object?, Object?>(:key, :value) in sections.entries) {
    final DifferenceKind? kind = DifferenceKind.values
        .where((kind) => kind.key == key)
        .firstOrNull;
    if (kind == null || value is! YamlMap?) {
      throw CompareException('known: `$key` is not a section');
    }
    known[kind] = {
      for (final MapEntry<Object?, Object?>(key: file, value: entry)
          in value?.entries ?? const <MapEntry<Object?, Object?>>[])
        '$file': _knownTests('$file', entry),
    };
  }
  return known;
}

Set<String> _knownTests(String file, Object? entry) {
  if (entry case {'why': String(), 'tests': final List<Object?> tests}
      when tests.isNotEmpty) {
    return {for (final test in tests) '$test'};
  }
  throw CompareException(
    'known: $file needs `why` with the reason and `tests` with their names',
  );
}

/// Reads the results that the build events [source] point to.
TestRun readTestRun(String source) {
  final kinds = <String, String>{};
  final FileResults alone = {};
  final groups = <String, FileResults>{};
  final seen = <String>{};
  for (final String line in const LineSplitter().convert(source)) {
    if (line.trim().isEmpty) continue;
    final event = jsonDecode(line) as Map<String, Object?>;
    final id = event['id'] as Map<String, Object?>?;
    if (id?['targetConfigured'] case {'label': final String label}) {
      if (event['configured'] case {'targetKind': final String kind}) {
        kinds[label] = kind;
      }
    }
    if (id?['testResult'] case {'label': final String label}) {
      final isGroup = kinds[label] == 'flutter_group_test rule';
      if (!isGroup && kinds[label] != 'flutter_test rule') continue;
      final FileResults results = _resultsOf(label, event['testResult']);
      seen.add(label);
      _addResults(isGroup ? groups[label] ??= {} : alone, results);
    }
  }
  final List<String> silent = [
    for (final MapEntry(key: label, value: kind) in kinds.entries)
      if (kind == 'flutter_group_test rule' || kind == 'flutter_test rule')
        if (!seen.contains(label)) label,
  ];
  if (silent.isNotEmpty) {
    throw CompareException('no test result of ${silent.join(', ')}');
  }
  if (groups.isEmpty) throw const CompareException('no flutter_test_group ran');
  return (alone: alone, groups: groups);
}

FileResults _resultsOf(String label, Object? testResult) {
  if (testResult case {'testActionOutput': final List<Object?> outputs}) {
    for (final output in outputs) {
      if (output
          case {
            'name': final String name,
            'uri': final String uri,
          }
          when p.posix.basename(name) == 'test.xml') {
        final Uri xml = Uri.parse(uri);
        if (!xml.isScheme('file')) {
          throw CompareException(
            '$label: $uri is not on this machine; '
            'add --remote_download_outputs=all to `bazel test`',
          );
        }
        return parseTestXml(_read(xml.toFilePath()));
      }
    }
  }
  throw CompareException('$label: the result has no test.xml');
}

void _addResults(FileResults target, FileResults more) {
  more.forEach((file, tests) {
    final Map<String, TestStatus> into = target[file] ??= {};
    // Of several runs of one test the worst counts.
    tests.forEach((test, status) {
      final TestStatus? before = into[test];
      if (before == null || status.index > before.index) into[test] = status;
    });
  });
}

/// Names can repeat in a file: each test keeps a result of its own.
void _addStatus(Map<String, TestStatus> tests, String test, TestStatus status) {
  var name = test;
  for (var number = 2; tests.containsKey(name); number++) {
    name = '$test #$number';
  }
  tests[name] = status;
}

final _xmlTag = RegExp('<(/?)([a-z-]+)([^>]*?)(/?)>');

/// Reads a test.xml of the Flutter test runner, which escapes `<` and `>` in every text.
FileResults parseTestXml(String xml) {
  final FileResults results = {};
  String? file;
  String? test;
  TestStatus status = TestStatus.passed;
  for (final RegExpMatch tag in _xmlTag.allMatches(xml)) {
    final bool isEnd = tag[1]!.isNotEmpty;
    final bool isWhole = tag[4]!.isNotEmpty;
    switch (tag[2]) {
      case 'testsuite' when !isEnd:
        results[file = _attribute(tag[3]!, 'name')] ??= {};
      case 'testcase':
        if (!isEnd) {
          test = _attribute(tag[3]!, 'name');
          status = TestStatus.passed;
        }
        if (isEnd || isWhole) _addStatus(results[file]!, test!, status);
      case 'failure' || 'error' when !isEnd:
        status = TestStatus.failed;
      case 'skipped' when !isEnd:
        status = TestStatus.skipped;
    }
  }
  return results;
}

String _attribute(String attributes, String name) {
  final String? value = RegExp('\\b$name="([^"]*)"').firstMatch(attributes)?[1];
  if (value == null) throw CompareException('test.xml: no `$name`');
  return value
      .replaceAll('&quot;', '"')
      .replaceAll('&gt;', '>')
      .replaceAll('&lt;', '<')
      .replaceAll('&amp;', '&');
}

/// Every test of a group in [run] with another result than alone.
List<Difference> findDifferences(TestRun run) => [
  for (final MapEntry(key: group, value: files) in run.groups.entries)
    for (final MapEntry(key: file, value: grouped) in files.entries)
      if (run.alone[file] case final alone?)
        for (final test in {...alone.keys, ...grouped.keys})
          if (_kindOf(test, alone, grouped) case final kind?)
            (
              kind: kind,
              group: group,
              file: file,
              test: test,
              alone: alone[test],
              grouped: grouped[test],
            ),
];

DifferenceKind? _kindOf(
  String test,
  Map<String, TestStatus> aloneTests,
  Map<String, TestStatus> groupedTests,
) {
  final TestStatus? alone = aloneTests[test];
  final TestStatus? grouped = groupedTests[test];
  if (alone == grouped) return null;
  if (_isGreen(grouped) && !_isGreen(alone)) {
    return DifferenceKind.passesOnlyInGroup;
  }
  // A file that fails as a whole has no result of its tests, or one of another name.
  if (grouped == null && !_isGreen(alone)) {
    return _isGreenFile(groupedTests) ? DifferenceKind.passesOnlyInGroup : null;
  }
  if (alone == null && !_isGreenFile(aloneTests)) return null;
  return DifferenceKind.differsInGroup;
}

bool _isGreen(TestStatus? status) =>
    status == TestStatus.passed || status == TestStatus.skipped;

bool _isGreenFile(Map<String, TestStatus> tests) =>
    tests.isNotEmpty && tests.values.every(_isGreen);

/// The lines to print: differences that [known] does not name, and names in [known] without one.
List<String> findProblems(TestRun run, KnownDifferences known) {
  final List<Difference> differences = findDifferences(run);
  final FileResults alone = run.alone;
  return [
    for (final MapEntry(key: group, value: files) in run.groups.entries)
      for (final file in files.keys)
        if (!alone.containsKey(file)) '$file: ran in $group and not alone',
    for (final d in differences)
      if (!(known[d.kind]?[d.file]?.contains(d.test) ?? false)) _describe(d),
    for (final MapEntry(key: kind, value: files) in known.entries)
      for (final MapEntry(key: file, value: tests) in files.entries)
        for (final test in tests)
          if (!differences.any(
            (d) => d.kind == kind && d.file == file && d.test == test,
          ))
            _describeOld(kind, file, test),
  ];
}

String _describeOld(DifferenceKind kind, String file, String test) =>
    'known: $file "$test" is no longer in `${kind.key}`; take it off the list';

String _describe(Difference d) =>
    '${d.kind.key}: ${d.file} "${d.test}": ${_name(d.alone)} alone, '
    '${_name(d.grouped)} in ${d.group}';

String _name(TestStatus? status) => status?.name ?? 'no result';
