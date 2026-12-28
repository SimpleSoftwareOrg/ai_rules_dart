// Whether the signature that a lint or a summary compares changes with every
// edit of a declaration that a fresh run sees.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:analyzer/dart/analysis/features.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:analyzer/src/dart/analysis/unlinked_api_signature.dart';
import 'package:analyzer/src/dart/ast/ast.dart'
    show AstNodeImpl, CompilationUnitImpl;
import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;
import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'analysis_cache.dart';
import 'analysis_session_test_support.dart';
import 'analyzer_summary.dart';
import 'api_signatures.dart';
import 'declaration_edits.dart';
import 'declaration_part_edits.dart';
import 'lib/worker_timing.dart';

const _version = '3.13';

/// The kinds that change nothing of a library but what its own lint says.
const _unread = {'body', 'comment'};

/// The part edits that a fresh summary does not tell apart.
const _notLinked = {
  'class body',
  'extension type body',
  'export configuration',
  'export configuration name',
  'export configuration value',
  'export configuration uri',
  'import configuration',
  'field formal covariant',
  'field formal final',
  'super formal covariant',
  'super formal final',
  'record type positional name',
  'record type positional metadata',
  'record type named metadata',
  'redirecting factory prefix',
  'part of metadata',
};

void main(List<String> args) {
  setUpRequests(() => Directory.systemTemp.createTempSync('decl_edits'));

  final byKind = <String, List<DeclarationEdit>>{};
  for (final DeclarationEdit edit in [
    ...declarationEdits(),
    ...declarationPartEdits,
  ]) {
    (byKind[edit.kind] ??= []).add(edit);
  }

  test('every part of a declaration is edited', () {
    final edited = <String>{};
    for (final DeclarationEdit edit in declarationPartEdits) {
      final Map<String, String> after = edit.files('f', edited: true);
      for (final MapEntry(key: name, value: before)
          in edit.files('f', edited: false).entries) {
        final difference = _Difference();
        difference.of(_parse(before), _parse(after[name]!), const []);
        // One that changes two nodes says of neither that it is compared.
        if (difference.nodes.length == 1) edited.addAll(difference.parts);
      }
    }
    final Set<String> parts = _partsOfDeclarations(
      File(Runfiles.create().rlocation(args.single)).readAsStringSync(),
    );
    expect(parts, hasLength(greaterThan(100)));
    expect(parts.difference(edited), isEmpty);
  });

  for (final MapEntry(key: kind, value: edits) in byKind.entries) {
    group('$kind:', () {
      test('the signature changes with what is read', () async {
        final _Fresh f = await _freshRuns(kind, edits);
        // An error hides what an edit does. That of [value] is one itself.
        if (kind != 'value') {
          expect(
            _named(edits, f.broken).toSet().difference(formsThatFail),
            isEmpty,
          );
        }
        final Set<int> read = {...f.linked, ...f.found};
        List<int> gaps(Uint8List Function(String) signature) => [
          for (final int i in read)
            if (!_changes(edits[i], signature)) i,
        ];
        expect(_named(edits, gaps(_signature)), isEmpty);
        // Without what we add, the check finds the analyzer's gaps.
        final Set<String> missed = switch (kind) {
          'value' => formsWithMissedValue,
          'moved' => formsWithMissedMove,
          _ => const {},
        };
        expect(_named(edits, gaps(_analyzerSignature)), containsAll(missed));
        // Every edit of a part is there to be seen.
        if (kind == 'part') {
          final Set<int> unread = {
            for (var i = 0; i < edits.length; i++)
              if (!read.contains(i)) i,
          };
          expect(_named(edits, unread), unorderedEquals(_notLinked));
          expect(
            _named(edits, [
              for (final (i, edit) in edits.indexed)
                if (edit.reader != null && !f.found.contains(i)) i,
            ]),
            isEmpty,
          );
        } else {
          expect(read, _unread.contains(kind) ? isEmpty : isNotEmpty);
        }
      }, timeout: longTest);

      test('a summary is written again when it stays', () async {
        final List<DeclarationEdit> same = [
          for (final edit in edits)
            if (!_changes(edit, _signature)) edit,
        ];
        expect(same, _withSame.contains(kind) ? isNotEmpty : isEmpty);
        if (same.isEmpty) return;
        final (:bool again, :bool right) = await _writesAgain(
          'same $kind',
          same,
        );
        expect((again, right), (true, true));
      }, timeout: longTest);

      test('a summary is made anew when it changes', () async {
        final List<DeclarationEdit> other = [
          for (final edit in edits)
            if (_changes(edit, _signature)) edit,
        ];
        expect(other, _unread.contains(kind) ? isEmpty : isNotEmpty);
        // One alone, too: of all together, one is enough to be noticed.
        final Iterable<DeclarationEdit> alone = kind == 'part'
            ? other.where((edit) => edit.part != null)
            : other.take(1);
        for (final List<DeclarationEdit> set in [
          other,
          for (final edit in alone) [edit],
        ]) {
          if (set.isEmpty) continue;
          final (:bool again, :bool right) = await _writesAgain(
            'new $kind',
            set,
          );
          expect((again, right), (false, true), reason: set.first.form);
        }
      }, timeout: longTest);
    });
  }
}

