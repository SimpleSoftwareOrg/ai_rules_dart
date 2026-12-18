/// XML property-list scanning, parsing and variable substitution.
///
/// Provides [PlistScanner] and [PlistEntry] for `merge_plists.dart`, and reads
/// the top-level `<dict>` entries of an XML plist and substitutes Xcode-style
/// `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders.
library;

import 'dart:convert';
import 'dart:io';

/// Xcode variables `rules_apple` replaces when bundling plists and
/// entitlements.
const Set<String> rulesApplePreservedVariables = <String>{
  'BUNDLE_NAME',
  'PRODUCT_NAME',
  'TARGET_NAME',
  'EXECUTABLE_NAME',
  'PRODUCT_BUNDLE_IDENTIFIER',
  'PRODUCT_BUNDLE_PACKAGE_TYPE',
  'AppIdentifierPrefix',
  'CFBundleIdentifier',
};

/// Flutter version variables replaced downstream by `apple_bundle_version`.
const Set<String> flutterVersionPreservedVariables = <String>{
  'FLUTTER_BUILD_NAME',
  'FLUTTER_BUILD_NUMBER',
};

final RegExp _plistVarRefPattern = RegExp(
  r'\$\(([A-Za-z_][A-Za-z0-9_]*)(?::([^)]*))?\)'
  r'|\$\{([A-Za-z_][A-Za-z0-9_]*)(?::([^}]*))?\}',
);
final RegExp _anyVarRefPattern = RegExp(r'\$\([^)]*\)|\$\{[^}]*\}');
final RegExp _validVarNamePattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
final RegExp _rfc1034DisallowedPattern = RegExp('[^0-9A-Za-z.]');

/// A `<key>`/value pair from a plist's root `<dict>`.
///
/// [rawValue] is the value element's verbatim XML, so nested structures
/// round-trip untouched.
class PlistEntry {
  /// Creates a root `<dict>` entry.
  const PlistEntry(this.key, this.rawValue);

  /// The `<key>` name.
  final String key;

  /// The verbatim XML of the entry's value element.
  final String rawValue;
}

Never _defaultReject(String source, String detail) =>
    throw FormatException('Malformed plist $source: $detail');

/// Minimal strict XML scanner, understanding only what plists need: the XML
/// declaration, the DOCTYPE, comments, and start/end/self-closing tags.
class PlistScanner {
  /// Creates a scanner over [text], reporting errors against [source] through
  /// [reject] (or throwing a [FormatException] by default).
  PlistScanner(
    this.text, {
    required this.source,
    Never Function(String detail)? reject,
  }) : _reject = reject ?? ((String detail) => _defaultReject(source, detail));

  static final RegExp _tagNameChar = RegExp('[A-Za-z0-9_.:-]');

  /// Full XML text being scanned.
  final String text;

  /// Display name of the source (file path or `<memory>`) for error messages.
  final String source;

  final Never Function(String detail) _reject;

  /// Current scan offset in [text].
  int pos = 0;

  /// Whether [pos] has reached the end of [text].
  bool get atEnd => pos >= text.length;

  void _skipComment() {
    final int end = text.indexOf('-->', pos + 4);
    if (end == -1) _reject('unterminated comment.');
    pos = end + 3;
  }

