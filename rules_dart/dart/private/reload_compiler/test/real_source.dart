/// Real source files: what they declare, and where.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:convert' show utf8;

import 'package:_fe_analyzer_shared/src/scanner/token.dart';
import 'package:front_end/src/util/parser_ast.dart';
import 'package:front_end/src/util/parser_ast_helper.dart';

/// What a declaration in a real file is.
enum Kind {
  variable,
  constant,
  function,
  getter,
  setter,
  field,
  staticField,
  staticConstant,
  method,
  staticMethod,
  operator,
  constructor,
  constConstructor,
  factory,
  enumValue,
  classType,
  mixin,
  mixinApplication,
  extension,
  extensionType,
  enumType,
  alias,
  importDirective,
  exportDirective;

  bool get isDirective => this == importDirective || this == exportDirective;
}

const _modifiers = {
  'abstract', 'external', 'static', 'covariant', 'late', 'var', 'final', //
  'const', 'factory', 'augment',
};

/// A declaration, by its tokens.
class Place {
  Place(
    this.kind,
    this.name, {
    required this.inside,
    required this.first,
    required this.begin,
    required this.last,
    required this.nameToken,
    this.parameters,
  });

  final Kind kind;

  /// The name, or the URI of a directive, or nothing.
  final String name;

  /// The class or other declaration that it is a member of, or nothing.
  final String inside;

  /// Its first token, of an annotation when it has one.
  final Token first;

  /// Its first token after the annotations.
  final Token begin;
  final Token last;
  final Token nameToken;

  /// The `(` of its parameters.
  final Token? parameters;

  bool has(String modifier) => this.modifier(modifier) != null;

  Token? modifier(String word) {
    for (Token t = begin; _modifiers.contains(t.lexeme); t = t.next!) {
      if (t.lexeme == word) return t;
    }
    return null;
  }

  /// The token after the modifiers: of the type, when there is one.
  Token get afterModifiers {
    Token t = begin;
    while (t != nameToken && _modifiers.contains(t.lexeme)) {
      t = t.next!;
    }
    return t;
  }

  /// The word `get` or `set` or `operator` before the name, or the name.
  Token get beforeName {
    final Token? before = nameToken.previous;
    return before != null &&
            before.charOffset >= begin.charOffset &&
            const {'get', 'set', 'operator'}.contains(before.lexeme)
        ? before
        : nameToken;
  }

  /// Where its type is written, or null when it has none.
  (Token, Token)? get type {
    final Token from = afterModifiers;
    final Token to = beforeName;
    return from == to ? null : (from, to.previous!);
  }

  /// The first token after the parameters, or after the name.
  Token get rest => (parameters?.endGroup ?? nameToken).next!;

  /// The names of its supertypes, as they are written in its head.
  List<String> get supertypes {
    if (kind != Kind.classType && kind != Kind.mixin) return const [];
    final names = <String>[];
    var isHead = false;
    for (
      Token t = nameToken.next!;
      t.charOffset < body.charOffset;
      t = _skip(t)
    ) {
      if (const {'extends', 'with', 'implements', 'on'}.contains(t.lexeme)) {
        isHead = true;
      } else if (isHead && t.isIdentifier && t.next!.lexeme != '.') {
        names.add(t.lexeme);
      }
    }
    return names;
  }

  /// The `{` that [last] closes, or [last].
  Token get body {
    for (Token t = nameToken; t != last && !t.isEof; t = t.next!) {
      if (t.endGroup == last) return t;
    }
    return last;
  }

  /// The parameters, each from its first to its last token, with the bracket
  /// that it is in.
  List<Parameter> get parameterList {
    final Token? open = parameters;
    return open?.endGroup == null ? const [] : _parameters(open!, '(');
  }
}

/// A parameter of a function.
class Parameter {
  Parameter(this.first, this.last, this.bracket);

  final Token first;
  final Token last;

  /// `(` for a required one without a name, else `[` or `{`.
  final String bracket;

  Token? get assignment => _find((t) => t.lexeme == '=');

