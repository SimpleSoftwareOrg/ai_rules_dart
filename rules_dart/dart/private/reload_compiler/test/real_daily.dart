/// The plain edits of a day's work, at places of an app that a parser found.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:math' show Random;

import 'package:_fe_analyzer_shared/src/scanner/token.dart';

import 'real_source.dart';

/// An edit, with the files that change at each save of it.
typedef DailyEdit = ({String kind, List<Map<String, String>> saves});

class DailyEdits {
  DailyEdits(int seed, this._paths) : _random = Random(seed);

  final Random _random;
  final List<String> _paths;
  final Map<String, (String, ParsedFile)> _parsed = {};
  late Map<String, String> _files;
  var _names = 0;
  var _turn = 0;

  static final Map<String, DailyEdit? Function(DailyEdits)> kinds = {
    'a changed body': (s) => s._body(),
    'a text': (s) => s._text(),
    'a colour': (s) => s._colour(),
    'another widget in build()': (s) => s._widget(),
    'a new field and its use': (s) => s._field(),
    'a new parameter and its callers': (s) => s._parameter(),
    'a new method and its use': (s) => s._method(),
    'a changed constant': (s) => s._constant(),
  };

  static final _generated = RegExp(r'\.(g|freezed|gr|gen)\.dart$');

  T _one<T>(List<T> from) => from[_random.nextInt(from.length)];
  String _fresh() => 'zq${_names++}';

  ParsedFile _parse(String path) {
    final String text = _files[path]!;
    final (String, ParsedFile)? old = _parsed[path];
    if (old != null && identical(old.$1, text)) return old.$2;
    final file = ParsedFile(text);
    _parsed[path] = (text, file);
    return file;
  }

  /// The next edit of [files]: each kind in its turn.
  DailyEdit? next(Map<String, String> files) {
    _files = files;
    final List<String> names = [...kinds.keys];
    final String kind = names[_turn++ % names.length];
    for (var i = 0; i < 3000; i++) {
      if (kinds[kind]!(this) case final DailyEdit edit) return edit;
    }
    return null;
  }

  (String, Place)? _place(Set<Kind> kinds) {
    final String path = _one(_paths);
    if (_generated.hasMatch(path)) return null;
    final List<Place> all = [
      for (final Place p in _parse(path).places)
        if (kinds.contains(p.kind)) p,
    ];
    return all.isEmpty ? null : (path, _one(all));
  }

  static const Set<Kind> _methods = {
    Kind.method,
    Kind.function,
    Kind.staticMethod,
  };

  /// A function with a body in braces.
  (String, Place)? _function([bool Function(Place)? test]) {
    final (String, Place)? found = _place(_methods);
    if (found == null) return null;
    final Place p = found.$2;
    if (p.body == p.last || p.body.lexeme != '{') return null;
    return test == null || test(p) ? found : null;
  }

  Map<String, String> _with(String path, List<(int, int, String)> changes) {
    String text = _files[path]!;
    for (final (int from, int to, String by)
        in changes..sort((a, b) => b.$1.compareTo(a.$1))) {
      text = text.replaceRange(from, to, by);
    }
    return {path: text};
  }

  DailyEdit? _body() {
    final (String, Place)? found = _function();
    if (found == null) return null;
    final (String path, Place p) = found;
    return (
      kind: 'a changed body',
      saves: [
        _with(path, [
          (p.body.end, p.body.end, "\n    assert('${_fresh()}'.isNotEmpty);"),
        ]),
      ],
    );
  }

  DailyEdit? _literal(String kind, String? Function(Token) change) {
    final (String, Place)? found = _function();
    if (found == null) return null;
    final (String path, Place p) = found;
    final changes = <(int, int, String)>[];
    for (Token t = p.body; t != p.last; t = t.next!) {
      if (change(t) case final String by) {
        changes.add((t.charOffset, t.charEnd, by));
      }
    }
    if (changes.isEmpty) return null;
    return (
      kind: kind,
      saves: [
        _with(path, [_one(changes)]),
      ],
    );
  }

  DailyEdit? _text() => _literal('a text', (t) {
    final String s = t.lexeme;
    return RegExp(r"^'[A-Za-z ]{3,}'$").hasMatch(s)
        ? "${s.substring(0, s.length - 1)} ${_fresh()}'"
        : null;
  });

  DailyEdit? _colour() => _literal('a colour', (t) {
    if (t.previous?.lexeme == '.' && t.previous?.previous?.lexeme == 'Colors') {
      return t.lexeme == 'red' ? 'green' : 'red';
    }
    if (t.lexeme.startsWith('0x') && t.lexeme.length == 10) {
      final int value = int.parse(t.lexeme.substring(2), radix: 16) ^ 0x010203;
      return '0x${value.toRadixString(16).padLeft(8, '0')}';
    }
    return null;
  });

