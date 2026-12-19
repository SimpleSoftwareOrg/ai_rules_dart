/// The two listings other tools consume: rule kinds and the public API.
library;

import 'stardoc.dart';

const _attrTypes = [
  'UNKNOWN', 'NAME', 'INT', 'LABEL', 'STRING', 'STRING_LIST', 'INT_LIST', //
  'LABEL_LIST', 'BOOLEAN', 'LABEL_STRING_DICT', 'STRING_DICT',
  'STRING_LIST_DICT', 'OUTPUT', 'OUTPUT_LIST', 'LABEL_DICT_UNARY',
  'LABEL_LIST_DICT',
];

/// The extracts sorted by file label, so output does not depend on arguments.
List<ModuleDoc> _sorted(List<ModuleDoc> modules) =>
    [...modules]..sort((a, b) => a.file.compareTo(b.file));

/// One `file<TAB>kind<TAB>name` line per rule-like symbol of each extract.
///
/// The kind is `rule`, `test_rule`, `executable_rule`, `macro`, `aspect`,
/// `repository_rule` or `module_extension`.
String emitRuleKinds(List<ModuleDoc> modules) {
  final lines = <String>[];
  for (final ModuleDoc m in _sorted(modules)) {
    final List<String> rows = [
      for (final c in m.callables) '${m.file}\t${c.kind}\t${c.name}',
    ];
    lines.addAll(rows..sort());
  }
  return lines.isEmpty ? '' : '${lines.join('\n')}\n';
}

/// The public API surface of each extract, as indented text.
///
/// Each symbol is `symbol <kind> <name>`; its attributes list the type,
/// `mandatory`, `natively_defined` and default, provider fields are listed by
/// name, and function parameters carry their role and default.
String emitApi(List<ModuleDoc> modules) {
  final out = StringBuffer();
  for (final ModuleDoc m in _sorted(modules)) {
    out.writeln('file ${m.file}');
    for (final CallableDoc c in [
      ...m.callables,
    ]..sort((a, b) => a.name.compareTo(b.name))) {
      _callable(out, c, '  ');
    }
    for (final ProviderDoc p in [
      ...m.providers,
    ]..sort((a, b) => a.name.compareTo(b.name))) {
      out.writeln('  symbol provider ${p.name}');
      for (final FieldDoc f in p.fields) {
        out.writeln('    field ${f.name}');
      }
    }
    for (final FuncDoc f in [
      ...m.functions,
    ]..sort((a, b) => a.name.compareTo(b.name))) {
      out.writeln('  symbol function ${f.name}');
      for (final ParamDoc p in f.params) {
        out.writeln(
          '    param ${p.name} role=${p.roleName} mandatory=${p.mandatory} default=${p.defaultValue}',
        );
      }
    }
  }
  return out.toString();
}

void _callable(StringBuffer out, CallableDoc c, String indent) {
  out.writeln(
    '$indent'
    'symbol ${c.kind} ${c.name}',
  );
  for (final AttrDoc a in c.attrs) {
    final String type = a.type < _attrTypes.length
        ? _attrTypes[a.type]
        : 'UNKNOWN';
    out.writeln(
      '$indent  attr ${a.name} type=$type mandatory=${a.mandatory} '
      'natively_defined=${a.nativelyDefined} default=${a.defaultValue}',
    );
  }
  for (final CallableDoc child in c.children) {
    _callable(out, child, '$indent  ');
  }
}

/// The words that mark an entry whose doc text starts with them, as
/// `docs/public_api_test.py` reads them.
const _statusWords = ['experimental', 'deprecated', 'beta'];

/// `experimental`, `deprecated`, `beta` or '' from the start of [doc].
///
/// A provider field's doc may start with its type (`depset[File]: Beta. ...`):
/// the word after the type counts too.
String apiStatus(String doc) {
  final String head = doc.trimLeft().replaceFirst(RegExp('^#+'), '').trimLeft();
  final RegExpMatch? typed = RegExp(
    r'^[\w\[\](), |]{1,40}:\s+',
  ).firstMatch(head);
  for (final String candidate in [
    head,
    if (typed != null) head.substring(typed.end),
  ]) {
    for (final String word in _statusWords) {
      if (candidate.toLowerCase().startsWith(word)) return word;
    }
  }
  return '';
}

