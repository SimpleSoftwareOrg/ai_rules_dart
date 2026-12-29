/// Finds the initializers whose place in a file other files' findings show.
///
/// A constant of a class is made with the initializers of the class's fields
/// and of its constructor. When one fails, the analyzer (14.5.0,
/// `constant/evaluation.dart`) reports that for the file that makes the
/// constant. For two of them it does so at the offset they have in their own
/// file: the initializer of a field (`_checkFields`), and the arguments of a
/// constructor that redirects to another (`_checkInitializers`). What the
/// finding says, and which `// ignore:` comment is taken for it, so depends on
/// where these stand. An API signature covers no place, so
/// `api_signatures.dart` adds them.
///
/// This reads characters, not a syntax tree: every file the analyzer parses is
/// searched, and few have such an initializer. Where it cannot tell, it takes
/// more.
library;

/// Where the initializers are in [content] that a constant of another file
/// may fail in, for each declaration that may have a const constructor:
///
/// - of its non-static final fields, from the `=` to the end of the
///   declaration;
/// - of its const constructors that redirect, from the `this` to the end.
///
/// The whole of [content] when brackets do not match up to the last of them.
/// None of an enum: only its own file makes its constants.
List<({int start, int end})> placedInitializers(String content) {
  final int lastConstructor = _lastConstConstructor(content);
  if (lastConstructor < 0) return const [];
  final scanner = _Scanner(content, lastConstructor);
  try {
    return scanner.declarations();
  } on _Unmatched {
    return [(start: 0, end: content.length)];
  }
}

/// Where [content] may declare its last const constructor, or -1: at a word
/// `const` where an expression cannot be, before what may be a constructor's
/// name.
///
/// Every file the analyzer parses is searched, so it looks at every fifth
/// character: one that is not in the word cannot be inside it.
int _lastConstConstructor(String content) {
  var found = -1;
  final int length = content.length;
  var last = 4;
  while (last < length) {
    final int unit = content.codeUnitAt(last);
    if (unit < 0x63 || unit > 0x74) {
      last += 5;
      continue;
    }
    switch (unit) {
      case 0x74: // t
        if (content.codeUnitAt(last - 1) == 0x73 &&
            content.codeUnitAt(last - 2) == 0x6E &&
            content.startsWith('const', last - 4)) {
          if (_mayConstruct(content, last - 4)) found = last - 4;
          last += 5;
        } else {
          last += 1;
        }
      case 0x73: // s
        last += 1;
      case 0x6E: // n
        last += 2;
      case 0x6F: // o
        last += 3;
      case 0x63: // c
        last += 4;
      default:
        last += 5;
    }
  }
  return found;
}

/// Whether the `const` at [at] in [content] may be a constructor's. In doubt,
/// as by a comment, it may.
bool _mayConstruct(String content, int at) {
  int before = at - 1;
  while (before >= 0 && content.codeUnitAt(before) <= 0x20) {
    before--;
  }
  if (before < 0) return false;
  if (_isWord(content.codeUnitAt(before))) {
    if (before == at - 1) return false;
    var start = before;
    while (start > 0 && _isWord(content.codeUnitAt(start - 1))) {
      start--;
    }
    final String word = content.substring(start, before + 1);
    if (word == 'class' || word == 'type') return true;
    if (_beforeExpression.contains(word)) {
      return _mayBeAnnotation(content, start) || _isInComment(content, start);
    }
  } else if ('=(,:[?&|'.contains(content[before]) ||
      before > 0 && content.startsWith('=>', before - 1)) {
    return _isInComment(content, before);
  }
  int after = _skipSpace(content, at + 5);
  final name = after;
  while (after < content.length && _isWord(content.codeUnitAt(after))) {
    after++;
  }
  if (after == name) return content.startsWith('/', after);
  if (const {'factory', 'new'}.contains(content.substring(name, after))) {
    return true;
  }
  after = _skipSpace(content, after);
  if (after == content.length) return false;
  return switch (content[after]) {
    '(' || '.' || '/' => true,
    // Type parameters: only a primary constructor has some, after one of the
    // two words above and maybe a comment.
    '<' => content[before] == '/' || _isInComment(content, before),
    _ => false,
  };
}

/// Whether the word at [start] in [content] may end an annotation, as in
/// `@when` or `@a.when`: only some of [_beforeExpression] are reserved.
bool _mayBeAnnotation(String content, int start) {
  int before = start - 1;
  while (before >= 0 && content.codeUnitAt(before) <= 0x20) {
    before--;
  }
  return before >= 0 &&
      ('@./'.contains(content[before]) || _isInComment(content, before));
}

/// The words an expression may follow.
const _beforeExpression = {
  'await',
  'case',
  'else',
  'in',
  'return',
  'throw',
  'when',
  'yield',
};

/// Whether a line comment may begin before [at] on its line in [content].
bool _isInComment(String content, int at) {
  var isSlash = false;
  for (var before = at; before >= 0; before--) {
    final int unit = content.codeUnitAt(before);
    if (unit == 0x0A) return false;
    if (unit == _slash && isSlash) return true;
    isSlash = unit == _slash;
  }
  return false;
}

