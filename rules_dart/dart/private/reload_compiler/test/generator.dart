/// Random declarations, expressions and edits for a [Program].
library;

import 'dart:math' show Random;

import 'program.dart';

/// An expression that a library can write, or a way to go on from one.
class Use {
  Use(this.text, {this.isConstant = false, this.type});

  final String text;
  final bool isConstant;

  /// The program's class of its value, when that is known.
  final String? type;
}

/// A declaration as another library, or its own, can name it.
class Seen {
  Seen(this.declaration, {this.prefix = '', this.isDeferred = false});

  final Declaration declaration;
  final String prefix;
  final bool isDeferred;

  String get name => '$prefix${declaration.name}';
}

const _literals = {
  'int': ['1', '2', '7'],
  'String': ["'a'", "'bc'"],
  'double': ['1.5', '2.5'],
  'num': ['1', '2.5'],
  'bool': ['true', 'false'],
  'Object': ['1', "'o'"],
  'List<int>': ['const [1]', 'const [1, 2]'],
  'Map<String, int>': ["const {'a': 1}", "const {'a': 2}"],
  'int?': ['null', '3'],
  '(int, String)': ["(1, 'r')", "(2, 'r')"],
  '({int x, String s})': ["(x: 1, s: 'r')", "(x: 1, s: 't')"],
};

/// Names that `dart:core` has too: a declaration of the program hides it from
/// whoever imports both, without a word of it in the importing library.
const _coreTypes = ['Duration', 'Symbol'];
const _coreFunctions = ['identical', 'print'];

/// Names that are hard to find in a source.
const _dollarNames = [r'$', r'$$', r'$1', r'_$'];

/// The edits, by name; the more often one is here, the more often it is made.
const _edits = [
  ('add member', 6),
  ('change member', 8),
  ('remove member', 3),
  ('add declaration', 4),
  ('change declaration', 7),
  ('change value', 4),
  ('setter', 2),
  ('null mark', 2),
  ('two rounds', 4),
  ('mistake', 1),
  ('remove declaration', 2),
  ('modifier', 1),
  ('superclass', 1),
  ('enum value', 1),
  ('export', 1),
  ('import', 1),
  ('comment', 2),
  ('order', 1),
  ('part', 1),
  ('move to part', 1),
  ('add file', 1),
  ('remove file', 1),
  ('lose file', 1),
];

/// Makes programs and edits from a seed; the same ones for the same seed.
class Generator implements ProgramSource {
  Generator(int seed) : _random = Random(seed);

  final Random _random;
  int _serial = 0;

  /// The names of the kinds of edits there are.
  static Iterable<String> get editKinds => _edits.map((e) => e.$1);

  @override
  bool once(int n) => _random.nextInt(n) == 0;

  T one<T>(List<T> from) => from[_random.nextInt(from.length)];

  T _weighted<T>(List<(T, int)> from) {
    int left = _random.nextInt(from.fold(0, (sum, e) => sum + e.$2));
    return from.firstWhere((e) => (left -= e.$2) < 0).$1;
  }

  String _value(String type) => one(_literals[type]!);

  String _name(String letter) => '$letter${_serial++}';

  @override
  Program program(int size) {
    var result = Program({});
    for (var i = 0; i < size; i++) {
      result = _withNewLibrary(result);
    }
    final List<String> names = [...result.libraries.keys];
    result = Program({
      ...result.libraries,
      Program.entry: Library(
        Program.entry,
        imports: {for (final name in names) name: Directive(name)},
        declarations: {
          'main': Declaration(Shape.main, 'main', text: 'void main() {}'),
        },
      ),
    });
    for (var i = 0; i < 3; i++) {
      result = _withNewDeclaration(result, result.libraries[Program.entry]!);
    }
    return result;
  }

  Program _withNewLibrary(Program program, {int least = 3}) {
    final int number = program.libraries.keys
        .where((name) => name != Program.entry)
        .fold(-1, (most, name) => _max(most, int.parse(name.substring(1))));
    final name = 'l${number + 1}';
    final List<String> others = [
      for (final other in program.libraries.keys)
        if (other != Program.entry) other,
    ];
    final chosen = <String>{
      for (final other in others)
        if (once(3)) other,
      if (others.isNotEmpty) one(others),
    };
    var library = Library(
      name,
      imports: {for (final other in chosen) other: _directive(program, other)},
      exports: {
        if (chosen.isNotEmpty && once(3))
          for (final other in [one(chosen.toList())]) other: Directive(other),
      },
      hasPart: once(4),
    );
    // A cycle with an earlier library.
    if (others.isNotEmpty && once(6)) {
      final Library other = program.libraries[one(others)]!;
      program = program.withLibrary(
        other.copy(imports: {...other.imports, name: Directive(name)}),
      );
    }
    Program result = program.withLibrary(library);
    for (int i = least + _random.nextInt(4); i > 0; i--) {
      library = result.libraries[name]!;
      result = _withNewDeclaration(result, library);
    }
    return result;
  }

  static int _max(int a, int b) => a > b ? a : b;

  Directive _directive(Program program, String target) {
    switch (_random.nextInt(10)) {
      case 0 || 1:
        return Directive(target, prefix: 'p_$target');
      case 2:
        return Directive(target, prefix: 'd_$target', isDeferred: true);
      case 3:
        final List<String> names = _exported(program, target, {}).keys.toList();
        if (names.isEmpty) break;
        return Directive(target, hidden: {one(names)});
      case 4:
        final List<String> names = _exported(program, target, {}).keys.toList();
        if (names.isEmpty) break;
        return Directive(target, shown: {one(names), one(names), one(names)});
    }
    return Directive(target);
  }

  // What a library sees.

  static Map<String, Declaration> _exported(
    Program program,
    String name,
    Set<String> path,
  ) {
    final Library? library = program.libraries[name];
    if (library == null || !path.add(name)) return const {};
    return {
      for (final d in library.exports.values)
        for (final e in _exported(program, d.target, path).entries)
          if (d.lets(e.key)) e.key: e.value,
      for (final d in library.declarations.values)
        if (!d.name.startsWith('_') && d.shape != Shape.main) d.name: d,
    };
  }

