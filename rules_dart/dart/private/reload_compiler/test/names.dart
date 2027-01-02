/// Random programs of few names, which many libraries declare and use.
///
/// The names of `generator.dart` are new ones each time, so whatever has a name
/// means the one declaration of it. Here a name can mean a member of a class,
/// of its superclass or of an extension, something of the one import or of the
/// other, and an edit changes which one it is.
library;

import 'dart:math' show Random;

import 'generator.dart' show Generator, Seen;
import 'program.dart';

/// What a declaration is for. It follows from the letter of its name.
enum _Role {
  plain(['A', 'B', 'C', 'D'], 6),
  interface(['I', 'J', 'K'], 4),
  implementation(['R', 'S'], 3),
  extension(['X', 'Y', 'Z'], 3),
  extensionType(['E', 'F', 'G'], 5),
  constant(['k', 'h'], 4),
  immutable(['P', 'Q'], 1),
  topLevel(['x', 'y', 'm', 'z'], 5),
  use(['u', 'v', 'w', 't', 'r', 's'], 7);

  const _Role(this.names, this.weight);

  final List<String> names;
  final int weight;

  static _Role of(String name) =>
      values.firstWhere((r) => r.names.contains(name[0]));
}

/// The names of members.
const _names = ['x', 'y', 'm'];

/// Types of which each fits the next, and none at all.
const _types = ['int', 'num', 'Object', ''];

const _libraryName = 'models';

const _edits = [
  ('small change', 8),
  ('static or final', 12),
  ('type', 9),
  ('interface', 5),
  ('other library', 3),
  ('other form', 6),
  ('add declaration', 2),
  ('remove declaration', 1),
  ('add member', 4),
  ('remove member', 2),
  ('header', 4),
  ('annotation', 4),
  ('library name', 1),
  ('directive', 2),
];

/// An expression, and the declaration that its value has for a type.
typedef _Value = (String, Declaration?);

/// Makes programs of few names from a seed.
class NamesGenerator implements ProgramSource {
  NamesGenerator(int seed, {String? kind})
    : _random = Random(seed),
      _wanted = [
        for (final e in _edits)
          if (kind == null || 'names, ${e.$1}'.contains(kind)) e,
      ];

  final Random _random;

  /// The kinds of edits that it makes.
  final List<(String, int)> _wanted;
  bool _tracks = false;

  /// The names of the kinds of edits there are.
  static Iterable<String> get editKinds => _edits.map((e) => 'names, ${e.$1}');

  @override
  bool once(int n) => _random.nextInt(n) == 0;

  T _one<T>(List<T> from) => from[_random.nextInt(from.length)];

  T _weighted<T>(Iterable<(T, int)> from) {
    int left = _random.nextInt(from.fold(0, (sum, e) => sum + e.$2));
    return from.firstWhere((e) => (left -= e.$2) < 0).$1;
  }

  /// Some of [from], at least one if there is one.
  List<T> _some<T>(List<T> from, int most) =>
      ([...from]..shuffle(_random)).take(1 + _random.nextInt(most)).toList();

  @override
  Program program(int size) {
    _tracks = once(4);
    final List<String> names = [for (var i = 0; i < size; i++) 'l$i'];
    // With circles nearly all is compiled after an edit, and with many imports
    // whoever uses something sees the edited library itself.
    final bool hasCircles = once(2);
    final bool isSparse = once(2);
    final Map<String, Directive> widgets = {
      if (_tracks)
        for (final uri in Program.flutter) uri: Directive(uri),
    };
    var result = Program({
      for (final name in names)
        name: Library(
          name,
          imports: {
            ...widgets,
            for (final (int i, String other) in names.indexed)
              if (other != name &&
                  (hasCircles || i < names.indexOf(name)) &&
                  (isSparse ? once(3) : !once(3)))
                other: _directive(other),
          },
          exports: {
            if (once(5))
              for (final other in [_one(names)])
                if (other != name &&
                    (hasCircles || names.indexOf(other) < names.indexOf(name)))
                  other: Directive(other),
          },
          libraryName: once(3) ? '' : _libraryName,
        ),
      Program.entry: Library(
        Program.entry,
        imports: {
          ...widgets,
          for (final name in names) name: Directive(name, prefix: 'p_$name'),
        },
        declarations: {
          'main': Declaration(Shape.main, 'main', text: 'void main() {}'),
        },
      ),
    });
    for (final name in names) {
      for (var i = 0; i < 6; i++) {
        final Library library = result.libraries[name]!;
        final _Role? role = i == 0 ? _Role.plain : null;
        result = _withNewDeclaration(result, library, role) ?? result;
      }
    }
    if (hasCircles) result = _withNearCircle(result, names);
    // What uses these comes last, when there is most to use.
    for (final name in names) {
      if (once(2)) result = _withTwins(result, result.libraries[name]!);
      for (var i = 0; i < 4; i++) {
        final Library library = result.libraries[name]!;
        result = _withNewDeclaration(result, library, _Role.use) ?? result;
      }
    }
    return result;
  }