  /// Consumes whitespace, comments, the XML declaration and the DOCTYPE.
  void skipInsignificant() {
    while (!atEnd) {
      final String c = text[pos];
      if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
        pos++;
      } else if (text.startsWith('<!--', pos)) {
        _skipComment();
      } else if (text.startsWith('<?', pos)) {
        final int end = text.indexOf('?>', pos);
        if (end == -1) _reject('unterminated processing instruction.');
        pos = end + 2;
      } else if (text.startsWith('<!DOCTYPE', pos)) {
        final int end = text.indexOf('>', pos);
        if (end == -1) _reject('unterminated DOCTYPE declaration.');
        pos = end + 1;
      } else {
        break;
      }
    }
  }

  /// Reads the tag at the current position. Returns
  /// `(name, selfClosing, isEndTag)`.
  (String, bool, bool) readTag() {
    if (atEnd || text[pos] != '<') {
      _reject('expected a tag at offset $pos.');
    }
    pos++;
    var isEndTag = false;
    if (!atEnd && text[pos] == '/') {
      isEndTag = true;
      pos++;
    }
    final int start = pos;
    while (!atEnd && _tagNameChar.hasMatch(text[pos])) {
      pos++;
    }
    if (pos == start) _reject('malformed tag at offset $start.');
    final String name = text.substring(start, pos);

    // Skip attributes; plist elements carry at most `version`, and we never
    // need to read one.
    var inQuote = '';
    while (!atEnd) {
      final String c = text[pos];
      if (inQuote.isNotEmpty) {
        if (c == inQuote) inQuote = '';
        pos++;
      } else if (c == '"' || c == "'") {
        inQuote = c;
        pos++;
      } else if (c == '>') {
        pos++;
        return (name, false, isEndTag);
      } else if (text.startsWith('/>', pos)) {
        pos += 2;
        return (name, true, isEndTag);
      } else {
        pos++;
      }
    }
    _reject('unterminated tag <$name.');
  }

  /// Consumes the element starting at the current position (which must be
  /// `<`) including everything nested inside it, and returns its verbatim
  /// XML.
  String readElement() {
    final int start = pos;
    final (String name, bool selfClosing, bool isEndTag) = readTag();
    if (isEndTag) _reject('unexpected close tag </$name>.');
    if (selfClosing) return text.substring(start, pos);

    var depth = 1;
    while (depth > 0) {
      final int next = text.indexOf('<', pos);
      if (next == -1) _reject('unterminated element <$name>.');
      pos = next;
      if (text.startsWith('<!--', pos)) {
        _skipComment();
        continue;
      }
      final (_, bool nestedSelfClosing, bool nestedIsEnd) = readTag();
      if (nestedIsEnd) {
        depth--;
      } else if (!nestedSelfClosing) {
        depth++;
      }
    }
    return text.substring(start, pos);
  }

  /// Reads the text content up to the next `<`.
  String readText() {
    final int next = text.indexOf('<', pos);
    if (next == -1) _reject('unterminated text content.');
    final String content = text.substring(pos, next);
    pos = next;
    return content;
  }
}

/// Parses the top-level `<dict>` entries of an XML plist.
List<PlistEntry> parsePlistEntries(String xml, {String source = '<memory>'}) {
  final int dictStart = xml.indexOf('<dict');
  if (dictStart == -1) {
    if (xml.contains('<dict/>')) return const <PlistEntry>[];
    throw FormatException('Plist $source does not contain a root <dict>.');
  }
  final int openEnd = xml.indexOf('>', dictStart);
  if (openEnd == -1) {
    throw FormatException('Malformed <dict> tag in $source.');
  }
  if (xml[openEnd - 1] == '/') {
    return const <PlistEntry>[];
  }

  final scanner = PlistScanner(xml, source: source)..pos = openEnd + 1;
  final entries = <PlistEntry>[];
  while (true) {
    scanner.skipInsignificant();
    if (scanner.atEnd) {
      throw FormatException('Root <dict> not closed in $source.');
    }
    final (String tagName, bool selfClosing, bool isEnd) = scanner.readTag();
    if (isEnd) {
      if (tagName != 'dict') {
        throw FormatException('Unexpected </$tagName> in $source.');
      }
      return entries;
    }
    if (tagName != 'key' || selfClosing) {
      throw FormatException('Expected <key> in $source, found <$tagName>.');
    }
    entries.add(_readPlistEntry(xml, scanner, source));
  }
}

PlistEntry _readPlistEntry(String xml, PlistScanner scanner, String source) {
  final int keyClose = xml.indexOf('</key>', scanner.pos);
  if (keyClose == -1) {
    throw FormatException('Unclosed <key> in $source.');
  }
  final String keyName = xml.substring(scanner.pos, keyClose).trim();
  scanner.pos = keyClose + '</key>'.length;
  scanner.skipInsignificant();
  final String valueXml = scanner.readElement();
  return PlistEntry(keyName, valueXml);
}

/// Reads an XML or binary plist from [path] and returns its XML string.
///
/// Binary plists (`bplist*`) are converted via `/usr/bin/plutil` on macOS.
/// On platforms without `plutil`, binary plists fail with a clear message.
String readPlistAsXml(String path, {String? source}) {
  final String label = source ?? path;
  final List<int> bytes = File(path).readAsBytesSync();
  final bool isBinary =
      bytes.length >= 6 &&
      bytes[0] == 0x62 &&
      bytes[1] == 0x70 &&
      bytes[2] == 0x6C &&
      bytes[3] == 0x69 &&
      bytes[4] == 0x73 &&
      bytes[5] == 0x74;
  if (isBinary) {
    const plutil = '/usr/bin/plutil';
    if (!Platform.isMacOS || !File(plutil).existsSync()) {
      throw FormatException(
        'Cannot process binary plist $label: $plutil is required on macOS to '
        'convert binary plists. Convert the file to XML '
        '(`plutil -convert xml1 $label`) and try again.',
      );
    }
    final ProcessResult res = Process.runSync(
      plutil,
      <String>['-convert', 'xml1', '-o', '-', path],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
      environment: const <String, String>{},
      includeParentEnvironment: false,
    );
    if (res.exitCode != 0) {
      throw FormatException(
        'Failed to convert binary plist $label with plutil: ${res.stderr}',
      );
    }
    return '${res.stdout}';
  }
  try {
    return utf8.decode(bytes);
  } on FormatException catch (e) {
    throw FormatException('Plist $label is not valid UTF-8: ${e.message}');
  }
}