  Token? get name {
    final Token? end = _find((t) => t.lexeme == '=' || t.lexeme == '(');
    Token t = end == null ? last : end.previous!;
    if (t.lexeme == '?') t = t.previous!;
    return t.isIdentifier ? t : null;
  }

  Token? _find(bool Function(Token) test) {
    for (Token t = first; ; t = _skip(t)) {
      if (t.charOffset > last.charOffset) return null;
      if (test(t)) return t;
    }
  }
}

/// The token after [t], or after the group that [t] opens.
Token _skip(Token t) => (t.endGroup ?? t).next!;

List<Parameter> _parameters(Token open, String bracket) {
  final result = <Parameter>[];
  final Token close = open.endGroup!;
  Token? first;
  for (Token t = open.next!; ; t = _skip(t)) {
    final atEnd = t == close;
    if (atEnd || t.lexeme == ',') {
      if (first != null) result.add(Parameter(first, t.previous!, bracket));
      first = null;
      if (atEnd) return result;
    } else if (first == null && (t.lexeme == '[' || t.lexeme == '{')) {
      result.addAll(_parameters(t, t.lexeme));
    } else {
      first ??= t;
    }
  }
}

/// A file that was parsed: its tokens, and all its declarations in order.
class ParsedFile {
  factory ParsedFile(String text) {
    final CompilationUnitEnd unit = getAST(
      utf8.encode(text),
      includeBody: false,
    );
    final reader = _Reader();
    for (final ParserAstNode node in unit.children ?? const []) {
      if (node is TopLevelDeclarationEnd) reader.read(node, '');
      // Directives with an error in them come as other nodes.
      if (node is ImportEnd || node is ExportEnd) reader.read(node, '');
    }
    return ParsedFile._(unit.token, reader.places, reader.parts);
  }
  ParsedFile._(this.end, this.places, this.parts);

  final Token end;
  final List<Place> places;

  /// The URIs of its parts.
  final List<String> parts;
}

class _Reader {
  final List<Place> places = [];
  final List<String> parts = [];

  void read(ParserAstNode node, String inside) {
    Token? annotation;
    void take(ParserAstNode child) {
      switch (child) {
        case final MetadataStarEnd all:
          for (final ParserAstNode one in all.children ?? const []) {
            if (one is MetadataEnd) annotation ??= one.beginToken;
          }
        case final PartEnd part:
          parts.add(part.getPartUriString());
        default:
          _declaration(child, inside, annotation);
      }
    }

    if (node is ImportEnd || node is ExportEnd) return take(node);
    node.children?.forEach(take);
  }

  void _add(
    Kind kind,
    String name,
    String inside,
    Token? annotation,
    Token begin,
    Token last,
    Token nameToken, [
    Token? parameters,
  ]) {
    // What the parser made up after an error has no place.
    if (last.charOffset < begin.charOffset || nameToken.isSynthetic) return;
    places.add(
      Place(
        kind,
        name,
        inside: inside,
        first: annotation ?? begin,
        begin: begin,
        last: last,
        nameToken: nameToken,
        parameters: parameters,
      ),
    );
  }

