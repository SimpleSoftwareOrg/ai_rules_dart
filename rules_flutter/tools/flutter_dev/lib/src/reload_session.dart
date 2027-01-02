/// The same debug session with the stock compile server and with the rules' reload compiler.
///
/// A copy of `e2e/stock_dev_loop` gets a panel of its own. Each session starts it from the same
/// sources and makes the same edits, and after each one reads what the app shows, as the widget
/// inspector tells it, and what the debugger evaluates. The two must be alike step by step.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/agent_e2e.dart';
import 'package:flutter_dev/src/reload_compiler.dart';
import 'package:flutter_dev/src/reload_compiler_versions.dart';
import 'package:path/path.dart' as p;

const String _panel = 'lib/panel.dart';
const String _other = 'lib/other.dart';
const String _extra = 'lib/extra.dart';
const String _shapes = 'packages/counter_lib/lib/shapes.dart';

/// What the panel adds to the project, by path.
const Map<String, String> panelSources = <String, String>{
  _shapes: r'''
/// Edited in every session: what it says, its classes and their members.
library;

const int answer = 1;

enum Mood { calm, loud }

Mood mood = Mood.calm;

mixin Extra {
  String extra() => 'extra';
}

class Base {
  const Base();
  String kind() => 'base';
}

class Shape extends Base {
  const Shape(this.name);
  final String name;
  String label() => 'shape $name';
}

String describe(Shape shape) => shape.label();
''',
  _other: r'''
/// No edit but those that say so: it uses what the others change.
library;

import 'package:counter_lib/shapes.dart';

const int doubled = answer * 2;

class Square extends Shape {
  const Square() : super('square');
  @override
  String label() => 'square of ${super.label()}';
}

String otherText() => '${describe(const Square())} ${const Square().kind()} $doubled';
''',
  _panel: r'''
import 'package:counter_lib/shapes.dart';
import 'package:flutter/material.dart';

import 'other.dart';

int builds = 0;

List<String> lines() => <String>[
  'panel 0',
  otherText(),
  'mood ${mood.name}',
];

class Panel extends StatefulWidget {
  const Panel({super.key});

  @override
  State<Panel> createState() => _PanelState();
}

class _PanelState extends State<Panel> {
  final String _first = lines().join(' ');

  @override
  Widget build(BuildContext context) {
    builds++;
    return Column(
      key: const ValueKey<String>('panel'),
      children: <Widget>[
        for (final String line in lines())
          Text(line, style: const TextStyle(fontSize: 8)),
        Text('first $_first', style: const TextStyle(fontSize: 8)),
      ],
    );
  }
}
''',
};

/// The main library of the project, with the panel where it shows the temporary folder, which is
/// another one in each session.
String mainWithPanel(String source) => _replaced(
  _replaced(source, r"Text('temp: $_tempDir'),", 'const Panel(),'),
  "import 'marks.dart';",
  "import 'marks.dart';\nimport 'panel.dart';",
);

/// [sources] after the edits of [step].
Map<String, String> edited(Map<String, String> sources, Step step) {
  final result = <String, String>{...sources};
  for (final (:String file, :String from, :String to) in step.edits) {
    result[file] = from.isEmpty ? to : _replaced(result[file]!, from, to);
  }
  return result;
}

String _replaced(String text, String from, String to) {
  if (from.allMatches(text).length != 1) {
    throw StateError('an edit of the session finds its text not once: $from');
  }
  return text.replaceFirst(from, to);
}

/// One text in a file that becomes another.
typedef Edit = ({String file, String from, String to});

/// Edits, and a hot reload (or a hot restart) after them.
class Step {
  /// A step called [name].
  const Step(
    this.name,
    this.edits, {
    this.shows = '',
    this.works = true,
    this.restart = false,
  });

  /// What the report calls it.
  final String name;

  /// What changes; an edit from an empty text writes a new file.
  final List<Edit> edits;

  /// What the app shows after it.
  final String shows;

  /// Whether the reload goes through.
  final bool works;

  /// Whether it is a hot restart.
  final bool restart;
}

