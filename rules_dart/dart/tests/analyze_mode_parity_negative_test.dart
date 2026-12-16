import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

const String _depSource =
    'class Base {\n  void configure(bool a, bool b) {}\n}\n';

const String _consumerSource = '''
import 'package:parity_dep/dep.dart';

class Impl extends Base {
  @override
  void configure(bool a, bool b) {}
}

class Holder {
  void flag(bool enabled) {}
  void both(bool a, bool b) {}
  void withInt(int x, bool b) {}
}

int triggerViolation(dynamic value) {
  int num = value;
  return num;
}
''';

const String _options =
    'analyzer:\n  language:\n    strict-casts: true\n'
    'linter:\n  rules:\n    no_dynamic_casts: true\n'
    '    avoid_positional_boolean_parameters: true\n';

String _packageConfig(String depRoot) =>
    '''
{
  "configVersion": 2,
  "packages": [
    {
      "name": "parity_negative",
      "rootUri": "../",
      "packageUri": "lib/",
      "languageVersion": "3.7"
    },
    {
      "name": "parity_dep",
      "rootUri": "$depRoot",
      "packageUri": "lib/",
      "languageVersion": "3.7"
    }
  ]
}''';

/// Writes a project directory; the dependency's source is present only when
/// [withDepSource] (source mode). Summary mode supplies it as a `.sum` instead.
Directory _project(Directory root, String name, {required bool withDepSource}) {
  final dir = Directory(p.join(root.path, name))..createSync();
  Directory(p.join(dir.path, 'lib')).createSync(recursive: true);
  Directory(p.join(dir.path, '.dart_tool')).createSync();
  File(
    p.join(dir.path, 'pubspec.yaml'),
  ).writeAsStringSync('name: parity_negative\nenvironment:\n  sdk: ^3.7.0\n');
  File(p.join(dir.path, 'analysis_options.yaml')).writeAsStringSync(_options);
  File(p.join(dir.path, 'lib', 'negative.dart'))
      .writeAsStringSync(_consumerSource);
  File(p.join(dir.path, '.dart_tool', 'package_config.json'))
      .writeAsStringSync(_packageConfig('../../${name}_dep/'));
  if (withDepSource) {
    final String depLib = p.join(root.path, '${name}_dep', 'lib');
    Directory(depLib).createSync(recursive: true);
    File(p.join(depLib, 'dep.dart')).writeAsStringSync(_depSource);
  }
  return dir;
}

/// The sorted diagnostic lines (rule and message, without paths) of [result].
List<String> _diagnostics(ProcessResult result) {
  final lines = <String>[
    for (final String line in '${result.stdout}'.split('\n'))
      if (line.contains('no_dynamic_casts') ||
          line.contains('avoid_positional_boolean_parameters'))
        line.trim().split(' - ').where((s) => !s.contains(':')).join(' - '),
  ]..sort();
  return lines;
}

/// The library of a split package that another target lists.
const String _siblingSource = '''
part 'a_part.dart';

@Deprecated('use two')
int one() => 1;

sealed class Shape {}

class Circle extends Shape {}

class Square extends Shape {}
''';

const String _siblingPart = '''
part of 'a.dart';

final class Sides {
  int get count => 4;
}
''';

/// The analyzed target's library of the same package. `unused` is a finding of
/// this file alone; the others need the declarations of `a.dart`.
const String _splitSource = '''
import 'package:split_kit/a.dart';

int two(Shape shape) {
  final int unused = 1;
  final String wrong = Sides().count;
  final int area = switch (shape) {
    Circle() => one(),
  };
  return wrong.length + area;
}

class Six extends Sides {}
''';

const String _splitOptions =
    'linter:\n  rules:\n    prefer_relative_imports: true\n'
    '    deprecated_member_use_from_same_package: true\n';

/// The codes of what `_splitSource` gets, whichever way `a.dart` reaches the
/// analyzer.
const List<String> _splitCodes = [
  'deprecated_member_use_from_same_package',
  'invalid_assignment',
  'invalid_use_of_type_outside_library',
  'non_exhaustive_switch_expression',
  'prefer_relative_imports',
  'unused_local_variable',
];

