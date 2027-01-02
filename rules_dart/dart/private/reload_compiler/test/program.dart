/// The sources of a small program, as values.
///
/// Nothing here changes in place: an edit makes a new [Program], so undoing
/// an edit is going back to the old one, and a fault can be made smaller by
/// taking pieces out of every program that led to it.
library;

/// What a declaration is. The generator rolls a new text for a declaration of
/// the same shape and name when it edits one.
enum Shape {
  variable,
  constant,
  function,
  external,
  asynchronous,
  accessor,
  switcher,
  alias,
  typeAlias,
  classType,
  genericClass,
  mixinApplication,
  mixinType,
  extension,
  extensionType,
  enumType,
  sealedType,
  main;

  /// Whether it can be written after `new`, or stand for a value's type.
  bool get isClass =>
      this == classType || this == genericClass || this == mixinApplication;
}

/// What a member of a class is.
enum MemberKind {
  constructor,
  namedConstructor,
  factory,
  method,
  getter,
  accessor,
  field,
  staticConstant,
  staticField,
  staticMethod,
  operator,
  call,
  noSuch,
  hidden,
}

/// One line in the body of a class.
class Member {
  Member(this.kind, this.name, this.text, {this.type});

  final MemberKind kind;
  final String name;
  final String text;

  /// The name of the program's class that it gives, when it does.
  final String? type;
}

/// A top level declaration.
class Declaration {
  Declaration(
    this.shape,
    this.name, {
    this.text = '',
    this.modifier = '',
    this.parameters = '',
    this.superclass,
    this.mixin,
    this.interface,
    this.on,
    this.values = const [],
    this.members = const {},
    this.type,
    this.inPart = false,
    this.annotation = '',
  });

  final Shape shape;
  final String name;

  /// The whole declaration, when it has no [members].
  final String text;

  /// `abstract`, `sealed` or nothing.
  final String modifier;

  /// The type parameters of a class, with their brackets.
  final String parameters;

  /// The types in the header, as they are written there.
  final String? superclass;
  final String? mixin;
  final String? interface;
  final String? on;

  /// The names of an enum's values.
  final List<String> values;
  final Map<String, Member> members;

  /// The name of the program's class that it gives or stands for.
  final String? type;

  /// Whether it is in the library's part file.
  final bool inPart;

  /// What is written before all of it, like `@pragma('vm:entry-point')`.
  final String annotation;

  /// The class whose name [written] ends with: `p.C1<int>` is `C1`.
  static String? bare(String? written) =>
      written?.split('<').first.split('.').last;

  bool get isConcrete => shape.isClass && modifier.isEmpty;

  /// Whether `const C()` can be written.
  bool get isConstant =>
      shape == Shape.mixinApplication ||
      (members['']?.text.contains('const $name(') ?? false);

  /// Whether the constructor without a name has a parameter `p`.
  bool get hasParameter => members['']?.text.contains('.p') ?? false;

  Declaration copy({
    String? text,
    String? modifier,
    String? Function()? superclass,
    String? Function()? mixin,
    List<String>? values,
    Map<String, Member>? members,
    bool? inPart,
    String? Function()? interface,
    String? annotation,
  }) => Declaration(
    shape,
    name,
    text: text ?? this.text,
    modifier: modifier ?? this.modifier,
    parameters: parameters,
    superclass: superclass == null ? this.superclass : superclass(),
    mixin: mixin == null ? this.mixin : mixin(),
    interface: interface == null ? this.interface : interface(),
    on: on,
    values: values ?? this.values,
    members: members ?? this.members,
    type: type,
    inPart: inPart ?? this.inPart,
    annotation: annotation ?? this.annotation,
  );

  Declaration withMember(Member member) =>
      copy(members: {...members, member.name: member});

  Declaration withoutMember(String name) =>
      copy(members: {...members}..remove(name));