/// The steps of a session, in order.
final List<Step> reloadSteps = <Step>[
  const Step('a body', <Edit>[
    (file: _shapes, from: r"'shape $name'", to: r"'SHAPE $name'"),
  ], shows: 'square of SHAPE square base 2'),
  const Step('a new method', <Edit>[
    (
      file: _shapes,
      from: '  final String name;\n',
      to: '  final String name;\n  int size() => name.length;\n',
    ),
    (
      file: _panel,
      from: "  'panel 0',\n",
      to: "  'panel 0',\n  'size \${const Shape('four').size()}',\n",
    ),
  ], shows: 'size 4'),
  const Step('a new optional parameter, callers as they are', <Edit>[
    (
      file: _shapes,
      from: 'describe(Shape shape) => shape.label()',
      to: r"describe(Shape shape, {String end = '!'}) => '${shape.label()}$end'",
    ),
  ], shows: 'SHAPE square! base'),
  const Step('another default value', <Edit>[
    (file: _shapes, from: "end = '!'", to: "end = '?'"),
  ], shows: 'SHAPE square? base'),
  const Step('a constant that another library computes with', <Edit>[
    (file: _shapes, from: 'answer = 1', to: 'answer = 21'),
  ], shows: 'base 42'),
  const Step('a changed signature without its caller', <Edit>[
    (
      file: _shapes,
      from: 'describe(Shape shape,',
      to: 'describe(String start, Shape shape,',
    ),
    (file: _shapes, from: r"'${shape.label()}", to: r"'$start${shape.label()}"),
  ], works: false),
  const Step('its caller too', <Edit>[
    (
      file: _other,
      from: 'describe(const Square())',
      to: "describe('> ', const Square())",
    ),
  ], shows: '> square of'),
  const Step('a class header', <Edit>[
    (
      file: _shapes,
      from: 'class Shape extends Base {',
      to: 'class Shape extends Base with Extra {',
    ),
    (
      file: _panel,
      from: "  'panel 0',\n",
      to: "  'panel 0',\n  const Shape('x').extra(),\n",
    ),
  ], shows: 'extra'),
  const Step('a mixin and a base class', <Edit>[
    (file: _shapes, from: "=> 'extra'", to: "=> 'mixed in'"),
    (file: _shapes, from: "=> 'base'", to: "=> 'ground'"),
  ], shows: 'mixed in'),
  const Step('an error', <Edit>[
    (file: _panel, from: "'panel 0'", to: "'panel 1' +"),
  ], works: false),
  const Step('the error stays', <Edit>[], works: false),
  const Step('its fix', <Edit>[
    (file: _panel, from: "'panel 1' +", to: "'panel 1'"),
  ], shows: 'panel 1'),
  const Step('errors in two libraries', <Edit>[
    (file: _shapes, from: 'answer = 21', to: "answer = 'many'"),
    (file: _other, from: 'otherText() =>', to: 'otherText() => 1 +'),
  ], works: false),
  const Step('one of them cured', <Edit>[
    (file: _other, from: 'otherText() => 1 +', to: 'otherText() =>'),
  ], works: false),
  const Step('both cured', <Edit>[
    (file: _shapes, from: "answer = 'many'", to: 'answer = 30'),
  ], shows: 'ground 60'),
  const Step('a new library', <Edit>[
    (
      file: _extra,
      from: '',
      to:
          "import 'package:counter_lib/shapes.dart';\n\n"
          'extension Loud on Shape {\n'
          '  String loud() => label().toUpperCase();\n'
          '}\n',
    ),
    (
      file: _panel,
      from: "import 'other.dart';\n",
      to: "import 'extra.dart';\nimport 'other.dart';\n",
    ),
    (
      file: _panel,
      from: "const Shape('x').extra()",
      to: "const Shape('x').loud()",
    ),
  ], shows: 'SHAPE X'),
  const Step('an enum that becomes a class, which the VM rejects', <Edit>[
    (
      file: _shapes,
      from: 'enum Mood { calm, loud }',
      to:
          "class Mood {\n  const Mood(this.name);\n  static const Mood calm = Mood('class');\n"
          '  final String name;\n}',
    ),
  ], works: false),
  const Step('the enum again, and a body', <Edit>[
    (
      file: _shapes,
      from:
          "class Mood {\n  const Mood(this.name);\n  static const Mood calm = Mood('class');\n"
          '  final String name;\n}',
      to: 'enum Mood { calm, loud }',
    ),
    (file: _panel, from: "'panel 1'", to: "'panel 2'"),
  ], shows: 'panel 2'),
  const Step('a new value of the enum', <Edit>[
    (file: _shapes, from: '{ calm, loud }', to: '{ calm, loud, late }'),
    (
      file: _panel,
      from: r"'mood ${mood.name}'",
      to: r"'moods ${Mood.values.length} ${Mood.late.name}'",
    ),
  ], shows: 'moods 3 late'),
  const Step('a hot restart', <Edit>[], shows: 'panel 2', restart: true),
  const Step('a body after it', <Edit>[
    (file: _shapes, from: r"'SHAPE $name'", to: r"'Form $name'"),
  ], shows: 'square of Form square'),
  const Step(
    'a hot restart with an edit',
    <Edit>[
      (file: _panel, from: "'panel 2'", to: "'panel 3'"),
    ],
    shows: 'first panel 3',
    restart: true,
  ),
  for (var i = 0; i < 30; i++) ..._rounds(i),
  const Step('the last hot restart', <Edit>[], shows: 'panel', restart: true),
];