/// A sibling's declarations the analyzer reports on by their name's offset,
/// which a summary does not hold (`summary_offsets.dart`).
const String _offsetsSibling = '''
base class Base {}

base mixin Mixin {}

class Box {
  final String? value = null;
}

class Declaring(final String? value);

extension type Wrapper(String? value) {}
''';

const String _offsetsSource = '''
import 'a.dart';

class Extends extends Base {}

class Implements implements Base {}

mixin On on Base {}

class With with Mixin {}

int box(Box b) => b.value == null ? 0 : b.value.length;

int declaring(Declaring d) => d.value == null ? 0 : d.value.length;

int wrapper(Wrapper w) => w.value == null ? 0 : w.value.length;
''';

/// What `_offsetsSource` gets, by line.
const List<String> _offsetsFindings = [
  '3 subtype_of_base_or_final_is_not_base_final_or_sealed',
  '5 invalid_use_of_type_outside_library',
  '5 subtype_of_base_or_final_is_not_base_final_or_sealed',
  '7 subtype_of_base_or_final_is_not_base_final_or_sealed',
  '9 subtype_of_base_or_final_is_not_base_final_or_sealed',
  '11 unchecked_use_of_nullable_value',
  '13 unchecked_use_of_nullable_value',
  '15 unchecked_use_of_nullable_value',
];

/// Writes a project of the package `split_kit` holding [sources] under `lib/`.
Directory _splitProject(
  Directory root,
  String name,
  Map<String, String> sources,
) {
  final dir = Directory(p.join(root.path, name));
  for (final MapEntry<String, String> file in {
    'pubspec.yaml': 'name: split_kit\nenvironment:\n  sdk: ^3.14.0\n',
    'analysis_options.yaml': _splitOptions,
    '.dart_tool/package_config.json':
        '{"configVersion": 2, "packages": [{"name": "split_kit", '
        '"rootUri": "../", "packageUri": "lib/", "languageVersion": "3.14"}]}',
    for (final MapEntry(:key, :value) in sources.entries) 'lib/$key': value,
  }.entries) {
    File(p.join(dir.path, file.key))
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(file.value);
  }
  return dir;
}

/// The diagnostics of `lib/b.dart` in [result], each with its position.
List<String> _splitFindings(ProcessResult result) => [
  for (final String line in '${result.stdout}'.split('\n'))
    if (line.contains('b.dart:')) line.trim(),
]..sort();

/// Runs `analyzer_summary` as the build does, over projects in a directory.
final class _Tool {
  _Tool(List<String> args) {
    final runfiles = Runfiles.create();
    tool = runfiles.rlocation(args[0]);
    sdkSummary = runfiles.rlocation(args[1]);
    sdkRoot = p.dirname(p.dirname(runfiles.rlocation(args[2])));
  }

  late final String tool;
  late final String sdkSummary;
  late final String sdkRoot;

  ProcessResult _run(List<String> args) => Process.runSync(
    // `analyzer_summary` is an AOT snapshot: `dart` refuses to run it.
    p.join(
      sdkRoot,
      'bin',
      Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
    ),
    [tool, ...args],
  );

  /// Writes the summary of [sources], `package:` URI to path, to [out].
  void summarize(Directory project, Map<String, String> sources, String out) {
    final ProcessResult built = _run([
      'summarize',
      '--sdk',
      sdkRoot,
      '--sdk-summary',
      sdkSummary,
      '--packages',
      p.join(project.path, '.dart_tool', 'package_config.json'),
      for (final MapEntry(:key, :value) in sources.entries) ...[
        '--source',
        value,
        '--uri',
        key,
      ],
      '--out',
      out,
    ]);
    expect(built.exitCode, 0, reason: '${built.stdout}${built.stderr}');
  }

  ProcessResult analyze(
    Directory project,
    String source,
    List<String> summaries,
  ) => _run([
    'analyze',
    '--sdk',
    sdkRoot,
    '--project',
    project.path,
    '--sdk-summary',
    sdkSummary,
    for (final String s in summaries) ...['--summary', s],
    '--source',
    source,
    '--stamp',
    p.join(project.path, 'out.stamp'),
  ]);
}