  void _declaration(ParserAstNode node, String inside, Token? annotation) {
    // An edit can leave something that has no name.
    if (node.children?.any((c) => c is RecoverableErrorHandle) ?? false) return;
    switch (node) {
      case final ImportEnd i when i.semicolon != null:
        _add(
          Kind.importDirective,
          _chosen(i.importKeyword, i.semicolon!) ?? i.getImportUriString(),
          '',
          annotation,
          i.importKeyword,
          i.semicolon!,
          i.importKeyword.next!,
        );
      case final ExportEnd e:
        _add(
          Kind.exportDirective,
          _chosen(e.exportKeyword, e.semicolon) ?? e.getExportUriString(),
          '',
          annotation,
          e.exportKeyword,
          e.semicolon,
          e.exportKeyword.next!,
        );
      case final TopLevelFieldsEnd f when f.count == 1:
        final Token name = f.getFieldIdentifiers().single.token;
        _add(
          f.varFinalOrConst?.lexeme == 'const' ? Kind.constant : Kind.variable,
          name.lexeme,
          '',
          annotation,
          f.beginToken,
          f.endToken,
          name,
        );
      case final FieldsEnd f when f.count == 1:
        final Token name = f.getFieldIdentifiers().single.token;
        _add(
          f.varFinalOrConst?.lexeme == 'const'
              ? Kind.staticConstant
              : f.staticToken != null
              ? Kind.staticField
              : Kind.field,
          name.lexeme,
          inside,
          annotation,
          f.beginToken,
          f.endToken,
          name,
        );
      case final TopLevelMethodEnd m:
        _add(
          _accessor(m.getOrSet) ?? Kind.function,
          m.getNameIdentifierToken().lexeme,
          '',
          annotation,
          m.beginToken,
          m.endToken,
          m.getNameIdentifierToken(),
          m.getOrSet?.lexeme == 'get'
              ? null
              : _open(m.getNameIdentifierToken(), m.endToken),
        );
      case final MethodEnd m:
        final Token name = m.getNameIdentifierToken();
        final isOperator = name.previous?.lexeme == 'operator';
        var isStatic = false;
        for (
          Token t = m.beginToken;
          _modifiers.contains(t.lexeme);
          t = t.next!
        ) {
          if (t.lexeme == 'static') isStatic = true;
        }
        _add(
          isOperator
              ? Kind.operator
              : _accessor(m.getOrSet) ??
                    (isStatic ? Kind.staticMethod : Kind.method),
          name.lexeme,
          inside,
          annotation,
          m.beginToken,
          m.endToken,
          name,
          m.getOrSet?.lexeme == 'get'
              ? null
              : isOperator
              ? m.beginParam
              : _open(name, m.endToken),
        );
      case final ConstructorEnd c:
        _constructor(
          _startsWith(c.beginToken, 'const')
              ? Kind.constConstructor
              : Kind.constructor,
          c.beginParam,
          inside,
          annotation,
          c.beginToken,
          c.endToken,
        );
      case final FactoryEnd f:
        final Token? open = _open(f.factoryKeyword, f.endToken);
        if (open != null) {
          _constructor(
            Kind.factory,
            open,
            inside,
            annotation,
            f.beginToken,
            f.endToken,
          );
        }
      case final TypedefEnd t:
        final Token name = t.getNameIdentifier().token;
        _add(
          Kind.alias,
          name.lexeme,
          '',
          annotation,
          t.typedefKeyword,
          t.endToken,
          name,
        );
      case final ClassDeclarationEnd c:
        final begin = c.children!.first as ClassDeclarationBegin;
        _type(Kind.classType, c, begin.name, annotation, c.beginToken);
      case final NamedMixinApplicationEnd n:
        _add(
          Kind.mixinApplication,
          n.classKeyword.next!.lexeme,
          '',
          annotation,
          n.begin,
          n.endToken,
          n.classKeyword.next!,
        );
      case final MixinDeclarationEnd m:
        _type(
          Kind.mixin,
          m,
          m.getMixinIdentifier().token,
          annotation,
          m.beginToken,
        );
      case final ExtensionDeclarationEnd e:
        final Token? name = e.getExtensionName();
        _type(
          Kind.extension,
          e,
          name ?? e.extensionKeyword,
          annotation,
          e.beginToken,
          name: name?.lexeme ?? '',
        );
      case final ExtensionTypeDeclarationEnd e:
        final Token? name = e.getExtensionTypeName();
        if (name != null) {
          _type(Kind.extensionType, e, name, annotation, e.beginToken);
        }
      case final EnumDeclarationEnd e:
        final Token name = e.getEnumIdentifier().token;
        _type(Kind.enumType, e, name, annotation, e.beginToken);
        // The values, up to the first `;` outside of a group.
        for (Token t = e.leftBrace.next!; t != e.leftBrace.endGroup;) {
          Token? first;
          while (t.lexeme == '@') {
            first ??= t;
            t = t.next!;
            while (t.next!.lexeme == '.') {
              t = t.next!.next!;
            }
            t = _skip(t);
            if (t.lexeme == '(') t = _skip(t);
          }
          if (!t.isIdentifier) break;
          final value = t;
          while (t != e.leftBrace.endGroup &&
              t.lexeme != ',' &&
              t.lexeme != ';') {
            t = _skip(t);
          }
          _add(
            Kind.enumValue,
            value.lexeme,
            name.lexeme,
            first,
            value,
            t.previous!,
            value,
          );
          if (t.lexeme != ',') break;
          t = t.next!;
        }
      default:
    }
  }