  Directive _directive(String target) => switch (_random.nextInt(8)) {
    < 4 => Directive(target, prefix: 'p_$target'),
    4 => Directive(target, hidden: {_one(_names)}),
    _ => Directive(target),
  };

  Program? _withNewDeclaration(
    Program program,
    Library library, [
    _Role? wanted,
  ]) {
    final _Role role =
        wanted ?? _weighted(_Role.values.map((r) => (r, r.weight)));
    // What it is made of.
    final Map<_Role, int> parts = switch (role) {
      _Role.implementation => const {_Role.interface: 2},
      _Role.extensionType when !once(4) => const {_Role.implementation: 1},
      _Role.use => {
        _one([
          _Role.plain,
          _Role.implementation,
          _Role.extensionType,
          _Role.extensionType,
          _Role.use,
        ]): 1,
      },
      _ => const {},
    };
    for (final MapEntry(key: part, value: count) in parts.entries) {
      program = _withParts(program, library.name, part, count);
    }
    library = program.libraries[library.name]!;
    final List<String> free = [
      for (final name in role.names)
        if (!library.declarations.containsKey(name)) name,
    ];
    if (free.isEmpty) return null;
    final Declaration? made = _declaration(program, library, _one(free));
    return made == null
        ? null
        : program.withLibrary(library.withDeclaration(made));
  }

  /// The program with a type that would be in a circle if one word of it was
  /// another: a member with a type, over one without, whose value has the type
  /// of the former.
  Program _withNearCircle(Program program, List<String> names) {
    final List<String> two = ([...names]..shuffle(_random)).sublist(0, 2);
    final Library a = program.libraries[two.first]!;
    final Library b = program.libraries[two.last]!;
    final String above = _one(_Role.plain.names);
    final String below = _one([..._Role.plain.names]..remove(above));
    final String member = _one(const ['x', 'y']);
    final String value = _one(_Role.use.names);
    final String other = _one([..._Role.use.names]..remove(value));
    Declaration variable(String name, String text) =>
        Declaration(Shape.variable, name, text: text);
    final String late = _one(['', 'late ']);
    final bool isOfParameter = once(3);
    final lower = Declaration(
      Shape.classType,
      below,
      superclass: isOfParameter ? null : above,
      members: {
        member: isOfParameter
            ? Member(MemberKind.field, member, 'var $member = $other;')
            : Member(MemberKind.getter, member, 'int get $member => 1;'),
        'n': Member(
          MemberKind.namedConstructor,
          'n',
          isOfParameter ? '$below.n(int $member);' : '$below.n();',
        ),
      },
    );
    final upper = Declaration(
      Shape.classType,
      above,
      members: {
        member: Member(
          MemberKind.field,
          member,
          '${late}final $member = $value;',
        ),
      },
    );
    return program
        .withLibrary(
          a
              .withoutDeclaration(above)
              .copy(imports: {...a.imports, b.name: Directive(b.name)})
              .withDeclaration(lower)
              .withDeclaration(
                variable(
                  value,
                  isOfParameter
                      ? 'final $value = $below.n;'
                      : 'final $value = $below.n().$member;',
                ),
              ),
        )
        .withLibrary(
          b
              .withoutDeclaration(below)
              .copy(imports: {...b.imports, a.name: Directive(a.name)})
              .withDeclaration(
                isOfParameter
                    ? variable(other, 'final $other = ($value, 1).\$2;')
                    : upper,
              ),
        );
  }

  /// The program in which the library [name] sees [count] declarations with
  /// [role], and whatever they stand for: from earlier libraries, which makes no
  /// circle, and written if need be.
  Program _withParts(Program program, String name, _Role role, int count) {
    for (var i = 0; i < 3; i++) {
      final Library library = program.libraries[name]!;
      final List<Seen> seen = _seen(program, library, role);
      final Set<String> sight = {
        for (final s in Generator.seen(program, library)) s.declaration.name,
      };
      String? missing;
      for (final s in seen) {
        final String? on = Declaration.bare(s.declaration.on);
        if (s.declaration.shape == Shape.extensionType &&
            on != 'int' &&
            !sight.contains(on)) {
          missing = on;
        }
      }
      if (seen.length >= count && missing == null) return program;
      final List<Library> others = [
        ...program.libraries.values.takeWhile((other) => other.name != name),
      ];
      final List<Library> having = [
        for (final other in others)
          if (!library.imports.containsKey(other.name) &&
              other.declarations.keys.any(
                (d) => missing == null ? _Role.of(d) == role : d == missing,
              ))
            other,
      ];
      if (having.isEmpty && missing == null) {
        final String other = others.isEmpty || once(3)
            ? name
            : _one(others).name;
        program =
            _withNewDeclaration(program, program.libraries[other]!, role) ??
            program;
        if (other == name || library.imports.containsKey(other)) continue;
        having.add(program.libraries[other]!);
      }
      if (having.isEmpty) return program;
      final String other = _one(having).name;
      program = program.withLibrary(
        library.copy(imports: {...library.imports, other: Directive(other)}),
      );
    }
    return program;
  }