/// Three kinds of edits, one after the other: a body in the package, one in the app, and a member
/// that comes, is used by another library and goes.
List<Step> _rounds(int i) => <Step>[
  switch (i % 3) {
    0 => Step('round $i: a body of the package', <Edit>[
      (
        file: _shapes,
        from: i == 0 ? r"'Form $name'" : "'form ${i - 3} \$name'",
        to: "'form $i \$name'",
      ),
    ], shows: 'form $i square'),
    1 => Step('round $i: a body of the app', <Edit>[
      (
        file: _panel,
        from: i == 1 ? "'panel 3'" : "'app ${i - 3}'",
        to: "'app $i'",
      ),
    ], shows: 'app $i'),
    _ => Step('round $i: a member that comes, one that goes', <Edit>[
      (
        file: _shapes,
        from: i == 2
            ? '  int size() => name.length;\n'
            : '  int size${i - 3}() => name.length + ${i - 3};\n',
        to: '  int size$i() => name.length + $i;\n',
      ),
      (
        file: _panel,
        from: i == 2 ? '.size()' : '.size${i - 3}()',
        to: '.size$i()',
      ),
    ], shows: 'size ${4 + i}'),
  },
];

/// What the debugger evaluates after each step: library, expression. The first library is one that
/// most steps do not compile again, the second one that they do.
const List<(String, String)> _expressions = <(String, String)>[
  (_other, 'otherText()'),
  (_other, "const Square().label() + Shape('new').label()"),
  (_panel, "lines().join(' | ')"),
  (_shapes, r"'$answer ${mood.name} ${Mood.values.length}'"),
];

/// What one step gave.
typedef StepResult = ({
  bool worked,
  String message,
  List<String> tree,
  List<String> values,
});

/// The [tree] of `ext.flutter.inspector.getRootWidgetTree` as lines: the widget, the text it
/// previews and where the source creates it, without the numbers of one run.
///
/// Bazel's kernel, from which a session starts, calls a file of the project `org-dartlang-app:///`,
/// and a compile server by its path. A library keeps the first name until it is compiled again, which
/// the two do at different edits; it is the same file.
List<String> treeLines(Object? tree, String workDir) {
  final lines = <String>[];
  void visit(Object? node, String indent) {
    if (node is! Map<String, Object?>) return;
    final place = node['creationLocation'] as Map<String, Object?>?;
    final String file = '${place?['file'] ?? ''}'.replaceFirst(
      RegExp(
        '^(.*${RegExp.escape(p.basename(workDir))}/|org-dartlang-app:///)',
      ),
      '',
    );
    final at = place == null
        ? ''
        : ' ($file:${place['line']}:${place['column']})';
    final preview = node['textPreview'] == null
        ? ''
        : ' "${node['textPreview']}"';
    lines.add(
      '$indent${node['description']}$preview$at'.replaceAll(
        RegExp('#[0-9a-f]{5}'),
        '#',
      ),
    );
    for (final Object? child
        in node['children'] as List<Object?>? ?? const <Object?>[]) {
      visit(child, '$indent ');
    }
  }

  visit(tree, '');
  return lines;
}

/// Where [stock] and [rules] differ after one step; empty when they are alike.
List<String> stepDifferences(StepResult stock, StepResult rules) => <String>[
  if (stock.worked != rules.worked)
    'the reload ${_outcome(stock)} with stock and ${_outcome(rules)} with rules',
  ..._differences('tree', stock.tree, rules.tree),
  ..._differences('value', stock.values, rules.values),
];

String _outcome(StepResult result) => result.worked ? 'worked' : 'failed';

List<String> _differences(String what, List<String> stock, List<String> rules) {
  for (var i = 0; i < stock.length || i < rules.length; i++) {
    final String? a = stock.elementAtOrNull(i);
    final String? b = rules.elementAtOrNull(i);
    if (a != b) return <String>['$what $i: stock: $a, rules: $b'];
  }
  return const <String>[];
}

