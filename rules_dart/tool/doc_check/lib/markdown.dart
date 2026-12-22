/// Renders per-file Markdown API reference pages and `README.md` index from
/// `starlark_doc_extract` `ModuleInfo` extracts, and checks them against
/// checked-in files and public `.bzl` coverage.
library;

import 'package:doc_check/emit.dart';
import 'package:doc_check/stardoc_model.dart';

const List<String> _attributeTypes = [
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

const List<String> _canonicalFileOrder = [
  '//dart:defs.bzl',
  '//dart:extensions.bzl',
  '//dart:providers.bzl',
  '//dart:toolchain.bzl',
  '//dart:repositories.bzl',
  '//dart:analyze.bzl',
  '//dart:utils.bzl',
  '//dart/pub:defs.bzl',
  '//dart/pub:extensions.bzl',
  '//dart/pub/plan:defs.bzl',
];

/// A rule, macro, or built-in target that receives `**kwargs` from a public macro.
class ForwardedRuleSpec {
  /// Creates a forwarding target reference.
  const new({
    required this.fileLabel,
    required this.symbolName,
    this.note = '',
  });

  /// The `.bzl` file label defining [symbolName], or empty when external/built-in.
  final String fileLabel;

  /// The rule, macro, or built-in method name receiving `**kwargs`.
  final String symbolName;

  /// Optional note shown when [fileLabel] is empty (external/built-in target).
  final String note;
}

/// Default forwarding map for `rules_dart` public `**kwargs` macros.
const Map<String, List<ForwardedRuleSpec>> defaultDartForwardedRules = {
  '//dart:defs.bzl#dart_library': [
    ForwardedRuleSpec(
      fileLabel: '//dart/private:dart_library.bzl',
      symbolName: 'dart_library',
    ),
  ],
  '//dart:defs.bzl#dart_binary': [
    ForwardedRuleSpec(
      fileLabel: '//dart/private:dart_binary.bzl',
      symbolName: 'dart_binary',
    ),
  ],
  '//dart:defs.bzl#dart_build_runner': [
    ForwardedRuleSpec(
      fileLabel: '//dart/build_runner/private:build_runner.bzl',
      symbolName: 'dart_build_runner_rule',
    ),
  ],
  '//dart:defs.bzl#dart_test': [
    ForwardedRuleSpec(
      fileLabel: '//dart/private:dart_test.bzl',
      symbolName: 'dart_test',
    ),
  ],
  '//dart:defs.bzl#dart_test_group': [
    ForwardedRuleSpec(
      fileLabel: '//dart/private:dart_test_group.bzl',
      symbolName: 'dart_group_test',
    ),
  ],
  '//dart:repositories.bzl#dart_register_toolchains': [
    ForwardedRuleSpec(
      fileLabel: '//dart:repositories.bzl',
      symbolName: 'dart_repositories',
    ),
  ],
  '//dart:utils.bzl#pinned_download': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'repository_ctx.download',
      note: 'Forwards keyword arguments to Bazel `repository_ctx.download` (for example `headers` or `auth`).',
    ),
  ],
  '//dart:utils.bzl#pinned_download_and_extract': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'repository_ctx.download_and_extract',
      note: 'Forwards keyword arguments to Bazel `repository_ctx.download_and_extract` (for example `strip_prefix` or `type`).',
    ),
  ],
  '//dart/pub/plan:defs.bzl#pub_plan_test': [
    ForwardedRuleSpec(
      fileLabel: '//dart/private:dart_test.bzl',
      symbolName: 'dart_test',
    ),
  ],
};

/// A runnable user-facing Bazel target listed on the API index page.
class RunnableTargetDoc {
  /// Creates a runnable target entry.
  const new({
    required this.label,
    required this.summary,
    required this.example,
  });

  /// Full Bazel target label.
  final String label;

  /// Short description of what the target does.
  final String summary;

  /// Example `bazel run` invocation.
  final String example;
}

