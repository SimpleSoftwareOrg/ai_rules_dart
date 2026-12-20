/// Byte-preserving JSON-with-comments (JSONC) parser and surgical editor for VS Code config files.
library;

import 'dart:convert';

/// Result of merging `flutter_dev` launch configurations into `.vscode/launch.json`.
class LaunchMergeResult {
  /// Creates a merge outcome.
  const LaunchMergeResult({
    required this.content,
    required this.valid,
    required this.changed,
  });

  /// Resulting file contents (`existingContent` when unchanged or invalid).
  final String content;

  /// False when an existing file could not be parsed as a VS Code launch object.
  final bool valid;

  /// True when [content] differs from the prior file contents.
  final bool changed;
}

/// Result of merging recommended settings into `.vscode/settings.json`.
class SettingsMergeResult {
  /// Creates a settings merge outcome.
  const SettingsMergeResult({
    required this.content,
    required this.valid,
    required this.changed,
    required this.keptKeys,
    required this.addedKeys,
  });

  /// Resulting file contents.
  final String content;

  /// False when an existing file could not be parsed as a JSON object.
  final bool valid;

  /// True when [content] differs from the prior file contents.
  final bool changed;

  /// Recommended keys already present in the file (never modified).
  final List<String> keptKeys;

  /// Recommended keys inserted into the file.
  final List<String> addedKeys;
}

/// Merges [desiredConfigs] into an existing `.vscode/launch.json` [existingContent], replacing only
/// configurations whose `"name"` starts with `'flutter_dev'` while keeping all user entries and
/// comments byte-for-byte.
LaunchMergeResult mergeVscodeLaunchJson(
  String? existingContent,
  List<Map<String, Object?>> desiredConfigs,
) {
  if (existingContent == null) {
    final String formatted = const JsonEncoder.withIndent('  ').convert(
      <String, Object?>{
        'version': '0.2.0',
        'configurations': desiredConfigs,
      },
    );
    return LaunchMergeResult(
      content: '$formatted\n',
      valid: true,
      changed: true,
    );
  }
  final Map<String, Object?>? decoded = _decodeJsoncObject(existingContent);
  if (decoded == null) {
    return LaunchMergeResult(
      content: existingContent,
      valid: false,
      changed: false,
    );
  }
  final Object? rawConfigs = decoded['configurations'];
  if (rawConfigs != null && rawConfigs is! List<Object?>) {
    return LaunchMergeResult(
      content: existingContent,
      valid: false,
      changed: false,
    );
  }
  if (rawConfigs is List<Object?> &&
      rawConfigs.any((Object? e) => e is! Map<String, Object?>)) {
    return LaunchMergeResult(
      content: existingContent,
      valid: false,
      changed: false,
    );
  }

  final _ObjectSpan root = _scanRootObject(existingContent);
  final _PropertySpan? configsProp = root.properties
      .cast<_PropertySpan?>()
      .firstWhere(
        (_PropertySpan? p) => p!.key == 'configurations',
        orElse: () => null,
      );

  if (configsProp == null) {
    if (desiredConfigs.isEmpty) {
      return LaunchMergeResult(
        content: existingContent,
        valid: true,
        changed: false,
      );
    }
    final String updated = _insertObjectEntries(
      existingContent,
      root,
      <MapEntry<String, Object?>>[
        MapEntry<String, Object?>('configurations', desiredConfigs),
      ],
    );
    return LaunchMergeResult(
      content: updated,
      valid: true,
      changed: updated != existingContent,
    );
  }

  final _ArraySpan? arraySpan = _scanArray(
    existingContent,
    configsProp.valueStart,
    configsProp.valueEnd,
  );
  if (arraySpan == null) {
    return LaunchMergeResult(
      content: existingContent,
      valid: false,
      changed: false,
    );
  }

  final ownedIndices = <int>[];
  final ownedDecoded = <Map<String, Object?>>[];
  final keptElements = <_ArrayElementSpan>[];
  for (var i = 0; i < arraySpan.elements.length; i++) {
    final _ArrayElementSpan el = arraySpan.elements[i];
    final Map<String, Object?>? obj = _decodeJsoncObject(
      existingContent.substring(el.start, el.end),
    );
    if (obj == null) {
      return LaunchMergeResult(
        content: existingContent,
        valid: false,
        changed: false,
      );
    }
    final Object? name = obj['name'];
    if (name is String && name.startsWith('flutter_dev')) {
      ownedIndices.add(i);
      ownedDecoded.add(obj);
    } else {
      keptElements.add(el);
    }
  }

  if (_jsonListEquals(ownedDecoded, desiredConfigs)) {
    return LaunchMergeResult(
      content: existingContent,
      valid: true,
      changed: false,
    );
  }

  // Collect surgical edits. Never touch comments or kept elements.
  final edits = <_TextEdit>[];
  for (final idx in ownedIndices) {
    final _ArrayElementSpan el = arraySpan.elements[idx];
    edits.add(_removeArrayElementEdit(existingContent, el));
  }

  if (desiredConfigs.isNotEmpty) {
    final String elemIndent = _detectArrayElementIndent(
      existingContent,
      arraySpan,
      root,
    );
    final int closeLineIndentStart = _horizontalStart(
      existingContent,
      arraySpan.closeIndex,
    );
    final String closeIndent = existingContent.substring(
      closeLineIndentStart,
      arraySpan.closeIndex,
    );

    final _ArrayElementSpan? lastKeptNeedingComma =
        keptElements.isNotEmpty && keptElements.last.commaEnd == null
        ? keptElements.last
        : null;

    final String formattedEntries = desiredConfigs
        .map((Map<String, Object?> c) => _formatIndentedJson(c, elemIndent))
        .join(',\n');

    final bool insertOnNewLine =
        _hasOnlyWhitespaceBeforeOnLine(existingContent, arraySpan.closeIndex) &&
        closeLineIndentStart > arraySpan.openIndex;
    final String insertion;
    final int insertOffset;
    if (keptElements.isEmpty && insertOnNewLine) {
      // Check if between '[' and closeLineIndentStart there is already a newline.
      final bool hasNewlineAfterOpen = existingContent
          .substring(arraySpan.openIndex + 1, closeLineIndentStart)
          .contains('\n');
      insertOffset = closeLineIndentStart;
      insertion =
          '${hasNewlineAfterOpen ? '' : '\n'}$formattedEntries\n$closeIndent';
    } else if (insertOnNewLine) {
      insertOffset = closeLineIndentStart;
      insertion = '$formattedEntries\n$closeIndent';
    } else {
      insertOffset = arraySpan.closeIndex;
      insertion = '\n$formattedEntries\n$closeIndent';
    }
    if (lastKeptNeedingComma != null &&
        lastKeptNeedingComma.end == insertOffset) {
      edits.add(_TextEdit(insertOffset, insertOffset, ',$insertion'));
    } else {
      if (lastKeptNeedingComma != null) {
        edits.add(
          _TextEdit(
            lastKeptNeedingComma.end,
            lastKeptNeedingComma.end,
            ',',
          ),
        );
      }
      edits.add(_TextEdit(insertOffset, insertOffset, insertion));
    }
  }

  final String updated = _applyEdits(existingContent, edits);
  return LaunchMergeResult(
    content: updated,
    valid: true,
    changed: updated != existingContent,
  );
}