  DailyEdit? _widget() {
    final (String, Place)? found = _function((p) => p.name == 'build');
    if (found == null) return null;
    final (String path, Place p) = found;
    if (!p.parameterList.any((one) => one.name?.lexeme == 'context')) {
      return null;
    }
    for (Token t = p.body.next!; t != p.last; t = (t.endGroup ?? t).next!) {
      if (t.lexeme != 'return') continue;
      Token end = t.next!;
      while (end.lexeme != ';') {
        end = (end.endGroup ?? end).next!;
      }
      return (
        kind: 'another widget in build()',
        saves: [
          _with(path, [
            (t.end, t.end, ' Center(child:'),
            (end.charOffset, end.charOffset, ')'),
          ]),
        ],
      );
    }
    return null;
  }

  DailyEdit? _field() {
    final (String, Place)? found = _function(
      (p) => p.kind == Kind.method && p.parameters != null,
    );
    if (found == null) return null;
    final (String path, Place p) = found;
    final Place type = _parse(path).places
        .firstWhere((one) => one.name == p.inside && one.inside.isEmpty);
    final String text = _files[path]!;
    if (type.kind != Kind.classType ||
        text.contains('const ${type.name}(') ||
        text.contains('const ${type.name}._(')) {
      return null;
    }
    final String name = _fresh();
    final int head = type.body.end;
    return (
      kind: 'a new field and its use',
      saves: [
        _with(path, [
          (head, head, '\n  int _$name = 1;'),
          (p.body.end, p.body.end, '\n    _$name++;'),
        ]),
      ],
    );
  }

  DailyEdit? _method() {
    final (String, Place)? found = _function((p) => p.kind == Kind.method);
    if (found == null) return null;
    final (String path, Place p) = found;
    final String name = _random.nextBool() ? _fresh() : '_${_fresh()}';
    return (
      kind: 'a new method and its use',
      saves: [
        _with(path, [
          (p.body.end, p.body.end, '\n    $name();'),
          (p.last.end, p.last.end, '\n\n  void $name() {}'),
        ]),
      ],
    );
  }

  DailyEdit? _constant() {
    final (String, Place)? found = _place(const {
      Kind.constant,
      Kind.staticConstant,
      Kind.variable,
      Kind.staticField,
    });
    if (found == null) return null;
    final (String path, Place p) = found;
    final changes = <(int, int, String)>[];
    for (Token t = p.rest; ; t = t.next!) {
      if (t.type == TokenType.INT || t.type == TokenType.DOUBLE) {
        final by = t.type == TokenType.INT ? '1${t.lexeme}' : '1.25';
        changes.add((t.charOffset, t.charEnd, by));
      }
      if (t == p.last || t.isEof) break;
    }
    if (changes.isEmpty) return null;
    return (
      kind: 'a changed constant',
      saves: [
        _with(path, [_one(changes)]),
      ],
    );
  }

  /// A named parameter more, and then each file that calls the function gives
  /// it. The name has to be declared once in the app.
  DailyEdit? _parameter() {
    final (String, Place)? found = _place(const {
      Kind.method,
      Kind.function,
      Kind.staticMethod,
      Kind.constConstructor,
      Kind.constructor,
    });
    if (found == null) return null;
    final (String path, Place p) = found;
    final bool isConstructor =
        p.kind == Kind.constConstructor || p.kind == Kind.constructor;
    final String name = isConstructor ? p.inside : p.name;
    if (isConstructor && p.name.isNotEmpty && p.name != p.inside ||
        name.startsWith('_') ||
        name == 'build') {
      return null;
    }
    final List<Parameter> all = p.parameterList;
    if (all.any((one) => one.bracket == '[')) return null;
    final String added = _fresh();
    final Token open = p.parameters!;
    final what = '${isConstructor ? 'this.' : 'int '}$added = 0';
    final int named = all.indexWhere((one) => one.bracket == '{');
    final saves = <Map<String, String>>[
      _with(path, [
        if (named >= 0)
          (all[named].first.charOffset, all[named].first.charOffset, '$what, ')
        else if (all.isEmpty)
          (open.end, open.end, '{$what}')
        else
          (all.last.last.end, all.last.last.end, ', {$what}'),
        if (isConstructor) (p.last.end, p.last.end, '\n  final int $added;'),
      ]),
    ];
    final call = RegExp('(?<![\\w\$])${RegExp.escape(name)}\\(');
    var declared = 0;
    for (final String other in _paths) {
      if (!_files[other]!.contains(name)) continue;
      for (final Place one in _parse(other).places) {
        if (one.name == name && one.inside != name && !one.kind.isDirective) {
          declared++;
        }
      }
      if (other == path || !call.hasMatch(_files[other]!)) continue;
      if (saves.length < 4) {
        saves.add({
          other: _files[other]!.replaceAllMapped(
            call,
            (m) => '${m[0]}$added: 1, ',
          ),
        });
      }
    }
    if (declared != 1 || saves.length == 1) return null;
    return (kind: 'a new parameter and its callers', saves: saves);
  }
}
