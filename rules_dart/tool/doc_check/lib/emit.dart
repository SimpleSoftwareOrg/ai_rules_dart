/// The machine-readable reports behind `--emit-rule-kinds` and `--emit-api`.
library;

import 'dart:convert';

import 'package:doc_check/stardoc_model.dart';

const _attributeTypes = [
  'UNKNOWN',
  'NAME',
  'INT',
  'LABEL',
  'STRING',
  'STRING_LIST',
  'INT_LIST',
  'LABEL_LIST',
  'BOOLEAN',
  'LABEL_STRING_DICT',
  'STRING_DICT',
  'STRING_LIST_DICT',
  'OUTPUT',
  'OUTPUT_LIST',
  'LABEL_DICT_UNARY',
  'LABEL_LIST_DICT',
];

const _paramRoles = [
  'unspecified',
  'ordinary',
  'positional_only',
  'keyword_only',
  'varargs',
  'kwargs',
];

const _encoder = JsonEncoder.withIndent('  ');

/// JSON mapping each extract file to `{symbol: kind}` for its public symbols.
///
/// A rule's kind is `rule`, `test` or `executable`; the other symbols carry
/// their symbol kind (`macro`, `aspect`, `repository_rule`,
/// `module_extension`).
String emitRuleKinds(List<ModuleDoc> modules) {
  final result = <String, Map<String, String>>{};
  for (final module in modules) {
    final Map<String, String> kinds = result.putIfAbsent(module.file, () => {});
    for (final SymbolDoc symbol in module.symbols) {
      if (symbol.name.startsWith('_')) continue;
      kinds[symbol.name] = _ruleKind(symbol);
    }
  }
  return _encoder.convert(_sortedMap(result));
}

String _ruleKind(SymbolDoc symbol) {
  if (symbol.isTest) return 'test';
  if (symbol.isExecutable) return 'executable';
  return symbol.kind;
}

Map<String, T> _sortedMap<T>(Map<String, T> map) => {
  for (final key in map.keys.toList()..sort()) key: map[key] as T,
};

/// JSON of the public API surface of every extract, keyed by file.
///
/// Each symbol lists its kind and, as they apply, its attributes (type,
/// mandatory, default, `natively_defined`), tag classes, provider fields and
/// function parameters (default and kind).
String emitApi(List<ModuleDoc> modules) {
  final result = <String, Map<String, Object>>{};
  for (final module in modules) {
    final Map<String, Object> api = result.putIfAbsent(module.file, () => {});
    for (final SymbolDoc symbol in module.symbols.where(_isPublic)) {
      api[symbol.name] = _symbolApi(symbol);
    }
    for (final FunctionDoc function in module.functions.where(_isPublic)) {
      api[function.name] = {
        'kind': 'function',
        'parameters': [for (final p in function.params) _paramApi(p)],
      };
    }
    for (final ProviderDoc provider in module.providers.where(_isPublic)) {
      api[provider.name] = {
        'kind': 'provider',
        'fields': provider.fields.keys.toList(),
      };
    }
  }
  return _encoder.convert({
    for (final file in result.keys.toList()..sort())
      file: _sortedMap(result[file]!),
  });
}

bool _isPublic(Object symbol) => switch (symbol) {
  SymbolDoc(:final name) => !name.startsWith('_'),
  FunctionDoc(:final name) => !name.startsWith('_'),
  ProviderDoc(:final name) => !name.startsWith('_'),
  _ => false,
};

Map<String, Object> _symbolApi(SymbolDoc symbol) => {
  'kind': _ruleKind(symbol),
  if (symbol.kind != 'module_extension')
    'attributes': [for (final a in symbol.attributes) _attributeApi(a)],
  if (symbol.children.isNotEmpty)
    'tag_classes': {
      for (final child in symbol.children)
        child.name: [for (final a in child.attributes) _attributeApi(a)],
    },
};

Map<String, Object> _attributeApi(AttributeDoc attribute) => {
  'name': attribute.name,
  'type': attribute.type < _attributeTypes.length
      ? _attributeTypes[attribute.type]
      : 'UNKNOWN',
  'mandatory': attribute.mandatory,
  'default': attribute.defaultValue,
  'natively_defined': attribute.nativelyDefined,
};