  /// The URI of a conditional directive that an app without a browser gets.
  static String? _chosen(Token from, Token to) {
    for (var t = from; t != to; t = t.next!) {
      if (t.lexeme != 'if' || t.next!.lexeme != '(') continue;
      final String library = t.next!.endGroup!.previous!.lexeme;
      if (!const {'io', 'ffi', 'isolate'}.contains(library)) continue;
      final String uri = t.next!.endGroup!.next!.lexeme;
      return uri.substring(1, uri.length - 1);
    }
    return null;
  }

  static bool _startsWith(Token begin, String word) {
    for (var t = begin; _modifiers.contains(t.lexeme); t = t.next!) {
      if (t.lexeme == word) return true;
    }
    return false;
  }

  static Kind? _accessor(Token? word) => switch (word?.lexeme) {
    'get' => Kind.getter,
    'set' => Kind.setter,
    _ => null,
  };

  /// The first `(` after [from], outside of type parameters.
  static Token? _open(Token from, Token last) {
    for (Token t = from.next!; t.charOffset <= last.charOffset; t = _skip(t)) {
      if (t.lexeme == '(') return t;
      if (t.isEof) break;
    }
    return null;
  }

  void _constructor(
    Kind kind,
    Token open,
    String inside,
    Token? annotation,
    Token begin,
    Token last,
  ) {
    final Token name = open.previous!;
    _add(
      kind,
      name.previous?.lexeme == '.' ? name.lexeme : '',
      inside,
      annotation,
      begin,
      last,
      name,
      open,
    );
  }

  void _type(
    Kind kind,
    ParserAstNode node,
    Token nameToken,
    Token? annotation,
    Token begin, {
    String? name,
  }) {
    var last = nameToken;
    for (Token t = nameToken.next!; !t.isEof; t = _skip(t)) {
      last = t;
      if (t.lexeme == ';') break;
      if (t.lexeme == '{' && t.endGroup != null) {
        last = t.endGroup!;
        break;
      }
    }
    final String own = name ?? nameToken.lexeme;
    _add(kind, own, '', annotation, begin, last, nameToken);
    void members(ParserAstNode node) {
      for (final ParserAstNode child in node.children ?? const []) {
        if (child is ClassOrMixinOrExtensionBodyEnd) members(child);
        if (child is MemberEnd) read(child, own);
      }
    }

    members(node);
  }
}

/// What the choice of an edit has to know of a file, without its tokens.
class FileIndex {
  factory FileIndex(String text) {
    final file = ParsedFile(text);
    final words = <String>{};
    Token t = file.end;
    while (t.previous != null && t.previous != t && !t.previous!.isEof) {
      t = t.previous!;
      if (t.isIdentifier) words.add(t.lexeme);
    }
    return FileIndex._(
      words,
      [for (final Place p in file.places) (p.kind, p.name, p.inside)],
      file.parts,
      {
        for (final Place p in file.places)
          if (p.supertypes case final List<String> all when all.isNotEmpty)
            p.name: all,
      },
    );
  }
  FileIndex._(this.words, this.places, this.parts, this.supertypes);

  /// Every identifier in it.
  final Set<String> words;

  /// The declarations, in the order of [ParsedFile.places].
  final List<(Kind, String name, String inside)> places;
  final List<String> parts;

  /// The names in the heads of its classes, by the name of the class.
  final Map<String, List<String>> supertypes;
}

/// The files of a program, which an edit does not change in place.
class RealProgram {
  RealProgram(this.files);

