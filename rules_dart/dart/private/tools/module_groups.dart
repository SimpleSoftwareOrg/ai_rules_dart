/// The files of a large package in groups, for the compiler to compile one
/// after another: each group after those it imports, an import cycle never
/// cut.
///
/// Nothing here has to be exact. A file whose directives cannot be told goes
/// last, and the compiler starts over when a group turns out to need a file
/// that is not in it or in one before.
library;

import 'dart:typed_data';

import 'package:_fe_analyzer_shared/src/scanner/error_token.dart'
    show ErrorToken;
import 'package:_fe_analyzer_shared/src/scanner/scanner.dart' show scan;
import 'package:_fe_analyzer_shared/src/scanner/token.dart' show Token;

/// An import or export: its URI, and those a condition gives in its place.
typedef NamedLibrary = ({
  String uri,
  List<({String key, String value, String uri})> conditional,
});

/// What the directives of a file name.
class Directives {
  final List<NamedLibrary> libraries = [];
  final List<String> parts = [];

  /// Whether the file is a part.
  bool isPart = false;
}

/// The directives [source] begins with, or null when they cannot be told.
Directives? directivesOf(Uint8List source) {
  for (var length = 4096; length < source.length; length *= 8) {
    final Uint8List start = Uint8List.sublistView(source, 0, length);
    final Directives? found = _directives(start, whole: false);
    if (found != null) return found;
  }
  return _directives(source, whole: true);
}

const _words = {'library', 'import', 'export', 'part', 'augment'};

/// Null when [source] ends before the directives do, unless it is the [whole]
/// file.
Directives? _directives(Uint8List source, {required bool whole}) {
  final found = Directives();
  Token token;
  try {
    token = scan(source).tokens;
  } on Object {
    return null;
  }
  // The scanner puts what it could not read first: the end cuts a block.
  while (token is ErrorToken) {
    token = token.next!;
  }
  while (true) {
    if (token.isEof) return whole ? found : null;
    if (token.lexeme == '@') {
      token = token.next!.next!;
      while (token.lexeme == '.') {
        token = token.next!.next!;
      }
      if (token.lexeme == '(') token = token.endGroup?.next ?? token.next!;
      continue;
    }
    if (!_words.contains(token.lexeme)) {
      // The last word may be cut.
      return !whole && token.next!.isEof ? null : found;
    }
    final directive = <String>[];
    while (token.lexeme != ';') {
      if (token.isEof) return null;
      directive.add(token.lexeme);
      token = token.next!;
    }
    token = token.next!;
    if (!_add(found, directive)) return null;
  }
}

/// Whether [directive] could be told, and is added [to] the others.
bool _add(Directives to, List<String> directive) {
  switch (directive) {
    case ['part', 'of', ...]:
      to.isPart = true;
    case ['part', final String literal, ...]:
      final String? uri = _text(literal);
      if (uri == null) return false;
      to.parts.add(uri);
    case [
      'import' || 'export',
      final String literal,
      ...final List<String> rest,
    ]:
      final String? uri = _text(literal);
      if (uri == null) return false;
      final conditional = <({String key, String value, String uri})>[];
      for (var i = 0; i + 1 < rest.length; i++) {
        if (rest[i] != 'if' || rest[i + 1] != '(') continue;
        final ({String key, String value, String uri})? branch = _condition(
          rest,
          i + 2,
          rest.indexOf(')', i),
        );
        if (branch == null) return false;
        conditional.add(branch);
      }
      to.libraries.add((uri: uri, conditional: conditional));
  }
  return true;
}

({String key, String value, String uri})? _condition(
  List<String> words,
  int from,
  int to,
) {
  if (to < from || to + 1 >= words.length) return null;
  final int equals = words.indexOf('==', from);
  final bool compares = equals >= 0 && equals < to;
  final String? value = compares ? _text(words[equals + 1]) : 'true';
  final String? uri = _text(words[to + 1]);
  if (value == null || uri == null) return null;
  return (
    key: words.sublist(from, compares ? equals : to).join(),
    value: value,
    uri: uri,
  );
}

final _literal = RegExp('^r?("""|\'\'\'|"|\')(.*)\\1\$', dotAll: true);