  /// [library] with a value of a class that two of its imports both have, each
  /// with a prefix, and a later library that only uses this value.
  Program _withTwins(Program program, Library library) {
    final Map<String, List<String>> classes = {};
    for (final Library other in program.libraries.values.takeWhile(
      (other) => other.name != library.name,
    )) {
      for (final String name in other.declarations.keys) {
        if (_Role.of(name) != _Role.plain) continue;
        (classes[name] ??= []).add(other.name);
      }
    }
    classes.removeWhere((_, where) => where.length < 2);
    if (classes.isEmpty) return program;
    final String name = _one([...classes.keys]);
    final List<String> two = (classes[name]!..shuffle(_random)).sublist(0, 2);
    final value = 'p_${two.first}.$name()';
    final String use = _one(_Role.use.names);
    final (Declaration twin, String read) = _one([
      (Declaration(Shape.variable, use, text: 'final $use = $value;'), use),
      (
        Declaration(
          Shape.function,
          use,
          text: 'p_${two.first}.$name $use() => $value;',
        ),
        '$use()',
      ),
      (Declaration(Shape.constant, 'k', text: 'const Object k = $value;'), 'k'),
    ]);
    program = program.withLibrary(
      library
          .copy(
            imports: {
              ...library.imports,
              for (final other in two)
                other: Directive(other, prefix: 'p_$other'),
            },
          )
          .withDeclaration(twin),
    );
    final List<Library> later = [
      ...program.libraries.values
          .skipWhile((other) => other.name != library.name)
          .skip(1),
    ]..removeWhere((other) => other.name == Program.entry);
    if (later.isEmpty) return program;
    final Library user = _one(later);
    final String inferred = _one([..._Role.use.names]..remove(use));
    final prefix = 'p_${library.name}';
    return program.withLibrary(
      user
          .copy(
            imports: {
              ...user.imports,
              library.name: Directive(library.name, prefix: prefix),
            },
          )
          .withDeclaration(
            read == 'k'
                ? Declaration(
                    Shape.constant,
                    'h',
                    text: 'const h = [$prefix.k];',
                  )
                : Declaration(
                    Shape.variable,
                    inferred,
                    text: 'final $inferred = [$prefix.$read];',
                  ),
          ),
    );
  }

  // What a library sees.

  List<Seen> _seen(Program program, Library library, _Role role) => [
    for (final s in Generator.seen(program, library))
      if (_Role.of(s.declaration.name) == role) s,
  ];

  // Declarations.

  Declaration? _declaration(Program program, Library library, String name) {
    List<Seen> seen(_Role role) => [
      for (final s in _seen(program, library, role))
        if (s.declaration.name != name) s,
    ];
    final List<Seen> interfaces = seen(_Role.interface);
    Declaration filled(Declaration d, int most) {
      var result = d;
      for (int i = _random.nextInt(most); i >= 0; i--) {
        result = result.withMember(_member(program, library, d, _one(_names)));
      }
      return result;
    }

    switch (_Role.of(name)) {
      case _Role.plain:
        final List<Seen> above = seen(_Role.plain);
        final String? superclass = above.isNotEmpty && !once(3)
            ? _one(above).name
            : _tracks
            ? 'Widget'
            : null;
        final d = Declaration(
          Shape.classType,
          name,
          superclass: superclass,
          annotation: once(8) ? _annotation(program, library, name)! : '',
        );
        return filled(
          d,
          3,
        ).withMember(_constructor(d, '')).withMember(_constructor(d, 'n'));
      case _Role.interface:
        var d = Declaration(
          Shape.classType,
          name,
          modifier: 'abstract',
          interface: interfaces.isNotEmpty && once(2)
              ? _list(interfaces)
              : null,
        );
        if (d.interface != null && once(2)) return d;
        for (final String member in _some(_names, 3)) {
          d = d.withMember(_abstract(member));
        }
        return d;
      case _Role.implementation:
        if (interfaces.isEmpty) return null;
        var d = Declaration(
          Shape.classType,
          name,
          interface: _list(interfaces),
        );
        for (final String member in _names) {
          d = d.withMember(
            member == 'm'
                ? Member(MemberKind.method, member, 'int m() => 1;')
                : Member(MemberKind.getter, member, 'int get $member => 1;'),
          );
        }
        return d;
      case _Role.extension:
        final List<Seen> classes = [
          ...seen(_Role.plain),
          ...seen(_Role.plain),
          ...interfaces,
        ];
        return filled(
          Declaration(
            Shape.extension,
            name,
            on: classes.isEmpty || once(20) ? 'int' : _one(classes).name,
          ),
          3,
        );
      case _Role.extensionType:
        final List<Seen> classes = seen(_Role.implementation);
        final String on = classes.isEmpty || once(4)
            ? 'int'
            : _one(classes).name;
        final Set<String> has = {
          for (final s in classes)
            if (s.name == on) ..._interfacesOf(program, s.declaration),
        };
        final List<Seen> above = on == 'int'
            ? const []
            : [
                for (final s in interfaces)
                  if (has.contains(s.declaration.name)) s,
                for (final s in seen(_Role.extensionType))
                  if (Declaration.bare(s.declaration.on) ==
                      Declaration.bare(on))
                    s,
              ];
        final d = Declaration(
          Shape.extensionType,
          name,
          on: on,
          interface: above.isEmpty
              ? null
              : once(3)
              ? _list(above)
              : (above..shuffle(_random)).map((s) => s.name).toSet().join(', '),
        );
        if (on != 'int') return once(3) ? filled(d, 1) : d;
        return filled(d, 1).withMember(_constantConstructor(d));
      case _Role.constant:
        final text = 'const $name = ${_constant(program, library)};';
        return Declaration(Shape.constant, name, text: text);
      case _Role.immutable:
        final List<Seen> others = seen(_Role.immutable);
        final String type = others.isEmpty ? 'int' : _one(others).name;
        return Declaration(
          Shape.classType,
          name,
          modifier: 'final',
          annotation: _immutable,
        ).withMember(
          Member(MemberKind.constructor, '', 'final $type x; $name(this.x);'),
        );
      case _Role.topLevel:
        final Member m = _member(program, library, null, name);
        return Declaration(_shapeOf(m.kind), name, text: m.text);
      case _Role.use:
        return _use(program, library, name);
    }
  }