int _skipSpace(String content, int from) {
  var at = from;
  while (at < content.length && content.codeUnitAt(at) <= 0x20) {
    at++;
  }
  return at;
}

final class _Unmatched implements Exception {
  const _Unmatched();
}

final class _Scanner {
  _Scanner(this._content, this._lastConstructor);

  /// A `this` that sets no field.
  static final _redirection = RegExp(r'this\b(?!\s*\.\s*[\w$]+\s*=)');

  final String _content;

  /// Where the last const constructor may be: what follows its declaration is
  /// not read.
  final int _lastConstructor;
  int _at = 0;

  List<({int start, int end})> declarations() {
    final placed = <({int start, int end})>[];
    if (_content.startsWith('#!')) _skipLine();
    var hasMembers = false;
    var isConst = false;
    while ((hasMembers || _at <= _lastConstructor) && _skipToToken()) {
      final int unit = _content.codeUnitAt(_at);
      if (_isWord(unit)) {
        switch (_word()) {
          case 'class' || 'mixin' || 'extension':
            hasMembers = true;
          case 'const':
            isConst = true;
        }
      } else if (unit == _openBrace && hasMembers) {
        _at++;
        _members(placed, isConst: isConst);
        hasMembers = isConst = false;
      } else {
        _skipOne(unit);
        if (unit == _openBrace || unit == _semicolon) {
          hasMembers = isConst = false;
        }
      }
    }
    return placed;
  }

  /// Goes past the members of a declaration and its closing brace.
  void _members(List<({int start, int end})> placed, {required bool isConst}) {
    final own = <({int start, int end})>[];
    var constant = isConst;
    // What of the member was read: whether it is a field that counts so far,
    // and whether it is none.
    var isFinal = false;
    var isOther = false;
    // Whether it began with `const`: a constructor, or a field that should be
    // static.
    var isConstant = false;
    while (_skipToToken()) {
      final int unit = _content.codeUnitAt(_at);
      if (_isWord(unit)) {
        switch (_word()) {
          case 'final':
            isFinal = true;
          case 'const':
            if (!isOther) constant = isConstant = true;
          // None is reserved: a field may be called so. An operator's name may
          // have an `=`.
          case 'static' || 'operator' || 'factory' when !isFinal:
            isOther = true;
        }
        continue;
      }
      switch (unit) {
        case _closeBrace:
          _at++;
          if (constant) placed.addAll(own);
          return;
        case _equals when !isOther:
          final int start = _at;
          _skipToSemicolon();
          if ((isFinal || isConstant) && !_content.startsWith('=>', start)) {
            own.add((start: start, end: _at));
          }
        case _atSign:
          _skipAnnotationName();
        case _colon || _comma when isConstant:
          // The initializers of a const constructor.
          isOther = true;
          _at++;
          if (_skipToToken() && _content.startsWith(_redirection, _at)) {
            final int start = _at;
            _skipToSemicolon();
            own.add((start: start, end: _at));
          }
        case _colon:
          // Those of another, which a body may follow.
          isOther = true;
          _at++;
        default:
          _skipOne(unit);
          if (unit == _semicolon || unit == _openBrace && !_goesOn()) {
            isFinal = isOther = isConstant = false;
          }
      }
    }
    throw const _Unmatched();
  }

  /// Goes past an `@` and the name after it, whose words mean nothing else:
  /// `@a.static` makes no field static.
  void _skipAnnotationName() {
    do {
      _at++;
      if (_skipToToken()) _word();
    } while (_skipToToken() && _content.codeUnitAt(_at) == _dot);
  }

  /// Whether the braces passed last were a literal in an expression that goes
  /// on, and no body: what follows cannot begin a member.
  bool _goesOn() {
    if (!_skipToToken()) return false;
    final int unit = _content.codeUnitAt(_at);
    if (!_isWord(unit)) {
      return unit != _atSign &&
          unit != _openParenthesis &&
          unit != _closeBrace &&
          unit != _semicolon;
    }
    final int end = _at + 2;
    return (_content.startsWith('as', _at) || _content.startsWith('is', _at)) &&
        (end == _content.length || !_isWord(_content.codeUnitAt(end)));
  }

  /// Goes to the semicolon that ends a declaration, or to the brace after the
  /// last one if none does.
  void _skipToSemicolon() {
    while (_skipToToken()) {
      final int unit = _content.codeUnitAt(_at);
      if (unit == _semicolon || unit == _closeBrace) return;
      _skipOne(unit);
    }
    throw const _Unmatched();
  }

  /// Goes past the character [unit], and past all it opens.
  void _skipOne(int unit) {
    _at++;
    // `~/` begins no comment, whatever follows.
    if (unit == _tilde &&
        _at < _content.length &&
        _content.codeUnitAt(_at) == _slash) {
      _at++;
    }
    switch (unit) {
      case _openParenthesis || _openBracket || _openBrace:
        _skipTo(_closing(unit));
      case _closeParenthesis || _closeBracket || _closeBrace:
        throw const _Unmatched();
    }
  }

