/// Edits of real source files, at places that a parser found.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:math' show Random;

import 'package:_fe_analyzer_shared/src/scanner/error_token.dart'
    show ErrorToken;
import 'package:_fe_analyzer_shared/src/scanner/token.dart';

import 'real_source.dart';

/// An edit of a program: what it was, where, and the files it gave.
/// Its `names` are those it is about, for an edit of another file to go with it.
typedef RealEdit = ({
  String kind,
  Kind place,
  String where,
  Set<String> names,
  RealProgram after,
});

/// A piece of a file with another text in its place.
typedef _Change = (int start, int end, String text);

typedef _Editor = List<_Change>? Function(EditSource source, Place place);

const Set<Kind> _variables = {
  Kind.variable,
  Kind.constant,
  Kind.field,
  Kind.staticField,
  Kind.staticConstant,
};
const Set<Kind> _functions = {Kind.function, Kind.method, Kind.staticMethod};
const Set<Kind> _constructors = {
  Kind.constructor,
  Kind.constConstructor,
  Kind.factory,
};
const Set<Kind> _types = {
  Kind.classType,
  Kind.mixin,
  Kind.extension,
  Kind.extensionType,
  Kind.enumType,
};
const Set<Kind> _bodies = {
  ..._functions,
  ..._constructors,
  Kind.getter,
  Kind.setter,
  Kind.operator,
};
const Set<Kind> _named = {
  ..._variables,
  ..._functions,
  ..._types,
  Kind.getter,
  Kind.setter,
  Kind.enumValue,
  Kind.alias,
  Kind.mixinApplication,
};
const Set<Kind> _typed = {
  ..._variables,
  ..._functions,
  Kind.getter,
  Kind.operator,
};
const Set<Kind> _members = {
  Kind.field,
  Kind.staticField,
  Kind.staticConstant,
  Kind.method,
  Kind.staticMethod,
  Kind.getter,
  Kind.setter,
  ..._constructors,
  Kind.operator,
};
final Set<Kind> _all = {...Kind.values};
final Set<Kind> _declarations = {
  for (final kind in Kind.values)
    if (!kind.isDirective) kind,
};

/// Types that hold what another one does, so that an edit often compiles.
const _wider = {
  'int': 'num',
  'double': 'num',
  'num': 'Object',
  'String': 'Object',
  'bool': 'Object',
  'List': 'Iterable',
  'Set': 'Iterable',
  'void': 'dynamic',
  'Object': 'dynamic',
  'dynamic': 'Object?',
};

/// Types that hold less, for members without a body.
const _narrower = {
  'num': 'int',
  'Object': 'String',
  'Iterable': 'List',
  'dynamic': 'int',
  'void': 'Never',
};

/// Makes edits from a seed.
class EditSource {
  EditSource(int seed, this.index) : random = Random(seed);

  final Random random;
  final ProgramIndex index;
  var _names = 0;

  /// The files where edits are made.
  List<String> paths = const [];

  late RealProgram _program;
  late String _path;

  /// The declarations of the file at [_path].
  List<Place> _places = const [];

  bool once(int n) => random.nextInt(n) == 0;
  T _one<T>(List<T> from) => from[random.nextInt(from.length)];

  String _fresh() => 'zq${_names++}';

  /// A name that others use too: mostly one that several files declare.
  String _shared() {
    for (var i = 0; ; i++) {
      final List<(Kind, String, String)> places = index
          .file(_one(paths))
          .places;
      if (places.isEmpty) continue;
      final (Kind kind, String name, _) = _one(places);
      if (i > 200) return _fresh();
      if (!_members.contains(kind) || !_isName(name) || name.startsWith('_')) {
        continue;
      }
      if ((index.declared[name] ?? 0) > 2 || i > 100) return name;
    }
  }

  static bool _isName(String name) =>
      RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(name);