  String get _header {
    final String keyword = switch (shape) {
      Shape.mixinType => 'mixin $name',
      Shape.extension => 'extension $name',
      Shape.extensionType => 'extension type const $name(${on!} it)',
      Shape.enumType => 'enum $name',
      _ => '$modifier class $name$parameters'.trimLeft(),
    };
    return [
      keyword,
      if (superclass != null) 'extends $superclass',
      if (mixin != null) 'with $mixin',
      if (on != null && shape != Shape.extensionType) 'on $on',
      if (interface != null) 'implements $interface',
    ].join(' ');
  }

  /// The lines, each with the path of the piece it belongs to, below [path].
  Iterable<(String, String)> lines(String path) sync* {
    if (annotation.isNotEmpty) yield (annotation, path);
    if (text.isNotEmpty) {
      yield (text, path);
      return;
    }
    yield ('$_header {', path);
    if (shape == Shape.enumType) {
      for (final String value in values) {
        yield ('  $value,', '$path/=$value');
      }
      yield ('  ;', path);
    }
    for (final Member member in members.values) {
      yield ('  ${member.text}', '$path/${member.name}');
    }
    yield ('}', path);
  }
}

/// An `import` or an `export`.
class Directive {
  Directive(
    this.target, {
    this.prefix = '',
    this.isDeferred = false,
    this.hidden = const {},
    this.shown,
  });

  /// The name of the library.
  final String target;
  final String prefix;
  final bool isDeferred;
  final Set<String> hidden;
  final Set<String>? shown;

  bool lets(String name) =>
      !hidden.contains(name) && (shown?.contains(name) ?? true);

  String written(String keyword, String uri) => [
    "$keyword '$uri'",
    if (isDeferred) 'deferred',
    if (prefix.isNotEmpty) 'as $prefix',
    if (shown != null && shown!.isNotEmpty) 'show ${shown!.join(', ')}',
    if (hidden.isNotEmpty) 'hide ${hidden.join(', ')}',
  ].join(' ');
}

/// A library of the program, with at most one part.
class Library {
  Library(
    this.name, {
    this.imports = const {},
    this.exports = const {},
    this.declarations = const {},
    this.hasPart = false,
    this.comments = 0,
    this.libraryName = '',
  });

  final String name;

  /// By the name of the other library.
  final Map<String, Directive> imports;
  final Map<String, Directive> exports;
  final Map<String, Declaration> declarations;
  final bool hasPart;

  /// How many comment lines are above everything: they move all offsets.
  final int comments;

  /// The name in its `library` directive, or nothing.
  final String libraryName;

  /// The package of the library of that name: the program has two.
  static String packageOf(String name) =>
      const {'l0', 'l1', 'l2', 'l3'}.contains(name) ? 'core' : 'app';

  /// What an import of the library of that name says.
  static String uriOf(String name) => name.startsWith('package:')
      ? name
      : 'package:${packageOf(name)}/$name.dart';

  String get _partName => '${name}_part.dart';

  Library copy({
    Map<String, Directive>? imports,
    Map<String, Directive>? exports,
    Map<String, Declaration>? declarations,
    bool? hasPart,
    int? comments,
    String? libraryName,
  }) => Library(
    name,
    imports: imports ?? this.imports,
    exports: exports ?? this.exports,
    declarations: declarations ?? this.declarations,
    hasPart: hasPart ?? this.hasPart,
    comments: comments ?? this.comments,
    libraryName: libraryName ?? this.libraryName,
  );

  Library withDeclaration(Declaration declaration) =>
      copy(declarations: {...declarations, declaration.name: declaration});

  Library withoutDeclaration(String name) =>
      copy(declarations: {...declarations}..remove(name));

  /// The files, by their path in the file system, with the lines of each and
  /// the path of the piece that a line belongs to.
  Map<String, List<(String, String)>> get files {
    final folder = '/${packageOf(name)}/lib';
    return {
      '$folder/$name.dart': [
        for (var i = 0; i < comments; i++) ('// Line $i.', name),
        if (libraryName.isNotEmpty) ('library $libraryName;', name),
        for (final d in imports.values)
          ('${d.written('import', uriOf(d.target))};', '$name/<${d.target}'),
        for (final d in exports.values)
          ('${d.written('export', uriOf(d.target))};', '$name/>${d.target}'),
        if (hasPart) ("part '$_partName';", '$name/part'),
        for (final d in declarations.values)
          if (!(hasPart && d.inPart)) ...d.lines('$name/${d.name}'),
      ],
      if (hasPart)
        '$folder/$_partName': [
          ("part of '$name.dart';", name),
          for (final d in declarations.values)
            if (d.inPart) ...d.lines('$name/${d.name}'),
        ],
    };
  }
}