  /// Goes past the bracket [close] that matches one already passed.
  ///
  /// Most of a file is in brackets, so this looks at each character once and
  /// at letters and spaces first.
  void _skipTo(int close) {
    final String content = _content;
    final int length = content.length;
    int at = _at;
    while (at < length) {
      final int unit = content.codeUnitAt(at++);
      if (unit >= 0x61 && unit <= 0x7A || unit <= 0x20) continue;
      switch (unit) {
        // `~/` begins no comment, whatever follows.
        case _tilde when at < length && content.codeUnitAt(at) == _slash:
          at++;
        case _quote || _doubleQuote:
          _at = at - 1;
          _skipString();
          at = _at;
        case _slash when at < length:
          final int next = content.codeUnitAt(at);
          if (next != _slash && next != _star) continue;
          _at = at - 1;
          next == _slash ? _skipLine() : _skipComment();
          at = _at;
        case _openParenthesis || _openBracket || _openBrace:
          _at = at;
          _skipTo(_closing(unit));
          at = _at;
        case _closeParenthesis || _closeBracket || _closeBrace:
          if (unit != close) throw const _Unmatched();
          _at = at;
          return;
      }
    }
    throw const _Unmatched();
  }

  /// Goes to the next character that is in no white space, comment or string,
  /// and returns whether there is one.
  bool _skipToToken() {
    while (_at < _content.length) {
      final int unit = _content.codeUnitAt(_at);
      if (unit <= 0x20) {
        _at++;
      } else if (unit == _quote || unit == _doubleQuote) {
        _skipString();
      } else if (unit == _slash && _content.startsWith('//', _at)) {
        _skipLine();
      } else if (unit == _slash && _content.startsWith('/*', _at)) {
        _skipComment();
      } else {
        return true;
      }
    }
    return false;
  }

  void _skipLine() {
    final String content = _content;
    final int length = content.length;
    int at = _at;
    while (at < length) {
      final int unit = content.codeUnitAt(at);
      if (unit == 0x0A || unit == 0x0D) break;
      at++;
    }
    _at = at;
  }

  /// Goes past a block comment and those in it.
  void _skipComment() {
    var open = 0;
    do {
      if (_content.startsWith('/*', _at)) {
        open++;
        _at += 2;
      } else if (_content.startsWith('*/', _at)) {
        open--;
        _at += 2;
      } else if (_at++ >= _content.length) {
        throw const _Unmatched();
      }
    } while (open > 0);
  }

  void _skipString() {
    final String content = _content;
    final int length = content.length;
    int at = _at;
    final bool isRaw =
        at > 0 &&
        content.codeUnitAt(at - 1) == 0x72 && // r
        (at < 2 || !_isWord(content.codeUnitAt(at - 2)));
    final int quote = content.codeUnitAt(at++);
    final bool isLong = _isTwice(quote, at);
    if (isLong) at += 2;
    while (at < length) {
      final int unit = content.codeUnitAt(at++);
      if (unit == quote) {
        if (isLong && !_isTwice(quote, at)) continue;
        _at = isLong ? at + 2 : at;
        return;
      }
      if (unit > _backslash) continue;
      if (!isLong && (unit == 0x0A || unit == 0x0D)) break;
      if (isRaw) continue;
      if (unit == _backslash) {
        at++;
      } else if (unit == _dollar &&
          at < length &&
          content.codeUnitAt(at) == _openBrace) {
        _at = at + 1;
        _skipTo(_closeBrace);
        at = _at;
      }
    }
    throw const _Unmatched();
  }

  /// Whether [unit] is at [at] and after it.
  bool _isTwice(int unit, int at) =>
      at + 1 < _content.length &&
      _content.codeUnitAt(at) == unit &&
      _content.codeUnitAt(at + 1) == unit;

  /// Goes past the word here and returns it.
  String _word() {
    final int start = _at;
    while (_at < _content.length && _isWord(_content.codeUnitAt(_at))) {
      _at++;
    }
    return _content.substring(start, _at);
  }
}

const _openBrace = 0x7B;
const _closeBrace = 0x7D;
const _openParenthesis = 0x28;
const _closeParenthesis = 0x29;
const _openBracket = 0x5B;
const _closeBracket = 0x5D;
const _semicolon = 0x3B;
const _colon = 0x3A;
const _comma = 0x2C;
const _equals = 0x3D;
const _atSign = 0x40;
const _dot = 0x2E;
const _slash = 0x2F;
const _star = 0x2A;
const _tilde = 0x7E;
const _dollar = 0x24;
const _backslash = 0x5C;
const _quote = 0x27;
const _doubleQuote = 0x22;

/// The bracket that closes the bracket [open].
int _closing(int open) => switch (open) {
  _openParenthesis => _closeParenthesis,
  _openBracket => _closeBracket,
  _ => _closeBrace,
};

/// Whether [unit] is one of an identifier's: a letter, a digit, `_` or `$`.
bool _isWord(int unit) =>
    unit >= 0x61 && unit <= 0x7A ||
    unit >= 0x41 && unit <= 0x5A ||
    unit >= 0x30 && unit <= 0x39 ||
    unit == 0x5F ||
    unit == 0x24;