/// Converts [text] into an RFC 1034 identifier, matching Xcode / `rules_apple`.
String convertToRfc1034(String text) =>
    text.replaceAll(_rfc1034DisallowedPattern, '-');

/// Escapes `&`, `<`, `>`, `"` and `'` in [text] for embedding in XML output.
String escapeXml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

/// Substitutes `$(VAR)`, `${VAR}`, `$(VAR:default=x)`, and `:rfc1034identifier`
/// placeholders outside `<!-- ... -->` XML comments in [text] using [variables].
///
/// Variables in [preserved] that are not overridden in [variables] pass through
/// verbatim so downstream tools (`rules_apple`, `apple_bundle_version`) can fill
/// them. Any other unprovided placeholder fails with a [FormatException].
///
/// Any replacement value that itself contains `$(...)` or `${...}` is refused.
/// Keys listed in [fileKeys] have their values omitted from error messages.
String substitutePlistVariables(
  String text,
  Map<String, String> variables, {
  String source = '<memory>',
  Set<String> preserved = rulesApplePreservedVariables,
  String hint = 'info_plist_values (or info_plist_value_files)',
  Set<String> fileKeys = const <String>{},
}) {
  for (final MapEntry<String, String> entry in variables.entries) {
    if (!_validVarNamePattern.hasMatch(entry.key)) {
      throw FormatException(
        'Invalid plist variable name "${entry.key}" for $source. '
        'Variable names must match [A-Za-z_][A-Za-z0-9_]*.',
      );
    }
    if (_anyVarRefPattern.hasMatch(entry.value)) {
      if (fileKeys.contains(entry.key)) {
        throw FormatException(
          'Plist variable "${entry.key}" (from value file) for $source must '
          r'not contain another variable reference ($(...) or ${...}).',
        );
      }
      throw FormatException(
        'Plist variable "${entry.key}" value "${entry.value}" for $source '
        r'must not contain another variable reference ($(...) or ${...}).',
      );
    }
  }

  String replaceSegment(String segment) => segment.replaceAllMapped(
    _plistVarRefPattern,
    (Match match) {
      final String raw = match.group(0)!;
      final String name = match.group(1) ?? match.group(3)!;
      final String? modifier = match.group(1) != null
          ? match.group(2)
          : match.group(4);

      if (modifier == null) {
        if (variables.containsKey(name)) {
          return escapeXml(variables[name]!);
        }
        if (preserved.contains(name)) {
          return raw;
        }
        throw FormatException(
          'Unknown plist variable "$raw" in $source. Add "$name" to $hint, '
          'or supply a default like \$($name:default=value).',
        );
      }

      if (modifier == 'rfc1034identifier') {
        if (variables.containsKey(name)) {
          return escapeXml(convertToRfc1034(variables[name]!));
        }
        if (preserved.contains(name)) {
          return raw;
        }
        throw FormatException(
          'Unknown plist variable "$raw" in $source. Add "$name" to $hint.',
        );
      }

      if (modifier.startsWith('default=')) {
        final String defaultValue = modifier.substring('default='.length);
        if (_anyVarRefPattern.hasMatch(defaultValue) ||
            defaultValue.contains(r'$(') ||
            defaultValue.contains(r'${')) {
          throw FormatException(
            'Default value for "$name" in "$raw" ($source) must not contain '
            r'another variable reference ($(...) or ${...}).',
          );
        }
        final String resolved = variables.containsKey(name)
            ? variables[name]!
            : defaultValue;
        return escapeXml(resolved);
      }

      throw FormatException(
        'Unsupported plist variable modifier ":$modifier" in "$raw" ($source).',
      );
    },
  );

  final out = StringBuffer();
  var pos = 0;
  while (pos < text.length) {
    final int commentStart = text.indexOf('<!--', pos);
    if (commentStart < 0) {
      out.write(replaceSegment(text.substring(pos)));
      break;
    }
    if (commentStart > pos) {
      out.write(replaceSegment(text.substring(pos, commentStart)));
    }
    final int commentEnd = text.indexOf('-->', commentStart + 4);
    if (commentEnd < 0) {
      out.write(text.substring(commentStart));
      break;
    }
    out.write(text.substring(commentStart, commentEnd + 3));
    pos = commentEnd + 3;
  }
  return out.toString();
}