  /// The text of every file, by path: `/<package>/lib/...`.
  final Map<String, String> files;

  RealProgram withFiles(Map<String, String> changed) =>
      RealProgram({...files, ...changed});
}

/// The indexes of a program's files, kept from one edit to the next.
class ProgramIndex {
  final Map<String, (String, FileIndex)> _files = {};

  /// How many files have a word.
  final Map<String, int> uses = {};

  /// How many declarations have a name.
  final Map<String, int> declared = {};

  /// The members of a class of that name, its own and those of its supertypes.
  final Map<String, Set<(Kind, String)>> _members = {};

  /// The classes whose head has a name.
  final Map<String, Set<String>> subtypes = {};
  final Map<String, Set<String>> _supertypes = {};

  /// What a class of that name inherits, of the instance members that others
  /// can name.
  List<(Kind, String)> inherited(String type) {
    final seen = <String>{type};
    final todo = <String>[...?_supertypes[type]];
    final result = <(Kind, String)>{};
    while (todo.isNotEmpty) {
      final String next = todo.removeLast();
      if (!seen.add(next)) continue;
      result.addAll(_members[next] ?? const {});
      todo.addAll(_supertypes[next] ?? const {});
    }
    return [...result];
  }

  /// What a new file brings; what an edit takes away stays, which costs a few
  /// edits that change nothing of this.
  void _relate(FileIndex index) {
    for (final (Kind kind, String name, String inside) in index.places) {
      if (inside.isEmpty || name.startsWith('_')) continue;
      if (const {
        Kind.field,
        Kind.getter,
        Kind.setter,
        Kind.method,
      }.contains(kind)) {
        (_members[inside] ??= {}).add((kind, name));
      }
    }
    for (final MapEntry(key: type, value: above) in index.supertypes.entries) {
      (_supertypes[type] ??= {}).addAll(above);
      for (final name in above) {
        (subtypes[name] ??= {}).add(type);
      }
    }
  }

  void _count(FileIndex index, int by) {
    for (final String word in index.words) {
      uses[word] = (uses[word] ?? 0) + by;
    }
    for (final (_, String name, _) in index.places) {
      declared[name] = (declared[name] ?? 0) + by;
    }
  }

  FileIndex file(String path) => _files[path]!.$2;

  /// Reads what changed, of the files at [paths].
  void update(RealProgram program, Iterable<String> paths) {
    for (final path in paths) {
      final String text = program.files[path]!;
      final (String, FileIndex)? old = _files[path];
      if (old != null && identical(old.$1, text)) continue;
      if (old != null) _count(old.$2, -1);
      final index = FileIndex(text);
      _files[path] = (text, index);
      _count(index, 1);
      _relate(index);
    }
  }

  /// Every file that the one at [entry] leads to, which has to be in
  /// [program]; what is not there, of `dart:` say, is left out.
  Set<String> reach(RealProgram program, String entry) {
    final reached = <String>{entry};
    final todo = <String>[entry];
    while (todo.isNotEmpty) {
      final String path = todo.removeLast();
      update(program, [path]);
      final FileIndex index = file(path);
      for (final String uri in [
        ...index.parts,
        for (final (Kind kind, String name, _) in index.places)
          if (kind.isDirective) name,
      ]) {
        final String? target = resolve(path, uri);
        if (target == null || !program.files.containsKey(target)) continue;
        if (reached.add(target)) todo.add(target);
      }
    }
    return reached;
  }

  /// The path that [uri] means in the file at [path], or null for `dart:`.
  static String? resolve(String path, String uri) {
    if (uri.startsWith('dart:')) return null;
    if (uri.startsWith('package:')) {
      final List<String> parts = uri.substring(8).split('/');
      return '/${parts.first}/lib/${parts.skip(1).join('/')}';
    }
    return Uri.parse('file://$path').resolve(uri).path;
  }

  /// How the file at [path] is imported.
  static String uri(String path) {
    final List<String> parts = path.split('/');
    return 'package:${parts[1]}/${parts.skip(3).join('/')}';
  }
}