/// Runs the session of [options] with both compile servers; the exit code is 0 when they are alike
/// and each step did what it says.
///
/// Without a compiler for the Dart version there is nothing to compare: an error, unless
/// [mayHaveNone].
Future<int> runReloadSession(
  AgentE2eOptions options, {
  required bool mayHaveNone,
  required Map<String, String> environment,
  required StringSink out,
  required StringSink err,
}) async {
  final String? dartVersion = switch (options.flutter) {
    final String flutter when flutter.contains('/') => stockDartVersion(
      p.dirname(p.dirname(File(flutter).resolveSymbolicLinksSync())),
    ),
    _ => null,
  };
  if (dartVersion != null && !reloadCompilerVersions.contains(dartVersion)) {
    err.writeln(
      'reload_session: the rules have no reload compiler for Dart $dartVersion: nothing to compare.',
    );
    return mayHaveNone ? 0 : 1;
  }
  final report = AgentE2eReport();
  final Directory copy = prepareTempWorkspace(
    options.cwd,
    flutterVersion: options.flutterVersion,
    environment: environment,
  );
  try {
    final sources = <String, String>{
      ...panelSources,
      'lib/main.dart': mainWithPanel(
        File(p.join(copy.path, 'lib', 'main.dart')).readAsStringSync(),
      ),
    };
    List<String> command = options.command;
    if (options.bootIosSimulator) {
      final String? udid = await bootIosSimulatorFor(
        options,
        report: report,
        workDir: copy.path,
        environment: environment,
        err: err,
      );
      if (udid == null) return 1;
      command = rewriteIosSimulatorDevice(command, udid);
    }
    final results = <String, List<StepResult>>{
      for (final compiler in const <String>['stock', 'rules'])
        compiler: await _session(
          compiler,
          command,
          options,
          copy.path,
          sources,
          report,
          environment,
          err,
        ),
    };
    final List<StepResult> stock = results['stock']!;
    final List<StepResult> rules = results['rules']!;
    for (var i = 0; i < stock.length && i < rules.length; i++) {
      final List<String> differences = stepDifferences(stock[i], rules[i]);
      report.check(
        'both',
        i == 0 ? 'the start' : reloadSteps[i - 1].name,
        differences.isEmpty,
        differences,
        err: err,
      );
    }
    out.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'passed': !report.failed,
        'failed': <Object?>[
          for (final Map<String, Object?> check in report.checks)
            if (check['ok'] != true) check,
        ],
        'reloads': <String, Object?>{
          for (var i = 1; i < stock.length && i < rules.length; i++)
            reloadSteps[i - 1].name: <String>[
              stock[i].message,
              rules[i].message,
            ],
        },
      }),
    );
  } finally {
    await cleanupTempWorkspace(
      copy,
      bazelExecutable: options.bazel,
      environment: environment,
    );
  }
  return report.failed ? 1 : 0;
}

Future<List<StepResult>> _session(
  String compiler,
  List<String> command,
  AgentE2eOptions options,
  String workDir,
  Map<String, String> sources,
  AgentE2eReport report,
  Map<String, String> environment,
  StringSink err,
) async {
  final extra = File(p.join(workDir, _extra));
  if (extra.existsSync()) extra.deleteSync();
  sources.forEach((String path, String text) => _write(workDir, path, text));
  // What the starter writes when the stock tool has started the compiler of the rules.
  List<File> marks() =>
      ReloadStarter.marks(p.join(workDir, '.dart_tool', 'flutter_dev'));
  for (final File left in marks()) {
    left.deleteSync();
  }

  final int run = command.indexOf('run');
  final AppSession app = await AppSession.start(
    <String>[
      ...command.sublist(0, run + 1),
      '--bazel-reload-compiler=$compiler',
      ...command.sublist(run + 1),
    ],
    workDir,
    environment: environment,
    rpcTimeout: options.rpcTimeout,
    err: err,
  );
  final results = <StepResult>[];
  var files = sources;
  void check(String name, bool ok, Object? detail) =>
      report.check(compiler, name, ok, detail, err: err);
  try {
    await app.started.timeout(options.startTimeout);
    await _frame(app, report, compiler, options.pollTimeout);
    await app.ext(
      'tap',
      const <String, String>{'tooltip': 'Increment'},
      report,
      compiler,
    );
    results.add(
      await _seen(app, report, compiler, workDir, (code: 0, message: '')),
    );
    final bool ours = marks().isNotEmpty;
    check(
      'compile server',
      ours == (compiler == 'rules'),
      'the compiler of the rules ${ours ? 'runs' : 'does not run'}',
    );
    for (final Step step in reloadSteps) {
      files = edited(files, step);
      for (final Edit edit in step.edits) {
        _write(workDir, edit.file, files[edit.file]!);
      }
      final ({int code, String message}) reply = await _reload(app, step);
      if (step.restart) {
        await _frame(app, report, compiler, options.pollTimeout);
      }
      final StepResult result = await _seen(
        app,
        report,
        compiler,
        workDir,
        reply,
      );
      results.add(result);
      check(
        step.name,
        result.worked == step.works &&
            result.tree.join('\n').contains(step.shows),
        <String, Object?>{
          'message': result.message,
          'expected': step.works ? step.shows : 'a failed reload',
          'tree': result.tree,
        },
      );
    }
  } on Object catch (e) {
    check('session', false, '$e');
  } finally {
    await app.stopAndVerify(report);
  }
  return results;
}