/// What the string [literal] holds, or null when it is no whole one.
String? _text(String literal) => _literal.firstMatch(literal)?[2];

/// A source of the package.
typedef GroupSource = ({Uri uri, int bytes, Directives? directives});

/// [sources] in groups of about [groupBytes], in the order to compile them, and
/// those that go `last`: each that names a library that is neither a source
/// nor [isThere], or a part that is no source, and whatever imports it. The
/// front end says which of them the module leaves out.
({List<List<Uri>> groups, List<Uri> last}) groupSources(
  List<GroupSource> sources, {
  required int groupBytes,
  required bool Function(Uri uri) isThere,
  required String? Function(String key) valueOf,
}) {
  final byUri = <Uri, GroupSource>{for (final s in sources) s.uri: s};
  final uses = <Uri, Set<Uri>>{for (final s in sources) s.uri: {}};
  final users = <Uri, Set<Uri>>{for (final s in sources) s.uri: {}};
  void use(Uri user, Uri used) {
    uses[user]!.add(used);
    users[used]!.add(user);
  }

  final last = <Uri>{};
  final owned = <Uri>{};
  for (final (:uri, bytes: _, :directives) in sources) {
    if (directives == null) {
      last.add(uri);
      continue;
    }
    for (final NamedLibrary library in directives.libraries) {
      final String chosen = library.conditional
          .firstWhere(
            (branch) => valueOf(branch.key) == branch.value,
            orElse: () => (key: '', value: '', uri: library.uri),
          )
          .uri;
      final Uri? relative = Uri.tryParse(chosen);
      if (relative == null) {
        last.add(uri);
        continue;
      }
      final Uri named = uri.resolveUri(relative);
      if (byUri.containsKey(named)) {
        use(uri, named);
      } else if (!isThere(named)) {
        last.add(uri);
      }
    }
    for (final String part in directives.parts) {
      final Uri? relative = Uri.tryParse(part);
      final Uri? named = relative == null ? null : uri.resolveUri(relative);
      if (named != null && byUri.containsKey(named)) {
        // A part goes with its library.
        use(uri, named);
        use(named, uri);
        owned.add(named);
      } else {
        last.add(uri);
        if (named != null) isThere(named);
      }
    }
  }
  for (final (:uri, bytes: _, :directives) in sources) {
    if (directives != null && directives.isPart && !owned.contains(uri)) {
      last.add(uri);
    }
  }
  final List<Uri> open = last.toList();
  while (open.isNotEmpty) {
    open.addAll(users[open.removeLast()]!.where(last.add));
  }

  final groups = <List<Uri>>[];
  var room = 0;
  for (final List<Uri> cycle in stronglyConnected([
    for (final s in sources)
      if (!last.contains(s.uri)) s.uri,
  ], (uri) => uses[uri]!)) {
    final int bytes = cycle.fold(0, (sum, uri) => sum + byUri[uri]!.bytes);
    if (groups.isEmpty || bytes > room) {
      groups.add([]);
      room = groupBytes;
    }
    groups.last.addAll(cycle);
    room -= bytes;
  }
  return (groups: groups, last: last.toList());
}

/// The strongly connected components of [nodes], each after those that its
/// [successors] are in. Both decide the order.
List<List<T>> stronglyConnected<T extends Object>(
  Iterable<T> nodes,
  Iterable<T> Function(T node) successors,
) {
  final index = <T, int>{};
  final low = <T, int>{};
  final stack = <T>[];
  final onStack = <T>{};
  final out = <List<T>>[];
  void visit(T v) {
    index[v] = low[v] = index.length;
    stack.add(v);
    onStack.add(v);
    for (final T w in successors(v)) {
      if (!index.containsKey(w)) {
        visit(w);
        if (low[w]! < low[v]!) low[v] = low[w]!;
      } else if (onStack.contains(w) && index[w]! < low[v]!) {
        low[v] = index[w]!;
      }
    }
    if (low[v] == index[v]) {
      final component = <T>[];
      T w;
      do {
        w = stack.removeLast();
        onStack.remove(w);
        component.add(w);
      } while (w != v);
      out.add(component);
    }
  }

  for (final T node in nodes) {
    if (!index.containsKey(node)) visit(node);
  }
  return out;
}
