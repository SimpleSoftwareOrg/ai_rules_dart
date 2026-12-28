// Generated modules that read a flavour, and a random series of edits to them,
// for the test that a flavour's fix-up never copies a module it changes (see
// `module_compiler_test.dart`).

import 'dart:math' show Random;

/// Modules `m0`, `m1`, ..., each of which may use every one before it.
///
/// A library declares constants, classes, mixins, enums, extension types,
/// extensions and functions. Any value in one may be a number, a read of the
/// environment or a constant of another library, so what a flavour changes
/// reaches others through defaults, `const` constructors, dot shorthands and
/// inherited members. A name is imported from its library or from one that
/// exports it. Some libraries only export others, whole, with `show` or with
/// `hide`, themselves exported again; two of what one exports may have the same
/// name, or the name of a declaration of its own. Some libraries import
/// `dart:js_interop` and are left out.
///
/// No class `implements` another here: where a flavour changes the default
/// value of a parameter in a signature that such a class only takes over, what
/// the front end writes depends on what else it has read (see
/// https://github.com/SimpleSoftwareOrg/ai_rules_dart/issues/1789).
class FlavourSeries {
  FlavourSeries(int seed) : _random = Random(seed) {
    for (var i = 0; i < 4; i++) {
      final module = _Module('m$i');
      _modules.add(module);
      // Before the others, which then find a name through it.
      if (i > 0 && _random.nextInt(3) > 0) _addBarrel(module);
      for (var k = 0; k < 2 + _random.nextInt(2); k++) {
        _addLibrary(module);
      }
      if (i == 0) {
        _read.declarations.last.values[0] = _environment();
      }
      if (_random.nextInt(4) > 0) _addLibrary(module, web: true);
      module.digests = _random.nextInt(3) == 0;
    }
  }

  final Random _random;
  final List<_Module> _modules = [];
  int _names = 0;

  /// The names of the modules, each after the ones it may use.
  List<String> get names => [for (final module in _modules) module.name];

  /// The modules that write library digests.
  Set<String> get digests => {
    for (final module in _modules)
      if (module.digests) module.name,
  };

  /// How many exports, names and calls of each kind the modules have now.
  Map<String, int> get shapes {
    final counts = <String, int>{};
    void count(String shape, bool found) =>
        counts[shape] = (counts[shape] ?? 0) + (found ? 1 : 0);
    for (final _Library library in _modules.expand((m) => m.libraries)) {
      count(
        'only exports',
        library.declarations.isEmpty && library.exports.isNotEmpty,
      );
      final Set<_Library> imported = {
        for (final _Declaration declaration in library.declarations)
          for (final _Declaration used in declaration.uses)
            _importedFrom(library, used),
      };
      final names = <String>{for (final d in library.declarations) d.name};
      for (final MapEntry(key: exported, value: combinator)
          in library.exports.entries) {
        count('show', combinator.show != null);
        count('hide', combinator.hide.isNotEmpty);
        count('chain', exported.exports.isNotEmpty);
        count('imported too', imported.contains(exported));
        final Iterable<String> given = _visible(exported).keys;
        count('own name', given.any(names.contains));
        count('one name twice', _clashes(library, exported).isNotEmpty);
      }
      for (final _Declaration declaration in library.declarations) {
        count('extension applied', declaration.kind == _Kind.applied);
        for (final _Declaration used in declaration.uses) {
          final _Library from = _importedFrom(library, used);
          count('through an export', from != _home(used) && from != library);
        }
      }
    }
    return counts;
  }

  /// The files of [module], by their name below its `lib`.
  Map<String, String> files(String module) => {
    for (final _Library library in _module(module).libraries)
      '${library.name}.dart': _text(library),
  };

  _Module _module(String name) => _modules.firstWhere((m) => m.name == name);

  /// Makes an edit, most of them to the lowest modules, and returns its name.
  String step() {
    final _Module module =
        _modules[_random.nextInt(5) < 3
            ? _random.nextInt(2)
            : _random.nextInt(4)];
    final _Library library =
        module.libraries[_random.nextInt(module.libraries.length)];
    final _Declaration? declaration = library.declarations.isEmpty
        ? null
        : library.declarations[_random.nextInt(library.declarations.length)];
    final at = '${module.name}/${library.name}';
    switch (_random.nextInt(8)) {
      case 0 || 1 when declaration != null:
        final int value = _random.nextInt(declaration.values.length);
        declaration.values[value] = _value(library, before: declaration);
        return 'value $value of ${declaration.name} in $at';
      case 2 when declaration != null:
        declaration.member = declaration.member == null
            ? _value(library, before: declaration)
            : null;
        return 'member of ${declaration.name} in $at';
      case 3 when declaration != null && !_isUsed(declaration):
        library.declarations.remove(declaration);
        return 'removed ${declaration.name} in $at';
      case 4:
        return 'new ${_addLibrary(module).name} in ${module.name}';
      case 5:
        final List<_Library> others = _below(library);
        if (others.isEmpty || library.web) continue again;
        _export(library, others[_random.nextInt(others.length)]);
        return 'export in $at';
      case 6 when library.exports.isNotEmpty:
        final _Library exported = library.exports.keys.elementAt(
          _random.nextInt(library.exports.length),
        );
        _export(library, exported);
        return 'export of ${exported.name} in $at';
      case 7 when !library.web:
        return 'twin ${_addTwin(library)} in $at';
      again:
      default:
        _declare(library);
        return 'new ${library.declarations.last.name} in $at';
    }
  }