void _write(String workDir, String path, String text) =>
    File(p.join(workDir, path)).writeAsStringSync(text);

Future<({int code, String message})> _reload(AppSession app, Step step) async {
  try {
    final Object? reply = await app.request('app.restart', <String, Object?>{
      'appId': app.appId,
      'fullRestart': step.restart,
      'reason': 'manual',
    });
    if (reply is Map) {
      return (
        code: reply['code'] as int? ?? -1,
        message: '${reply['message'] ?? ''}'.trim(),
      );
    }
    return (code: -1, message: '$reply');
  } on RpcError catch (e) {
    return (code: -1, message: e.message);
  }
}

/// Waits for the first frame after a start: a hot restart answers before it.
Future<void> _frame(
  AppSession app,
  AgentE2eReport report,
  String compiler,
  Duration limit,
) async {
  final bool shown = await pollUntil(
    limit,
    () async =>
        (await app.ext(
          'renderState',
          const <String, String>{},
          report,
          compiler,
        ))['firstFrameBuilt'] ==
        true,
  );
  if (!shown) throw StateError('no first frame');
  await app.ext(
    'waitFor',
    const <String, String>{'key': 'panel'},
    report,
    compiler,
  );
}

Future<StepResult> _seen(
  AppSession app,
  AgentE2eReport report,
  String compiler,
  String workDir,
  ({int code, String message}) reply,
) async {
  await app.ext('settle', const <String, String>{}, report, compiler);
  final Map<String, Object?> tree = await app.ext(
    'ext.flutter.inspector.getRootWidgetTree',
    const <String, String>{
      'groupName': 'reload_session',
      'isSummaryTree': 'true',
      'withPreviews': 'true',
    },
    report,
    compiler,
  );
  return (
    worked: reply.code == 0,
    message: reply.message,
    tree: tree['rpcError'] == null
        ? treeLines(tree['result'] ?? tree, workDir)
        : <String>['${tree['rpcError']}'],
    values: await _evaluated(app.vmServiceUri!),
  );
}

/// The [_expressions] in the isolate that shows the panel, or what the debugger said instead.
Future<List<String>> _evaluated(String wsUri) async {
  final WebSocket socket = await WebSocket.connect(wsUri);
  final client = VmServiceClient(socket);
  List<Map<String, Object?>> maps(Object? list) =>
      (list as List<Object?>? ?? const <Object?>[])
          .cast<Map<String, Object?>>();
  try {
    for (final Map<String, Object?> isolate in maps(
      (await client.call('getVM'))['isolates'],
    )) {
      final Object? id = isolate['id'];
      final List<Map<String, Object?>> libraries = maps(
        (await client.call('getIsolate', <String, Object?>{
          'isolateId': id,
        }))['libraries'],
      );
      Object? library(String path) => libraries
          .where(
            (Map<String, Object?> l) =>
                '${l['uri']}'.endsWith('/${p.basename(path)}') &&
                '${l['uri']}'.startsWith('package:counter'),
          )
          .firstOrNull?['id'];
      if (library(_panel) == null) continue;
      final values = <String>[];
      for (final (String path, String expression) in _expressions) {
        try {
          final Map<String, Object?> value = await client.call(
            'evaluate',
            <String, Object?>{
              'isolateId': id,
              'targetId': library(path),
              'expression': expression,
            },
          );
          values.add('${value['valueAsString'] ?? value['message']}');
        } on Object catch (e) {
          values.add('$e');
        }
      }
      return values;
    }
    return const <String>['no isolate shows the panel'];
  } finally {
    await client.close();
    await socket.close();
  }
}
