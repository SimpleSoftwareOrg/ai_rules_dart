/// Small Starlark text helpers shared by the initializers.
library;

/// Removes `#` comments outside strings from Starlark [content].
String stripStarlarkComments(String content) {
  final buffer = StringBuffer();
  String? quote;
  var escaped = false;
  var inComment = false;

  for (var i = 0; i < content.length; i++) {
    final int unit = content.codeUnitAt(i);
    if (inComment) {
      if (unit == 0x0A) {
        inComment = false;
        buffer.writeCharCode(unit);
      }
      continue;
    }
    if (quote != null) {
      if (escaped) {
        buffer.writeCharCode(unit);
        escaped = false;
      } else if (unit == 0x5C) {
        buffer.writeCharCode(unit);
        escaped = true;
      } else if (content.startsWith(quote, i)) {
        buffer.write(quote);
        i += quote.length - 1;
        quote = null;
      } else {
        buffer.writeCharCode(unit);
      }
      continue;
    }
    if (unit == 0x23) {
      inComment = true;
      continue;
    }
    final String? delim = quoteDelimiter(content, i);
    if (delim != null) {
      buffer.write(delim);
      quote = delim;
      i += delim.length - 1;
      continue;
    }
    buffer.writeCharCode(unit);
  }
  return buffer.toString();
}

/// Returns the quote delimiter starting at [index] in [text], or `null`.
String? quoteDelimiter(String text, int index) {
  final int unit = text.codeUnitAt(index);
  if (unit != 0x22 && unit != 0x27) return null;
  final ch = String.fromCharCode(unit);
  if (index + 2 < text.length &&
      text.codeUnitAt(index + 1) == unit &&
      text.codeUnitAt(index + 2) == unit) {
    return '$ch$ch$ch';
  }
  return ch;
}

/// Returns the text between the parentheses starting at [openIndex], or `null`.
String? balancedParenBody(String text, int openIndex) {
  var depth = 0;
  String? quote;
  var escaped = false;
  for (var i = openIndex; i < text.length; i++) {
    final int unit = text.codeUnitAt(i);
    if (quote != null) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5C) {
        escaped = true;
      } else if (text.startsWith(quote, i)) {
        i += quote.length - 1;
        quote = null;
      }
      continue;
    }
    final String? delim = quoteDelimiter(text, i);
    if (delim != null) {
      quote = delim;
      i += delim.length - 1;
    } else if (unit == 0x28) {
      depth++;
    } else if (unit == 0x29) {
      depth--;
      if (depth == 0) {
        return text.substring(openIndex + 1, i);
      }
    }
  }
  return null;
}

/// Extracts repository names from `use_repo(<var>, ...)` calls in [stripped].
Set<String> extractUseRepos(String stripped, String repoVar) {
  final repos = <String>{};
  final pattern = RegExp('\\buse_repo\\s*\\(\\s*${RegExp.escape(repoVar)}\\b');
  for (final Match match in pattern.allMatches(stripped)) {
    final int openParen = stripped.indexOf('(', match.start);
    if (openParen < 0) continue;
    final String? body = balancedParenBody(stripped, openParen);
    if (body == null) continue;
    for (final Match m in RegExp(
      r'["\x27]([^"\x27]+)["\x27]',
    ).allMatches(body)) {
      repos.add(m.group(1)!);
    }
  }
  return repos;
}

/// Whether [buildContent] enables the `gazelle:dart_flutter_rules` directive.
bool hasFlutterRulesDirective(String buildContent) {
  final pattern = RegExp(
    r'^[ \t]*#[ \t]*gazelle:dart_flutter_rules(?:[ \t]+(\S+))?',
    multiLine: true,
  );
  final Iterable<RegExpMatch> matches = pattern.allMatches(buildContent);
  if (matches.isEmpty) return false;
  final String value = (matches.last.group(1) ?? '').toLowerCase();
  return value != 'false' && value != 'off';
}

/// Non-empty lines of [content] that are not comments.
List<String> nonCommentLines(String content) {
  return <String>[
    for (final String line in content.split('\n'))
      if (line.trim().isNotEmpty && !line.trimLeft().startsWith('#'))
        line.trim(),
  ];
}

/// Whether [strippedBuild] exports `pubspec.lock`.
bool exportsLockFile(String strippedBuild) {
  return RegExp(
    r'\bexports_files\s*\([^)]*["\x27]pubspec\.lock["\x27]',
    dotAll: true,
  ).hasMatch(strippedBuild);
}

/// Sanitizes [raw] into a Bazel identifier, using [fallback] if needed.
String sanitizeIdentifier(String raw, {String fallback = 'flutter_app'}) {
  final String lower = raw.toLowerCase().replaceAll(RegExp('[^a-z0-9_]'), '_');
  if (lower.isEmpty || RegExp('^[0-9_]').hasMatch(lower)) {
    return fallback;
  }
  return lower;
}

/// Escapes [raw] for use inside a Starlark double-quoted string.
String escapeStarlarkString(String raw) => raw
    .replaceAll(r'\', r'\\')
    .replaceAll('"', r'\"')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r')
    .replaceAll('\t', r'\t');

/// Collapses line breaks in [raw] for a single-line Starlark comment.
String commentText(String raw) => raw.replaceAll(RegExp(r'[\r\n]+'), ' ');