/// The kinds with an edit that leaves the signature alone.
const _withSame = {'value', 'type', 'body', 'comment', 'moved'};

/// The parts that the analyzer's own syntax tree, [ast], names for the nodes a
/// declaration is made of, but for those that say nothing.
Set<String> _partsOfDeclarations(String ast) => {
  for (final declared in _parse(ast).declarations.whereType<ClassDeclaration>())
    if (_nodeName(declared.namePart.typeName.lexeme) case final node
        when !_noDeclaration.hasMatch(node))
      for (final m in declared.body.members.whereType<MethodDeclaration>())
        if (m.name.lexeme == '_childEntities2')
          for (final part in {
            if ('${m.body}'.contains('super.')) 'metadata',
            for (final Match part in RegExp(
              r"\.add\w+\(\s*'(\w+)'",
            ).allMatches('${m.body}'))
              part[1]!,
          })
            if (!_saysNothing.hasMatch('$node.$part')) '$node.$part',
};

String _nodeName(String type) => type.replaceFirst(RegExp(r'Impl$'), '');

/// Nodes of statements, expressions, patterns and comments, a native function's,
/// and those that no parser makes yet.
final _noDeclaration = RegExp(
  '(Statement|(?<!^Function)Expression|Pattern|Target|Literal|Block'
  r'|Assignment|TearOff|Element|Instantiation)$'
  r'|^(?!Super|Redirecting).*Invocation2?$|^Super(Expression|Reference)'
  '|^(Adjacent|Anonymous|Cascade|Case|Catch|Comment|DeclaredId|For[EP]a|IfNull'
  '|Interpolation|Label|Logical|NamedArg|Native|Parsed|Pattern|Receiver|Script'
  '|StaticQ|Switch|When|ExtensionOverride|Map|RecordLiteral|StringI)'
  r'|^((Getter|Setter|Operator)Declaration|MethodDeclaration2)$',
);

/// Tokens that are always the same or come with another part, the insides of
/// function bodies, and parts that no language version has yet or that only a
/// mistake has.
final _saysNothing = RegExp(
  '(Parenthesis|Bracket|Delimiter|semicolon|colon|comma|period|[eE]quals?'
  '|equalToken|separator|atSign|functionDefinition'
  '|(assert|class|typedef|if|enum|export|extension|type|this|super|function'
  r'|import|library|part|of|get|extends|implements|on|with)Keyword)$'
  r'|Combinator\.keyword|MixinDeclaration\.mixinKeyword'
  r'|BlockFunctionBody\.block|ExpressionFunctionBody\.(star|expression2)'
  '|augmentKeyword|varianceKeyword|nativeClause|scriptTag|recovery'
  r'|TopLevelVariableDeclaration\.abstractKeyword'
  r'|^VariableDeclaration(List)?\.metadata',
);

/// Where two syntax trees are not the same.
final class _Difference {
  /// The nodes with a part that is not the same, and those parts with the ones
  /// that lead there.
  final Set<AstNode> nodes = {};
  final Set<String> parts = {};