  static Shape _shapeOf(MemberKind kind) => switch (kind) {
    MemberKind.method => Shape.function,
    MemberKind.accessor || MemberKind.getter => Shape.accessor,
    _ => Shape.variable,
  };

  /// Whether the type of a member of [d] comes from several interfaces.
  static bool _isOverSeveral(Declaration d) =>
      d.shape == Shape.extensionType && (d.interface?.contains(', ') ?? false);

  /// The names of all interfaces of [d].
  static Set<String> _interfacesOf(Program program, Declaration d) {
    final found = <String>{};
    final todo = <Declaration>[d];
    while (todo.isNotEmpty) {
      for (final String i in (todo.removeLast().interface ?? '').split(', ')) {
        final Declaration? above = program.declaration(Declaration.bare(i)!);
        if (above != null && found.add(above.name)) todo.add(above);
      }
    }
    return found;
  }

  String _list(List<Seen> from) =>
      _some(from, 3).map((s) => s.name).toSet().join(', ');

  static const _immutable = "@pragma('vm:deeply-immutable')";

  String? _annotation(Program program, Library library, String name) {
    final List<Seen> constants = _seen(program, library, _Role.constant);
    return switch (_Role.of(name)) {
      _Role.immutable => _immutable,
      _Role.plain => _one([
        "@pragma('vm:entry-point')",
        "@pragma('track-creation-locations')",
        '@deprecated',
        if (constants.isNotEmpty) '@${_one(constants).name}',
      ]),
      _Role.topLevel || _Role.use => _one([
        "@pragma('vm:prefer-inline')",
        "@pragma('vm:entry-point')",
        if (constants.isNotEmpty) '@${_one(constants).name}',
      ]),
      _ => null,
    };
  }

  // Members.

  Member _constructor(Declaration d, String name) {
    final String own = name.isEmpty ? d.name : '${d.name}.$name';
    final MemberKind kind = name.isEmpty
        ? MemberKind.constructor
        : MemberKind.namedConstructor;
    final String field = _one(_names.take(2).toList());
    final key = _tracks ? ', super.key' : '';
    return Member(
      kind,
      name,
      _one([
        '$own();',
        'const $own();',
        if (_tracks) 'const $own({super.key});',
        '$own({this.$field = 1$key});',
        '$own({int $field = 1$key});',
        if (d.superclass != null && d.superclass != 'Widget')
          '$own({super.$field});',
        if (name.isNotEmpty) ...[
          '$own(this.$field);',
          '$own(int $field);',
          '$own(super.$field) : super.n();',
        ],
      ]),
    );
  }

  Member _constantConstructor(Declaration d) => Member(
    MemberKind.namedConstructor,
    'n',
    _one([
      'const ${d.name}.n() : it = ${_random.nextInt(9)};',
      'const ${d.name}.n() : this(${_random.nextInt(9)});',
      'const ${d.name}.n([int p = 1]) : it = p + ${_random.nextInt(9)};',
    ]),
  );

  Member _abstract(String name) {
    final String type = _one(_types);
    return name == 'm'
        ? Member(MemberKind.method, name, '$type m();'.trimLeft())
        : Member(MemberKind.getter, name, '$type get $name;'.trimLeft());
  }