/// Default runnable targets documented on `rules_dart/docs/api/README.md`.
const List<RunnableTargetDoc> defaultDartRunnableTargets = [
  RunnableTargetDoc(
    label: '@rules_dart//dart',
    summary: 'Runs the Dart CLI from the registered Dart SDK toolchain.',
    example: 'bazel run @rules_dart//dart -- --version',
  ),
  RunnableTargetDoc(
    label: '@rules_dart//dart/pub/plan:plan',
    summary:
        'Writes and checks the precomputed pub plan shipped with a lock file.',
    example: 'bazel run @rules_dart//dart/pub/plan -- write --lock pubspec.lock --out pub_plan.json',
  ),
];

/// A public Bazel build setting parsed from `docs/api.txt`.
class FlagDoc {
  /// Creates a flag entry.
  const new({
    required this.label,
    required this.kind,
    required this.defaultValue,
    required this.status,
  });

  /// Target label of the build setting.
  final String label;

  /// Rule kind (for example `bool_flag` or `string_flag`).
  final String kind;

  /// Default value recorded in `api.txt`.
  final String defaultValue;

  /// Stability marker (`experimental`, `beta`, `deprecated`, or empty).
  final String status;
}

/// Parses `flag ...` lines from `docs/api.txt`.
List<FlagDoc> parseApiFlags(String apiText) {
  final flags = <FlagDoc>[];
  for (final String rawLine in apiText.split('\n')) {
    final String line = rawLine.trim();
    if (!line.startsWith('flag ')) continue;
    final List<String> parts = line.split(' ');
    if (parts.length < 4) continue;
    var status = '';
    String defaultPart = parts.sublist(3).join(' ');
    final RegExpMatch? statusMatch = RegExp(
      r' \[(experimental|beta|deprecated)\]$',
    ).firstMatch(defaultPart);
    if (statusMatch != null) {
      status = statusMatch.group(1)!;
      defaultPart = defaultPart.substring(0, statusMatch.start);
    }
    if (defaultPart.startsWith('default=')) {
      defaultPart = defaultPart.substring('default='.length);
    }
    flags.add(
      FlagDoc(
        label: parts[1],
        kind: parts[2],
        defaultValue: defaultPart,
        status: status,
      ),
    );
  }
  flags.sort((a, b) => a.label.compareTo(b.label));
  return flags;
}

/// Returns the Markdown filename for a public `.bzl` label such as `//dart/pub:defs.bzl`.
String pageNameForLabel(String label) {
  var rest = label;
  if (rest.startsWith('//')) {
    rest = rest.substring(2);
  }
  if (rest.startsWith('dart:')) {
    rest = rest.substring('dart:'.length);
  } else if (rest.startsWith('dart/')) {
    rest = rest.substring('dart/'.length);
  }
  rest = rest.replaceAll(':', '_').replaceAll('/', '_');
  if (rest.endsWith('.bzl')) {
    rest = '${rest.substring(0, rest.length - '.bzl'.length)}.md';
  }
  return rest;
}