  void of(AstNode a, AstNode b, List<String> path) {
    final Map<String, Object> before = _parts(a);
    final Map<String, Object> after = _parts(b);
    for (final String name in {...before.keys, ...after.keys}) {
      final here = [...path, '${_name(a)}.$name'];
      final bool same = switch ((before[name], after[name])) {
        (final Token x, final Token y) => x.lexeme == y.lexeme,
        (final AstNode x, final AstNode y) => _inside(x, y, here),
        (final List<Token> x, final List<Token> y) => '$x' == '$y',
        (final List<AstNode> x, final List<AstNode> y)
            when x.length == y.length =>
          [
            for (final (int i, AstNode node) in x.indexed)
              _inside(node, y[i], here),
          ].every((same) => same),
        _ => false,
      };
      if (same) continue;
      nodes.add(a);
      parts.addAll(here);
    }
  }

  /// Looks into nodes of declarations; false when [a] and [b] are not the same
  /// and no such.
  bool _inside(AstNode a, AstNode b, List<String> path) {
    if (_name(a) != _name(b)) return false;
    if (a is Statement || a is Expression && a is! FunctionExpression) {
      return a.toSource() == b.toSource();
    }
    of(a, b, path);
    return true;
  }

  static Map<String, Object> _parts(AstNode node) => {
    // The analyzer's own names of the parts, so that a new one has no edit yet.
    // ignore: experimental_member_use
    for (final part in (node as AstNodeImpl).namedChildEntities2)
      part.name: part.value,
  };

  static String _name(AstNode node) => _nodeName('${node.runtimeType}');
}

CompilationUnit _parse(String text) => parseString(
  content: text,
  featureSet: FeatureSet.latestLanguageVersion(),
  throwIfDiagnostics: false,
).unit;

/// By index, the edits that change what is linked of their library, those that
/// change what a lint found in a library that reads it, and those whose
/// library has an error at first.
typedef _Fresh = ({Set<int> linked, Set<int> found, Set<int> broken});

Future<_Fresh> _freshRuns(String kind, List<DeclarationEdit> edits) async {
  final String id = kind.replaceAll(' ', '_');
  final dep = Directory(p.join(tmp.path, 'dep_$id'))..createSync();
  final RequestTarget own = target('own_$id')..languageVersion = _version;
  final RequestTarget user = target('user_$id')
    ..languageVersion = _version
    ..summaries.add(p.join(dep.path, 'dep.sum'))
    ..digests.add(p.join(dep.path, 'dep.digest'));
  for (final (i, edit) in edits.indexed) {
    for (final (n, String text) in edit.readers('f$i.dart').values.indexed) {
      own.files['r${i}_$n.dart'] = text;
      user.files['r${i}_$n.dart'] = text
          .replaceFirst("'f$i.dart'", "'package:dep/f$i.dart'")
          .replaceFirst("'help.dart'", "'package:dep/help.dart'");
    }
  }
  Future<List<Map<String, String>>> run({required bool edited}) async {
    final Map<String, String> files = _libraries(edits, edited: edited);
    await summarizeLibraries(dep, files, languageVersion: _version);
    own.files.addAll(files);
    return [
      {
        for (final String line in File(
          p.join(dep.path, 'dep.digest'),
        ).readAsLinesSync())
          ?RegExp(r'/(f\d+)\.dart').firstMatch(line)?.group(1): line,
      },
      for (final t in [own, if (kind == 'part') user]) await _findings(t),
    ];
  }

  final List<Map<String, String>> before = await run(edited: false);
  final List<Map<String, String>> after = await run(edited: true);
  Set<int> changed(int run, String letter) => {
    for (final String file in {...before[run].keys, ...after[run].keys})
      if (file.startsWith(letter) && before[run][file] != after[run][file])
        _index(file),
  };
  return (
    linked: changed(0, 'f'),
    found: {for (var run = 1; run < before.length; run++) ...changed(run, 'r')},
    broken: {
      for (final MapEntry(key: file, value: text) in before[1].entries)
        if (file.startsWith('f') &&
            text.contains(RegExp(r'^\s*error ', multiLine: true)))
          _index(file),
    },
  );
}

int _index(String file) => int.parse(RegExp(r'\d+').firstMatch(file)![0]!);

/// What a lint of [t] reports, by library; two findings of one place come in any
/// order.
Future<Map<String, String>> _findings(RequestTarget t) async {
  final byFile = <String, String>{};
  for (final String line in const LineSplitter().convert(
    (await run(t)).printed,
  )..sort()) {
    final String? file = RegExp(r'\b([rf]\d+\w*)\.dart').firstMatch(line)?[1];
    if (file != null) byFile[file] = '${byFile[file] ?? ''}$line\n';
  }
  return byFile;
}