/// Merges [recommended] keys into an existing `.vscode/settings.json` [existingContent] without
/// altering any existing keys, values, comments, or formatting.
SettingsMergeResult mergeVscodeSettingsJson(
  String? existingContent,
  Map<String, Object?> recommended,
) {
  if (existingContent == null) {
    final formatted =
        '${const JsonEncoder.withIndent('  ').convert(recommended)}\n';
    return SettingsMergeResult(
      content: formatted,
      valid: true,
      changed: true,
      keptKeys: const <String>[],
      addedKeys: recommended.keys.toList(),
    );
  }
  final Map<String, Object?>? decoded = _decodeJsoncObject(existingContent);
  if (decoded == null) {
    return SettingsMergeResult(
      content: existingContent,
      valid: false,
      changed: false,
      keptKeys: const <String>[],
      addedKeys: const <String>[],
    );
  }

  final _ObjectSpan root = _scanRootObject(existingContent);
  final existingKeys = <String>{for (final p in root.properties) p.key};
  final kept = <String>[];
  final missing = <MapEntry<String, Object?>>[];
  for (final MapEntry<String, Object?> e in recommended.entries) {
    if (existingKeys.contains(e.key)) {
      kept.add(e.key);
    } else {
      missing.add(e);
    }
  }
  if (missing.isEmpty) {
    return SettingsMergeResult(
      content: existingContent,
      valid: true,
      changed: false,
      keptKeys: kept,
      addedKeys: const <String>[],
    );
  }

  final String updated = _insertObjectEntries(existingContent, root, missing);
  return SettingsMergeResult(
    content: updated,
    valid: true,
    changed: updated != existingContent,
    keptKeys: kept,
    addedKeys: <String>[for (final e in missing) e.key],
  );
}

