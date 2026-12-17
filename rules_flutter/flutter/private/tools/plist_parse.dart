/// XML property-list parsing and variable substitution.
///
/// Reads the top-level `<dict>` entries of an XML plist and substitutes
/// Xcode-style `$(VAR)`, `${VAR}`, and `$(VAR:default=x)` placeholders.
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

/// A root `<dict>` entry in an XML property list.
class PlistEntry {
  /// Creates a root `<dict>` entry.
  const PlistEntry(this.key, this.rawValue);

  /// The `<key>` name.
  final String key;

  /// The verbatim XML of the entry's value element.
  final String rawValue;
}

/// Cursor over an XML plist string while its top-level `<dict>` entries are
/// read. Holds the mutable scan position that the nested readers share.
class _PlistReader {
  _PlistReader(this.xml, {required this.source});

  final String xml;
  final String source;
  int pos = 0;

  void skipTrivia() {
    while (pos < xml.length) {
      final String c = xml[pos];
      if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
        pos++;
      } else if (xml.startsWith('<!--', pos)) {
        final int end = xml.indexOf('-->', pos + 4);
        if (end == -1) {
          throw FormatException('Unterminated comment in $source.');
        }
        pos = end + 3;
      } else {
        break;
      }
    }
  }

  (String, bool, bool) readTag() {
    if (pos >= xml.length || xml[pos] != '<') {
      throw FormatException('Expected tag at offset $pos in $source.');
    }
    pos++;
    var isEnd = false;
    if (pos < xml.length && xml[pos] == '/') {
      isEnd = true;
      pos++;
    }
    final String name = _readTagName();
    return _readTagClose(name, isEnd);
  }

  String _readTagName() {
    final int nameStart = pos;
    while (pos < xml.length && RegExp('[A-Za-z0-9_.:-]').hasMatch(xml[pos])) {
      pos++;
    }
    return xml.substring(nameStart, pos);
  }

  (String, bool, bool) _readTagClose(String name, bool isEnd) {
    var inQuote = '';
    while (pos < xml.length) {
      final String c = xml[pos];
      if (inQuote.isNotEmpty) {
        if (c == inQuote) inQuote = '';
        pos++;
      } else if (c == '"' || c == "'") {
        inQuote = c;
        pos++;
      } else if (c == '>') {
        pos++;
        return (name, false, isEnd);
      } else if (xml.startsWith('/>', pos)) {
        pos += 2;
        return (name, true, isEnd);
      } else {
        pos++;
      }
    }
    throw FormatException('Unterminated tag <$name in $source.');
  }

  String readElement() {
    final int start = pos;
    final (String name, bool selfClosing, bool isEnd) = readTag();
    if (isEnd) {
      throw FormatException('Unexpected closing tag </$name> in $source.');
    }
    if (selfClosing) return xml.substring(start, pos);
    var depth = 1;
    while (depth > 0) {
      final int next = xml.indexOf('<', pos);
      if (next == -1) {
        throw FormatException('Unterminated <$name> in $source.');
      }
      pos = next;
      if (!_skipCommentOrStep()) {
        final (_, bool nestedSelfClosing, bool nestedEnd) = readTag();
        if (nestedEnd) {
          depth--;
        } else if (!nestedSelfClosing) {
          depth++;
        }
      }
    }
    return xml.substring(start, pos);
  }

  /// Skips an XML comment at the cursor; returns false when the cursor is on
  /// a real tag that the caller must read.
  bool _skipCommentOrStep() {
    if (!xml.startsWith('<!--', pos)) return false;
    final int end = xml.indexOf('-->', pos + 4);
    if (end == -1) {
      throw FormatException('Unterminated comment in $source.');
    }
    pos = end + 3;
    return true;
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

  final reader = _PlistReader(xml, source: source)..pos = openEnd + 1;
  final entries = <PlistEntry>[];
  while (true) {
    reader.skipTrivia();
    if (reader.pos >= xml.length) {
      throw FormatException('Root <dict> not closed in $source.');
    }
    final (String tagName, bool selfClosing, bool isEnd) = reader.readTag();
    if (isEnd) {
      if (tagName != 'dict') {
        throw FormatException('Unexpected </$tagName> in $source.');
      }
      return entries;
    }
    if (tagName != 'key' || selfClosing) {
      throw FormatException('Expected <key> in $source, found <$tagName>.');
    }
    entries.add(_readPlistEntry(xml, reader, source));
  }
}

PlistEntry _readPlistEntry(String xml, _PlistReader reader, String source) {
  final int keyClose = xml.indexOf('</key>', reader.pos);
  if (keyClose == -1) {
    throw FormatException('Unclosed <key> in $source.');
  }
  final String keyName = xml.substring(reader.pos, keyClose).trim();
  reader.pos = keyClose + '</key>'.length;
  reader.skipTrivia();
  final String valueXml = reader.readElement();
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
/// placeholders in [text] using [variables].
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

  return text.replaceAllMapped(_plistVarRefPattern, (Match match) {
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
  });
}
