/// Updates the goldens of many `flutter_test` targets in one command.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:path/path.dart' as p;

/// The tag that keeps a target out of an update.
const String skipGoldenUpdateTag = 'no-golden-update';

/// The kinds of query tokens parsed from `bazel query --output=build`.
enum _TokenKind { identifier, string, punctuation }

/// Runs one command and returns its exit code and output.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
});

/// Options of one `update_goldens` run.
class UpdateGoldensOptions {
  /// Creates options.
  const UpdateGoldensOptions({
    required this.patterns,
    required this.all,
    required this.bazelArgs,
    required this.help,
  });

  /// Parses [arguments] as the command line after the executable.
  factory UpdateGoldensOptions.parse(List<String> arguments) {
    final ArgParser parser = _buildArgParser();
    final ArgResults results = parser.parse(arguments);
    return UpdateGoldensOptions(
      patterns: List<String>.of(results.rest),
      all: results['all'] as bool,
      bazelArgs: List<String>.of(results['bazel-arg'] as List<String>),
      help: results['help'] as bool,
    );
  }

  /// Positional target patterns; empty means `//...`.
  final List<String> patterns;

  /// Whether targets without a discovered golden are included.
  final bool all;

  /// Extra arguments passed to every Bazel command.
  final List<String> bazelArgs;

  /// Whether help was requested.
  final bool help;
}

/// The text printed for `--help` and argument errors.
const String updateGoldensUsage = '''
Usage: bazel run @rules_flutter//tools/update_goldens -- [options] [patterns...]

Updates the goldens of flutter_test and flutter_prebuilt_test targets under the
given patterns (default //...).

Options:
  --all                 Include tests without a .png in data or matchesGoldenFile
  --bazel-arg=<arg>     Pass <arg> to every Bazel command (repeatable)
  -h, --help            Show this help.
''';

ArgParser _buildArgParser() => ArgParser()
  ..addFlag(
    'all',
    negatable: false,
    help: 'Include tests whose goldens another helper writes.',
  )
  ..addMultiOption(
    'bazel-arg',
    splitCommas: false,
    help: 'An argument to pass to every Bazel command.',
  )
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

/// The target patterns, with no pattern meaning the whole workspace.
List<String> targetPatterns(List<String> patterns) =>
    patterns.isEmpty ? const <String>['//...'] : patterns;

/// Builds the Bazel query that finds Flutter test rules under [patterns].
String goldenQuery(List<String> patterns) {
  final List<String> scope = targetPatterns(patterns);
  return r'kind("^(flutter_test|flutter_prebuilt_test) rule$", '
      'set(${scope.join(' ')}))';
}

/// The metadata of one queried rule that selection needs.
class GoldenTarget {
  /// Creates a target.
  const GoldenTarget({
    required this.label,
    required this.tags,
    required this.data,
    required this.srcs,
    this.main,
  });

  /// The full target label, such as `//app:widget_test`.
  final String label;

  /// The Bazel tags on the target.
  final List<String> tags;

  /// The labels of the target's `data` attribute.
  final List<String> data;

  /// The labels of the target's `srcs` attribute.
  final List<String> srcs;

  /// The label of the target's `main` attribute, when it has one.
  final String? main;
}

/// The targets selected for an update and how many were left out.
class SelectionResult {
  /// Creates a selection result.
  const SelectionResult({
    required this.selected,
    required this.skippedByTag,
    required this.skippedWithoutGolden,
  });

  /// The targets to build and update, in query order.
  final List<GoldenTarget> selected;

  /// How many targets were removed because of [skipGoldenUpdateTag].
  final int skippedByTag;

  /// How many remaining targets had no discoverable golden.
  final int skippedWithoutGolden;
}