  /// Something called [name]: in [declaration], or at the top level.
  Member _member(
    Program program,
    Library library,
    Declaration? declaration,
    String name,
  ) {
    final String type = _one(_types);
    final typed = type.isEmpty ? '' : '$type ';
    final variable = type.isEmpty ? 'var ' : typed;
    // A value of another library, mostly where its type is the one here.
    final String value = once(type.isEmpty ? 2 : 6)
        ? _expression(program, library, declaration).$1
        : '${_random.nextInt(9)}';
    final bool hasFields =
        declaration == null || declaration.shape == Shape.classType;
    final String widget = _tracks && declaration?.shape == Shape.extension
        ? _one(['@widgetFactory ', ''])
        : '';
    final (MemberKind kind, String text) = _one([
      (MemberKind.getter, '${typed}get $name => $value;'),
      (MemberKind.accessor, 'set $name(${typed}v) {}'),
      (
        MemberKind.accessor,
        '${typed}get $name => $value; set $name(${typed}v) {}',
      ),
      (MemberKind.method, '$widget$typed$name() => $value;'),
      (MemberKind.method, '$typed$name([${variable}p = 1]) => $value;'),
      if (hasFields) ...[
        (MemberKind.field, '$variable$name = $value;'),
        (MemberKind.field, 'final $typed$name = $value;'),
        (MemberKind.field, 'late final $typed$name = $value;'),
        if (type.isNotEmpty) (MemberKind.field, 'late final $type $name;'),
      ],
    ]);
    if (declaration == null || !once(4)) return Member(kind, name, text);
    return Member(_static(kind), name, _flipped(text));
  }

  static MemberKind _static(MemberKind kind) => switch (kind) {
    MemberKind.method => MemberKind.staticMethod,
    MemberKind.field => MemberKind.staticField,
    _ => kind,
  };

  /// A static member as one of an object, or the other way.
  static String _flipped(String text) => text.contains('static ')
      ? text.replaceAll('static ', '')
      : 'static ${text.replaceAll('; set ', '; static set ')}';

  // Expressions.

  /// The ways to read a member of [object], which has type [type], or of the
  /// class, whatever it turns out to mean; and whether several declarations have
  /// that name.
  Iterable<(String, {bool isShared})> _reads(
    Program program,
    Library library,
    String object,
    Seen type,
  ) sync* {
    final classes = <Declaration>{};
    for (
      Declaration? d = type.declaration;
      d != null && classes.add(d);
      d = program.declaration(Declaration.bare(d.superclass) ?? '')
    ) {}
    final all = <Declaration>[
      ...classes,
      for (final d in classes)
        for (final String i in (d.interface ?? '').split(', '))
          ?program.declaration(Declaration.bare(i)!),
      for (final x in _seen(program, library, _Role.extension))
        if (classes.any((d) => d.name == Declaration.bare(x.declaration.on)))
          x.declaration,
    ];
    final Map<String, List<Member>> members = {};
    for (final d in all) {
      for (final Member m in d.members.values) {
        if (_names.contains(m.name)) (members[m.name] ??= []).add(m);
      }
    }
    for (final MapEntry(key: name, value: same) in members.entries) {
      for (final m in same) {
        final call = RegExp('\\b$name\\([^)]*\\) =>|^\\S* ?m\\(\\);');
        final read = m.text.contains(call) ? '$name()' : name;
        final bool isStatic =
            m.text.contains('static ') &&
            (once(8) || same.every((s) => s.text.contains('static ')));
        yield (
          isStatic ? '${type.name}.$read' : '$object.$read',
          isShared: same.length > 1,
        );
      }
    }
  }

  /// An object that [library] can make, by what makes it.
  List<(String, Seen)> _objects(Program program, Library library) => [
    for (final s in _seen(program, library, _Role.plain)) ('${s.name}()', s),
    for (final s in _seen(program, library, _Role.implementation))
      ('${s.name}()', s),
    for (final s in _seen(program, library, _Role.extensionType))
      if (s.declaration.on == 'int')
        ('${s.name}(1)', s)
      else
        for (final r in _seen(program, library, _Role.implementation))
          if (r.declaration.name == Declaration.bare(s.declaration.on))
            ('${s.name}(${r.name}())', s),
  ];

  _Value _expression(Program program, Library library, [Declaration? inside]) {
    final named = <_Value>[
      for (final role in [_Role.topLevel, _Role.use, _Role.constant])
        for (final s in _seen(program, library, role))
          if (!s.declaration.text.startsWith('void '))
            (
              s.declaration.shape == Shape.function ? '${s.name}()' : s.name,
              null,
            ),
    ];
    final made = <_Value>[
      for (final s in _seen(program, library, _Role.plain)) ...[
        ('${s.name}.new', null),
        ('${s.name}.n', null),
      ],
      if (inside != null)
        for (final name in _names) (name, null),
    ];
    final ofSeveral = <_Value>[];
    final shared = <_Value>[];
    final read = <_Value>[];
    for (final (text, type) in _objects(program, library)) {
      made.add((text, type.declaration));
      for (final (String value, :isShared) in _reads(
        program,
        library,
        text,
        type,
      )) {
        (_isOverSeveral(type.declaration)
                ? ofSeveral
                : isShared
                ? shared
                : read)
            .add((value, null));
      }
    }
    final kinds = <(List<_Value>, int)>[
      if (named.isNotEmpty) (named, 6),
      if (ofSeveral.isNotEmpty) (ofSeveral, 2),
      if (shared.isNotEmpty) (shared, 5),
      if (read.isNotEmpty) (read, 3),
      if (made.isNotEmpty) (made, 4),
    ];
    if (kinds.isEmpty) return ('1', null);
    final _Value value = _one(_weighted(kinds));
    if (!once(5)) return value;
    final String text = value.$1;
    return (_one(['[$text]', '($text, 1)', '($text, 1).\$1']), null);
  }