/// A whole program. The last library has `main` and imports all others.
class Program {
  Program(this.libraries);

  final Map<String, Library> libraries;

  /// The name of the library that has `main`.
  static const entry = 'main';

  /// What a library imports to write widgets, and to read where one was made.
  static const flutter = [
    'package:flutter/src/widgets/framework.dart',
    'package:flutter/src/widgets/widget_inspector.dart',
  ];

  /// Whether it has widgets, and the compilers track where they are made.
  bool get tracksWidgets =>
      libraries[entry]?.imports.containsKey(flutter.last) ?? false;

  Program withLibrary(Library library) => Program(
    libraries.containsKey(library.name)
        ? {...libraries, library.name: library}
        : {library.name: library, ...libraries},
  );

  /// The files by path: each line, and the path of the piece it belongs to.
  Map<String, List<(String, String)>> get lines => {
    for (final library in libraries.values) ...library.files,
  };

  /// The text of every file, by path.
  late final Map<String, String> files = {
    for (final MapEntry(:key, :value) in lines.entries)
      key: [for (final (text, _) in value) '$text\n'].join(),
  };

  /// The declaration of a class of that name, wherever it is.
  Declaration? declaration(String name) {
    for (final Library library in libraries.values) {
      if (library.declarations[name] case final Declaration found) return found;
    }
    return null;
  }

  /// The pieces that [without] takes out, the large ones first.
  List<String> get pieces {
    final all = <String>{
      for (final l in libraries.values)
        if (l.name != entry) l.name,
      for (final file in lines.values)
        for (final (_, path) in file)
          if (path.contains('/') && !path.endsWith('/main')) path,
    };
    int depth(String path) => '/'.allMatches(path).length;
    return [
      for (var i = 0; i < 3; i++)
        for (final path in all)
          if (depth(path) == i) path,
    ];
  }

  /// This program without the piece at [path], or itself when it has none.
  Program without(String path) {
    final List<String> parts = path.split('/');
    final Library? library = libraries[parts.first];
    if (library == null) return this;
    if (parts.length == 1) {
      if (library.name == entry) return this;
      return Program({
        for (final l in libraries.values)
          if (l != library)
            l.name: l.copy(
              imports: {...l.imports}..remove(library.name),
              exports: {...l.exports}..remove(library.name),
            ),
      });
    }
    final String piece = parts[1];
    if (piece == 'part') return withLibrary(library.copy(hasPart: false));
    if (piece.startsWith('<')) {
      return withLibrary(
        library.copy(imports: {...library.imports}..remove(piece.substring(1))),
      );
    }
    if (piece.startsWith('>')) {
      return withLibrary(
        library.copy(exports: {...library.exports}..remove(piece.substring(1))),
      );
    }
    final Declaration? declaration = library.declarations[piece];
    if (declaration == null) return this;
    if (parts.length == 2) {
      return withLibrary(library.withoutDeclaration(piece));
    }
    final String member = parts[2];
    if (member.startsWith('=')) {
      final List<String> values = [...declaration.values]
        ..remove(member.substring(1));
      return withLibrary(
        values.isEmpty
            ? library.withoutDeclaration(piece)
            : library.withDeclaration(declaration.copy(values: values)),
      );
    }
    return withLibrary(
      library.withDeclaration(declaration.withoutMember(member)),
    );
  }
}

/// Something that makes programs and edits from a seed.
abstract interface class ProgramSource {
  /// Whether a thing that happens once in [n] times happens now.
  bool once(int n);

  /// A program of [size] libraries and `main`. Much of what is random in it
  /// does not compile: the caller takes that out.
  Program program(int size);

  /// A random edit: what it is called, where it was, and the program after it;
  /// null when this kind has nothing to change in the program.
  ({String kind, String place, Program after})? edit(Program program);
}