void main(List<String> args) {
  late _Tool tool;
  late Directory tmp;
  setUp(() {
    tool = _Tool(args);
    tmp = Directory.systemTemp.createTempSync('lint_parity_');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('violations are reported identically from dependency summaries and from staged dependency sources', () {
    final Directory sourceProject = _project(
      tmp,
      'source',
      withDepSource: true,
    );
    final Directory summaryProject = _project(
      tmp,
      'summary',
      withDepSource: false,
    );

    // Summary mode: the dependency arrives only as a `.sum` bundle.
    final String depSum = p.join(tmp.path, 'dep.sum');
    tool.summarize(sourceProject, {
      'package:parity_dep/dep.dart': p.join(
        tmp.path,
        'source_dep',
        'lib',
        'dep.dart',
      ),
    }, depSum);

    final ProcessResult source = tool.analyze(
      sourceProject,
      'lib/negative.dart',
      const [],
    );
    final ProcessResult summary = tool.analyze(
      summaryProject,
      'lib/negative.dart',
      [depSum],
    );

    for (final (String mode, ProcessResult r) in [
      ('source', source),
      ('summary', summary),
    ]) {
      expect(r.exitCode, isNot(0), reason: '$mode mode must fail');
      expect(r.stdout, contains('no_dynamic_casts'), reason: mode);
      expect(
        r.stdout,
        contains('avoid_positional_boolean_parameters'),
        reason: mode,
      );
    }
    expect(_diagnostics(source), isNotEmpty);
    expect(_diagnostics(summary), _diagnostics(source));
  });

  /// Analyzes `lib/b.dart`, [source], with the libraries of [sibling] staged
  /// and with their summary, and returns its findings, which must be the same.
  List<String> bothModes(Map<String, String> sibling, String source) {
    final own = {'b.dart': source};
    final Directory sourceProject = _splitProject(tmp, 'source', {
      ...sibling,
      ...own,
    });
    final Directory summaryProject = _splitProject(tmp, 'summary', own);
    final String siblingSum = p.join(tmp.path, 'a.sum');
    tool.summarize(sourceProject, {
      for (final String name in sibling.keys)
        'package:split_kit/$name': p.join(sourceProject.path, 'lib', name),
    }, siblingSum);

    final ProcessResult staged = tool.analyze(
      sourceProject,
      'lib/b.dart',
      const [],
    );
    final ProcessResult summarized = tool.analyze(
      summaryProject,
      'lib/b.dart',
      [siblingSum],
    );
    expect(staged.exitCode, isNot(0));
    expect(summarized.exitCode, isNot(0));
    expect(summarized.stderr, staged.stderr);
    final List<String> findings = _splitFindings(staged);
    expect(_splitFindings(summarized), findings);
    return findings;
  }

  test("a split package gets the same findings from a sibling target's summary and from its sources", () {
    final List<String> findings = bothModes(const {
      'a.dart': _siblingSource,
      'a_part.dart': _siblingPart,
    }, _splitSource);
    expect(
      [for (final String line in findings) line.split(' - ').last]..sort(),
      _splitCodes,
    );
  });

  test("a split package gets the same findings that need the offset of a sibling's declaration", () {
    final List<String> findings = bothModes(const {
      'a.dart': _offsetsSibling,
    }, _offsetsSource);
    final lineAndCode = RegExp(r'b\.dart:(\d+):.* - (\w+)$');
    expect([
      for (final String finding in findings)
        if (lineAndCode.firstMatch(finding) case final RegExpMatch m)
          '${m[1]} ${m[2]}',
    ], unorderedEquals(_offsetsFindings));
  });

  test(
    'a part listed apart from its library fails and says where it belongs',
    () {
      final Directory siblingProject = _splitProject(tmp, 'source', const {
        'a.dart': _siblingSource,
      });
      final String siblingSum = p.join(tmp.path, 'a.sum');
      tool.summarize(siblingProject, {
        'package:split_kit/a.dart': p.join(
          siblingProject.path,
          'lib',
          'a.dart',
        ),
      }, siblingSum);

      final Directory partProject = _splitProject(tmp, 'part', const {
        'a_part.dart': _siblingPart,
      });
      final ProcessResult result = tool.analyze(
        partProject,
        'lib/a_part.dart',
        [siblingSum],
      );
      expect(result.exitCode, isNot(0));
      expect(
        '${result.stdout}${result.stderr}',
        contains(
          'package:split_kit/a_part.dart belongs to a library read from a '
          "dependency's summary: list a `part` in the target that lists its "
          'library.',
        ),
      );
    },
  );
}