  /// The kinds of edits by name, each with the declarations it is for.
  static final Map<String, (Set<Kind>, _Editor)> _editors = {
    'remove': (_declarations, _remove),
    'rename': (_named, (s, p) => [_replace(p.nameToken, s._fresh())]),
    'another name that others have': (
      _members.difference(_constructors).difference({Kind.operator}),
      (s, p) => [_replace(p.nameToken, s._shared())],
    ),
    'copy': (_named, (s, p) => s._copy(p, s._fresh())),
    'copy with a name that others have': (
      _named,
      (s, p) => s._copy(p, s._shared()),
    ),
    'swap with the next': (_declarations, (s, p) => s._swap(p)),
    'comment above': (_all, (s, p) => [_before(p.first, '// A word.\n')]),
    'comment behind': (_all, (s, p) => [_after(p.last, ' // A word.')]),
    'comment in the name': (
      _declarations,
      (s, p) => [_after(p.nameToken, ' /* a word */')],
    ),
    'annotation': (
      _declarations,
      (s, p) => [_before(p.begin, "@Deprecated('${s._fresh()}') ")],
    ),
    'pragma': (
      _bodies,
      (s, p) => [_before(p.begin, "@pragma('vm:never-inline') ")],
    ),
    'no annotation': (
      _declarations,
      (s, p) => p.first == p.begin ? null : [_cut(p.first, p.begin)],
    ),
    'type with or without null': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        return type == null ? null : [_nullable(type.$2)];
      },
    ),
    'wider type': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        return type == null ? null : _widen(type.$1, type.$2);
      },
    ),
    'narrower type': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        return type == null ? null : _widen(type.$1, type.$2, _narrower);
      },
    ),
    'type dynamic': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        return type == null ? null : [_over(type, 'dynamic ')];
      },
    ),
    'no type': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        if (type == null) return null;
        final bool needsWord =
            _variables.contains(p.kind) &&
            !p.has('final') &&
            !p.has('const') &&
            !p.has('var');
        return [_over(type, needsWord ? 'var ' : '')];
      },
    ),
    'a type': (
      _typed,
      (s, p) {
        if (p.type != null) return null;
        final Token? word = p.modifier('var');
        return word == null
            ? [_before(p.beforeName, 'Object? ')]
            : [_replace(word, 'Object?')];
      },
    ),
    'type argument': (
      _typed,
      (s, p) {
        final (Token, Token)? type = p.type;
        if (type == null) return null;
        for (Token t = type.$1; t != type.$2; t = t.next!) {
          if (t.lexeme == '<' && t.endGroup != null) {
            return s.once(2)
                ? _widen(t.next!, t.next!)
                : [_over((t, t.endGroup!), '')];
          }
        }
        return null;
      },
    ),
    'final or not': (
      {Kind.variable, Kind.field, Kind.staticField},
      (s, p) {
        final Token? word = p.modifier('final');
        if (word != null) {
          return [_replace(word, p.type == null ? 'var' : '')];
        }
        final Token? open = p.modifier('var');
        return open != null
            ? [_replace(open, 'final')]
            : [_before(p.afterModifiers, 'final ')];
      },
    ),
    'late or not': (
      {Kind.variable, Kind.field, Kind.staticField},
      (s, p) {
        final Token? word = p.modifier('late');
        if (word != null) return [_replace(word, '')];
        final Token before =
            p.modifier('final') ?? p.modifier('var') ?? p.afterModifiers;
        return [_before(before, 'late ')];
      },
    ),
    'static or not': (
      {
        Kind.field,
        Kind.staticField,
        Kind.method,
        Kind.staticMethod,
        Kind.getter,
        Kind.setter,
      },
      (s, p) {
        if (p.inside.isEmpty) return null;
        final Token? word = p.modifier('static');
        return word != null
            ? [_replace(word, '')]
            : [_before(p.begin, 'static ')];
      },
    ),
    'const or final': (
      {Kind.constant, Kind.staticConstant, Kind.variable, Kind.staticField},
      (s, p) {
        final Token? word = p.modifier('const') ?? p.modifier('final');
        if (word == null) return null;
        return [_replace(word, word.lexeme == 'const' ? 'final' : 'const')];
      },
    ),
    'value': (_variables, (s, p) => s._literal(p.nameToken, p.last)),
    'no value': (
      _variables,
      (s, p) {
        if (p.rest.lexeme != '=') return null;
        return [(_start(p.rest), _start(p.last), '')];
      },
    ),
    'field to getter': (
      {
        Kind.variable,
        Kind.field,
        Kind.staticField,
        Kind.constant,
        Kind.staticConstant,
      },
      (s, p) {
        final (Token, Token)? type = p.type;
        final hasValue = p.rest.lexeme == '=';
        return [
          for (final word in const [
            'final',
            'late',
            'var',
            'const',
            'covariant',
          ])
            if (p.modifier(word) case final Token found) _replace(found, ''),
          _before(p.nameToken, type == null ? 'dynamic get ' : 'get '),
          if (hasValue)
            _replace(p.rest, '=>')
          else
            _before(p.last, ' => throw 0'),
        ];
      },
    ),
    'getter to field': (
      {Kind.getter},
      (s, p) {
        if (p.rest.lexeme != '=>') return null;
        return [
          _before(p.afterModifiers, 'late final '),
          _replace(p.beforeName, ''),
          _replace(p.rest, '='),
        ];
      },
    ),
    'getter to method': (
      {Kind.getter},
      (s, p) {
        return [_replace(p.beforeName, ''), _after(p.nameToken, '()')];
      },
    ),
    'method to getter': (
      {Kind.method, Kind.staticMethod, Kind.function},
      (s, p) {
        final Token? open = p.parameters;
        if (open == null || open.next != open.endGroup) return null;
        if (open.previous != p.nameToken) return null;
        return [
          _before(p.nameToken, 'get '),
          _over((open, open.endGroup!), ''),
        ];
      },
    ),
    'a setter too': (
      {Kind.getter},
      (s, p) {
        final word = p.has('static') ? 'static ' : '';
        return [
          _before(
            p.first,
            '${word}set ${p.nameToken.lexeme}(Object? v) {}\n  ',
          ),
        ];
      },
    ),
    'body': (_bodies, (s, p) => s._literal(p.rest, p.last)),
    'a line in the body': (
      _bodies,
      (s, p) {
        for (Token t = p.rest; t.charOffset < p.last.charOffset; t = t.next!) {
          if (t.lexeme == '{') {
            return [_after(t, " assert('${s._fresh()}' != '');")];
          }
          if (t.lexeme == '=>' || t.lexeme == ';') return null;
        }
        return null;
      },
    ),
    'body that throws': (
      {..._functions, Kind.getter},
      (s, p) {
        if (p.rest.lexeme != '{') return null;
        return [(_start(p.rest), _end(p.last), "=> throw '${s._fresh()}';")];
      },
    ),
    'optional parameter more': (
      _withParameters,
      (s, p) => s._parameter(p, true),
    ),
    'required parameter more': (
      _withParameters,
      (s, p) => s._parameter(p, false),
    ),
    'parameter less': (
      _withParameters,
      (s, p) {
        final Parameter? one = s._parameterOf(p);
        if (one == null) return null;
        final Token after = one.last.next!;
        return [
          (
            _start(one.first),
            after.lexeme == ',' ? _end(after) : _end(one.last),
            '',
          ),
        ];
      },
    ),
    'name of a parameter': (
      _withParameters,
      (s, p) {
        final Token? name = s._parameterOf(p)?.name;
        return name == null ? null : [_replace(name, s._fresh())];
      },
    ),
    'parameter with or without null': (
      _withParameters,
      (s, p) {
        final Parameter? one = s._parameterOf(p);
        final Token? name = one?.name;
        if (one == null || name == null || name == one.first) return null;
        final Token last = name.previous!;
        if (last.lexeme == '.' ||
            const {'required', 'final', 'covariant'}.contains(last.lexeme)) {
          return null;
        }
        return [_nullable(last)];
      },
    ),
    'wider parameter': (
      _withParameters,
      (s, p) {
        final Parameter? one = s._parameterOf(p);
        final Token? name = one?.name;
        if (one == null || name == null || name == one.first) return null;
        return _widen(one.first, name.previous!);
      },
    ),
    'default value': (
      _withParameters,
      (s, p) {
        for (final Parameter one in p.parameterList) {
          final Token? sign = one.assignment;
          if (sign == null) continue;
          final List<_Change>? found = s._literal(sign, one.last);
          if (found != null) return found;
        }
        return null;
      },
    ),
    'no default value': (
      _withParameters,
      (s, p) {
        for (final Parameter one in p.parameterList) {
          final Token? sign = one.assignment;
          if (sign != null) return [(_start(sign), _end(one.last), '')];
        }
        return null;
      },
    ),
    'required or not': (
      _withParameters,
      (s, p) {
        final Parameter? one = s._parameterOf(p);
        if (one == null || one.bracket != '{') return null;
        return one.first.lexeme == 'required'
            ? [_replace(one.first, '')]
            : [
                _before(one.first, 'required '),
                if (one.assignment case final Token sign)
                  (_start(sign), _end(one.last), ''),
              ];
      },
    ),
    'covariant or not': (
      {Kind.method, Kind.setter, Kind.field},
      (s, p) {
        if (p.kind == Kind.field) {
          if (p.modifier('covariant') case final Token word) {
            return [_replace(word, '')];
          }
          return p.has('final') ? null : [_before(p.begin, 'covariant ')];
        }
        final Parameter? one = s._parameterOf(p);
        if (one == null) return null;
        return one.first.lexeme == 'covariant'
            ? [_replace(one.first, '')]
            : [_before(one.first, 'covariant ')];
      },
    ),
    'const constructor or not': (
      {Kind.constructor, Kind.constConstructor},
      (s, p) => p.modifier('const') == null
          ? [_before(p.begin, 'const ')]
          : [_replace(p.modifier('const')!, '')],
    ),
    'word of a class': (
      {Kind.classType},
      (s, p) {
        const words = {
          'abstract',
          'sealed',
          'base',
          'final',
          'interface',
          'mixin',
        };
        final there = <Token>[];
        for (Token t = p.begin; t.lexeme != 'class'; t = t.next!) {
          if (words.contains(t.lexeme)) there.add(t);
        }
        if (there.isNotEmpty && s.once(2)) return [_replace(s._one(there), '')];
        if (there.isEmpty) {
          return [_before(p.begin, '${s._one(words.toList())} ')];
        }
        return [_replace(s._one(there), s._one(words.toList()))];
      },
    ),
    'no supertype': (
      _types,
      (s, p) => s._clause(p, (from, to) => [_over((from, to), '')]),
    ),
    'one supertype less': (
      _types,
      (s, p) => s._clause(p, (from, to) {
        Token first = from.next!;
        for (
          var t = first;
          t.charOffset <= to.charOffset;
          t = (t.endGroup ?? t).next!
        ) {
          if (t.lexeme != ',') continue;
          if (s.once(2)) return [(_start(first), _end(t), '')];
          first = t.next!;
        }
        return first == from.next
            ? null
            : [(_start(first.previous!), _end(to), '')];
      }),
    ),
    'a supertype more': (
      _types,
      (s, p) {
        if (p.kind == Kind.extension) return null;
        final Token body = p.body;
        Token? clause;
        for (Token t = p.nameToken; t != body; t = t.next!) {
          if (t.lexeme == 'implements') clause = t;
        }
        final String type = s._typeOfFile() ?? 'Comparable<Object?>';
        return clause == null
            ? [_before(body, 'implements $type ')]
            : [_after(clause, ' $type,')];
      },
    ),
    'type parameter': (
      {..._types, Kind.alias, ..._functions}.difference({Kind.enumType}),
      (s, p) {
        final Token next = p.nameToken.next!;
        if (next.lexeme != '<' || next.endGroup == null) {
          return p.name.isEmpty ? null : [_after(p.nameToken, '<ZZ>')];
        }
        if (s.once(3)) return [_over((next, next.endGroup!), '')];
        for (var t = next; t != next.endGroup; t = t.next!) {
          if (t.lexeme == 'extends') {
            return _widen(t.next!, t.next!) ?? [_nullable(t.next!)];
          }
        }
        return [_before(next.endGroup!, ', ZZ')];
      },
    ),
    'a subclass': (
      {Kind.classType, Kind.mixinApplication},
      (s, p) {
        final word = s.once(2) ? 'extends' : 'implements';
        return [
          _after(
            p.last,
            '\nbase class ${s._fresh()} $word ${p.name} {\n'
            '  @override\n'
            '  dynamic noSuchMethod(Invocation i) => null;\n}',
          ),
        ];
      },
    ),
    'another member': (
      _types,
      (s, p) {
        if (p.last.lexeme != '}') return null;
        final String name = s._shared();
        final word = s.once(4) || p.name.isEmpty ? 'static ' : '';
        return [
          _before(
            p.last,
            s._one([
              '  ${word}int get $name => 1;\n',
              '  ${word}String $name() => "a";\n',
              '  static const $name = 3;\n',
              '  ${word}set $name(int v) {}\n',
            ]),
          ),
        ];
      },
    ),
    'a member that is inherited': (
      _types,
      (s, p) {
        if (p.last.lexeme != '}' || p.kind == Kind.enumType) return null;
        final List<(Kind, String)> above = s.index.inherited(p.name);
        if (above.isEmpty) return null;
        final (Kind kind, String name) = s._one(above);
        return [
          _before(
            p.last,
            kind == Kind.method
                ? '  dynamic $name([Object? a, Object? b, Object? c]) => throw 0;\n'
                : s._one([
                    '  late var $name = throw 0;\n',
                    '  late final $name = throw 0;\n',
                    '  get $name => throw 0;\n',
                    '  set $name(covariant v) {}\n',
                  ]),
          ),
        ];
      },
    ),
    'an extension with members that others have': (
      {Kind.classType, Kind.mixin, Kind.enumType, Kind.alias},
      (s, p) {
        final String name = s._shared();
        return [
          _after(
            p.last,
            '\nextension ${s._fresh()} on ${p.name} {\n'
            '  ${s._one(['int get $name => 1;', 'set $name(Object? v) {}', 'void $name() {}'])}\n}',
          ),
        ];
      },
    ),
    'a declaration more': (
      {..._types, Kind.function, Kind.variable, Kind.constant, Kind.alias},
      (s, p) {
        if (p.inside.isNotEmpty) return null;
        final String name = s._topLevel();
        return [
          _after(
            p.last,
            s._one([
              '\nint get $name => 1;',
              '\nString $name() => "a";',
              '\nconst $name = 3;',
              '\nclass $name {\n  const $name();\n}',
              '\ntypedef $name = int;',
            ]),
          ),
        ];
      },
    ),
    'value of an enum more': (
      {Kind.enumValue},
      (s, p) {
        final String rest = s._text(p.nameToken.next!, p.last);
        return [
          _after(p.last, ', ${s._fresh()}${p.nameToken == p.last ? '' : rest}'),
        ];
      },
    ),
    'argument of an enum value': (
      {Kind.enumValue},
      (s, p) => s._literal(p.nameToken, p.last),
    ),
    'type under an extension': (
      {Kind.extension, Kind.extensionType},
      (s, p) {
        if (p.kind == Kind.extensionType) {
          Token t = p.nameToken.next!;
          while (t.lexeme != '(') {
            if (t.isEof) return null;
            t = (t.endGroup ?? t).next!;
          }
          final Token name = t.endGroup!.previous!;
          if (name == t.next) return null;
          return _widen(t.next!, name.previous!) ?? [_nullable(name.previous!)];
        }
        for (Token t = p.nameToken; t != p.last; t = t.next!) {
          if (t.lexeme == '{') return null;
          if (t.lexeme != 'on') continue;
          final Token last = p.body == p.last ? t.next! : p.body.previous!;
          return _widen(t.next!, last) ?? [_nullable(last)];
        }
        return null;
      },
    ),
    'typedef': (
      {Kind.alias},
      (s, p) {
        if (p.rest.lexeme != '=' &&
            p.nameToken.next?.endGroup?.next?.lexeme != '=') {
          return null;
        }
        final Token last = p.last.previous!;
        Token sign = p.rest;
        while (sign.lexeme != '=') {
          sign = sign.next!;
        }
        return s.once(2)
            ? [_nullable(last)]
            : _widen(sign.next!, last) ?? [_nullable(last)];
      },
    ),
    'no import': ({Kind.importDirective}, _remove),
    'no export': ({Kind.exportDirective}, _remove),
    'hide': (
      {Kind.importDirective, Kind.exportDirective},
      (s, p) {
        final String? name = s._nameIn(p);
        return name == null ? null : [_before(p.last, ' hide $name')];
      },
    ),
    'show': (
      {Kind.importDirective, Kind.exportDirective},
      (s, p) {
        for (Token t = p.begin; t != p.last; t = t.next!) {
          if (t.lexeme != 'show') continue;
          final Token first = t.next!;
          if (first.next!.lexeme != ',') {
            return [_over((t, p.last.previous!), '')];
          }
          return [(_start(first), _end(first.next!), '')];
        }
        final String? name = s._nameIn(p);
        return name == null ? null : [_before(p.last, ' show $name')];
      },
    ),
    'import to export': (
      {Kind.importDirective},
      (s, p) {
        for (Token t = p.begin; t != p.last; t = t.next!) {
          if (t.lexeme == 'as' || t.lexeme == 'deferred') return null;
        }
        return [
          _before(
            p.begin,
            '${s._text(p.begin, p.last).replaceFirst('import', 'export')}\n',
          ),
        ];
      },
    ),
    'export to import': (
      {Kind.exportDirective},
      (s, p) => [_replace(p.begin, 'import')],
    ),
    'an export more': (
      {Kind.importDirective, Kind.exportDirective},
      (s, p) {
        final String path = s._one(s.paths);
        if (path == s._path || s._isPart(path)) return null;
        return [_before(p.first, "export '${ProgramIndex.uri(path)}';\n")];
      },
    ),
    'name of a library': (
      {Kind.importDirective, Kind.exportDirective},
      (s, p) {
        final Place first = s._places.first;
        if (p != first || first.begin.previous?.isEof != true) return null;
        return [
          _before(first.first, 'library ${s._one(['same', s._fresh()])};\n'),
        ];
      },
    ),
    'an import more': (
      {Kind.importDirective, Kind.exportDirective},
      (s, p) {
        final String path = s._one(s.paths);
        if (path == s._path || s._isPart(path)) return null;
        return [_before(p.first, "import '${ProgramIndex.uri(path)}';\n")];
      },
    ),
  };

  static const Set<Kind> _withParameters = {
    ..._functions,
    ..._constructors,
    Kind.operator,
  };

  /// The names of the edits of one place.
  static final List<String> kinds = [..._editors.keys, _renameAll, _valueAll];

  /// Those that mostly do not compile. They look for errors that are missed,
  /// and for what comes after errors.
  static const Set<String> _mostlyWrong = {
    'remove', 'rename', 'another name that others have', 'no supertype', //
    'static or not', 'getter to method', 'method to getter', 'no import',
    'required parameter more', 'parameter less', 'no value', 'type argument',
    'name of a parameter', 'type parameter', 'word of a class',
    'const constructor or not', 'no export', 'one supertype less',
    'parameter with or without null', 'type under an extension',
    'rename everywhere', 'a supertype more', 'a subclass',
  };

  /// Whether an edit of this kind is made now: those of [_mostlyWrong] are
  /// left out every other time.
  bool isWanted(String kind) => !_mostlyWrong.contains(kind) || once(2);
  static const _renameAll = 'rename everywhere';
  static const _valueAll = 'type everywhere';

  /// An edit of the kind [kind] somewhere in [program], or null when none was
  /// found. With [about], in a file that has one of these words.
  RealEdit? edit(RealProgram program, String kind, {Set<String>? about}) {
    _program = program;
    if (kind == _renameAll || kind == _valueAll) {
      return _everywhere(program, kind);
    }
    final (Set<Kind> places, _Editor editor) = _editors[kind]!;
    for (var i = 0; i < 12; i++) {
      final (String, int)? chosen = _choose(places, about: about);
      if (chosen == null) return null;
      _path = chosen.$1;
      final String text = program.files[_path]!;
      _places = ParsedFile(text).places;
      final Place place = _places[chosen.$2];
      final List<_Change>? changes = editor(this, place);
      if (changes == null || changes.isEmpty) continue;
      final String after = _apply(text, changes);
      if (after == text) continue;
      return (
        kind: kind,
        place: place.kind,
        where:
            '$_path ${[if (place.inside.isNotEmpty) place.inside, place.name].join('.')}',
        names: {place.name, if (place.inside.isNotEmpty) place.inside},
        after: program.withFiles({_path: after}),
      );
    }
    return null;
  }

  /// Changes a word in all files that have it.
  RealEdit? _everywhere(RealProgram program, String kind) {
    for (var i = 0; i < 20; i++) {
      final (String, int)? chosen = _choose(_named);
      if (chosen == null) return null;
      final (Kind place, String old, String inside) = index
          .file(chosen.$1)
          .places[chosen.$2];
      if (!_isName(old) || (index.uses[old] ?? 0) < 2) continue;
      String name = _fresh();
      if (old.startsWith('_')) name = '_$name';
      final changed = <String, String>{};
      for (final String path in paths) {
        if (!index.file(path).words.contains(old)) continue;
        final String text = program.files[path]!;
        final changes = <_Change>[];
        for (
          Token t = ParsedFile(text).end.previous!;
          !t.isEof && t.previous != null && t.previous != t;
          t = t.previous!
        ) {
          if (t is! ErrorToken && t.lexeme == old) {
            changes.add(_replace(t, name));
          }
        }
        if (changes.isNotEmpty) changed[path] = _apply(text, changes);
      }
      if (kind == _valueAll) {
        // The name as it was, for something else: a typedef of it.
        if (place != Kind.classType && place != Kind.enumType) continue;
        final String text = changed[chosen.$1]!;
        for (final MapEntry(:key, :value) in changed.entries.toList()) {
          if (key != chosen.$1 && once(2)) changed.remove(key);
          if (value == program.files[key]) changed.remove(key);
        }
        changed[chosen.$1] = '$text\ntypedef $old = $name;\n';
      }
      return (
        kind: kind,
        place: place,
        where:
            '${[if (inside.isNotEmpty) inside, old].join('.')} in ${changed.length} files',
        names: {old, name},
        after: program.withFiles(changed),
      );
    }
    return null;
  }

  /// A declaration of one of [kinds]: of a few random ones, mostly that whose
  /// name the most files have.
  (String, int)? _choose(Set<Kind> kinds, {Set<String>? about}) {
    List<String> from = about == null
        ? paths
        : [
            for (final path in paths)
              if (index.file(path).words.any(about.contains)) path,
          ];
    if (from.isEmpty) return null;
    final List<String> app = [
      for (final path in from)
        if (path.startsWith('/app/')) path,
    ];
    // The app is a few files of hundreds, and has what packages seldom have.
    if (app.isNotEmpty && once(6)) from = app;
    (String, int)? best;
    var most = -1;
    final bool any = once(4);
    for (var i = 0, found = 0; i < 400 && found < (any ? 1 : 5); i++) {
      final String path = _one(from);
      final List<(Kind, String, String)> places = index.file(path).places;
      if (places.isEmpty) continue;
      final int number = random.nextInt(places.length);
      final (Kind kind, String name, _) = places[number];
      if (!kinds.contains(kind)) continue;
      found++;
      final int uses = index.uses[name] ?? 0;
      if (uses <= most) continue;
      most = uses;
      best = (path, number);
    }
    return best;
  }

  // What the editors are made of.

  static int _start(Token t) => t.charOffset;
  static int _end(Token t) => t.charOffset + t.charCount;
  static _Change _replace(Token t, String text) => (_start(t), _end(t), text);
  static _Change _before(Token t, String text) => (_start(t), _start(t), text);
  static _Change _after(Token t, String text) => (_end(t), _end(t), text);
  static _Change _cut(Token from, Token to) => (_start(from), _start(to), '');
  static _Change _over((Token, Token) range, String text) =>
      (_start(range.$1), _end(range.$2), text);

  static String _apply(String text, List<_Change> changes) {
    final sorted = <_Change>[...changes]
      ..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    final result = StringBuffer();
    var at = 0;
    for (final (int start, int end, String by) in sorted) {
      if (start < at) continue;
      result
        ..write(text.substring(at, start))
        ..write(by);
      at = end;
    }
    return '${result..write(text.substring(at))}';
  }

  String _text(Token from, Token to) => from.charOffset > to.charOffset
      ? ''
      : _program.files[_path]!.substring(_start(from), _end(to));

  static List<_Change> _remove(EditSource _, Place p) {
    // The comma behind the value of an enum goes with it.
    final Token next = p.last.next!;
    final Token last = p.kind == Kind.enumValue && next.lexeme == ','
        ? next
        : p.last;
    return [_over((p.first, last), '')];
  }

  /// The declaration and the next one of its kind of place in another order.
  List<_Change>? _swap(Place p) {
    for (final Place next in _places) {
      if (next.first.charOffset <= p.last.charOffset) continue;
      if (next.inside != p.inside || next.kind.isDirective) return null;
      if ((next.kind == Kind.enumValue) != (p.kind == Kind.enumValue)) {
        return null;
      }
      return [
        _over((p.first, p.last), _text(next.first, next.last)),
        _over((next.first, next.last), _text(p.first, p.last)),
      ];
    }
    return null;
  }

  /// A second declaration like [p], with another name.
  List<_Change>? _copy(Place p, String name) {
    final String text = _text(p.first, p.last);
    final int at = _start(p.nameToken) - _start(p.first);
    final String old = p.nameToken.lexeme;
    if (p.name.isEmpty) return null;
    var copy =
        '${text.substring(0, at)}$name${text.substring(at + old.length)}';
    if (_types.contains(p.kind)) {
      copy = copy.replaceAll(
        RegExp('\\b${RegExp.escape(old)}\\b(?=[(.])'),
        name,
      );
    }
    final separator = p.kind == Kind.enumValue ? ', ' : '\n';
    return [_after(p.last, '$separator$copy')];
  }

  static _Change _nullable(Token last) =>
      last.lexeme == '?' ? _replace(last, '') : _after(last, '?');

  /// A wider type in the place of the first one that has one.
  static List<_Change>? _widen(
    Token from,
    Token to, [
    Map<String, String> types = _wider,
  ]) {
    for (var t = from; t.charOffset <= to.charOffset; t = t.next!) {
      final String? wider = types[t.lexeme];
      if (wider != null) return [_replace(t, wider)];
    }
    return null;
  }

  /// Another value for one of the literals between two tokens.
  List<_Change>? _literal(Token from, Token to) {
    final found = <_Change>[];
    for (var t = from; t.charOffset <= to.charOffset; t = t.next!) {
      final String text = t.lexeme;
      if (t.type == TokenType.INT) {
        found.add(_replace(t, '${(int.tryParse(text) ?? 6) + 1}'));
      } else if (t.type == TokenType.DOUBLE) {
        found.add(_replace(t, '7.25'));
      } else if (text == 'true' || text == 'false') {
        found.add(_replace(t, text == 'true' ? 'false' : 'true'));
      } else if (t.type == TokenType.STRING &&
          text.length > 1 &&
          text[0] == text[text.length - 1] &&
          !text.startsWith(text[0] * 3)) {
        found.add((_end(t) - 1, _end(t) - 1, _fresh()));
      } else if (t.isEof) {
        break;
      }
    }
    return found.isEmpty ? null : [_one(found)];
  }

  Parameter? _parameterOf(Place p) {
    final List<Parameter> all = p.parameterList;
    return all.isEmpty ? null : _one(all);
  }

  List<_Change>? _parameter(Place p, bool isOptional) {
    final Token? open = p.parameters;
    if (open == null || p.kind == Kind.operator) return null;
    final String name = _fresh();
    final List<Parameter> all = p.parameterList;
    if (!isOptional) {
      return [_after(open, 'Object? $name${all.isEmpty ? '' : ', '}')];
    }
    for (final one in all) {
      if (one.bracket != '(') return [_before(one.first, 'Object? $name, ')];
    }
    return [
      _after(
        all.isEmpty ? open : all.last.last,
        '${all.isEmpty ? '' : ', '}${once(2) ? '[int $name = 1]' : '{int $name = 1}'}',
      ),
    ];
  }

  /// One of the lists of types in the head of [p], with the word before it.
  List<_Change>? _clause(
    Place p,
    List<_Change>? Function(Token from, Token to) change,
  ) {
    final Token body = p.body;
    const words = {'extends', 'with', 'implements', 'on'};
    final clauses = <(Token, Token)>[];
    Token? from;
    for (Token t = p.nameToken.next!; ; t = (t.endGroup ?? t).next!) {
      final bool atEnd = t.charOffset >= body.charOffset;
      if (atEnd || words.contains(t.lexeme)) {
        if (from != null) clauses.add((from, t.previous!));
        from = t;
      }
      if (atEnd) break;
    }
    if (clauses.isEmpty) return null;
    final (Token first, Token last) = _one(clauses);
    return change(first, last);
  }

  /// A class of the same file.
  String? _typeOfFile() {
    final List<String> names = [
      for (final (Kind kind, String name, _) in index.file(_path).places)
        if (kind == Kind.classType || kind == Kind.mixin) name,
    ];
    return names.isEmpty ? null : _one(names);
  }

  /// The name of something at the top level of another file.
  String _topLevel() {
    for (var i = 0; i < 100; i++) {
      final List<(Kind, String, String)> places = index
          .file(_one(paths))
          .places;
      if (places.isEmpty) continue;
      final (Kind kind, String name, String inside) = _one(places);
      if (inside.isEmpty && !kind.isDirective && _isName(name)) return name;
    }
    return _fresh();
  }

  bool _isPart(String path) =>
      _program.files[path]!.contains(RegExp('^part of ', multiLine: true));

  /// A name that the library of a directive declares.
  String? _nameIn(Place directive) {
    final String? path = ProgramIndex.resolve(_path, directive.name);
    if (path == null || !paths.contains(path)) return null;
    final List<String> names = [
      for (final (Kind kind, String name, String inside)
          in index.file(path).places)
        if (inside.isEmpty && !kind.isDirective && _isName(name)) name,
    ];
    return names.isEmpty ? null : _one(names);
  }
}
