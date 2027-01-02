/// An app that uses the declarations of real packages, made from a seed.
///
/// It is one library after the other, each with one line for each use. Many
/// lines do not compile, because the class is generic or the name is not
/// exported: the caller takes those out.
library;

import 'dart:math' show Random;

import 'real_source.dart';

/// The files of the app, by path, over the libraries at [publicPaths].
Map<String, String> appOf(
  ProgramIndex index, {
  required int seed,
  required List<String> publicPaths,
  required Set<String> reached,
  int libraries = 8,
  int uses = 40,
}) {
  final random = Random(seed);
  T one<T>(List<T> from) => from[random.nextInt(from.length)];
  final Map<String, List<String>> packages = {};
  for (final path in reached) {
    (packages[path.split('/')[1]] ??= []).add(path);
  }
  final files = <String, String>{};
  for (var number = 0; number < libraries; number++) {
    final String public = publicPaths[number % publicPaths.length];
    final List<String> from = packages[public.split('/')[1]]!;
    final lines = <String>[
      "import '${ProgramIndex.uri(public)}' as p;",
      if (number > 0) "import 'u${number - 1}.dart' as q;",
      if (number.isOdd && number > 1) "export 'u${number - 2}.dart';",
    ];
    // What packages seldom have, each used by the next library.
    final int last = number - 1;
    lines.addAll([
      'extension type const E$number(int it) { const E$number.of([int a = 1]) : this(a + 1); int get hashed => it; }',
      'const bool b$number = false;',
      'class S$number { static int count = 0; static int tally = 0; final int size = 1; set length(int v) {} }',
      'extension SX$number on S$number { int get count => 2; }',
      if (number > 0) ...[
        'const k$number = [q.E$last.of(), identical(q.b$last, false)];',
        'class T$number extends q.S$last { final int length = 2; }',
        'f$number(T$number t, q.S$last s) { t.length = 1; return s.count; }',
      ],
      if (number > 1) ...[
        'final w$number = [q.k$last, q.f$last];',
        'void h$number(q.T$last t) { t.length = 2; }',
      ],
      // Of a library that is exported, without a subclass here.
      if (number.isEven && number > 2) ...[
        'extension SY$number on q.S${number - 3} { String get tally => ""; }',
        'g$number(q.S${number - 3} s) => [s.tally];',
      ],
    ]);
    for (var i = 0; i < uses; i++) {
      (Kind, String, String)? best;
      var most = -1;
      for (var tries = 0, found = 0; tries < 200 && found < 3; tries++) {
        final List<(Kind, String, String)> places = index
            .file(one(from))
            .places;
        if (places.isEmpty) continue;
        final (Kind, String, String) place = one(places);
        final (Kind kind, String name, String inside) = place;
        if (kind.isDirective ||
            name.startsWith('_') ||
            inside.startsWith('_')) {
          continue;
        }
        found++;
        final int uses = index.uses[name] ?? 0;
        if (uses > most) {
          most = uses;
          best = place;
        }
      }
      if (best == null) continue;
      final (Kind kind, String name, String type) = best;
      // Half of the members are used in a subclass, which may get its own.
      final List<String> below = [
        for (final sub in index.subtypes[type] ?? const <String>{})
          if (!sub.startsWith('_')) sub,
      ];
      if (below.isNotEmpty && random.nextBool()) {
        best = (kind, name, one(below));
      }
      lines.add(one(_usesOf(best, '${number}_$i')));
      if (number > 0 && random.nextInt(4) == 0) {
        final before = '${number - 1}_${random.nextInt(uses)}';
        lines.add(
          one([
            'final r${number}_$i = q.v$before;',
            'const c${number}_x$i = [q.c$before];',
            'class D${number}_$i extends q.C$before {}',
            'final r${number}_$i = q.f$before;',
          ]),
        );
      }
    }
    files['/app/lib/u$number.dart'] = '${lines.join('\n')}\n';
  }
  files['/app/lib/main.dart'] = [
    for (var i = 0; i < libraries; i++) "import 'u$i.dart' as u$i;",
    'void main() {}\n',
  ].join('\n');
  return files;
}

/// Lines that use a declaration, each in another way.
List<String> _usesOf((Kind, String, String) place, String id) {
  final (Kind kind, String name, String type) = place;
  final own = 'p.$type';
  return switch (kind) {
    Kind.variable || Kind.function || Kind.getter when type.isEmpty => [
      'final v$id = p.$name;',
      'f$id() => p.$name;',
      'const c$id = p.$name;',
      'const c$id = [p.$name];',
      'final v$id = identical(p.$name, null);',
      'const c$id = p.$name is void Function();',
    ],
    Kind.constant => [
      'const c$id = p.$name;',
      'const c$id = (p.$name, [p.$name]);',
      'const c$id = identical(p.$name, false);',
      'final v$id = p.$name;',
      'f$id([Object? a = p.$name]) => a;',
      'bool f$id(Object a) => switch (a) { p.$name => true, _ => false };',
    ],
    Kind.staticConstant ||
    Kind.staticField ||
    Kind.staticMethod ||
    Kind.enumValue => [
      'const c$id = $own.$name;',
      'const c$id = {$own.$name: 1};',
      'final v$id = $own.$name;',
      'f$id([Object? a = $own.$name]) => a;',
      'bool f$id(Object a) => switch (a) { $own.$name => true, _ => false };',
    ],
    Kind.field || Kind.getter => [
      'f$id($own a) => a.$name;',
      'f$id<T extends $own>(T a) => [a.$name];',
      'Object? f$id(Object a) => switch (a) { $own(:final $name) => $name, _ => 0 };',
      'f$id($own? a) => a?.$name ?? 0;',
      'void f$id($own a, dynamic b) { a.$name = b; }',
      'class C$id extends $own { dynamic noSuchMethod(Invocation i) => 0; late final x$id = $name; g$id() => super.$name; }',
      'extension C$id on $own { get x$id => $name; }',
    ],
    Kind.method => [
      'f$id($own a) => a.$name;',
      'f$id($own a) => a.$name();',
      'abstract class C$id implements $own { @override dynamic $name; }',
    ],
    Kind.setter => [
      'void f$id($own a, dynamic b) { a.$name = b; }',
      'extension C$id on $own { void x$id(dynamic b) { $name = b; } }',
    ],
    Kind.constructor || Kind.constConstructor || Kind.factory => [
      'const c$id = $own.${name.isEmpty ? 'new' : name};',
      'final v$id = $own.${name.isEmpty ? 'new' : name};',
      'const c$id = $own${name.isEmpty ? '' : '.$name'}();',
      'final v$id = $own${name.isEmpty ? '' : '.$name'}();',
      'class C$id extends $own { C$id() : super${name.isEmpty ? '' : '.$name'}(); }',
    ],
    Kind.classType ||
    Kind.mixin ||
    Kind.mixinApplication ||
    Kind.extensionType ||
    Kind.enumType => [
      'typedef C$id = p.$name;',
      'abstract class C$id extends p.$name {}',
      'abstract class C$id implements p.$name {}',
      'abstract class C$id with p.$name {}',
      'base class C$id extends p.$name { @override dynamic noSuchMethod(Invocation i) => 0; }',
      'extension C$id on p.$name { int get zz => 1; }',
      'extension type C$id(p.$name it) implements p.$name {}',
      'const c$id = <p.$name>[];',
      'f$id(Object a) => a is p.$name ? a : null;',
    ],
    Kind.alias => [
      'typedef C$id = p.$name;',
      'p.$name? f$id() => null;',
      'const c$id = <p.$name>[];',
    ],
    _ => ['final v$id = p.$name;'],
  };
}