  _Library _addLibrary(_Module module, {bool web = false}) {
    final library = _Library(module, 'l${_names++}', web: web);
    module.libraries.add(library);
    for (var i = 0; i <= _random.nextInt(4); i++) {
      _declare(library);
    }
    return library;
  }

  /// Adds a library that only exports others to [module].
  void _addBarrel(_Module module) {
    final library = _Library(module, 'l${_names++}', web: false);
    module.libraries.add(library);
    final List<_Library> others = _below(library);
    if (_random.nextBool()) library.exports[_read] = const _Combinator();
    for (var i = 0; i <= _random.nextInt(2); i++) {
      _export(library, others[_random.nextInt(others.length)]);
    }
  }

  /// Exports [exported] from [library], whole or a part of its names.
  void _export(_Library library, _Library exported) {
    final List<String> names = _visible(exported).keys.toList();
    final Set<String> some = {
      for (final name in names)
        if (_random.nextBool()) name,
    };
    library.exports[exported] = switch (_random.nextInt(6)) {
      0 when some.isNotEmpty => _Combinator(show: some),
      1 => _Combinator(hide: some),
      _ => const _Combinator(),
    };
  }

  /// Declares a constant in [library] with the name of another library's
  /// declaration, exports both from libraries that may, and returns the name,
  /// null when [library] uses each.
  String? _addTwin(_Library library) {
    final Set<String> taken = {
      for (final _Declaration declaration in library.declarations) ...[
        declaration.name,
        for (final _Declaration used in declaration.uses) used.name,
      ],
    };
    final List<_Declaration> others = [
      for (final _Library other in _below(library))
        for (final _Declaration declaration in other.declarations)
          if (!taken.contains(declaration.name)) declaration,
    ];
    if (others.isEmpty) return null;
    final _Declaration other = others[_random.nextInt(others.length)];
    final _Value value = _value(library);
    if (value.of?.name == other.name) return null;
    final _Library home = _home(other);
    library.declarations.add(
      _Declaration(_Kind.constant, other.name, null, [value]),
    );
    for (final _Library above in _modules.expand((m) => m.libraries).toList()) {
      if (above.web || !_isBelow(library, above) && above != library) continue;
      if (_random.nextInt(3) > 0) continue;
      above.exports[home] = const _Combinator();
      if (above != library) above.exports[library] = const _Combinator();
    }
    return other.name;
  }

  /// What a library that imports [library] gets, by its name: a declaration of
  /// its own, or else of the first it exports that has the name.
  Map<String, _Declaration> _visible(_Library library) {
    final out = <String, _Declaration>{
      for (final _Declaration declaration in library.declarations)
        declaration.name: declaration,
    };
    for (final MapEntry(key: exported, value: combinator)
        in library.exports.entries) {
      _visible(exported).forEach((name, declaration) {
        if (combinator.admits(name)) out.putIfAbsent(name, () => declaration);
      });
    }
    return out;
  }

  /// The names [exported] has for something else than [library] exports by
  /// them, through an export before it.
  Set<String> _clashes(_Library library, _Library exported) {
    final Map<String, _Declaration> visible = _visible(library);
    final Set<String> own = {for (final d in library.declarations) d.name};
    return {
      for (final MapEntry(key: name, value: declaration) in _visible(
        exported,
      ).entries)
        if (!own.contains(name) &&
            library.exports[exported]!.admits(name) &&
            visible[name] != declaration)
          name,
    };
  }

  /// The library [library] imports for [used]: its own, or for every other name
  /// one that exports it.
  _Library _importedFrom(_Library library, _Declaration used) {
    final _Library home = _home(used);
    if (home == library || int.parse(used.name.substring(1)).isEven) {
      return home;
    }
    return _below(library).lastWhere(
      (other) => _visible(other)[used.name] == used,
      orElse: () => home,
    );
  }