/// Selects the targets to update from [targets].
///
/// Targets tagged [skipGoldenUpdateTag] are always removed. Unless [all] is
/// set, a target is kept only when its `data` names a `.png` file or one of its
/// sources contains `matchesGoldenFile`.
SelectionResult selectGoldenTargets(
  List<GoldenTarget> targets, {
  required String workspace,
  required bool all,
}) {
  final selected = <GoldenTarget>[];
  var skippedByTag = 0;
  var skippedWithoutGolden = 0;
  for (final target in targets) {
    if (target.tags.contains(skipGoldenUpdateTag)) {
      skippedByTag++;
      continue;
    }
    if (!all && !targetHasGolden(target, workspace)) {
      skippedWithoutGolden++;
      continue;
    }
    selected.add(target);
  }
  return SelectionResult(
    selected: selected,
    skippedByTag: skippedByTag,
    skippedWithoutGolden: skippedWithoutGolden,
  );
}

/// Whether [target] names a `.png` in `data` or has a source with
/// `matchesGoldenFile`.
bool targetHasGolden(GoldenTarget target, String workspace) {
  if (target.data.any((String label) => label.endsWith('.png'))) return true;
  return _sourcesContainMatchesGoldenFile(target, workspace);
}

bool _sourcesContainMatchesGoldenFile(
  GoldenTarget target,
  String workspace,
) {
  final sources = <String>[
    if (target.main != null) target.main!,
    ...target.srcs,
  ];
  for (final label in sources) {
    final String? path = _sourcePath(target.label, label, workspace);
    if (path == null) continue;
    final file = File(path);
    if (!file.existsSync()) continue;
    try {
      if (file.readAsStringSync().contains('matchesGoldenFile')) return true;
    } on FileSystemException {
      continue;
    }
  }
  return false;
}

String? _sourcePath(String targetLabel, String sourceLabel, String workspace) {
  if (sourceLabel.startsWith('@')) return null;
  final String filePart;
  if (sourceLabel.startsWith('//')) {
    final String rest = sourceLabel.substring(2);
    final int colon = rest.indexOf(':');
    if (colon >= 0) {
      final String pkg = rest.substring(0, colon);
      final String name = rest.substring(colon + 1);
      filePart = pkg.isEmpty ? name : '$pkg/$name';
    } else {
      filePart = rest;
    }
  } else if (sourceLabel.startsWith(':')) {
    final String pkg = _packageOf(targetLabel);
    final String name = sourceLabel.substring(1);
    filePart = pkg.isEmpty ? name : '$pkg/$name';
  } else {
    final String pkg = _packageOf(targetLabel);
    final String relative = sourceLabel.startsWith('./')
        ? sourceLabel.substring(2)
        : sourceLabel;
    filePart = pkg.isEmpty ? relative : '$pkg/$relative';
  }
  return p.joinAll(<String>[workspace, ...filePart.split('/')]);
}

String _packageOf(String label) {
  var rest = label;
  if (rest.startsWith('@')) {
    final int slashSlash = rest.indexOf('//');
    if (slashSlash < 0) return '';
    rest = rest.substring(slashSlash + 2);
  } else if (rest.startsWith('//')) {
    rest = rest.substring(2);
  } else {
    return '';
  }
  final int colon = rest.indexOf(':');
  return colon < 0 ? rest : rest.substring(0, colon);
}

/// Parses the `--output=build` text of a Bazel query into [GoldenTarget]s.
List<GoldenTarget> parseQueryBuildOutput(String output, String workspace) {
  final headers = <({int position, String path})>[];
  var offset = 0;
  for (final String rawLine in output.split('\n')) {
    final String line = rawLine.endsWith('\r')
        ? rawLine.substring(0, rawLine.length - 1)
        : rawLine;
    if (line.startsWith('# ')) {
      final String value = line.substring(2).trim();
      if (_isBuildFileHeader(value)) {
        headers.add((position: offset, path: value));
      }
    }
    offset += rawLine.length + 1;
  }

  final List<_Token> tokens = _lex(output);
  final targets = <GoldenTarget>[];
  var i = 0;
  while (i < tokens.length) {
    final _Token token = tokens[i];
    if (token.kind == _TokenKind.identifier &&
        i + 1 < tokens.length &&
        tokens[i + 1].text == '(') {
      final String callName = token.text;
      final int close = _matchingParen(tokens, i + 1);
      if (callName == 'flutter_test' || callName == 'flutter_prebuilt_test') {
        final Map<String, List<String>> attrs = _parseAttributes(
          tokens,
          i + 2,
          close,
        );
        final List<String>? names = attrs['name'];
        final String? name = names == null || names.isEmpty ? null : names[0];
        if (name != null && name.isNotEmpty) {
          String? headerPath;
          for (final header in headers) {
            if (header.position <= token.start) headerPath = header.path;
          }
          targets.add(
            GoldenTarget(
              label: _targetLabel(name, headerPath, workspace),
              tags: attrs['tags'] ?? const <String>[],
              data: attrs['data'] ?? const <String>[],
              srcs: attrs['srcs'] ?? const <String>[],
              main: _firstString(attrs['main']),
            ),
          );
        }
      }
      i = close + 1;
    } else {
      i++;
    }
  }
  return targets;
}