/// Decodes a JSONC object string, returning null on syntax error or non-object root.
Map<String, Object?>? _decodeJsoncObject(String source) {
  try {
    final Object? value = jsonDecode(
      stripJsonCommentsAndTrailingCommas(source),
    );
    return value is Map<String, Object?> ? value : null;
  } on FormatException {
    return null;
  }
}

/// Strips `//` line comments, `/* */` block comments, and trailing commas before `}` or `]`
/// while preserving string literals verbatim.
String stripJsonCommentsAndTrailingCommas(String source) {
  final noComments = StringBuffer();
  var i = 0;
  while (i < source.length) {
    final String ch = source[i];
    if (ch == '"') {
      final int end = _scanStringEnd(source, i);
      noComments.write(source.substring(i, end));
      i = end;
      continue;
    }
    if (ch == '/' && i + 1 < source.length && source[i + 1] == '/') {
      i += 2;
      while (i < source.length && source[i] != '\n') {
        i++;
      }
      continue;
    }
    if (ch == '/' && i + 1 < source.length && source[i + 1] == '*') {
      i += 2;
      while (i + 1 < source.length &&
          !(source[i] == '*' && source[i + 1] == '/')) {
        if (source[i] == '\n') noComments.write('\n');
        i++;
      }
      if (i + 1 >= source.length) {
        throw const FormatException('Unterminated block comment');
      }
      i += 2;
      continue;
    }
    noComments.write(ch);
    i++;
  }

  final text = noComments.toString();
  final out = StringBuffer();
  i = 0;
  while (i < text.length) {
    final String ch = text[i];
    if (ch == '"') {
      final int end = _scanStringEnd(text, i);
      out.write(text.substring(i, end));
      i = end;
      continue;
    }
    if (ch == ',') {
      final int j = _skipTrailingCommaWhitespace(text, i + 1);
      if (j < text.length && (text[j] == '}' || text[j] == ']')) {
        i++;
        continue;
      }
    }
    out.write(ch);
    i++;
  }
  return out.toString();
}

int _skipTrailingCommaWhitespace(String text, int start) {
  var j = start;
  while (j < text.length && _isWhitespace(text[j])) {
    j++;
  }
  return j;
}

int _scanStringEnd(String s, int quoteIndex) {
  int i = quoteIndex + 1;
  while (i < s.length) {
    final String ch = s[i];
    if (ch == r'\') {
      i += 2;
      continue;
    }
    if (ch == '"') return i + 1;
    i++;
  }
  return s.length;
}

bool _isWhitespace(String ch) =>
    ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n';

bool _isHorizontalWhitespace(String ch) => ch == ' ' || ch == '\t';