  String _constant(Program program, Library library) {
    final constants = <String>[
      '${_random.nextInt(9)}',
      _one(['true', 'false']),
      for (final s in _seen(program, library, _Role.constant)) ...[
        s.name,
        'identical(${s.name}, ${_one(['true', 'false', '1'])})',
      ],
      for (final s in _seen(program, library, _Role.extensionType))
        if (s.declaration.on == 'int') ...[
          '${s.name}.n()',
          '${s.name}.n()',
          '${s.name}(${_random.nextInt(9)})',
        ],
      for (final s in _seen(program, library, _Role.plain)) ...[
        '${s.name}()',
        '${s.name}.new',
      ],
    ];
    final String value = _one(constants);
    if (!once(3)) return value;
    return _one([
      '[$value]',
      '($value, x: 1)',
      '{$value: 1}',
      '<Object>{$value}',
    ]);
  }

  /// Something that uses what others declare.
  Declaration _use(Program program, Library library, String name) {
    final (String text, Declaration? type) = _expression(program, library);
    final List<(String, Seen)> objects = _objects(program, library);
    final targets = <String>[
      for (final s in _seen(program, library, _Role.topLevel)) s.name,
      for (final (object, type) in objects)
        for (final (read, isShared: _) in _reads(
          program,
          library,
          object,
          type,
        ))
          if (!read.contains('(', read.startsWith(object) ? object.length : 0))
            read,
    ];
    final List<Seen> types = [
      ..._seen(program, library, _Role.plain),
      ..._seen(program, library, _Role.interface),
      ..._seen(program, library, _Role.extensionType),
    ];
    Declaration made(Shape shape, String text) =>
        Declaration(shape, name, text: text);
    return _one([
      for (final _ in const [1, 2]) ...[
        made(Shape.variable, 'final $name = $text;'),
        made(Shape.variable, 'var $name = [$text];'),
        made(Shape.function, '$name() => $text;'),
      ],
      made(Shape.function, 'Object? $name() => $text;'),
      if (objects.isNotEmpty)
        for (final (object, type) in [_one(objects)])
          made(Shape.function, '${type.name} $name() => $object;'),
      if (targets.isNotEmpty) ...[
        made(
          Shape.function,
          'void $name() { ${_one(targets)} = ${_one(['1', '2', '1.5'])}; }',
        ),
        made(Shape.function, 'void $name() { ${_one(targets)} = 1; }'),
      ],
      if (types.isNotEmpty) ...[
        for (final Seen t in [_one(types)])
          for (final String member in [_one(_names)])
            made(
              Shape.function,
              '$name(Object? o) => switch (o) '
              '{ ${t.name}($member: int _) => 1, _ => 2 };',
            ),
        for (final Seen t in [_one(types)])
          for (final (read, isShared: _) in _some([
            for (final r in _reads(program, library, 'o', t))
              if (r.$1.startsWith('o.')) r,
          ], 1))
            made(Shape.function, '$name(${t.name} o) => [$read];'),
      ],
      if (type != null)
        made(Shape.function, '$name() => <Object?>[$text, $text];'),
    ]);
  }

  // Edits.

  @override
  ({String kind, String place, Program after})? edit(Program program) {
    final String kind = _weighted(_wanted);
    final List<Library> libraries = [
      for (final l in program.libraries.values)
        if (l.name != Program.entry) l,
    ]..shuffle(_random);
    // First those members whose name means something else when they change.
    for (final ofNamesakes in [if (!once(3)) true, false]) {
      for (final library in libraries) {
        final (String, Library)? change = _edit(
          program,
          library,
          kind,
          ofNamesakes: ofNamesakes,
        );
        if (change == null) continue;
        final (String place, Library after) = change;
        final Program changed = program.withLibrary(after);
        if ('${changed.files}' == '${program.files}') continue;
        return (
          kind: 'names, $kind',
          place: '${library.name} $place',
          after: changed,
        );
      }
    }
    return null;
  }

  /// Whether the superclasses, subclasses or extensions of [d] have a member
  /// called [name] too.
  static bool _hasNamesake(Program program, Declaration d, String name) {
    bool isAbove(Declaration? upper, Declaration lower) {
      final seen = <String>{};
      for (
        Declaration? at = lower;
        at != null && seen.add(at.name);
        at = program.declaration(Declaration.bare(at.superclass) ?? '')
      ) {
        if (at.name == upper?.name) return true;
      }
      return false;
    }

    Declaration? classOf(Declaration d) => d.shape == Shape.extension
        ? program.declaration(Declaration.bare(d.on)!)
        : d;
    final Declaration? own = classOf(d);
    if (own == null) return false;
    for (final Library library in program.libraries.values) {
      for (final Declaration other in library.declarations.values) {
        if (identical(other, d) || !other.members.containsKey(name)) continue;
        final _Role role = _Role.of(other.name);
        if (role != _Role.plain && role != _Role.extension) continue;
        final Declaration? its = classOf(other);
        if (its == null) continue;
        if (isAbove(its, own) || isAbove(own, its)) return true;
      }
    }
    return false;
  }