String? _firstString(List<String>? values) =>
    values == null || values.isEmpty ? null : values[0];

String _targetLabel(String name, String? headerPath, String workspace) {
  if (name.startsWith('//') || name.startsWith('@')) return name;
  final ({String? repo, String pkg}) location = _locationFromHeader(
    headerPath,
    workspace,
  );
  final prefix = location.repo == null
      ? '//${location.pkg}'
      : '@${location.repo}//${location.pkg}';
  return '$prefix:$name';
}

String _stripHeaderLocation(String value) =>
    value.replaceFirst(RegExp(r':\d+(?::\d+)?$'), '');

String _stripBuildFile(String path) {
  for (final suffix in const <String>[
    '/BUILD.bazel',
    '/BUILD',
    ':BUILD.bazel',
    ':BUILD',
  ]) {
    if (path == suffix.substring(1)) return '';
    if (path.endsWith(suffix)) {
      return path.substring(0, path.length - suffix.length);
    }
  }
  return path;
}

bool _isBuildFileHeader(String value) {
  final String header = _stripHeaderLocation(
    value,
  ).replaceAll(r'\', '/');
  return header == 'BUILD' ||
      header == 'BUILD.bazel' ||
      header.endsWith('/BUILD') ||
      header.endsWith('/BUILD.bazel') ||
      header.endsWith(':BUILD') ||
      header.endsWith(':BUILD.bazel');
}

({String? repo, String pkg}) _locationFromHeader(
  String? headerPath,
  String workspace,
) {
  if (headerPath == null) return (repo: null, pkg: '');
  final String header = _stripHeaderLocation(
    headerPath.trim(),
  ).replaceAll(r'\', '/');
  final int slashSlash = header.indexOf('//');
  if (slashSlash >= 0 && (header.startsWith('//') || header.startsWith('@'))) {
    final String? repo = slashSlash == 0
        ? null
        : header.substring(1, slashSlash);
    final String rest = header.substring(slashSlash + 2);
    return (repo: repo, pkg: _stripBuildFile(rest));
  }
  final String dir = _stripBuildFile(header);
  if (dir.isEmpty) return (repo: null, pkg: '');
  final roots = <String>[
    workspace.replaceAll(r'\', '/').replaceFirst(RegExp(r'/+$'), ''),
  ];
  try {
    final String resolved =
        Directory(
              workspace,
            )
            .resolveSymbolicLinksSync()
            .replaceAll(r'\', '/')
            .replaceFirst(
              RegExp(r'/+$'),
              '',
            );
    if (!roots.contains(resolved)) roots.add(resolved);
  } on FileSystemException {
    // The workspace may not exist in a parser-only test; the given path is
    // still tried below.
  }
  for (final root in roots) {
    if (dir == root) return (repo: null, pkg: '');
    if (root.isNotEmpty && dir.startsWith('$root/')) {
      return (repo: null, pkg: dir.substring(root.length + 1));
    }
  }
  final List<String> segments = dir.split('/');
  for (var i = 0; i + 1 < segments.length; i++) {
    if (segments[i] == 'external') {
      return (
        repo: segments[i + 1],
        pkg: segments.skip(i + 2).join('/'),
      );
    }
  }
  return (
    repo: null,
    pkg: dir.startsWith('/') ? dir.substring(1) : dir,
  );
}

List<_Token> _lex(String source) {
  final tokens = <_Token>[];
  var i = 0;
  while (i < source.length) {
    final String ch = source[i];
    if (ch.trim().isEmpty) {
      i++;
      continue;
    }
    if (ch == '#') {
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (ch == '"' || ch == "'" || _isRawStringStart(source, i)) {
      final _Token token = _scanString(source, i);
      tokens.add(token);
      i = token.end;
      continue;
    }
    if (_isIdentifierStart(ch)) {
      final start = i;
      i++;
      while (i < source.length && _isIdentifierPart(source[i])) {
        i++;
      }
      tokens.add(
        _Token(
          _TokenKind.identifier,
          source.substring(start, i),
          start,
          i,
        ),
      );
      continue;
    }
    const punctuation = {'(', ')', '[', ']', '{', '}', ',', '='};
    tokens.add(
      _Token(
        punctuation.contains(ch)
            ? _TokenKind.punctuation
            : _TokenKind.identifier,
        ch,
        i,
        i + 1,
      ),
    );
    i++;
  }
  return tokens;
}

bool _isRawStringStart(String source, int index) {
  if (source[index] != 'r' && source[index] != 'R') return false;
  if (index + 1 >= source.length) return false;
  final String next = source[index + 1];
  return next == '"' || next == "'";
}

_Token _scanString(String source, int start) {
  var i = start;
  var isRaw = false;
  if (source[i] == 'r' || source[i] == 'R') {
    isRaw = true;
    i++;
  }
  final String quote = source[i];
  i++;
  while (i < source.length) {
    if (!isRaw && source[i] == r'\' && i + 1 < source.length) {
      i += 2;
      continue;
    }
    if (source[i] == quote) {
      i++;
      break;
    }
    i++;
  }
  return _Token(_TokenKind.string, source.substring(start, i), start, i);
}

bool _isIdentifierStart(String ch) {
  final int code = ch.codeUnitAt(0);
  return (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95;
}

bool _isIdentifierPart(String ch) {
  final int code = ch.codeUnitAt(0);
  return _isIdentifierStart(ch) || (code >= 48 && code <= 57);
}

int _matchingParen(List<_Token> tokens, int open) {
  var depth = 0;
  for (var i = open; i < tokens.length; i++) {
    final String text = tokens[i].text;
    if (tokens[i].kind == _TokenKind.punctuation) {
      if (text == '(' || text == '[' || text == '{') depth++;
      if (text == ')' || text == ']' || text == '}') {
        depth--;
        if (depth == 0) return i;
      }
    }
  }
  return tokens.length - 1;
}

Map<String, List<String>> _parseAttributes(
  List<_Token> tokens,
  int start,
  int close,
) {
  final attrs = <String, List<String>>{};
  var i = start;
  while (i < close) {
    if (tokens[i].kind == _TokenKind.identifier &&
        i + 1 < close &&
        tokens[i + 1].text == '=') {
      final String name = tokens[i].text;
      i += 2;
      final valueStart = i;
      var depth = 0;
      while (i < close) {
        final _Token token = tokens[i];
        if (token.kind == _TokenKind.punctuation) {
          if (token.text == '(' || token.text == '[' || token.text == '{') {
            depth++;
          } else if (token.text == ')' ||
              token.text == ']' ||
              token.text == '}') {
            depth--;
          } else if (token.text == ',' && depth == 0) {
            break;
          }
        }
        i++;
      }
      final values = <String>[
        for (final _Token token in tokens.sublist(valueStart, i))
          if (token.kind == _TokenKind.string) _unquote(token.text),
      ];
      attrs[name] = values;
      if (i < close && tokens[i].text == ',') i++;
    } else {
      i++;
    }
  }
  return attrs;
}

String _unquote(String tokenText) {
  var body = tokenText;
  var isRaw = false;
  if ((body.startsWith('r') || body.startsWith('R')) &&
      body.length > 1 &&
      (body[1] == '"' || body[1] == "'")) {
    isRaw = true;
    body = body.substring(1);
  }
  if (body.length < 2) return body;
  final String quote = body[0];
  var start = 1;
  int end = body.length - 1;
  if (body.startsWith('$quote$quote$quote') &&
      body.endsWith('$quote$quote$quote') &&
      body.length >= 6) {
    start = 3;
    end = body.length - 3;
  } else if (body[end] != quote) {
    end = body.length;
  }
  final String inner = body.substring(start, end);
  if (isRaw) return inner;
  final buffer = StringBuffer();
  for (var i = 0; i < inner.length; i++) {
    final String ch = inner[i];
    if (ch == r'\' && i + 1 < inner.length) {
      i++;
      switch (inner[i]) {
        case 'n':
          buffer.write('\n');
        case 'r':
          buffer.write('\r');
        case 't':
          buffer.write('\t');
        case r'\':
          buffer.write(r'\');
        case '"':
          buffer.write('"');
        case "'":
          buffer.write("'");
        default:
          buffer.write(inner[i]);
      }
    } else {
      buffer.write(ch);
    }
  }
  return buffer.toString();
}

class _Token {
  const _Token(this.kind, this.text, this.start, this.end);

  final _TokenKind kind;
  final String text;
  final int start;
  final int end;
}

/// Runs the updater with [arguments] and returns the process exit code.
Future<int> runUpdateGoldens(
  List<String> arguments, {
  Map<String, String>? environment,
  StringSink? out,
  StringSink? err,
  ProcessRunner? runner,
}) async {
  final Map<String, String> env = environment ?? Platform.environment;
  final StringSink stdoutSink = out ?? stdout;
  final StringSink stderrSink = err ?? stderr;
  final ProcessRunner run = runner ?? _defaultRunner;

  final UpdateGoldensOptions options;
  try {
    options = UpdateGoldensOptions.parse(arguments);
  } on FormatException catch (e) {
    stderrSink
      ..writeln('update_goldens: ${e.message}')
      ..writeln(updateGoldensUsage);
    return 64;
  }
  if (options.help) {
    stdoutSink.writeln(updateGoldensUsage);
    return 0;
  }

  final String workspace =
      env['BUILD_WORKSPACE_DIRECTORY'] ?? Directory.current.path;
  final String? bazelEnv = env['BAZEL'];
  final String bazel = bazelEnv == null || bazelEnv.isEmpty
      ? 'bazel'
      : bazelEnv;
  final List<String> extra = options.bazelArgs;

  final ProcessResult queryResult;
  try {
    queryResult = await run(
      bazel,
      <String>[
        'query',
        '--output=build',
        ...extra,
        goldenQuery(options.patterns),
      ],
      workingDirectory: workspace,
    );
  } on ProcessException catch (e) {
    stderrSink.writeln('update_goldens: cannot start `$bazel`: ${e.message}');
    return 1;
  }
  if (queryResult.exitCode != 0) {
    stderrSink.writeln(
      'update_goldens: bazel query failed (exit ${queryResult.exitCode})',
    );
    final String queryError = '${queryResult.stderr}'.trimRight();
    if (queryError.isNotEmpty) stderrSink.writeln(queryError);
    return 1;
  }

  final List<GoldenTarget> targets;
  try {
    targets = parseQueryBuildOutput('${queryResult.stdout}', workspace);
  } on FormatException catch (e) {
    stderrSink.writeln('update_goldens: cannot parse bazel query: $e');
    return 1;
  }
  final SelectionResult selection = selectGoldenTargets(
    targets,
    workspace: workspace,
    all: options.all,
  );
  if (selection.skippedByTag > 0) {
    stdoutSink.writeln(
      'update_goldens: skipped ${selection.skippedByTag} target(s) tagged '
      '$skipGoldenUpdateTag',
    );
  }
  if (!options.all) {
    stdoutSink.writeln(
      'update_goldens: skipped ${selection.skippedWithoutGolden} target(s) '
      'without a golden (no .png in data or matchesGoldenFile in sources); '
      'pass --all to include them',
    );
  }

  final selected = <String>[
    for (final GoldenTarget target in selection.selected) target.label,
  ];
  var buildFailed = false;
  if (selected.isNotEmpty) {
    final ProcessResult build;
    try {
      build = await run(
        bazel,
        <String>['build', ...extra, ...selected],
        workingDirectory: workspace,
      );
    } on ProcessException catch (e) {
      stderrSink.writeln('update_goldens: cannot start `$bazel`: ${e.message}');
      return 1;
    }
    _writeProcessOutput(build, stdoutSink, stderrSink);
    if (build.exitCode != 0) {
      buildFailed = true;
      stderrSink.writeln(
        'update_goldens: bazel build failed (exit ${build.exitCode})',
      );
    }
  }

  final failed = <String>[];
  for (final label in selected) {
    stdoutSink.writeln('update_goldens: updating $label');
    final ProcessResult result;
    try {
      result = await run(
        bazel,
        <String>['run', ...extra, label, '--', '--update-goldens'],
        workingDirectory: workspace,
      );
    } on ProcessException catch (e) {
      failed.add(label);
      stderrSink.writeln(
        'update_goldens: $label failed: cannot start `$bazel`: ${e.message}',
      );
      continue;
    }
    _writeProcessOutput(result, stdoutSink, stderrSink);
    if (result.exitCode != 0) {
      failed.add(label);
      stderrSink.writeln(
        'update_goldens: $label failed (exit ${result.exitCode})',
      );
    }
  }

  final List<String>? changed = await _changedPngs(run, workspace);
  if (changed != null) {
    stdoutSink.writeln('Changed images:');
    if (changed.isEmpty) {
      stdoutSink.writeln('  (none)');
    } else {
      for (final String path in changed) {
        stdoutSink.writeln('  $path');
      }
    }
  }
  stdoutSink.writeln('Failed targets:');
  if (failed.isEmpty) {
    stdoutSink.writeln('  (none)');
  } else {
    for (final label in failed) {
      stdoutSink.writeln('  $label');
    }
  }
  return buildFailed || failed.isNotEmpty ? 1 : 0;
}

void _writeProcessOutput(
  ProcessResult result,
  StringSink out,
  StringSink err,
) {
  final stdoutText = '${result.stdout}';
  if (stdoutText.isNotEmpty) {
    out.write(stdoutText.endsWith('\n') ? stdoutText : '$stdoutText\n');
  }
  final stderrText = '${result.stderr}';
  if (stderrText.isNotEmpty) {
    err.write(stderrText.endsWith('\n') ? stderrText : '$stderrText\n');
  }
}

Future<List<String>?> _changedPngs(
  ProcessRunner run,
  String workspace,
) async {
  final ProcessResult result;
  try {
    result = await run(
      'git',
      const <String>['status', '--porcelain', '--', '*.png'],
      workingDirectory: workspace,
    );
  } on ProcessException {
    return null;
  }
  if (result.exitCode != 0) return null;
  final paths = <String>[];
  for (final String line in const LineSplitter().convert('${result.stdout}')) {
    if (line.length <= 3) continue;
    String path = line.substring(3).trim();
    final int renamedAt = path.indexOf(' -> ');
    if (renamedAt >= 0) path = path.substring(renamedAt + 4);
    if (path.length >= 2 && path.startsWith('"') && path.endsWith('"')) {
      path = path
          .substring(1, path.length - 1)
          .replaceAll(r'\"', '"')
          .replaceAll(r'\\', r'\');
    }
    if (path.isNotEmpty) paths.add(path);
  }
  return paths;
}

Future<ProcessResult> _defaultRunner(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) => Process.run(
  executable,
  arguments,
  workingDirectory: workingDirectory,
  environment: Platform.environment,
  includeParentEnvironment: false,
  stdoutEncoding: utf8,
  stderrEncoding: utf8,
);