/// Whether a worker writes the summary of [edits] again after they are made, and
/// whether what it writes is what a fresh one makes.
Future<({bool again, bool right})> _writesAgain(
  String name,
  List<DeclarationEdit> edits,
) async {
  final AnalysisCache cache = newCache();
  Future<({String timing, List<int> sum})> ask(
    Map<String, String> files, [
    AnalysisCache? cache,
  ]) => _summarize(name.replaceAll(' ', '_'), files, cache);
  await ask(_libraries(edits, edited: false), cache);
  final Map<String, String> after = _libraries(edits, edited: true);
  final ({List<int> sum, String timing}) now = await ask(after, cache);
  return (
    again: now.timing.contains('replay=hit'),
    right: base64.encode(now.sum) == base64.encode((await ask(after)).sum),
  );
}

/// The libraries of [edits] with `help.dart`.
Map<String, String> _libraries(
  List<DeclarationEdit> edits, {
  required bool edited,
}) => {
  'help.dart': declarationHelp,
  for (final (i, edit) in edits.indexed) ...edit.files('f$i', edited: edited),
};

List<String> _named(List<DeclarationEdit> edits, Iterable<int> which) => [
  for (final int i in which) edits[i].form,
];

/// Whether [signature] is another for a file of [edit].
bool _changes(DeclarationEdit edit, Uint8List Function(String) signature) {
  final Map<String, String> after = edit.files('f', edited: true);
  return edit
      .files('f', edited: false)
      .entries
      .any(
        (file) =>
            base64.encode(signature(file.value)) !=
            base64.encode(signature(after[file.key]!)),
      );
}

Uint8List _analyzerSignature(String text) => computeUnlinkedApiSignature(
  parseString(
        content: text,
        featureSet: FeatureSet.latestLanguageVersion(),
        throwIfDiagnostics: false,
      ).unit
      as CompilationUnitImpl,
);

Uint8List _signature(String text) {
  final Uint8List signature = _analyzerSignature(text);
  return completeApiSignature(signature, text) ?? signature;
}

/// Summarizes the package [name] of [files] as the summary action does.
Future<({String timing, List<int> sum})> _summarize(
  String name,
  Map<String, String> files,
  AnalysisCache? cache,
) async {
  final String dir = p.join(tmp.path, name);
  final String stage = p.join(dir, 'stage');
  final inputs = <String>[
    sdkSummary.path,
    for (final MapEntry(key: name, value: text) in files.entries)
      (File(p.join(dir, 'in', name))
            ..parent.createSync(recursive: true)
            ..writeAsStringSync(text))
          .path,
  ];
  final timing = WorkerTiming('t');
  final err = StringBuffer();
  final int code = await runCachedRequest(
    [
      'summarize',
      ...['--sdk', sdkDir.path, '--sdk-summary', sdkSummary.path],
      ...['--stage-dir', stage, '--summary-root', stage],
      ...['--packages', p.join(stage, '$name.package_config.json')],
      ...['--out', p.join(dir, 'out.sum')],
      ...['--digest-out', p.join(dir, 'out.digest')],
      ...['--unused-inputs-out', p.join(dir, 'out.unused')],
      for (final String file in files.keys) ...[
        ...['--source', p.join(stage, 'lib', file)],
        ...['--stage-from', p.join(dir, 'in', file)],
        ...['--uri', 'package:$name/$file'],
      ],
      ...['--package-record', '$name\t\t$_version'],
      ...['--own-root', '$name\t$stage'],
    ],
    outSink: err,
    errSink: err,
    resourceProvider: PhysicalResourceProvider.INSTANCE,
    analysisCache: cache,
    inputDigests: {
      for (final path in inputs)
        p.normalize(path): Uint8List.fromList(
          sha256.convert(File(path).readAsBytesSync()).bytes,
        ),
    },
    timing: timing,
  );
  expect(code, 0, reason: '$err');
  return (
    timing: timing.line(),
    sum: File(p.join(dir, 'out.sum')).readAsBytesSync(),
  );
}