  /// Whether [library] can name [declaration]: nothing it declares or uses, and
  /// nothing the declaration that is being made [uses], has the same name.
  static bool _canName(
    _Library library,
    _Declaration declaration, [
    Set<_Declaration> uses = const {},
  ]) => declaration.uses
      .followedBy([declaration])
      .every(
        (used) => library.declarations
            .expand((other) => [other, ...other.uses])
            .followedBy(uses)
            .every((other) => other == used || other.name != used.name),
      );

  /// The libraries [library] may use: those before it, and one that is left
  /// out only when it is left out itself.
  List<_Library> _below(_Library library) => [
    for (final _Module module in _modules)
      for (final _Library other in module.libraries)
        if (_isBelow(other, library) && (library.web || !other.web)) other,
  ];

  static bool _isBelow(_Library a, _Library b) {
    final int modules = a.module.name.compareTo(b.module.name);
    return modules < 0 ||
        modules == 0 &&
            a.module.libraries.indexOf(a) < b.module.libraries.indexOf(b);
  }

  bool _isUsed(_Declaration declaration) => _modules.any(
    (module) => module.libraries.any(
      (library) =>
          library.declarations.any((other) => other.uses.contains(declaration)),
    ),
  );

  void _declare(_Library library) {
    final _Kind kind = _Kind.values[_random.nextInt(_Kind.values.length)];
    final List<_Declaration> types = [
      for (final _Library other in [..._below(library), library])
        for (final _Declaration declaration in other.declarations)
          if (kind.on.contains(declaration.kind) &&
              _canName(library, declaration))
            declaration,
    ];
    final _Declaration? on = types.isEmpty
        ? null
        : types[_random.nextInt(types.length)];
    if (on == null && kind.on.isNotEmpty) {
      return library.declarations.add(
        _Declaration(_Kind.constant, 'c${_names++}', null, [_value(library)]),
      );
    }
    final declaration = _Declaration(kind, '${kind.prefix}${_names++}', on, []);
    for (var i = 0; i < 3; i++) {
      declaration.values.add(_value(library, uses: declaration.uses));
    }
    library.declarations.add(declaration);
  }

  _Value _environment() =>
      _Value("const int.fromEnvironment('${'AB'[_random.nextInt(2)]}')");

  /// The library that reads the environment most, which exporters prefer.
  _Library get _read => _modules.first.libraries.first;

  /// A value for a declaration of [library], from what is [before] it, beside
  /// what it [uses] already.
  _Value _value(
    _Library library, {
    _Declaration? before,
    Set<_Declaration> uses = const {},
  }) {
    // Rare, as most of a program reads no environment.
    if (_random.nextInt(40) == 0) return _environment();
    if (_random.nextBool()) return _Value('${_random.nextInt(100)}');
    final List<_Declaration> all =
        [
          for (final _Library other in _below(library)) ...other.declarations,
          ...library.declarations.takeWhile((other) => other != before),
        ].where((declaration) {
          return declaration.kind.value != null &&
              _canName(library, declaration, uses);
        }).toList();
    if (all.isEmpty) return _Value('${_random.nextInt(100)}');
    final _Declaration declaration = all[_random.nextInt(all.length)];
    return _Value(
      declaration.kind.value!.replaceAll('#', declaration.name),
      declaration,
    );
  }

  String _text(_Library library) {
    final needed = <String, _Declaration>{
      for (final _Declaration declaration in library.declarations)
        for (final _Declaration used in declaration.uses) used.name: used,
    };
    final imports = <String>{};
    for (final _Declaration used in needed.values) {
      final _Library from = _importedFrom(library, used);
      if (from == library) continue;
      final others = <String>[
        for (final MapEntry(key: name, value: declaration) in _visible(
          from,
        ).entries)
          if ((needed[name] ?? declaration) != declaration) name,
      ];
      imports.add("'${from.uri}'${_combinator('hide', others)}");
    }
    return [
      if (library.web) "import 'dart:js_interop';",
      for (final String import in imports.toList()..sort()) 'import $import;',
      for (final MapEntry(key: exported, value: combinator)
          in library.exports.entries)
        _exportLine(library, exported, combinator),
      if (library.web) 'JSObject? get js${library.name} => null;',
      for (final _Declaration declaration in library.declarations)
        declaration.text,
      '',
    ].join('\n');
  }

  String _exportLine(
    _Library library,
    _Library exported,
    _Combinator combinator,
  ) {
    final Set<String> hidden = combinator.hide.union(
      _clashes(library, exported),
    );
    return "export '${exported.uri}'${_combinator('show', combinator.show)}"
        '${_combinator('hide', hidden)};';
  }