  /// What [library] can name.
  static List<Seen> seen(Program program, Library library) => [
    for (final d in library.declarations.values)
      if (d.shape != Shape.main) Seen(d),
    for (final i in library.imports.values)
      for (final e in _exported(program, i.target, {}).entries)
        if (i.lets(e.key) && !library.declarations.containsKey(e.key))
          Seen(
            e.value,
            prefix: i.prefix.isEmpty ? '' : '${i.prefix}.',
            isDeferred: i.isDeferred,
          ),
  ];

  /// The ways to use the members of [declaration] on [receiver].
  Iterable<Use> _onInstance(Declaration declaration, String receiver) sync* {
    for (final Member m in declaration.members.values) {
      switch (m.kind) {
        case MemberKind.method || MemberKind.hidden:
          yield Use('$receiver.${m.name}()', type: m.type);
        case MemberKind.getter || MemberKind.accessor || MemberKind.field:
          yield Use('$receiver.${m.name}', type: m.type);
        case MemberKind.operator:
          yield switch (m.name) {
            '[]' => Use('$receiver[1]'),
            '-' => Use('(-$receiver)'),
            '==' => Use('($receiver == $receiver)'),
            _ => Use('($receiver ${m.name} 1)'),
          };
        case MemberKind.call:
          yield Use('$receiver()');
        case MemberKind.constructor ||
            MemberKind.namedConstructor ||
            MemberKind.factory ||
            MemberKind.staticConstant ||
            MemberKind.staticField ||
            MemberKind.staticMethod ||
            MemberKind.noSuch:
      }
    }
  }

  Iterable<Use> _onClass(Declaration declaration, String name) sync* {
    for (final Member m in declaration.members.values) {
      final bool constant = m.text.startsWith('const ');
      switch (m.kind) {
        case MemberKind.staticConstant:
          yield Use('$name.${m.name}', isConstant: true, type: m.type);
        case MemberKind.staticField:
          yield Use('$name.${m.name}', type: m.type);
        case MemberKind.staticMethod:
          yield Use('$name.${m.name}()', type: m.type);
          yield Use('$name.${m.name}', isConstant: true);
        case MemberKind.namedConstructor || MemberKind.factory:
          yield Use('$name.${m.name}()', type: declaration.name);
          if (constant) {
            yield Use(
              'const $name.${m.name}()',
              isConstant: true,
              type: declaration.name,
            );
          }
        case MemberKind.constructor ||
            MemberKind.method ||
            MemberKind.getter ||
            MemberKind.accessor ||
            MemberKind.field ||
            MemberKind.operator ||
            MemberKind.call ||
            MemberKind.noSuch ||
            MemberKind.hidden:
      }
    }
  }

  /// The expressions that name [seen].
  Iterable<Use> _uses(Program program, Seen seen) sync* {
    final Declaration d = seen.declaration;
    final String name = seen.name;
    switch (d.shape) {
      case Shape.variable || Shape.accessor:
        yield Use(name, type: d.type);
      case Shape.constant:
        yield Use(name, isConstant: true, type: d.type);
      case Shape.function ||
          Shape.external ||
          Shape.asynchronous ||
          Shape.switcher:
        yield Use('$name()', type: d.type);
        yield Use(name, isConstant: true);
      case Shape.classType || Shape.genericClass || Shape.mixinApplication:
        yield* _onClass(d, name);
        if (!d.isConcrete) return;
        yield Use('$name()', type: d.name);
        yield Use('$name.new', isConstant: true);
        if (d.isConstant) {
          yield Use('const $name()', isConstant: true, type: d.name);
          if (d.hasParameter) {
            final String value = _value(one(_literals.keys.toList()));
            yield Use('const $name(p: $value)', isConstant: true, type: d.name);
          }
        }
        yield* _onInstance(d, '$name()');
      case Shape.alias:
        final Declaration? target = program.declaration(d.type!);
        if (target == null || !target.isConcrete) return;
        yield Use('$name()', type: d.type);
        yield Use('$name.new', isConstant: true);
        if (target.isConstant) {
          yield Use('const $name()', isConstant: true, type: d.type);
        }
        yield* _onClass(target, name);
      case Shape.typeAlias || Shape.sealedType:
        yield Use('const <$name>[]', isConstant: true);
      case Shape.mixinType:
        yield* _onClass(d, name);
      case Shape.extension:
        yield* _onClass(d, name);
        final receiver = d.on == 'int' ? '1' : '${d.on}()';
        // An extension works without its name, unless it is deferred.
        if (!seen.isDeferred) yield* _onInstance(d, receiver);
        yield* _onInstance(d, '$name($receiver)');
      case Shape.extensionType:
        yield Use('$name(1)', type: d.name);
        yield Use('const $name(1)', isConstant: true, type: d.name);
        yield* _onInstance(d, '$name(1)');
        yield* _onClass(d, name);
      case Shape.enumType:
        for (final String value in d.values) {
          final String short = value.split('(').first;
          yield Use('$name.$short', isConstant: true, type: d.name);
          yield Use('$name.$short.index', isConstant: true);
        }
        yield Use('$name.values', isConstant: true);
        yield* _onInstance(d, '$name.values.first');
        yield* _onClass(d, name);
      case Shape.main:
    }
  }

