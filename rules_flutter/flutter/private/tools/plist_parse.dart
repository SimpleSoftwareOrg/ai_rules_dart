/// XML property-list parsing and variable substitution.
///
/// Reads the top-level `<dict>` entries of an XML plist and substitutes
/// Xcode-style `$(VAR)` / `${VAR}` placeholders. Shared by the `Info.plist`
/// merger in `plist_info.dart` and the `CodeResources` renderer in
/// `code_resources.dart`.

// ---------------------------------------------------------------------------
// XML plist parsing and variable substitution
// ---------------------------------------------------------------------------

/// A root `<dict>` entry in an XML property list.
class PlistEntry {
  final String key;
  final String rawValue;

  const PlistEntry(this.key, this.rawValue);
}

/// The name of an XML tag, which may be empty.
final RegExp _tagName = RegExp(r'[A-Za-z0-9_.:-]*');

/// Minimal strict XML scanner, understanding only what plists need: the XML
/// declaration, the DOCTYPE, comments, and start/end/self-closing tags.
class PlistScanner {
  final String text;

  /// Ends the scan with a message; throws.
  final Never Function(String detail) reject;
  int pos = 0;

  PlistScanner(this.text, this.reject);

  bool get atEnd => pos >= text.length;

  /// Consumes whitespace, comments, the XML declaration and the DOCTYPE.
  void skipInsignificant() {
    while (!atEnd) {
      final String c = text[pos];
      if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
        pos++;
      } else if (text.startsWith('<!--', pos)) {
        final int end = text.indexOf('-->', pos + 4);
        if (end == -1) reject('unterminated comment.');
        pos = end + 3;
      } else if (text.startsWith('<?', pos)) {
        final int end = text.indexOf('?>', pos);
        if (end == -1) reject('unterminated processing instruction.');
        pos = end + 2;
      } else if (text.startsWith('<!DOCTYPE', pos)) {
        final int end = text.indexOf('>', pos);
        if (end == -1) reject('unterminated DOCTYPE declaration.');
        pos = end + 1;
      } else {
        break;
      }
    }
  }

  /// Reads the tag at the current position. Returns
  /// (name, selfClosing, isEndTag).
  (String, bool, bool) readTag() {
    if (atEnd || text[pos] != '<') {
      reject('expected a tag at offset $pos.');
    }
    pos++;
    var isEndTag = false;
    if (!atEnd && text[pos] == '/') {
      isEndTag = true;
      pos++;
    }
    final int start = pos;
    pos = _tagName.matchAsPrefix(text, pos)!.end;
    if (pos == start) reject('malformed tag at offset $start.');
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
    reject('unterminated tag <$name.');
  }

  /// Consumes the element starting at the current position (which must be
  /// `<`) including everything nested inside it, and returns its verbatim
  /// XML.
  String readElement() {
    final int start = pos;
    final (String name, bool selfClosing, bool isEndTag) = readTag();
    if (isEndTag) reject('unexpected close tag </$name>.');
    if (selfClosing) return text.substring(start, pos);

    var depth = 1;
    while (depth > 0) {
      final int next = text.indexOf('<', pos);
      if (next == -1) reject('unterminated element <$name>.');
      pos = next;
      if (text.startsWith('<!--', pos)) {
        final int end = text.indexOf('-->', pos + 4);
        if (end == -1) reject('unterminated comment.');
        pos = end + 3;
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
    if (next == -1) reject('unterminated text content.');
    final String content = text.substring(pos, next);
    pos = next;
    return content;
  }
}

/// Parses the top-level `<dict>` entries of an XML plist.
List<PlistEntry> parsePlistEntries(String xml, {String source = '<memory>'}) {
  final int dictStart = xml.indexOf('<dict');
  if (dictStart == -1) {
    if (xml.contains('<dict/>')) return const [];
    throw FormatException('Plist $source does not contain a root <dict>.');
  }
  final int openEnd = xml.indexOf('>', dictStart);
  if (openEnd == -1) {
    throw FormatException('Malformed <dict> tag in $source.');
  }
  if (xml[openEnd - 1] == '/') {
    return const [];
  }

  final reader = PlistScanner(
    xml,
    (detail) => throw FormatException('Cannot read plist $source: $detail'),
  )..pos = openEnd + 1;
  final entries = <PlistEntry>[];
  while (true) {
    reader.skipInsignificant();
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

PlistEntry _readPlistEntry(String xml, PlistScanner reader, String source) {
  final int keyClose = xml.indexOf('</key>', reader.pos);
  if (keyClose == -1) {
    throw FormatException('Unclosed <key> in $source.');
  }
  final String keyName = xml.substring(reader.pos, keyClose).trim();
  reader.pos = keyClose + '</key>'.length;
  reader.skipInsignificant();
  final String valueXml = reader.readElement();
  return PlistEntry(keyName, valueXml);
}

/// Substitutes `$(VAR)` and `${VAR}` placeholders in [text] using [variables].
String substitutePlistVariables(String text, Map<String, String> variables) {
  return text.replaceAllMapped(
    RegExp(r'\$\(([A-Za-z0-9_]+)\)|\$\{([A-Za-z0-9_]+)\}'),
    (match) {
      final String name = match.group(1) ?? match.group(2)!;
      return variables[name] ?? '';
    },
  );
}

/// Escapes `&`, `<` and `>` in [text] for embedding in XML output.
String escapeXml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