int _skipIgnorable(String s, int index) {
  var i = index;
  while (i < s.length) {
    final String ch = s[i];
    if (_isWhitespace(ch)) {
      i++;
      continue;
    }
    if (ch == '/' && i + 1 < s.length && s[i + 1] == '/') {
      i += 2;
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    if (ch == '/' && i + 1 < s.length && s[i + 1] == '*') {
      i += 2;
      while (i + 1 < s.length && !(s[i] == '*' && s[i + 1] == '/')) {
        i++;
      }
      i = i + 1 < s.length ? i + 2 : s.length;
      continue;
    }
    break;
  }
  return i;
}

int _scanValueEnd(String s, int start) {
  var i = start;
  if (i >= s.length) return i;
  final String ch = s[i];
  if (ch == '"') return _scanStringEnd(s, i);
  if (ch == '{' || ch == '[') {
    final close = ch == '{' ? '}' : ']';
    var depth = 0;
    while (i < s.length) {
      final String c = s[i];
      if (c == '"') {
        i = _scanStringEnd(s, i);
        continue;
      }
      if (c == '/' &&
          i + 1 < s.length &&
          (s[i + 1] == '/' || s[i + 1] == '*')) {
        i = _skipIgnorable(s, i);
        continue;
      }
      if (c == ch) {
        depth++;
      } else if (c == close) {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return s.length;
  }
  // Primitive literal (number, true, false, null).
  while (i < s.length) {
    final String c = s[i];
    if (_isWhitespace(c) || c == ',' || c == '}' || c == ']' || c == '/') {
      break;
    }
    i++;
  }
  return i;
}

class _PropertySpan {
  const _PropertySpan({
    required this.key,
    required this.keyStart,
    required this.valueStart,
    required this.valueEnd,
  });

  final String key;
  final int keyStart;
  final int valueStart;
  final int valueEnd;
}

class _ObjectSpan {
  const _ObjectSpan({
    required this.openIndex,
    required this.closeIndex,
    required this.properties,
    required this.hasTrailingComma,
  });

  final int openIndex;
  final int closeIndex;
  final List<_PropertySpan> properties;
  final bool hasTrailingComma;
}

_ObjectSpan _scanRootObject(String s) {
  final int open = _skipIgnorable(s, 0);
  int i = _skipIgnorable(s, open + 1);
  final props = <_PropertySpan>[];
  var hasTrailingComma = false;

  while (i < s.length && s[i] != '}') {
    final keyStart = i;
    final int keyEnd = _scanStringEnd(s, keyStart);
    final key = jsonDecode(s.substring(keyStart, keyEnd)) as String;
    i = _skipIgnorable(s, keyEnd);
    if (i < s.length && s[i] == ':') i++;
    final int valueStart = _skipIgnorable(s, i);
    final int valueEnd = _scanValueEnd(s, valueStart);
    props.add(
      _PropertySpan(
        key: key,
        keyStart: keyStart,
        valueStart: valueStart,
        valueEnd: valueEnd,
      ),
    );
    i = _skipIgnorable(s, valueEnd);
    if (i < s.length && s[i] == ',') {
      i = _skipIgnorable(s, i + 1);
      hasTrailingComma = i < s.length && s[i] == '}';
    } else {
      hasTrailingComma = false;
    }
  }
  return _ObjectSpan(
    openIndex: open,
    closeIndex: i,
    properties: props,
    hasTrailingComma: hasTrailingComma,
  );
}

class _ArrayElementSpan {
  const _ArrayElementSpan({
    required this.start,
    required this.end,
    required this.commaEnd,
  });

  final int start;
  final int end;
  final int? commaEnd;
}

class _ArraySpan {
  const _ArraySpan({
    required this.openIndex,
    required this.closeIndex,
    required this.elements,
  });

  final int openIndex;
  final int closeIndex;
  final List<_ArrayElementSpan> elements;
}

_ArraySpan? _scanArray(String s, int openIndex, int endBound) {
  if (openIndex >= s.length || s[openIndex] != '[') return null;
  int i = _skipIgnorable(s, openIndex + 1);
  final elements = <_ArrayElementSpan>[];
  while (i < endBound && s[i] != ']') {
    final start = i;
    final int end = _scanValueEnd(s, start);
    i = _skipIgnorable(s, end);
    int? commaEnd;
    if (i < endBound && s[i] == ',') {
      commaEnd = i + 1;
      i = _skipIgnorable(s, commaEnd);
    }
    elements.add(_ArrayElementSpan(start: start, end: end, commaEnd: commaEnd));
  }
  return _ArraySpan(openIndex: openIndex, closeIndex: i, elements: elements);
}

class _TextEdit {
  const _TextEdit(this.start, this.end, this.replacement);

  final int start;
  final int end;
  final String replacement;
}

String _applyEdits(String source, List<_TextEdit> edits) {
  final indexed =
      <({int index, _TextEdit edit})>[
        for (var i = 0; i < edits.length; i++) (index: i, edit: edits[i]),
      ]..sort((a, b) {
        final int cmp = b.edit.start.compareTo(a.edit.start);
        if (cmp != 0) return cmp;
        final int endCmp = b.edit.end.compareTo(a.edit.end);
        if (endCmp != 0) return endCmp;
        return b.index.compareTo(a.index);
      });
  var out = source;
  for (final item in indexed) {
    final _TextEdit e = item.edit;
    out = out.substring(0, e.start) + e.replacement + out.substring(e.end);
  }
  return out;
}

int _horizontalStart(String s, int index) {
  var i = index;
  while (i > 0 && _isHorizontalWhitespace(s[i - 1])) {
    i--;
  }
  return i;
}

bool _hasOnlyWhitespaceBeforeOnLine(String s, int index) {
  final int hStart = _horizontalStart(s, index);
  return hStart == 0 || s[hStart - 1] == '\n';
}

_TextEdit _removeArrayElementEdit(String s, _ArrayElementSpan el) {
  final int tokenEnd = el.commaEnd ?? el.end;
  final int lineIndentStart = _horizontalStart(s, el.start);
  final bool ownStart = lineIndentStart == 0 || s[lineIndentStart - 1] == '\n';
  if (ownStart) {
    var after = tokenEnd;
    while (after < s.length && _isHorizontalWhitespace(s[after])) {
      after++;
    }
    if (after < s.length && s[after] == '\r') after++;
    if (after < s.length && s[after] == '\n') {
      return _TextEdit(lineIndentStart, after + 1, '');
    }
    if (after == s.length) {
      return _TextEdit(lineIndentStart, after, '');
    }
  }
  return _TextEdit(el.start, tokenEnd, '');
}

String _detectArrayElementIndent(
  String s,
  _ArraySpan arraySpan,
  _ObjectSpan root,
) {
  for (final _ArrayElementSpan el in arraySpan.elements) {
    if (_hasOnlyWhitespaceBeforeOnLine(s, el.start)) {
      return s.substring(_horizontalStart(s, el.start), el.start);
    }
  }
  if (root.properties.isNotEmpty) {
    final int firstKeyStart = root.properties.first.keyStart;
    if (_hasOnlyWhitespaceBeforeOnLine(s, firstKeyStart)) {
      final String objIndent = s.substring(
        _horizontalStart(s, firstKeyStart),
        firstKeyStart,
      );
      return '$objIndent  ';
    }
  }
  return '    ';
}

String _formatIndentedJson(Object? value, String indent) {
  final String encoded = const JsonEncoder.withIndent('  ').convert(value);
  final List<String> lines = const LineSplitter().convert(encoded);
  if (lines.length <= 1) return '$indent$encoded';
  return <String>[
    for (final line in lines) '$indent$line',
  ].join('\n');
}

String _insertObjectEntries(
  String source,
  _ObjectSpan root,
  List<MapEntry<String, Object?>> entries,
) {
  final String propIndent;
  if (root.properties.isNotEmpty &&
      _hasOnlyWhitespaceBeforeOnLine(source, root.properties.first.keyStart)) {
    propIndent = source.substring(
      _horizontalStart(source, root.properties.first.keyStart),
      root.properties.first.keyStart,
    );
  } else {
    propIndent = '  ';
  }
  final int closeIndentStart = _horizontalStart(source, root.closeIndex);
  final bool closeOnOwnLine =
      _hasOnlyWhitespaceBeforeOnLine(source, root.closeIndex) &&
      closeIndentStart > root.openIndex;
  final String closeIndent = closeOnOwnLine
      ? source.substring(closeIndentStart, root.closeIndex)
      : '';

  final edits = <_TextEdit>[];
  final int? commaAt = root.properties.isNotEmpty && !root.hasTrailingComma
      ? root.properties.last.valueEnd
      : null;

  final String formattedProps = <String>[
    for (final MapEntry<String, Object?> e in entries)
      _formatProperty(e.key, e.value, propIndent),
  ].join(',\n');

  final int insertAt = closeOnOwnLine ? closeIndentStart : root.closeIndex;
  final leadingNewline =
      closeOnOwnLine &&
          source.substring(root.openIndex + 1, closeIndentStart).contains('\n')
      ? ''
      : '\n';
  final trailing = root.hasTrailingComma ? ',\n$closeIndent' : '\n$closeIndent';
  final insertion = '$leadingNewline$formattedProps$trailing';
  if (commaAt != null && commaAt == insertAt) {
    edits.add(_TextEdit(insertAt, insertAt, ',$insertion'));
  } else {
    if (commaAt != null) edits.add(_TextEdit(commaAt, commaAt, ','));
    edits.add(_TextEdit(insertAt, insertAt, insertion));
  }
  return _applyEdits(source, edits);
}

String _formatProperty(String key, Object? value, String indent) {
  final String encodedKey = jsonEncode(key);
  final String encodedValue = const JsonEncoder.withIndent('  ').convert(value);
  final List<String> lines = const LineSplitter().convert(encodedValue);
  if (lines.length == 1) return '$indent$encodedKey: $encodedValue';
  return <String>[
    '$indent$encodedKey: ${lines.first}',
    for (final line in lines.skip(1)) '$indent$line',
  ].join('\n');
}

bool _jsonListEquals(List<Object?> a, List<Object?> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!_jsonValueEquals(a[i], b[i])) return false;
  }
  return true;
}

bool _jsonValueEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map<Object?, Object?> && b is Map<Object?, Object?>) {
    if (a.length != b.length) return false;
    for (final MapEntry<Object?, Object?> e in a.entries) {
      if (!b.containsKey(e.key) || !_jsonValueEquals(e.value, b[e.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List<Object?> && b is List<Object?>) {
    return _jsonListEquals(a, b);
  }
  return a == b;
}