  String _expression(
    Program program,
    Library library, {
    bool constant = false,
    int depth = 0,
  }) {
    final List<Use> uses = [
      for (final s in seen(program, library))
        if (!s.isDeferred) ..._uses(program, s),
    ];
    final List<Use> fitting = constant && !once(12)
        ? uses.where((u) => u.isConstant).toList()
        : uses;
    Use use = fitting.isEmpty || once(10)
        ? Use(_value(one(_literals.keys.toList())), isConstant: true)
        : one(fitting);
    String inner() =>
        _expression(program, library, constant: constant, depth: depth + 1);
    if (constant) {
      if (depth > 1 || !once(4)) return use.text;
      return one([
        '[${use.text}]',
        '(${use.text}, ${inner()})',
        '(x: ${use.text}, y: 1)',
        '{1: ${use.text}}',
        "'s\${${use.text}}'",
        'identical(${use.text}, ${inner()})',
        'identical(${_value('bool')}, ${use.text})',
        '(${use.text} is int)',
        'Duration(seconds: 1)',
      ]);
    }
    // On through the types of values, which the library need not import.
    while (use.type != null && !once(3)) {
      final Declaration? type = program.declaration(use.type!);
      if (type == null) break;
      final List<Use> next = [..._onInstance(type, use.text)];
      if (next.isEmpty) break;
      use = one(next);
    }
    if (depth > 1 || !once(3)) return use.text;
    return one([
      '[${use.text}, ${inner()}]',
      '(${use.text}, x: ${inner()})',
      '"\${${use.text}} and \${${inner()}}"',
      '(${use.text} == ${inner()})',
      '(() => ${use.text})',
      'identical(${use.text}, 1)',
      '(${use.text} as dynamic ?? ${inner()})',
      'switch (${use.text} as Object?) { int x when x > 1 => x, _ => ${inner()} }',
      'switch (${use.text}) { (var a, x: final b) => [a, b], _ => 0 }',
      if (!use.text.contains(RegExp(r'\W'))) '"\$${use.text}"',
      if (_pattern(program, library) case final String pattern)
        'switch (${use.text} as Object?) { $pattern => ${inner()}, _ => 1 }',
    ]);
  }