Map<String, Object> _paramApi(ParamDoc param) => {
  'name': param.name,
  'kind': param.role < _paramRoles.length
      ? _paramRoles[param.role]
      : 'unspecified',
  'mandatory': param.mandatory,
  'default': param.defaultValue,
};

/// The words that mark an entry whose doc text starts with them, as
/// `docs/public_api_test.py` reads them.
const _statusWords = ['experimental', 'deprecated', 'beta'];

/// `experimental`, `deprecated`, `beta` or '' from the start of [doc].
///
/// A provider field's doc may start with its type (`depset[File]: Beta. ...`):
/// the word after the type counts too.
String apiStatus(String doc) {
  final String head = doc.trimLeft().replaceFirst(RegExp('^#+'), '').trimLeft();
  final RegExpMatch? typed = RegExp(r'^[\w\[\](), |]{1,40}:\s+')
      .firstMatch(head);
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
/// alone: `@rules_dart//dart:defs.bzl dart_library function`, `... param
/// srcs default=[]`, `... attr deps LABEL_LIST default=[]`, `... field
/// sources`, `... tag toolchain attr version STRING mandatory`. An entry
/// marked by its doc text, or whose symbol is, ends in `[experimental]`,
/// `[beta]` or `[deprecated]`. Attributes every rule has (`natively_defined`,
/// a rule's `name`) and names starting with `_` are left out. [repo] names the
/// module (`rules_dart`).
String emitApiText(List<ModuleDoc> modules, {required String repo}) {
  final lines = <String>{};
  for (final ModuleDoc module in modules.where((m) => _isPublicFile(m.file))) {
    final String file = module.file.startsWith('//')
        ? '@$repo${module.file}'
        : module.file;
    void add(String status, String text) =>
        lines.add(status.isEmpty ? '$file $text' : '$file $text [$status]');
    for (final SymbolDoc symbol in module.symbols.where(_isPublic)) {
      final String status = apiStatus(symbol.doc);
      add(status, '${symbol.name} ${symbol.kind}');
      for (final AttributeDoc a in symbol.attributes.where(_isOwnAttribute)) {
        add(_or(status, a.doc), '${symbol.name} attr ${_attributeLine(a)}');
      }
      for (final SymbolDoc tag in symbol.children) {
        final String tagStatus = _or(status, tag.doc);
        add(tagStatus, '${symbol.name} tag ${tag.name}');
        for (final AttributeDoc a in tag.attributes) {
          if (a.nativelyDefined || a.name.startsWith('_')) continue;
          add(
            _or(tagStatus, a.doc),
            '${symbol.name} tag ${tag.name} attr ${_attributeLine(a)}',
          );
        }
      }
    }
    for (final ProviderDoc provider in module.providers.where(_isPublic)) {
      final String status = apiStatus(provider.doc);
      add(status, '${provider.name} provider');
      provider.fields.forEach(
        (name, doc) => add(_or(status, doc), '${provider.name} field $name'),
      );
    }
    for (final FunctionDoc function in module.functions.where(_isPublic)) {
      final String status = apiStatus(function.doc);
      add(status, '${function.name} function');
      for (final ParamDoc p in function.params) {
        add(_or(status, p.doc), '${function.name} param ${_paramLine(p)}');
      }
    }
  }
  final List<String> sorted = lines.toList()..sort();
  return sorted.isEmpty ? '' : '${sorted.join('\n')}\n';
}

/// `name` (type NAME) is every rule's; native attributes are Bazel's.
bool _isOwnAttribute(AttributeDoc a) =>
    !a.nativelyDefined && !a.name.startsWith('_') && a.type != 1;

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

String _oneLine(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

String _attributeLine(AttributeDoc a) {
  final String type = a.type < _attributeTypes.length
      ? _attributeTypes[a.type]
      : 'UNKNOWN';
  return a.mandatory
      ? '${a.name} $type mandatory'
      : '${a.name} $type default=${_oneLine(a.defaultValue)}';
}

String _paramLine(ParamDoc p) => switch (p.role) {
  4 => '*${p.name}',
  5 => '**${p.name}',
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