  (String, Library)? _edit(
    Program program,
    Library library,
    String kind, {
    required bool ofNamesakes,
  }) {
    if (ofNamesakes && kind != 'type' && kind != 'static or final') return null;
    final List<Declaration> all = [...library.declarations.values]
      ..shuffle(_random);
    (String, Library) put(Declaration d, [String member = '']) =>
        ('${d.name} $member', library.withDeclaration(d));
    switch (kind) {
      case 'small change':
        for (final d in all) {
          if (d.text.isNotEmpty) {
            final String text = _changed(d.text, isMember: false);
            if (text != d.text) return put(d.copy(text: text));
            continue;
          }
          for (final Member m in [...d.members.values]..shuffle(_random)) {
            final String text = _changed(
              m.text,
              isMember:
                  m.kind != MemberKind.constructor &&
                  m.kind != MemberKind.namedConstructor,
            );
            if (text == m.text) continue;
            return put(d.withMember(Member(m.kind, m.name, text)), m.name);
          }
        }
        return null;
      case 'static or final' || 'type':
        for (final d in all) {
          final _Role role = _Role.of(d.name);
          String changed(String text) => kind == 'type'
              ? _withOtherType(text)
              : _withOtherWord(text, isMember: d.text.isEmpty);
          if (role == _Role.topLevel && !ofNamesakes) {
            final String text = changed(d.text);
            if (text != d.text) return put(d.copy(text: text));
          }
          if (role != _Role.plain && role != _Role.extension) continue;
          for (final Member m in [...d.members.values]..shuffle(_random)) {
            if (!_names.contains(m.name)) continue;
            if (ofNamesakes && !_hasNamesake(program, d, m.name)) continue;
            final String text = changed(m.text);
            if (text == m.text) continue;
            return put(d.withMember(Member(m.kind, m.name, text)), m.name);
          }
        }
        return null;
      case 'interface':
        for (final d in all) {
          if (_Role.of(d.name) != _Role.interface) continue;
          final String name = _one(_names);
          return put(
            d.members.containsKey(name) && once(4)
                ? d.withoutMember(name)
                : d.withMember(_abstract(name)),
            name,
          );
        }
        return null;
      case 'other library':
        // Another library with the same name in it, and maybe its own; rather
        // with a class of that name.
        for (final isClass in const [true, false]) {
          for (final d in all) {
            for (final RegExpMatch use in _prefixed.allMatches(d.text)) {
              if ((_Role.of(use[2]!) == _Role.plain) != isClass) continue;
              final List<String> others = [
                for (final s in Generator.seen(program, library))
                  if (s.declaration.name == use[2] &&
                      s.prefix.isNotEmpty &&
                      s.prefix != use[1])
                    s.prefix,
              ];
              if (others.isEmpty) continue;
              return put(
                d.copy(text: d.text.replaceAll(use[1]!, _one(others))),
              );
            }
          }
        }
        return null;
      case 'other form':
        for (final d in all) {
          final _Role role = _Role.of(d.name);
          if (d.text.isNotEmpty) {
            return put(_declaration(program, library, d.name) ?? d);
          }
          if (role == _Role.implementation || role == _Role.immutable) continue;
          if (d.members.isEmpty) continue;
          final Member m = _one([...d.members.values]);
          final Member changed = switch (role) {
            _Role.interface => _abstract(m.name),
            _Role.extensionType when m.name == 'n' => _constantConstructor(d),
            _ when m.name.isEmpty || m.name == 'n' => _constructor(d, m.name),
            _ => _member(program, library, d, m.name),
          };
          return put(d.withMember(changed), m.name);
        }
        return null;
      case 'add declaration':
        final Program? after = _withNewDeclaration(program, library);
        return after == null ? null : ('', after.libraries[library.name]!);
      case 'remove declaration':
        if (all.isEmpty) return null;
        return (all.first.name, library.withoutDeclaration(all.first.name));
      case 'add member' || 'remove member':
        for (final d in all) {
          final _Role role = _Role.of(d.name);
          if (role != _Role.plain && role != _Role.extension) continue;
          final String name = _one(_names);
          if (kind == 'remove member') {
            if (!d.members.containsKey(name)) continue;
            return put(d.withoutMember(name), name);
          }
          if (d.members.containsKey(name)) continue;
          return put(d.withMember(_member(program, library, d, name)), name);
        }
        return null;
      case 'header':
        for (final d in all) {
          if (d.interface case final String list) {
            final List<String> types = list.split(', ');
            return put(
              d.copy(
                interface: () => types.length > 1 && !once(3)
                    ? (types..shuffle(_random)).join(', ')
                    : types.length > 1
                    ? types.first
                    : _list(_seen(program, library, _Role.interface)),
              ),
            );
          }
          if (_Role.of(d.name) != _Role.plain || d.text.isNotEmpty) continue;
          final List<Seen> above = [
            for (final s in _seen(program, library, _Role.plain))
              if (s.declaration.name != d.name) s,
          ];
          return put(
            d.copy(
              superclass: () => above.isEmpty || once(3)
                  ? (_tracks ? 'Widget' : null)
                  : _one(above).name,
            ),
          );
        }
        return null;
      case 'annotation':
        for (final d in all) {
          final String? annotation = _annotation(program, library, d.name);
          if (annotation == null) continue;
          return put(
            d.copy(annotation: d.annotation.isEmpty ? annotation : ''),
          );
        }
        return null;
      case 'library name':
        return (
          '',
          library.copy(
            libraryName: library.libraryName.isEmpty ? _libraryName : '',
          ),
        );
      case 'directive':
        final List<String> targets = [
          for (final target in library.imports.keys)
            if (!target.startsWith('package:')) target,
        ];
        if (targets.isEmpty) return null;
        final String target = _one(targets);
        // The prefix stays: without it nothing would compile.
        final Directive old = library.imports[target]!;
        return (
          'of $target',
          library.copy(
            imports: {
              ...library.imports,
              target: Directive(
                target,
                prefix: old.prefix,
                hidden: old.hidden.isEmpty ? {_one(_names)} : const {},
              ),
            },
          ),
        );
    }
    throw StateError('no such edit: $kind');
  }