  /// A pattern over a class and one of its members, or over a constant.
  String? _pattern(Program program, Library library) {
    final patterns = <String>[];
    for (final Seen s in seen(program, library)) {
      if (s.isDeferred) continue;
      final Declaration d = s.declaration;
      if (d.shape == Shape.constant) patterns.add(s.name);
      for (final String value in d.values) {
        patterns.add('${s.name}.${value.split('(').first}');
      }
      if (!d.shape.isClass) continue;
      for (final Member m in d.members.values) {
        if (m.kind != MemberKind.field && m.kind != MemberKind.getter) continue;
        patterns
          ..add('${s.name}(:final ${m.name}) when ${m.name} != null')
          ..add('${s.name}(${m.name}: 1)');
      }
    }
    return patterns.isEmpty ? null : one(patterns);
  }

  /// The name of a constant that [library] sees.
  String? _constant(Program program, Library library) {
    final List<String> all = [
      for (final s in seen(program, library))
        if (!s.isDeferred && s.declaration.shape == Shape.constant) s.name,
    ];
    return all.isEmpty ? null : one(all);
  }

  // Declarations.

  /// The name of a class that [library] can write, which passes [test].
  Seen? _class(
    Program program,
    Library library, [
    bool Function(Declaration)? test,
  ]) {
    final List<Seen> all = [
      for (final s in seen(program, library))
        if (!s.isDeferred && (test ?? (d) => d.shape.isClass)(s.declaration)) s,
    ];
    return all.isEmpty ? null : one(all);
  }

  /// The class as a type of a value or a supertype.
  String _typed(Seen seen) => seen.declaration.shape == Shape.genericClass
      ? '${seen.name}${one(['<Object>', '<num>', ''])}'
      : seen.name;

  Program _withNewDeclaration(Program program, Library library) {
    final Shape shape = _weighted(const [
      (Shape.variable, 2),
      (Shape.constant, 3),
      (Shape.function, 4),
      (Shape.external, 1),
      (Shape.asynchronous, 1),
      (Shape.accessor, 1),
      (Shape.switcher, 2),
      (Shape.alias, 1),
      (Shape.typeAlias, 1),
      (Shape.classType, 8),
      (Shape.genericClass, 1),
      (Shape.mixinApplication, 1),
      (Shape.mixinType, 2),
      (Shape.extension, 2),
      (Shape.extensionType, 1),
      (Shape.enumType, 1),
      (Shape.sealedType, 1),
    ]);
    if (shape == Shape.sealedType) return _withSealed(program, library);
    final String letter = switch (shape) {
      Shape.variable => 'v',
      Shape.constant => 'k',
      Shape.accessor => 'g',
      Shape.switcher => 'a',
      Shape.alias || Shape.typeAlias => 'T',
      Shape.mixinType => 'M',
      Shape.extension => 'X',
      Shape.extensionType => 'Y',
      Shape.enumType => 'E',
      Shape.function || Shape.external || Shape.asynchronous => 'f',
      _ => 'C',
    };
    final bool isType = 'TMXYEC'.contains(letter);
    String name = _name(letter);
    if (once(12)) name = '_$name';
    if (once(30)) name = one(isType ? _coreTypes : _coreFunctions);
    if (once(30)) name = one(_dollarNames);
    if (library.declarations.containsKey(name)) return program;
    final Declaration? made = _declaration(program, library, shape, name);
    if (made == null) return program;
    return program.withLibrary(
      library.withDeclaration(made.copy(inPart: library.hasPart && once(3))),
    );
  }

  /// A new text for a declaration of that shape and name.
  Declaration? _declaration(
    Program program,
    Library library,
    Shape shape,
    String name,
  ) {
    final String type = one(_literals.keys.toList());
    String value() => _value(type);
    String expression() => _expression(program, library);
    String constant() => _expression(program, library, constant: true);
    final Seen? other = _class(program, library);
    final String? otherName = other?.declaration.name;
    Declaration made(String text, {String? type}) =>
        Declaration(shape, name, text: text, type: type);
    switch (shape) {
      case Shape.variable:
        return one([
          made('final $name = ${expression()};'),
          made('var $name = ${expression()};'),
          made('$type? $name;'),
          made('late final $name = ${expression()};'),
          made('late $type $name;'),
          made('late final $type $name;'),
          made('$type $name = ${value()};'),
          if (other != null) made('${_typed(other)}? $name;', type: otherName),
        ]);
      case Shape.constant:
        return one([
          made('const $name = ${constant()};'),
          made('const $name = ${constant()};'),
          made('const $type $name = ${value()};'),
          made('const $name = ${_value('bool')};'),
          if (other != null && other.declaration.isConstant)
            made('const $name = ${other.name}();', type: otherName),
        ]);
      case Shape.function:
        final String? annotation = once(6) ? constant() : null;
        final prefix = annotation != null && annotation.startsWith('const ')
            ? '@${annotation.substring(6)} '
            : '';
        return one([
          made('$prefix$type $name() => ${value()};'),
          made('$prefix$name() => ${expression()};'),
          made(
            'dynamic $name({Object? z = ${constant()}}) => ${expression()};',
          ),
          made('Object? $name([Object? z = ${constant()}]) => z;'),
          made('String $name() => "\${${expression()}}";'),
          made('$type $name<T extends num>([T? x]) => ${value()};'),
          if (_assignable(program, library) case final String target)
            made('void $name() { $target; }'),
          if (other != null) ...[
            made('${_typed(other)}? $name() => null;', type: otherName),
            made('bool $name([Object? x]) => x is ${_typed(other)};'),
            if (other.declaration.isConcrete)
              made('${other.name} $name() => .new();', type: otherName),
          ],
        ]);
      case Shape.external:
        return made('external $type $name();');
      case Shape.asynchronous:
        final List<Seen> deferred = [
          for (final s in seen(program, library))
            if (s.isDeferred) s,
        ];
        final loads = <String>[];
        for (final s in deferred) {
          for (final Use u in _uses(program, s)) {
            if (u.text.startsWith('const')) continue;
            final String prefix = s.prefix.substring(0, s.prefix.length - 1);
            loads.add(
              'Future<Object?> $name() async '
              '{ await $prefix.loadLibrary(); return ${u.text}; }',
            );
          }
        }
        if (loads.isNotEmpty && !once(5)) return made(one(loads));
        return one([
          made('Future<Object?> $name() async => ${expression()};'),
          made('Iterable<Object?> $name() sync* { yield ${expression()}; }'),
          made('Stream<Object?> $name() async* { yield ${expression()}; }'),
        ]);
      case Shape.accessor:
        return one([
          made('$type get $name => ${value()};'),
          made('$type get $name => ${value()}; set $name($type x) {}'),
          made('get $name => ${expression()};'),
        ]);
      case Shape.switcher:
        return _switcher(program, library, name);
      case Shape.alias:
        if (other == null) return null;
        return made('typedef $name = ${other.name};', type: otherName);
      case Shape.typeAlias:
        return one([
          made('typedef $name = $type;'),
          made('typedef $name = $type Function($type);'),
          made('typedef $name<T> = List<T>;'),
          if (other != null) ...[
            made('typedef $name = (${_typed(other)}, int);'),
            made('typedef $name<T extends ${_typed(other)}> = Map<int, T>;'),
            made('typedef $name = ${_typed(other)} Function({$type? x});'),
          ],
        ]);
      case Shape.classType || Shape.genericClass:
        return _classType(program, library, shape, name);
      case Shape.mixinApplication:
        final Seen? mixin = _class(program, library, _isMixin);
        if (other == null || mixin == null) return null;
        return Declaration(
          shape,
          name,
          text: 'class $name = ${_typed(other)} with ${mixin.name};',
        );
      case Shape.mixinType:
        final bool isOn = other != null && once(4);
        return _filled(
          program,
          library,
          Declaration(shape, name, on: isOn ? _typed(other) : null),
        );
      case Shape.extension:
        final bool isOn =
            other != null && other.declaration.isConcrete && once(2);
        return _filled(
          program,
          library,
          Declaration(shape, name, on: isOn ? other.name : 'int'),
        );
      case Shape.extensionType:
        return _filled(
          program,
          library,
          Declaration(
            shape,
            name,
            on: one(['int', 'num', 'Object']),
            interface: one([null, null, 'Object']),
          ),
        );
      case Shape.enumType:
        if (!once(3)) {
          return Declaration(shape, name, values: [_name('e'), _name('e')]);
        }
        return _filled(
          program,
          library,
          Declaration(
            shape,
            name,
            values: ['${_name('e')}(${constant()})', '${_name('e')}(2)'],
          ).withMember(
            Member(
              MemberKind.constructor,
              '',
              'final Object? p; const $name(this.p);',
            ),
          ),
        );
      case Shape.sealedType || Shape.main:
        return null;
    }
  }

  static bool _isMixin(Declaration d) => d.shape == Shape.mixinType;

  Declaration _filled(Program program, Library library, Declaration empty) {
    var result = empty;
    for (int i = 1 + _random.nextInt(4); i > 0; i--) {
      result = _withNewMember(program, library, result);
    }
    return result;
  }

  Declaration _classType(
    Program program,
    Library library,
    Shape shape,
    String name,
  ) {
    final Seen? superclass = once(2) ? _class(program, library) : null;
    final Seen? mixin = once(3) ? _class(program, library, _isMixin) : null;
    final Seen? interface = once(6) ? _class(program, library) : null;
    final Seen? bound = once(2) ? _class(program, library) : null;
    final bool isAbstract = once(6);
    var result = Declaration(
      shape,
      name,
      modifier: isAbstract ? 'abstract' : '',
      parameters: shape == Shape.classType
          ? ''
          : '<T extends ${bound == null ? 'Object' : _typed(bound)}>',
      superclass: superclass == null ? null : _typed(superclass),
      mixin: mixin?.name,
      interface: interface == null ? null : _typed(interface),
    );
    result = result.withMember(
      _member(program, library, result, MemberKind.constructor, ''),
    );
    if (interface != null && !isAbstract) {
      result = result.withMember(
        _member(program, library, result, MemberKind.noSuch, 'noSuch'),
      );
    }
    return _filled(program, library, result);
  }

  /// A sealed class, two that extend it, and switches over them here and in a
  /// library that sees them.
  Program _withSealed(Program program, Library library) {
    final String name = _name('S');
    Library changed = library.withDeclaration(
      Declaration(
        Shape.sealedType,
        name,
        modifier: 'sealed',
      ).withMember(Member(MemberKind.constructor, '', 'const $name();')),
    );
    for (var i = 0; i < 2; i++) {
      final String below = _name('C');
      changed = changed.withDeclaration(
        Declaration(Shape.classType, below, superclass: name)
            .withMember(Member(MemberKind.constructor, '', 'const $below();'))
            .withMember(
              _member(program, library, null, MemberKind.field, _name('w')),
            ),
      );
    }
    Program result = program.withLibrary(changed);
    for (final Library l in [...result.libraries.values]) {
      if (l.name != library.name && !once(2)) continue;
      final Seen? family = _class(result, l, (d) => d.name == name);
      if (family == null) continue;
      final Declaration made = _switcherOver(result, l, _name('a'), family);
      result = result.withLibrary(l.withDeclaration(made));
    }
    return result;
  }

  Declaration? _switcher(Program program, Library library, String name) {
    final Seen? over = _class(
      program,
      library,
      (d) => d.shape == Shape.sealedType || d.shape == Shape.enumType,
    );
    return over == null ? null : _switcherOver(program, library, name, over);
  }

  /// An exhaustive switch without a default over all that [over] has now.
  Declaration _switcherOver(
    Program program,
    Library library,
    String name,
    Seen over,
  ) {
    final Declaration d = over.declaration;
    final cases = <String>[
      for (final value in d.values) '${over.name}.${value.split('(').first}',
      for (final s in seen(program, library))
        if (!s.isDeferred &&
            Declaration.bare(s.declaration.superclass) == d.name)
          _casePattern(s),
    ];
    final String arms = [for (final (i, c) in cases.indexed) '$c => $i']
        .join(', ');
    return Declaration(
      Shape.switcher,
      name,
      text: once(3)
          ? 'int $name([(${over.name}, bool)? x]) => switch (x) '
                '{ null => 9, (_, true) => 8, '
                '${[for (final (i, c) in cases.indexed) '($c, false) => $i'].join(', ')} };'
          : 'int $name([${over.name}? x]) => switch (x) { null => 9, $arms };',
    );
  }

  String _casePattern(Seen s) {
    final List<String> fields = [
      for (final m in s.declaration.members.values)
        if (m.kind == MemberKind.field) m.name,
    ];
    return fields.isEmpty || once(2)
        ? '${s.name}()'
        : '${s.name}(:var ${one(fields)})';
  }

  /// Something that the library can assign to.
  /// An assignment to something that the library sees, of a value that fits
  /// when the text of the target names its type.
  String? _assignable(Program program, Library library) {
    final targets = <(String, String, String)>[];
    for (final Seen s in seen(program, library)) {
      final Declaration d = s.declaration;
      if (s.isDeferred) continue;
      if (d.shape == Shape.accessor && d.text.contains(' set ') ||
          d.shape == Shape.variable && _hasSetter(d.text)) {
        targets.add((s.name, d.name, d.text));
      }
      for (final Member m in d.members.values) {
        if (d.isConcrete &&
            (m.kind == MemberKind.accessor ||
                m.kind == MemberKind.field && _hasSetter(m.text))) {
          targets.add(('${s.name}().${m.name}', m.name, m.text));
        }
        if (m.kind == MemberKind.staticField && _hasSetter(m.text)) {
          targets.add(('${s.name}.${m.name}', m.name, m.text));
        }
      }
    }
    if (targets.isEmpty) return null;
    final (String target, String name, String text) = one(targets);
    final String? type = _literals.keys
        .where((t) => text.contains(' $t $name') || text.startsWith('$t $name'))
        .firstOrNull;
    return '$target = ${type == null ? 'null as dynamic' : _value(type)}';
  }

  /// Whether a variable with that text can be assigned to.
  static bool _hasSetter(String text) =>
      !text.contains('final ') ||
      text.contains('late final ') && !text.contains('=');

  /// The text of a `late final` variable without its value, or with one, and so
  /// with a setter or without; null for any other text.
  String? _otherSetter(String text) {
    final Match? match = RegExp(
      r'^((?:static )?late final (.+) \S+?)( = .*)?;$',
    ).firstMatch(text);
    final String? type = match?.group(2);
    if (match == null || !_literals.containsKey(type)) return null;
    final String head = match.group(1)!;
    return match.group(3) == null ? '$head = ${_value(type!)};' : '$head;';
  }

  /// The text of something that gives a record, which could be null and now
  /// cannot, or the other way; null for any other text.
  static String? _otherNullMark(String text, String name) {
    for (final String type in _literals.keys) {
      if (!type.startsWith('(')) continue;
      final pattern = RegExp(
        '${RegExp.escape(type)}(\\??)( (?:get )?${RegExp.escape(name)}\\b)',
      );
      final Match? match = pattern.firstMatch(text);
      if (match == null) continue;
      final mark = match.group(1)!.isEmpty ? '?' : '';
      return text.replaceFirst(pattern, '$type$mark${match.group(2)}');
    }
    return null;
  }

  // Members.

  Declaration _withNewMember(
    Program program,
    Library library,
    Declaration declaration,
  ) {
    final bool isClass =
        declaration.shape == Shape.classType ||
        declaration.shape == Shape.genericClass;
    final MemberKind kind = _weighted([
      (MemberKind.method, 6),
      (MemberKind.getter, 2),
      (MemberKind.accessor, 1),
      (MemberKind.staticConstant, 1),
      (MemberKind.staticField, 1),
      (MemberKind.staticMethod, 1),
      (MemberKind.operator, 1),
      (MemberKind.hidden, 1),
      if (isClass) ...const [
        (MemberKind.field, 4),
        (MemberKind.namedConstructor, 1),
        (MemberKind.factory, 1),
        (MemberKind.noSuch, 1),
      ],
      if (declaration.shape != Shape.enumType) (MemberKind.call, 1),
    ]);
    String name = switch (kind) {
      MemberKind.method => _name('m'),
      MemberKind.getter ||
      MemberKind.accessor ||
      MemberKind.field => _name('w'),
      MemberKind.staticConstant ||
      MemberKind.staticField ||
      MemberKind.staticMethod => _name('s'),
      MemberKind.namedConstructor || MemberKind.factory => _name('n'),
      MemberKind.operator => one(const ['+', '[]', '-', '==', '~/']),
      MemberKind.call => 'call',
      MemberKind.noSuch => 'noSuch',
      MemberKind.hidden => _name('_p'),
      MemberKind.constructor => '',
    };
    // Sometimes the name of a member elsewhere, to override or to hide it.
    if (once(3)) {
      final names = <String>{
        for (final l in program.libraries.values)
          for (final d in l.declarations.values)
            for (final m in d.members.values)
              if (m.kind == kind) m.name,
      };
      if (names.isNotEmpty) name = one(names.toList());
    }
    if (once(40) && name.length > 1 && kind == MemberKind.method) {
      name = one(const [r'$', r'm$', 'then', 'iterator', 'toString']);
    }
    return declaration.withMember(
      _member(program, library, declaration, kind, name),
    );
  }

  /// A new text for a member of that kind and name.
  Member _member(
    Program program,
    Library library,
    Declaration? declaration,
    MemberKind kind,
    String name,
  ) {
    final String type = one(_literals.keys.toList());
    String value() => _value(type);
    String expression() => _expression(program, library);
    String constant() => _expression(program, library, constant: true);
    final String own = declaration?.name ?? '';
    final Seen? other = _class(program, library);
    final bool constantOther = other?.declaration.isConstant ?? false;
    final String? otherName = other?.declaration.name;
    Member made(String text, {String? type}) =>
        Member(kind, name, text, type: type);
    final Declaration? superclass = declaration?.superclass == null
        ? null
        : program.declaration(Declaration.bare(declaration!.superclass)!);
    switch (kind) {
      case MemberKind.constructor:
        final List<String> named = [
          for (final m in superclass?.members.values ?? const <Member>[])
            if (m.kind == MemberKind.namedConstructor) m.name,
        ];
        return one([
          made('const $own();'),
          made('const $own();'),
          made('const $own();'),
          made('final Object? p; const $own({this.p = ${constant()}});'),
          made(
            'final Object? _q; const $own([Object? q = ${constant()}]) '
            ': _q = q;',
          ),
          if (superclass?.hasParameter ?? false) ...[
            made('const $own({super.p});'),
            made('const $own({super.p = ${constant()}});'),
            made('const $own() : super(p: ${constant()});'),
          ],
          if (named.isNotEmpty) made('const $own() : super.${one(named)}();'),
          if (once(4)) made('$own();'),
        ]);
      case MemberKind.namedConstructor:
        return one([
          made('const $own.$name() : this();'),
          made('$own.$name() : this();'),
          made('$own.$name({$type? x}) : this();'),
        ]);
      case MemberKind.factory:
        final Seen? below = _class(
          program,
          library,
          (d) => Declaration.bare(d.superclass) == own && d.isConcrete,
        );
        return one([
          made('factory $own.$name() => $own();'),
          made('factory $own.$name() => throw ${expression()};'),
          made('const factory $own.$name() = $own;'),
          if (below != null) ...[
            made('factory $own.$name() = ${below.name};'),
            made('const factory $own.$name() = ${below.name};'),
            if (below.declaration.hasParameter)
              made('const factory $own.$name({Object? p}) = ${below.name};'),
          ],
        ]);
      case MemberKind.method:
        if (declaration?.modifier == 'abstract' && once(3)) {
          return made('$type $name();');
        }
        return one([
          made('$type $name() => ${value()};'),
          made('dynamic $name() => ${expression()};'),
          made('$name() => ${value()};'),
          made('$type $name([$type? p = ${value()}]) => ${value()};'),
          made('Object? $name([Object? p = ${constant()}]) => p;'),
          made(
            'String $name({int q = ${_value('int')}}) => "\${${expression()}}";',
          ),
          made('$type $name<T extends num>([T? x]) => ${value()};'),
          made('external $type $name();'),
          if (other != null) ...[
            made('${_typed(other)}? $name() => null;', type: otherName),
            if (declaration?.shape.isClass ?? false)
              made(
                '$type $name([covariant ${_typed(other)}? x]) => ${value()};',
              ),
          ],
          if (superclass != null && superclass.members.containsKey(name))
            made('dynamic $name() => super.$name();'),
        ]);
      case MemberKind.getter:
        return one([
          made('$type get $name => ${value()};'),
          made('get $name => ${expression()};'),
          if (other != null && other.declaration.isConcrete)
            made(
              '${other.name} get $name => ${other.name}();',
              type: otherName,
            ),
        ]);
      case MemberKind.accessor:
        return one([
          made('$type get $name => ${value()}; set $name($type x) {}'),
          made(
            '$type get $name => ${value()}; set $name(covariant $type x) {}',
          ),
          made('dynamic get $name => ${expression()}; set $name(Object? x) {}'),
        ]);
      case MemberKind.field:
        return one([
          made('final $type $name = ${value()};'),
          made('final $name = ${value()};'),
          made('final $name = ${constant()};'),
          if (_constant(program, library) case final String k) ...[
            made('final $name = $k;'),
            made('final $name = [$k];'),
          ],
          if (constantOther)
            made('final $name = const ${other!.name}();', type: otherName),
          if (declaration?.modifier == 'abstract')
            made('abstract final $type $name;'),
          if (!(declaration?.isConstant ?? true)) ...[
            made('late final $type $name = ${value()};'),
            made('late $type $name;'),
            made('late final $type $name;'),
            made('$type $name = ${value()};'),
          ],
        ]);
      case MemberKind.staticConstant:
        return one([
          made('static const $name = ${value()};'),
          made('static const $name = ${constant()};'),
          if (constantOther)
            made('static const $name = ${other!.name}();', type: otherName),
        ]);
      case MemberKind.staticField:
        return one([
          made('static final $name = ${expression()};'),
          made('static $type $name = ${value()};'),
          made('static late final $name = ${expression()};'),
          made('static late final $type $name;'),
        ]);
      case MemberKind.staticMethod:
        return one([
          made('static $type $name() => ${value()};'),
          made('static $name([Object? p = ${constant()}]) => ${expression()};'),
        ]);
      case MemberKind.operator:
        final String result = one(['int', 'String']);
        return switch (name) {
          '==' => made('bool operator ==(Object o) => ${_value('bool')};'),
          '-' => made('$result operator -() => ${_value(result)};'),
          _ => made('$result operator $name(int o) => ${_value(result)};'),
        };
      case MemberKind.call:
        return made('$type call() => ${value()};');
      case MemberKind.noSuch:
        return made('dynamic noSuchMethod(Invocation i) => ${value()};');
      case MemberKind.hidden:
        return made('$type $name() => ${value()};');
    }
  }

  // Edits.

  @override
  ({String kind, String place, Program after})? edit(Program program) {
    final String kind = _weighted(_edits);
    for (final Library library in [
      ...program.libraries.values,
    ]..shuffle(_random)) {
      final (String, Program)? change = _edit(program, library, kind);
      if (change == null) continue;
      final (String place, Program after) = change;
      if (_sameText(program, after)) continue;
      return (
        kind: kind,
        place: '${library.name} $place'.trimRight(),
        after: after,
      );
    }
    return null;
  }

  /// One of [names], mostly one that the program writes only where it is
  /// declared: taking away another gives an error.
  String _leastNamed(Program program, List<String> names) {
    if (once(3)) return one(names);
    final String text = program.files.values.join();
    bool isUsed(String name) =>
        RegExp('\\b${RegExp.escape(name)}\\b').allMatches(text).length > 1;
    final List<String> free = [
      for (final name in names)
        if (!isUsed(name)) name,
    ];
    return one(free.isEmpty ? names : free);
  }

  static bool _sameText(Program a, Program b) =>
      a.files.length == b.files.length &&
      a.files.entries.every((e) => b.files[e.key] == e.value);

  (String, Program)? _edit(Program program, Library library, String kind) {
    final List<Declaration> all = [...library.declarations.values];
    final List<Declaration> withBody = [
      for (final d in all)
        if (d.text.isEmpty) d,
    ];
    Program put(Library changed) => program.withLibrary(changed);
    (String, Program) putDeclaration(Declaration d, [String member = '']) =>
        ('${d.name} $member', put(library.withDeclaration(d)));
    switch (kind) {
      case 'add member':
        if (withBody.isEmpty) return null;
        return putDeclaration(_withNewMember(program, library, one(withBody)));
      case 'change member':
        if (withBody.isEmpty) return null;
        final Declaration d = one(withBody);
        // An enum's constructor and a sealed class's go with what is around.
        final List<Member> members = [
          for (final m in d.members.values)
            if (m.kind != MemberKind.constructor || d.shape.isClass) m,
        ];
        if (members.isEmpty) return null;
        final Member old = one(members);
        final Member changed = _member(program, library, d, old.kind, old.name);
        return putDeclaration(d.withMember(changed), old.name);
      case 'remove member':
        if (withBody.isEmpty) return null;
        final Declaration d = one(withBody);
        if (d.members.isEmpty) return null;
        final String name = _leastNamed(program, [...d.members.keys]);
        return putDeclaration(d.withoutMember(name), name);
      case 'add declaration':
        return ('', _withNewDeclaration(program, library));
      case 'change declaration':
        final List<Declaration> some = [
          for (final d in all)
            if (d.text.isNotEmpty && d.shape != Shape.main) d,
        ];
        if (some.isEmpty) return null;
        final Declaration old = one(some);
        final Declaration? changed = _declaration(
          program,
          library,
          old.shape,
          old.name,
        );
        if (changed == null) return null;
        return putDeclaration(changed.copy(inPart: old.inPart));
      case 'change value':
        final List<Declaration> constants = [
          for (final d in all)
            if (d.shape == Shape.constant) d,
        ];
        if (constants.isEmpty) return null;
        final Declaration old = one(constants);
        // Another constant may have this one in it: that is an error.
        final String value =
            (once(3) ? _constant(program, library) : null) ??
            _value(one(_literals.keys.toList()));
        return putDeclaration(
          Declaration(
            old.shape,
            old.name,
            text: 'const ${old.name} = $value;',
            inPart: old.inPart,
          ),
        );
      case 'setter' || 'null mark':
        String? other(String text, String name) =>
            kind == 'setter' ? _otherSetter(text) : _otherNullMark(text, name);
        final changed = <(Declaration, String)>[];
        for (final d in all) {
          if (other(d.text, d.name) case final String text) {
            changed.add((d.copy(text: text), ''));
          }
          for (final Member m in d.members.values) {
            if (other(m.text, m.name) case final String text) {
              final member = Member(m.kind, m.name, text, type: m.type);
              changed.add((d.withMember(member), m.name));
            }
          }
        }
        if (changed.isEmpty) return null;
        final (Declaration d, String member) = one(changed);
        return putDeclaration(d, member);
      case 'two rounds':
        return _twoRounds(program, library);
      case 'mistake':
        // As after half of a rename: a name is gone, and the file has an error.
        final List<String> names = [
          for (final d in all)
            if (d.shape != Shape.main) d.name,
        ];
        if (names.isEmpty) return null;
        final String name = one(names);
        return (
          name,
          put(
            library
                .withoutDeclaration(name)
                .withDeclaration(
                  Declaration(
                    Shape.variable,
                    _name('v'),
                    text: 'final v${_serial - 1} = missing;',
                  ),
                ),
          ),
        );
      case 'remove declaration':
        final List<String> names = [
          for (final d in all)
            if (d.shape != Shape.main) d.name,
        ];
        if (names.isEmpty) return null;
        final String name = _leastNamed(program, names);
        return (name, put(library.withoutDeclaration(name)));
      case 'modifier':
        final List<Declaration> classes = [
          for (final d in withBody)
            if (d.shape.isClass) d,
        ];
        if (classes.isEmpty) return null;
        final Declaration d = one(classes);
        final next = <String>['', 'abstract', 'base', 'final', 'interface']
          ..remove(d.modifier);
        return putDeclaration(
          d.copy(modifier: once(2) ? next.first : one(next)),
        );
      case 'superclass':
        final List<Declaration> classes = [
          for (final d in withBody)
            if (d.shape.isClass) d,
        ];
        if (classes.isEmpty) return null;
        final Declaration d = one(classes);
        final Seen? other = _class(program, library);
        if (d.mixin != null && once(2)) {
          return putDeclaration(d.copy(mixin: () => null));
        }
        if (d.superclass != null || other == null) {
          return putDeclaration(d.copy(superclass: () => null));
        }
        return putDeclaration(d.copy(superclass: () => _typed(other)));
      case 'enum value':
        final List<Declaration> enums = [
          for (final d in all)
            if (d.shape == Shape.enumType) d,
        ];
        if (enums.isEmpty) return null;
        final Declaration d = one(enums);
        final arguments = d.values.first.contains('(') ? '(3)' : '';
        return putDeclaration(
          d.copy(
            values: switch (_random.nextInt(3)) {
              0 => [...d.values, '${_name('e')}$arguments'],
              1 when d.values.length > 1 => d.values.sublist(1),
              _ => d.values.reversed.toList(),
            },
          ),
        );
      case 'export':
        final List<String> targets = [
          for (final name in program.libraries.keys)
            if (name != library.name && name != Program.entry) name,
        ];
        if (targets.isEmpty || library.name == Program.entry) return null;
        final String target = one(targets);
        final Map<String, Directive> exports = {...library.exports};
        if (exports.remove(target) == null) {
          final List<String> names = _exported(
            program,
            target,
            {},
          ).keys.toList();
          exports[target] = names.isEmpty || once(2)
              ? Directive(target)
              : Directive(target, shown: {one(names)});
        }
        return ('of $target', put(library.copy(exports: exports)));
      case 'import':
        final List<String> targets = [
          for (final name in program.libraries.keys)
            if (name != library.name && name != Program.entry) name,
        ];
        if (targets.isEmpty || library.name == Program.entry) return null;
        final String target = one(targets);
        final Map<String, Directive> imports = {...library.imports};
        imports.containsKey(target) && once(2)
            ? imports.remove(target)
            : imports[target] = _directive(program, target);
        return ('of $target', put(library.copy(imports: imports)));
      case 'comment':
        final int lines = (library.comments + 1) % 3;
        return ('', put(library.copy(comments: lines)));
      case 'order':
        if (all.length < 2) return null;
        final Declaration moved = one(all);
        return (
          moved.name,
          put(library.withoutDeclaration(moved.name).withDeclaration(moved)),
        );
      case 'part':
        return ('', put(library.copy(hasPart: !library.hasPart)));
      case 'move to part':
        if (!library.hasPart || all.isEmpty) return null;
        final Declaration d = one(all);
        return putDeclaration(d.copy(inPart: !d.inPart));
      case 'add file':
        final Program more = _withNewLibrary(program, least: 1);
        final String name = more.libraries.keys.first;
        final Library user = more.libraries[library.name]!;
        final Library entry = more.libraries[Program.entry]!;
        return (
          name,
          more
              .withLibrary(
                user.copy(imports: {...user.imports, name: Directive(name)}),
              )
              .withLibrary(
                entry.copy(imports: {...entry.imports, name: Directive(name)}),
              ),
        );
      case 'remove file':
        if (library.name == Program.entry) return null;
        return ('', program.without(library.name));
      case 'lose file':
        if (library.name == Program.entry) return null;
        return (
          'still imported',
          Program({...program.libraries}..remove(library.name)),
        );
    }
    throw StateError('no such edit: $kind');
  }

  /// An edit of two files after which a third one, the middle, follows in a
  /// later round than the reader of its constants: the type of a function
  /// changes that the middle calls, and the reader is edited itself. If there
  /// are no such three files, the edit makes [library] the middle of some.
  (String, Program)? _twoRounds(Program program, Library library) {
    final threes = <(Library, Declaration, Library, Seen)>[];
    Seen? callable;
    for (final Library middle in program.libraries.values) {
      final List<Declaration> constants = [
        for (final d in middle.declarations.values)
          if (d.shape == Shape.constant || d.shape == Shape.enumType) d,
      ];
      if (constants.isEmpty) continue;
      for (final Seen s in seen(program, middle)) {
        final Declaration function = s.declaration;
        if (function.shape != Shape.function || s.isDeferred) continue;
        final Library owner = program.libraries.values.firstWhere(
          (l) => identical(l.declarations[function.name], function),
        );
        if (owner == middle) continue;
        if (middle == library) callable = s;
        if (!middle.declarations.values.any(
          (d) => d.text.contains('= ${s.name}();'),
        )) {
          continue;
        }
        for (final Library reader in program.libraries.values) {
          if (reader == middle || reader == owner) continue;
          for (final Seen c in seen(program, reader)) {
            if (c.isDeferred || !constants.contains(c.declaration)) continue;
            threes.add((owner, function, reader, c));
          }
        }
      }
    }
    if (threes.isEmpty) {
      if (callable == null) return null;
      final String name = _name('v');
      final text = 'final $name = ${callable.name}();';
      return (
        name,
        program.withLibrary(
          library.withDeclaration(
            Declaration(Shape.variable, name, text: text),
          ),
        ),
      );
    }
    final List<(Library, Declaration, Library, Seen)> threesOfBool = [
      for (final t in threes)
        if (t.$4.declaration.text.contains(RegExp('= (true|false);'))) t,
    ];
    final (Library owner, Declaration function, Library reader, Seen constant) =
        one(threesOfBool.isEmpty || once(2) ? threes : threesOfBool);
    final String type = one(_literals.keys.toList());
    final String read = one([
      for (final Use u in _uses(program, constant))
        if (u.isConstant) u.text,
    ]);
    final String literal = _value(one(_literals.keys.toList()));
    final String value = one([
      read,
      'identical(${_value('bool')}, $read)',
      'identical($read, ${_value('bool')})',
      'identical($read, $literal)',
      'identical(const [$read], const [$literal])',
      '[$read, $literal]',
      '{$read: 1, #other: $literal}',
      '($read, x: $read)',
      "'s\${$read}'",
      '($read is bool)',
    ]);
    final Shape shape = one([Shape.constant, Shape.function, Shape.enumType]);
    final String name = _name(switch (shape) {
      Shape.constant => 'k',
      Shape.enumType => 'E',
      _ => 'f',
    });
    final Declaration reading = switch (shape) {
      Shape.constant => Declaration(shape, name, text: 'const $name = $value;'),
      Shape.enumType =>
        Declaration(
          shape,
          name,
          values: ['${_name('e')}($value)', '${_name('e')}(2)'],
        ).withMember(
          Member(
            MemberKind.constructor,
            '',
            'final Object? p; const $name(this.p);',
          ),
        ),
      _ => Declaration(
        shape,
        name,
        text: 'Object? $name([Object? z = $value]) => z;',
      ),
    };
    return (
      '${function.name} ${reader.name}',
      program
          .withLibrary(
            owner.withDeclaration(
              Declaration(
                Shape.function,
                function.name,
                text: '$type ${function.name}() => ${_value(type)};',
                inPart: function.inPart,
              ),
            ),
          )
          .withLibrary(reader.withDeclaration(reading)),
    );
  }
}