/// The public API of the extracts as sorted lines, one per item, without doc text.
///
/// Every line starts with the public file and the symbol, so a line stands
/// alone: `@rules_flutter//flutter:ios.bzl flutter_ios_app function`,
/// `... param families default=["iphone", "ipad"]`, `... attr srcs LABEL_LIST
/// default=[]`, `... field version_file`, `... tag pin attr model LABEL
/// mandatory`. An entry marked by its doc text, or whose symbol is, ends in
/// `[experimental]`, `[beta]` or `[deprecated]`. Attributes every rule has
/// (`natively_defined`, a rule's `name`) and names starting with `_` are left out. [repo] names
/// the module (`rules_flutter`).
String emitApiText(List<ModuleDoc> modules, {required String repo}) {
  final lines = <String>{};
  for (final ModuleDoc m in modules.where((m) => _isPublicFile(m.file))) {
    final String file = _publicLabel(m.file, repo);
    void add(String status, String text) => lines.add(
      status.isEmpty ? '$file $text' : '$file $text [$status]',
    );
    for (final CallableDoc c in m.callables) {
      if (c.name.startsWith('_')) continue;
      final String status = apiStatus(c.doc);
      add(status, '${c.name} ${c.kind}');
      for (final AttrDoc a in c.attrs) {
        // `name` (type NAME) is every rule's; a tag's own `name` is kept.
        if (a.nativelyDefined || a.name.startsWith('_') || a.type == 1) {
          continue;
        }
        add(_or(status, a.doc), '${c.name} attr ${_attr(a)}');
      }
      for (final CallableDoc tag in c.children) {
        final String tagStatus = _or(status, tag.doc);
        add(tagStatus, '${c.name} tag ${tag.name}');
        for (final AttrDoc a in tag.attrs) {
          if (a.nativelyDefined || a.name.startsWith('_')) continue;
          add(
            _or(tagStatus, a.doc),
            '${c.name} tag ${tag.name} attr ${_attr(a)}',
          );
        }
      }
    }
    for (final ProviderDoc p in m.providers) {
      if (p.name.startsWith('_')) continue;
      final String status = apiStatus(p.doc);
      add(status, '${p.name} provider');
      for (final FieldDoc f in p.fields) {
        add(_or(status, f.doc), '${p.name} field ${f.name}');
      }
    }
    for (final FuncDoc f in m.functions) {
      if (f.name.startsWith('_')) continue;
      final String status = apiStatus(f.doc);
      add(status, '${f.name} function');
      for (final ParamDoc p in f.params) {
        add(_or(status, p.doc), '${f.name} param ${_param(p)}');
      }
    }
  }
  final List<String> sorted = lines.toList()..sort();
  return sorted.isEmpty ? '' : '${sorted.join('\n')}\n';
}

/// Whether [label] is a file users load: none of its folders is `private`
/// or `internal`. A public macro's attributes that it passes on to a private
/// rule are the `kwarg` lines `docs/public_api_test.py` writes.
bool _isPublicFile(String label) {
  final String path = label.contains(':')
      ? label.substring(0, label.lastIndexOf(':'))
      : label;
  return !path
      .split('/')
      .any((folder) => folder == 'private' || folder == 'internal');
}

/// The symbol's [status], else the one [doc] gives.
String _or(String status, String doc) =>
    status.isNotEmpty ? status : apiStatus(doc);

String _publicLabel(String label, String repo) =>
    label.startsWith('//') ? '@$repo$label' : label;

String _oneLine(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

String _attr(AttrDoc a) {
  final String type = a.type < _attrTypes.length
      ? _attrTypes[a.type]
      : 'UNKNOWN';
  return a.mandatory
      ? '${a.name} $type mandatory'
      : '${a.name} $type default=${_oneLine(a.defaultValue)}';
}

String _param(ParamDoc p) => switch (p.roleName) {
  'varargs' => '*${p.name}',
  'kwargs' => '**${p.name}',
  _ =>
    p.mandatory
        ? '${p.name} mandatory'
        : '${p.name} default=${_oneLine(p.defaultValue)}',
};

/// The lines of a `docs/api.txt` that the extracts give: those starting with
/// `@`, but for the `kwarg` lines `docs/public_api_test.py` writes and checks.
List<String> extractApiLines(String apiText) => [
  for (final line in apiText.split('\n'))
    if (line.startsWith('@') && line.split(' ').elementAtOrNull(2) != 'kwarg')
      line,
];

/// What `docs/api.txt` says the extracts give that they do not (`removed`),
/// and the other way round (`added`); both empty when the file is current.
({List<String> removed, List<String> added}) apiTextDiff(
  String apiText,
  String generated,
) {
  final List<String> want = extractApiLines(generated);
  final List<String> have = extractApiLines(apiText);
  final Set<String> wantSet = want.toSet();
  final Set<String> haveSet = have.toSet();
  return (
    removed: [
      for (final l in have)
        if (!wantSet.contains(l)) l,
    ],
    added: [
      for (final l in want)
        if (!haveSet.contains(l)) l,
    ],
  );
}