  static final _type = RegExp(
    r'\b(int|num|Object) (?=get |x\b|y\b|m\b|v\b|z\b)',
  );
  static final _final = RegExp(r'\bfinal ');
  static final _number = RegExp(r'\b\d\b');
  static final _prefix = RegExp(r'\bp_l\d\.');
  static final _prefixed = RegExp(r'\b(p_l\d\.)(\w+)');

  /// A member or variable that is static, or final, if it was not, or was.
  String _withOtherWord(String text, {required bool isMember}) {
    final start = text.startsWith('static ') ? 'static ' : '';
    final String rest = text.substring(start.length);
    final bool isField = RegExp(r'^[\w ]+ = ').hasMatch(text);
    if (isMember && (!isField || once(2))) return _flipped(text);
    if (!isField) return text;
    if (rest.startsWith('final ')) {
      final String bare = rest.substring(6);
      return '$start${_type.hasMatch(bare) ? '' : 'var '}$bare';
    }
    return rest.startsWith('late ')
        ? text
        : '${start}final ${rest.replaceFirst('var ', '')}';
  }

  /// A member or variable with a type less, or with one.
  String _withOtherType(String text) {
    final RegExpMatch? type = _type.firstMatch(text);
    if (type == null) {
      return text
          .replaceFirst(RegExp('(?<=^|static )(?=get )'), 'int ')
          .replaceFirst(RegExp('(?<=^|static )var '), 'int ')
          .replaceFirst(RegExp(r'(?<=final )(?=\w =)'), 'int ');
    }
    if (type.start > 0 && text[type.start - 1] == '(') return text;
    final bool needsWord =
        !text.contains('final ') &&
        !text.contains('get ') &&
        !text.contains('(');
    return text.replaceRange(
      type.start,
      type.end,
      once(3)
          ? '${_one(['int', 'num', 'Object'])} '
          : needsWord
          ? 'var '
          : '',
    );
  }

  /// [text] with one small thing in another way, which leaves the rest right.
  String _changed(String text, {required bool isMember}) {
    final String type = _one(_types);
    final List<String> ways = [
      if (isMember) ...[_flipped(text), _flipped(text)],
      if (text.contains(_type))
        for (final _ in const [1, 2, 3])
          text.replaceFirst(
            _type,
            type.isEmpty && !text.contains('get ') && !text.contains('(')
                ? 'var '
                : type.isEmpty
                ? ''
                : '$type ',
          ),
      if (text.startsWith('get ') || text.startsWith('m()')) 'int $text',
      if (text.contains(_final))
        text
            .replaceFirst(_final, '')
            .replaceFirst(RegExp(r'^(static )?(?=\S+ =)'), 'var '),
      if (text.startsWith('var ')) text.replaceFirst('var ', 'final '),
      if (RegExp('^(int|num|Object) . =').hasMatch(text)) 'final $text',
      if (text.contains('(this.')) text.replaceFirst('(this.', '(int '),
      if (text.contains('(int ') && !isMember)
        text.replaceFirst('(int ', '(this.'),
      if (text.contains(_number))
        for (final _ in const [1, 2])
          text.replaceFirst(_number, '${_random.nextInt(9)}'),
      if (text.contains(_prefix))
        for (final _ in const [1, 2, 3])
          text.replaceAll(_prefix, 'p_l${_random.nextInt(5)}.'),
      if (text.contains(' = true') || text.contains(' = false'))
        text.contains(' = true')
            ? text.replaceFirst(' = true', ' = false')
            : text.replaceFirst(' = false', ' = true'),
    ];
    return ways.isEmpty ? text : _one(ways);
  }
}
