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
/// exports it. Some libraries import `dart:js_interop` and are left out.
class FlavourSeries {
  FlavourSeries(int seed) : _random = Random(seed) {
    for (var i = 0; i < 4; i++) {
      final module = _Module('m$i');
      _modules.add(module);
      for (var k = 0; k < 2 + _random.nextInt(2); k++) {
        _addLibrary(module);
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
        library.exports.add(others[_random.nextInt(others.length)]);
        return 'export in $at';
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
          if (kind.on.contains(declaration.kind)) declaration,
    ];
    final _Declaration? on = types.isEmpty
        ? null
        : types[_random.nextInt(types.length)];
    if (on == null && kind.on.isNotEmpty) {
      return library.declarations.add(
        _Declaration(_Kind.constant, 'c${_names++}', null, [_value(library)]),
      );
    }
    library.declarations.add(
      _Declaration(kind, '${kind.prefix}${_names++}', on, [
        for (var i = 0; i < 3; i++) _value(library),
      ]),
    );
  }

  /// A value for a declaration of [library], from what is [before] it.
  _Value _value(_Library library, {_Declaration? before}) {
    // Rare, as most of a program reads no environment.
    if (_random.nextInt(40) == 0) {
      return _Value("const int.fromEnvironment('${'AB'[_random.nextInt(2)]}')");
    }
    if (_random.nextBool()) return _Value('${_random.nextInt(100)}');
    final List<_Declaration> all = [
      for (final _Library other in _below(library)) ...other.declarations,
      ...library.declarations.takeWhile((other) => other != before),
    ].where((declaration) => declaration.kind.value != null).toList();
    if (all.isEmpty) return _Value('${_random.nextInt(100)}');
    final _Declaration declaration = all[_random.nextInt(all.length)];
    return _Value(
      declaration.kind.value!.replaceAll('#', declaration.name),
      declaration,
    );
  }

  String _text(_Library library) {
    final imports = <String>{};
    for (final _Declaration declaration in library.declarations) {
      for (final _Declaration used in declaration.uses) {
        final _Library home = _home(used);
        if (home == library) continue;
        // Through a library that exports it, for every other name.
        final _Library from = int.parse(used.name.substring(1)).isEven
            ? home
            : _below(library).lastWhere(
                (other) => other.exports.contains(home),
                orElse: () => home,
              );
        imports.add(from.uri);
      }
    }
    return [
      if (library.web) "import 'dart:js_interop';",
      for (final String uri in imports.toList()..sort()) "import '$uri';",
      for (final _Library exported in library.exports)
        "export '${exported.uri}';",
      if (library.web) 'JSObject? get js${library.name} => null;',
      for (final _Declaration declaration in library.declarations)
        declaration.text,
      '',
    ].join('\n');
  }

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
  final Set<_Library> exports = {};

  String get uri => 'package:${module.name}/$name.dart';
}

/// What a declaration is: `#` stands for its name, `@` for the name of the
/// declaration it is [on], `0`, `1` and `2` in braces for its values, and
/// `{+}` for its extra member.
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
    ?member?.of,
    for (var i = 0; i < values.length; i++)
      if (kind.text.contains('{$i}')) ?values[i].of,
  };

  String get text {
    String text = kind.text.replaceAll('#', name);
    if (on case final _Declaration on) text = text.replaceAll('@', on.name);
    for (var i = 0; i < values.length; i++) {
      text = text.replaceAll('{$i}', values[i].text);
    }
    return text.replaceAll(
      '{+}',
      member == null ? '' : 'int n$name([int x = ${member!.text}]) => x;',
    );
  }
}
