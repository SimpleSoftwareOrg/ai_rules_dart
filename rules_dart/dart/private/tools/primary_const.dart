/// Finds the files that may declare a class with a primary const constructor.
///
/// The analyzer misses an edit of such a class (see `api_signatures.dart`).
/// This imports nothing, so that the runner of `dart_build_runner` compiles it
/// with whatever `analyzer` a lock has.
library;

/// Whether [content] may declare a class with a primary const constructor:
/// whether the word `const` follows the word `class`, comments aside.
bool mayDeclarePrimaryConst(String content) {
  const next = 'const';
  for (
    int at = _classFrom(content, 0);
    at >= 0;
    at = _classFrom(content, at + 5)
  ) {
    if (at > 0 && _isWord(content.codeUnitAt(at - 1))) continue;
    final int after = _skipSpace(content, at + 5);
    if (after < 0) return true;
    if (!content.startsWith(next, after)) continue;
    final int end = after + next.length;
    if (end == content.length || !_isWord(content.codeUnitAt(end))) return true;
  }
  return false;
}

/// Where the first `class` in [content] at or after [from] is, or -1.
///
/// Every file the analyzer parses is searched, so it looks at every fifth
/// character: one that is not in the word cannot be inside it.
int _classFrom(String content, int from) {
  int last = from + 4;
  while (last < content.length) {
    switch (content.codeUnitAt(last)) {
      case 0x73: // s
        if (content.startsWith('class', last - 4)) return last - 4;
        last += 1;
      case 0x61: // a
        last += 2;
      case 0x6C: // l
        last += 3;
      case 0x63: // c
        last += 4;
      default:
        last += 5;
    }
  }
  return -1;
}

/// The first place in [content] at or after [from] that is in no white space
/// and no line comment, or -1 when a block comment is there: those nest, and
/// hardly anyone writes one here.
int _skipSpace(String content, int from) {
  var at = from;
  while (at < content.length) {
    final int unit = content.codeUnitAt(at);
    if (unit == 0x20 || unit == 0x0A || unit == 0x0D || unit == 0x09) {
      at++;
    } else if (content.startsWith('//', at)) {
      while (at < content.length &&
          content.codeUnitAt(at) != 0x0A &&
          content.codeUnitAt(at) != 0x0D) {
        at++;
      }
    } else {
      return content.startsWith('/*', at) ? -1 : at;
    }
  }
  return at;
}

/// Whether [unit] is one of an identifier's: a letter, a digit, `_` or `$`.
bool _isWord(int unit) =>
    unit >= 0x61 && unit <= 0x7A ||
    unit >= 0x41 && unit <= 0x5A ||
    unit >= 0x30 && unit <= 0x39 ||
    unit == 0x5F ||
    unit == 0x24;