/// Returns whether a `.bzl` file at [relativePath] with [source] is public API
/// requiring a documentation page (has `visibility("public")`, is not a shim,
/// and is outside `private/`, `internal/`, `tests/`, and `test/`).
bool isPublicBzlSource(String relativePath, String source) {
  final String normalized = relativePath.replaceAll(r'\', '/');
  final List<String> segments = normalized.split('/');
  if (segments.any(
    (s) => s == 'private' || s == 'internal' || s == 'tests' || s == 'test',
  )) {
    return false;
  }
  final List<String> lines = source.split('\n');
  if (lines.any((l) => l.trim() == '# public-api: shim')) {
    return false;
  }
  return RegExp(
    r'^visibility\(\s*"public"\s*\)',
    multiLine: true,
  ).hasMatch(source);
}

/// Converts a relative path like `dart/pub/defs.bzl` into `//dart/pub:defs.bzl`.
String labelFromRelativePath(String relativePath) {
  final String normalized = relativePath.replaceAll(r'\', '/');
  final int slash = normalized.lastIndexOf('/');
  if (slash < 0) return '//:$normalized';
  return '//${normalized.substring(0, slash)}:${normalized.substring(slash + 1)}';
}

/// Returns whether [label] is a public non-private `.bzl` file.
bool isPublicExtractFile(String label) {
  final String pkg = label.contains(':')
      ? label.substring(0, label.lastIndexOf(':'))
      : label;
  return !pkg
      .split('/')
      .any((folder) => folder == 'private' || folder == 'internal');
}

/// Checks that every non-native public attribute of [modules] and every
/// referenced forwarded rule has non-empty documentation text.
List<String> findMissingAttributeDocs(
  List<ModuleDoc> modules, {
  Map<String, List<ForwardedRuleSpec>> forwardedRules =
      defaultDartForwardedRules,
}) {
  final errors = <String>[];
  final Map<String, SymbolDoc> privateSymbols = _indexSymbols(modules);
  for (final m in modules) {
    if (!isPublicExtractFile(m.file)) continue;
    for (final SymbolDoc s in m.symbols) {
      if (s.name.startsWith('_')) continue;
      _checkSymbolAttrDocs(m.file, s, errors);
    }
    for (final FunctionDoc f in m.functions) {
      if (f.name.startsWith('_')) continue;
      final bool hasKwargs = f.params.any((p) => p.role == 5);
      if (!hasKwargs) continue;
      final key = '${m.file}#${f.name}';
      final List<ForwardedRuleSpec>? specs = forwardedRules[key];
      if (specs == null) {
        errors.add(
          '$key: macro takes **kwargs but has no forwarded rule mapping',
        );
        continue;
      }
      for (final ForwardedRuleSpec spec in specs) {
        if (spec.fileLabel.isEmpty) continue;
        final SymbolDoc? target =
            privateSymbols['${spec.fileLabel}#${spec.symbolName}'];
        if (target == null) {
          errors.add(
            '$key: missing extract for forwarded rule ${spec.fileLabel}#${spec.symbolName}',
          );
          continue;
        }
        _checkSymbolAttrDocs(spec.fileLabel, target, errors);
      }
    }
  }
  errors.sort();
  return errors;
}

void _checkSymbolAttrDocs(
  String fileLabel,
  SymbolDoc symbol,
  List<String> errors,
) {
  for (final AttributeDoc attr in symbol.attributes) {
    if (attr.nativelyDefined || attr.name.startsWith('_')) continue;
    if (attr.doc.trim().isEmpty) {
      errors.add(
        '$fileLabel:${symbol.name}.${attr.name}: missing attribute doc',
      );
    }
  }
  for (final SymbolDoc tag in symbol.children) {
    for (final AttributeDoc attr in tag.attributes) {
      if (attr.nativelyDefined || attr.name.startsWith('_')) continue;
      if (attr.doc.trim().isEmpty) {
        errors.add(
          '$fileLabel:${symbol.name}.${tag.name}.${attr.name}: missing tag attribute doc',
        );
      }
    }
  }
}

/// Renders all API reference files (`README.md` + one `<page>.md` per public `.bzl`).
///
/// Throws [FormatException] if a `**kwargs` macro is unmapped, a forwarded rule
/// extract is missing, or a public attribute has empty documentation text.
Map<String, String> renderApiDocs(
  List<ModuleDoc> modules, {
  required String repo,
  String apiText = '',
  List<RunnableTargetDoc> runnableTargets = defaultDartRunnableTargets,
  Map<String, List<ForwardedRuleSpec>> forwardedRules =
      defaultDartForwardedRules,
  String moduleTitle = 'rules_dart',
}) {
  final List<String> missingDocs = findMissingAttributeDocs(
    modules,
    forwardedRules: forwardedRules,
  );
  if (missingDocs.isNotEmpty) {
    throw FormatException(
      'Documentation gaps in API reference:\n${missingDocs.join('\n')}',
    );
  }

  final List<ModuleDoc> publicModules = [
    for (final m in modules)
      if (isPublicExtractFile(m.file)) m,
  ]..sort((a, b) => a.file.compareTo(b.file));

  final Map<String, SymbolDoc> allSymbols = _indexSymbols(modules);
  final Map<String, String> canonicalByIdentity = _resolveCanonicalFiles(
    publicModules,
  );

  final out = <String, String>{};
  final indexEntries = <_IndexEntry>[];
  final fileSummaries = <({String label, String page, String summary})>[];

  for (final module in publicModules) {
    final String page = pageNameForLabel(module.file);
    final displayLabel = '@$repo${module.file}';
    fileSummaries.add((
      label: displayLabel,
      page: page,
      summary: _firstSentence(module.doc),
    ));
    out[page] = _renderModulePage(
      module: module,
      repo: repo,
      displayLabel: displayLabel,
      page: page,
      allSymbols: allSymbols,
      canonicalByIdentity: canonicalByIdentity,
      forwardedRules: forwardedRules,
      indexEntries: indexEntries,
    );
  }

  out['README.md'] = _renderIndexPage(
    moduleTitle: moduleTitle,
    repo: repo,
    fileSummaries: fileSummaries,
    indexEntries: indexEntries,
    runnableTargets: runnableTargets,
    flags: parseApiFlags(apiText),
  );
  return {
    for (final MapEntry<String, String> entry in out.entries)
      entry.key: '${entry.value.trimRight()}\n',
  };
}

Map<String, SymbolDoc> _indexSymbols(List<ModuleDoc> modules) {
  final map = <String, SymbolDoc>{};
  for (final m in modules) {
    for (final SymbolDoc s in m.symbols) {
      map['${m.file}#${s.name}'] = s;
    }
  }
  return map;
}

Map<String, String> _resolveCanonicalFiles(List<ModuleDoc> publicModules) {
  final Set<String> publicFiles = {for (final m in publicModules) m.file};
  final candidates = <String, Set<String>>{};
  final originFiles = <String, String>{};

  void record(
    String kindGroup,
    String name,
    OriginKey? origin,
    String moduleFile,
  ) {
    if (name.startsWith('_')) return;
    final key = '$kindGroup:$name';
    candidates.putIfAbsent(key, () => <String>{}).add(moduleFile);
    final String originFile = origin?.file ?? '';
    if (originFile.isNotEmpty && publicFiles.contains(originFile)) {
      originFiles.putIfAbsent(key, () => originFile);
    }
  }

  for (final m in publicModules) {
    for (final SymbolDoc s in m.symbols) {
      record('symbol', s.name, s.origin, m.file);
    }
    for (final ProviderDoc p in m.providers) {
      record('provider', p.name, p.origin, m.file);
    }
    for (final FunctionDoc f in m.functions) {
      record('function', f.name, f.origin, m.file);
    }
  }

  final canonical = <String, String>{};
  for (final MapEntry<String, Set<String>> entry in candidates.entries) {
    final String key = entry.key;
    final Set<String> files = entry.value;
    final String? direct = originFiles[key];
    if (direct != null && files.contains(direct)) {
      canonical[key] = direct;
      continue;
    }
    String? chosen;
    for (final String preferred in _canonicalFileOrder) {
      if (files.contains(preferred)) {
        chosen = preferred;
        break;
      }
    }
    if (chosen == null) {
      final List<String> sorted = files.toList()..sort();
      chosen = sorted.first;
    }
    canonical[key] = chosen;
  }
  return canonical;
}

class _IndexEntry {
  const new({
    required this.name,
    required this.kind,
    required this.status,
    required this.fileLabel,
    required this.page,
    required this.anchor,
    required this.summary,
  });

  final String name;
  final String kind;
  final String status;
  final String fileLabel;
  final String page;
  final String anchor;
  final String summary;
}

String _renderModulePage({
  required ModuleDoc module,
  required String repo,
  required String displayLabel,
  required String page,
  required Map<String, SymbolDoc> allSymbols,
  required Map<String, String> canonicalByIdentity,
  required Map<String, List<ForwardedRuleSpec>> forwardedRules,
  required List<_IndexEntry> indexEntries,
}) {
  final buf = StringBuffer();
  buf.writeln('# `$displayLabel`');
  buf.writeln();
  buf.writeln('[API reference](README.md)');
  buf.writeln();
  if (module.doc.trim().isNotEmpty) {
    buf.writeln(module.doc.trim());
    buf.writeln();
  }

  final List<SymbolDoc> symbols = [
    for (final s in module.symbols)
      if (!s.name.startsWith('_')) s,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final List<ProviderDoc> providers = [
    for (final p in module.providers)
      if (!p.name.startsWith('_')) p,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final List<FunctionDoc> functions = [
    for (final f in module.functions)
      if (!f.name.startsWith('_')) f,
  ]..sort((a, b) => a.name.compareTo(b.name));

  final tocNames = <String>[
    for (final s in symbols) s.name,
    for (final p in providers) p.name,
    for (final f in functions) f.name,
  ];
  if (tocNames.isNotEmpty) {
    buf.writeln('## Contents');
    buf.writeln();
    for (final name in tocNames) {
      buf.writeln('- [`$name`](#${_githubAnchor(name)})');
    }
    buf.writeln();
  }

  for (final symbol in symbols) {
    final String canonicalFile = canonicalByIdentity['symbol:${symbol.name}']!;
    final String kindLabel = _symbolKindDisplay(symbol);
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: symbol.name,
        kindLabel: kindLabel,
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(symbol.doc);
    indexEntries.add(
      _IndexEntry(
        name: symbol.name,
        kind: kindLabel.toLowerCase(),
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(symbol.name),
        summary: _firstSentence(symbol.doc),
      ),
    );
    _writeSymbolSection(buf, symbol, displayLabel, status);
  }

  for (final provider in providers) {
    final String canonicalFile =
        canonicalByIdentity['provider:${provider.name}']!;
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: provider.name,
        kindLabel: 'Provider',
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(provider.doc);
    indexEntries.add(
      _IndexEntry(
        name: provider.name,
        kind: 'provider',
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(provider.name),
        summary: _firstSentence(provider.doc),
      ),
    );
    _writeProviderSection(buf, provider, displayLabel, status);
  }

  for (final fn in functions) {
    final String canonicalFile = canonicalByIdentity['function:${fn.name}']!;
    final List<ForwardedRuleSpec>? specs =
        forwardedRules['${module.file}#${fn.name}'];
    final bool isMacro = specs != null || fn.params.any((p) => p.role == 5);
    final kindLabel = isMacro ? 'Macro' : 'Function';
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: fn.name,
        kindLabel: kindLabel,
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(fn.doc);
    indexEntries.add(
      _IndexEntry(
        name: fn.name,
        kind: kindLabel.toLowerCase(),
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(fn.name),
        summary: _firstSentence(fn.doc),
      ),
    );
    _writeFunctionSection(
      buf,
      fn,
      displayLabel: displayLabel,
      kindLabel: kindLabel,
      status: status,
      forwardedSpecs: specs ?? const [],
      allSymbols: allSymbols,
    );
  }

  return buf.toString();
}

void _writeReexport(
  StringBuffer buf, {
  required String name,
  required String kindLabel,
  required String repo,
  required String canonicalFile,
}) {
  final String canonicalPage = pageNameForLabel(canonicalFile);
  final String anchor = _githubAnchor(name);
  buf.writeln('## `$name`');
  buf.writeln();
  buf.writeln(
    '*$kindLabel* — Re-exported from [`@$repo$canonicalFile`]($canonicalPage#$anchor).',
  );
  buf.writeln();
}

void _writeSymbolSection(
  StringBuffer buf,
  SymbolDoc symbol,
  String displayLabel,
  String status,
) {
  buf.writeln('## `${symbol.name}`');
  buf.writeln();
  final String kindLabel = _symbolKindDisplay(symbol);
  buf.writeln(_kindBadgeLine(kindLabel, status));
  buf.writeln();
  buf.writeln('```starlark');
  if (symbol.kind == 'module_extension') {
    buf.writeln(
      '${symbol.name} = use_extension("$displayLabel", "${symbol.name}")',
    );
  } else {
    buf.writeln('load("$displayLabel", "${symbol.name}")');
  }
  buf.writeln('```');
  buf.writeln();
  if (symbol.doc.trim().isNotEmpty) {
    buf.writeln(symbol.doc.trim());
    buf.writeln();
  }
  if (symbol.attributes.isNotEmpty) {
    _writeAttributeTable(buf, 'Attributes', symbol.attributes);
  }
  for (final SymbolDoc tag in symbol.children) {
    buf.writeln('### `${symbol.name}.${tag.name}`');
    buf.writeln();
    if (tag.doc.trim().isNotEmpty) {
      buf.writeln(tag.doc.trim());
      buf.writeln();
    }
    if (tag.attributes.isNotEmpty) {
      _writeAttributeTable(buf, 'Attributes', tag.attributes);
    }
  }
}

void _writeProviderSection(
  StringBuffer buf,
  ProviderDoc provider,
  String displayLabel,
  String status,
) {
  buf.writeln('## `${provider.name}`');
  buf.writeln();
  buf.writeln(_kindBadgeLine('Provider', status));
  buf.writeln();
  buf.writeln('```starlark');
  buf.writeln('load("$displayLabel", "${provider.name}")');
  buf.writeln('```');
  buf.writeln();
  if (provider.doc.trim().isNotEmpty) {
    buf.writeln(provider.doc.trim());
    buf.writeln();
  }
  if (provider.fields.isNotEmpty) {
    buf.writeln('### Fields');
    buf.writeln();
    buf.writeln('| Field | Description |');
    buf.writeln('| --- | --- |');
    for (final MapEntry<String, String> entry in provider.fields.entries) {
      buf.writeln('| `${entry.key}` | ${_tableCell(entry.value)} |');
    }
    buf.writeln();
  }
}

void _writeFunctionSection(
  StringBuffer buf,
  FunctionDoc fn, {
  required String displayLabel,
  required String kindLabel,
  required String status,
  required List<ForwardedRuleSpec> forwardedSpecs,
  required Map<String, SymbolDoc> allSymbols,
}) {
  buf.writeln('## `${fn.name}`');
  buf.writeln();
  buf.writeln(_kindBadgeLine(kindLabel, status));
  buf.writeln();
  buf.writeln('```starlark');
  buf.writeln('load("$displayLabel", "${fn.name}")');
  buf.writeln();
  buf.writeln('${fn.name}(${_formatParamsSignature(fn.params)})');
  buf.writeln('```');
  buf.writeln();
  if (fn.doc.trim().isNotEmpty) {
    buf.writeln(fn.doc.trim());
    buf.writeln();
  }
  if (fn.params.isNotEmpty) {
    buf.writeln('### Parameters');
    buf.writeln();
    buf.writeln('| Parameter | Required | Default | Description |');
    buf.writeln('| --- | --- | --- | --- |');
    for (final ParamDoc p in fn.params) {
      final String name = switch (p.role) {
        4 => '*${p.name}',
        5 => '**${p.name}',
        _ => p.name,
      };
      final requiredCell = p.mandatory ? 'Yes' : 'No';
      final defaultCell = p.mandatory || p.defaultValue.isEmpty
          ? '—'
          : '`${_oneLine(p.defaultValue)}`';
      buf.writeln(
        '| `$name` | $requiredCell | $defaultCell | ${_tableCell(p.doc)} |',
      );
    }
    buf.writeln();
  }
  if (fn.returnDoc.trim().isNotEmpty) {
    buf.writeln('### Returns');
    buf.writeln();
    buf.writeln(fn.returnDoc.trim());
    buf.writeln();
  }
  if (forwardedSpecs.isNotEmpty) {
    final Set<String> paramNames = {for (final p in fn.params) p.name};
    final List<AttributeDoc> merged = _mergeForwardedAttrs(
      forwardedSpecs,
      allSymbols,
      excludeNames: paramNames,
    );
    final List<ForwardedRuleSpec> ruleSpecs = [
      for (final s in forwardedSpecs)
        if (s.fileLabel.isNotEmpty) s,
    ];
    final List<ForwardedRuleSpec> externalSpecs = [
      for (final s in forwardedSpecs)
        if (s.fileLabel.isEmpty) s,
    ];
    buf.writeln('### Attributes forwarded via `**kwargs`');
    buf.writeln();
    if (ruleSpecs.isNotEmpty) {
      final String targets = ruleSpecs
          .map((s) => '`${s.symbolName}`')
          .join(', ');
      buf.writeln('Forwards keyword arguments to $targets.');
      buf.writeln();
    }
    for (final ext in externalSpecs) {
      buf.writeln(
        ext.note.isNotEmpty
            ? ext.note
            : 'Forwards keyword arguments to `${ext.symbolName}`.',
      );
      buf.writeln();
    }
    if (merged.isNotEmpty) {
      _writeAttributeTable(buf, '', merged);
    }
  }
}

List<AttributeDoc> _mergeForwardedAttrs(
  List<ForwardedRuleSpec> specs,
  Map<String, SymbolDoc> allSymbols, {
  required Set<String> excludeNames,
}) {
  final byName = <String, AttributeDoc>{};
  for (final spec in specs) {
    final SymbolDoc? target =
        allSymbols['${spec.fileLabel}#${spec.symbolName}'];
    if (target == null) continue;
    for (final AttributeDoc attr in target.attributes) {
      if (attr.name.startsWith('_')) continue;
      if (attr.nativelyDefined && attr.name != 'name') continue;
      if (excludeNames.contains(attr.name)) continue;
      byName.putIfAbsent(attr.name, () => attr);
    }
  }
  final List<AttributeDoc> result = byName.values.toList()
    ..sort((a, b) {
      if (a.name == 'name' && b.name != 'name') return -1;
      if (b.name == 'name' && a.name != 'name') return 1;
      if (a.mandatory != b.mandatory) return a.mandatory ? -1 : 1;
      return a.name.compareTo(b.name);
    });
  return result;
}

void _writeAttributeTable(
  StringBuffer buf,
  String heading,
  List<AttributeDoc> attributes,
) {
  final List<AttributeDoc> visible =
      [
        for (final a in attributes)
          if (!a.name.startsWith('_') &&
              (!a.nativelyDefined || a.name == 'name'))
            a,
      ]..sort((a, b) {
        if (a.name == 'name' && b.name != 'name') return -1;
        if (b.name == 'name' && a.name != 'name') return 1;
        if (a.mandatory != b.mandatory) return a.mandatory ? -1 : 1;
        return a.name.compareTo(b.name);
      });
  if (visible.isEmpty) return;
  if (heading.isNotEmpty) {
    buf.writeln('### $heading');
    buf.writeln();
  }
  buf.writeln('| Attribute | Type | Mandatory | Default | Description |');
  buf.writeln('| --- | --- | --- | --- | --- |');
  for (final a in visible) {
    final String typeName = a.type < _attributeTypes.length
        ? _attributeTypes[a.type]
        : 'UNKNOWN';
    final mandatoryCell = a.mandatory ? 'Yes' : 'No';
    final defaultCell = a.mandatory || a.defaultValue.isEmpty
        ? '—'
        : '`${_oneLine(a.defaultValue)}`';
    buf.writeln(
      '| `${a.name}` | `$typeName` | $mandatoryCell | $defaultCell | ${_tableCell(a.doc)} |',
    );
  }
  buf.writeln();
}

String _renderIndexPage({
  required String moduleTitle,
  required String repo,
  required List<({String label, String page, String summary})> fileSummaries,
  required List<_IndexEntry> indexEntries,
  required List<RunnableTargetDoc> runnableTargets,
  required List<FlagDoc> flags,
}) {
  final buf = StringBuffer();
  buf.writeln('# `$moduleTitle` API reference');
  buf.writeln();
  buf.writeln(
    'Generated from `starlark_doc_extract` metadata. [Back to $moduleTitle README](../../README.md).',
  );
  buf.writeln();
  buf.writeln(
    'Regenerate with `bazel run //docs:render_api_docs` inside `$moduleTitle/`.',
  );
  buf.writeln();

  buf.writeln('## Files');
  buf.writeln();
  buf.writeln('| File | Summary |');
  buf.writeln('| --- | --- |');
  for (final f in fileSummaries) {
    buf.writeln('| [`${f.label}`](${f.page}) | ${_tableCell(f.summary)} |');
  }
  buf.writeln();

  if (runnableTargets.isNotEmpty) {
    buf.writeln('## Runnable targets');
    buf.writeln();
    buf.writeln('| Target | Purpose | Example |');
    buf.writeln('| --- | --- | --- |');
    for (final t in runnableTargets) {
      buf.writeln(
        '| `${t.label}` | ${_tableCell(t.summary)} | `${t.example}` |',
      );
    }
    buf.writeln();
  }

  if (flags.isNotEmpty) {
    buf.writeln('## Flags');
    buf.writeln();
    buf.writeln('| Flag | Kind | Default | Status |');
    buf.writeln('| --- | --- | --- | --- |');
    for (final f in flags) {
      final String status = f.status.isEmpty ? 'stable' : f.status;
      buf.writeln(
        '| `${f.label}` | `${f.kind}` | `${f.defaultValue}` | $status |',
      );
    }
    buf.writeln();
  }

  final sortedSymbols = [...indexEntries]
    ..sort((a, b) {
      final int byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.fileLabel.compareTo(b.fileLabel);
    });
  buf.writeln('## Symbols');
  buf.writeln();
  buf.writeln('| Symbol | Kind | File | Summary |');
  buf.writeln('| --- | --- | --- | --- |');
  for (final s in sortedSymbols) {
    final String kindCell = s.status.isEmpty
        ? s.kind
        : '${s.kind} (${s.status})';
    buf.writeln(
      '| [`${s.name}`](${s.page}#${s.anchor}) | $kindCell | `${s.fileLabel}` | ${_tableCell(s.summary)} |',
    );
  }
  buf.writeln();
  return buf.toString();
}

String _symbolKindDisplay(SymbolDoc s) {
  if (s.kind == 'rule') {
    if (s.isTest) return 'Test rule';
    if (s.isExecutable) return 'Executable rule';
    return 'Rule';
  }
  return switch (s.kind) {
    'macro' => 'Macro',
    'aspect' => 'Aspect',
    'repository_rule' => 'Repository rule',
    'module_extension' => 'Module extension',
    _ => s.kind,
  };
}

String _kindBadgeLine(String kindLabel, String status) {
  if (status.isEmpty) return '*$kindLabel*';
  final String label = switch (status) {
    'experimental' => 'Experimental',
    'beta' => 'Beta',
    'deprecated' => 'Deprecated',
    _ => status,
  };
  return '*$kindLabel* · **$label**';
}

String _formatParamsSignature(List<ParamDoc> params) {
  final parts = <String>[];
  for (final p in params) {
    if (p.role == 4) {
      parts.add('*${p.name}');
    } else if (p.role == 5) {
      parts.add('**${p.name}');
    } else if (p.mandatory || p.defaultValue.isEmpty) {
      parts.add(p.name);
    } else {
      parts.add('${p.name} = ${_oneLine(p.defaultValue)}');
    }
  }
  return parts.join(', ');
}

String _oneLine(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

String _tableCell(String value) {
  final String collapsed = _oneLine(value);
  if (collapsed.isEmpty) return '—';
  return collapsed.replaceAll('|', r'\|');
}

String _githubAnchor(String name) =>
    name.toLowerCase().replaceAll(RegExp('[^a-z0-9_-]+'), '-');

String _firstSentence(String doc) {
  final String trimmed = doc.trim();
  if (trimmed.isEmpty) return '';
  final String firstPara = trimmed.split(RegExp(r'\r?\n\s*\r?\n')).first;
  String oneLine = _oneLine(firstPara);
  final RegExpMatch? prefix = RegExp(
    r'^(?:Experimental|Beta|Deprecated)\.\s+',
    caseSensitive: false,
  ).firstMatch(oneLine);
  if (prefix != null) {
    oneLine = oneLine.substring(prefix.end);
  }
  var inBackticks = false;
  for (var i = 0; i < oneLine.length; i++) {
    final int code = oneLine.codeUnitAt(i);
    if (code == 96) {
      inBackticks = !inBackticks;
      continue;
    }
    if (!inBackticks && code == 46) {
      final atEnd = i + 1 == oneLine.length;
      final bool beforeSpace = !atEnd && oneLine.codeUnitAt(i + 1) == 32;
      if (atEnd || beforeSpace) {
        final String prefix = oneLine.substring(0, i + 1);
        if (!prefix.endsWith('e.g.') && !prefix.endsWith('i.e.')) {
          return prefix;
        }
      }
    }
  }
  return oneLine;
}