  static String _combinator(String keyword, Iterable<String>? names) =>
      names == null || names.isEmpty ? '' : ' $keyword ${names.join(', ')}';

  _Library _home(_Declaration declaration) => _modules
      .expand((module) => module.libraries)
      .firstWhere((library) => library.declarations.contains(declaration));
}

class _Module {
  _Module(this.name);

  final String name;
  final List<_Library> libraries = [];
  bool digests = false;
}

class _Library {
  _Library(this.module, this.name, {required this.web});

  final _Module module;
  final String name;
  final bool web;
  final List<_Declaration> declarations = [];
  final Map<_Library, _Combinator> exports = {};

  String get uri => 'package:${module.name}/$name.dart';
}

/// The names an export gives, all when neither is set.
class _Combinator {
  const _Combinator({this.show, this.hide = const {}});

  final Set<String>? show;
  final Set<String> hide;

  bool admits(String name) =>
      (show?.contains(name) ?? true) && !hide.contains(name);
}

/// What a declaration is: `#` stands for its name, `@` for the name of the
/// declaration it is [on], `%` for what that one is on, `0`, `1` and `2` in
/// braces for its values, and `{+}` for its extra member.
enum _Kind {
  constant('c', 'const # = {0};', value: '#'),
  type(
    'K',
    'class # { const #([this.v = {0}]); final int v; '
        'static const int s = {1}; static const # cur = #({2}); '
        'int m([int x = {1}]) => x; {+} }',
    value: '#.s',
  ),
  subtype(
    'K',
    'class # extends @ { const #([super.v]); static const int s = {0}; '
        'static const # cur = #({1}); final int extra = {2}; {+} }',
    value: '#.s',
    on: {type},
  ),
  alias('A', 'typedef # = @;', value: '#.s', on: {type}),
  mixin(
    'M',
    'mixin # { int mm() => {0}; static const int s = {1}; {+} }',
    value: '#.s',
  ),
  mixed(
    'X',
    'class # with @ { static const int s = {0}; {+} }',
    value: '#.s',
    on: {mixin},
  ),
  enumeration(
    'E',
    'enum # { a({0}), b({1}); const #(this.v); final int v; '
        'static const int s = {2}; static const # cur = {0} > 3 ? a : b; {+} }',
    value: '#.s',
  ),
  wrapper(
    'T',
    'extension type const #(int v) { static const int s = {0}; '
        'static const # cur = #({1}); int t() => {2}; {+} }',
    value: '#.s',
  ),
  extension(
    'X',
    'extension # on @ { int e#([int x = {0}]) => x; {+} }',
    on: {type, enumeration, wrapper},
  ),
  // Calls a member of the extension without naming the extension.
  applied('n', 'Object? #() => [%.cur.e@(), {0}];', on: {extension}),
  getter(
    'g',
    '@ #() => .cur;\nObject? of#() => #();',
    on: {type, enumeration, wrapper},
  ),
  parameter(
    'f',
    'int #(@ x, [int y = {0}]) => y;\nint of#() => #(.cur);',
    on: {type, enumeration, wrapper},
  ),
  // Names the function only, and folds what its parameter's type declares.
  shorthand('d', 'int #() => @(.cur, {0});', on: {parameter}),
  folded(
    'v',
    'const # = @();\nfinal later# = [@.cur, const @({0})];',
    on: {type},
  ),
  body('b', 'Object? #([int x = {0}]) => [{1}, () => {2}];');

  const _Kind(this.prefix, this.text, {this.value, this.on = const {}});

  final String prefix;
  final String text;

  /// How others read a constant of it, null for what has none.
  final String? value;

  /// What it needs a declaration of.
  final Set<_Kind> on;
}

class _Value {
  _Value(this.text, [this.of]);

  final String text;
  final _Declaration? of;
}

class _Declaration {
  _Declaration(this.kind, this.name, this.on, this.values);

  final _Kind kind;
  final String name;
  final _Declaration? on;
  final List<_Value> values;
  _Value? member;

  Set<_Declaration> get uses => {
    ?on,
    if (kind == _Kind.applied) ?on?.on,
    ?member?.of,
    for (var i = 0; i < values.length; i++)
      if (kind.text.contains('{$i}')) ?values[i].of,
  };

  String get text {
    String text = kind.text.replaceAll('#', name);
    if (on case final _Declaration on) {
      text = text.replaceAll('@', on.name);
      if (on.on case final _Declaration type) {
        text = text.replaceAll('%', type.name);
      }
    }
    for (var i = 0; i < values.length; i++) {
      text = text.replaceAll('{$i}', values[i].text);
    }
    return text.replaceAll(
      '{+}',
      member == null ? '' : 'int n$name([int x = ${member!.text}]) => x;',
    );
  }
}
