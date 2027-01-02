/// Recompiles only the libraries that can notice an edit.
///
/// The stock compiler compiles an edited library and, when more than the
/// bodies of its functions changed, every library that imports it, directly or
/// not. Here the edited library is compiled alone, what it declares is compared
/// with what the others know of it, and only those follow that can notice a
/// difference. They are compared in the same way, round after round, until
/// nothing that a library declares has changed. A library can notice a changed
/// declaration d when
///
/// * one of its classes or extension types has the class of d among its
///   supertypes: it inherits d, or has to agree with it, without a word,
/// * its source contains the name of d. There is no other way to reach d but
///   those above and the names the language looks up itself ([_implicit]),
/// * it exports the library of d: it may have to name d in its export list,
/// * it applies a mixin of the library: the VM's kernel copies mixins.
///
/// Many libraries share the names of members. So where the kernel of a library
/// says all that it uses, the library also has to refer to d. That is so for
/// instance members, getters, setters and variables. It is not so for what a
/// constant can contain: functions, constructors and constants. `f is int` is
/// `true` in the kernel and says nothing of `f`. There the name alone decides.
///
/// Whatever these rules do not cover sets [NarrowReload.wide], and the edit is
/// compiled as the stock compiler does it. In doubt the answer is wide: a
/// needless compilation costs time, a missing one is a wrong program.
///
/// This file is ours and is shared by all Dart lines. What the SDK of a line
/// has to call is in `patches/<line>`.
library;

import 'dart:io' show stderr;
import 'dart:typed_data';

import 'package:_fe_analyzer_shared/src/messages/codes.dart'
    show DiagnosticMessageFromJson;
import 'package:_fe_analyzer_shared/src/messages/severity.dart'
    show CfeSeverity;
import 'package:kernel/ast.dart';
import 'package:kernel/binary/ast_to_binary.dart';
import 'package:kernel/src/printer.dart';

const AstTextStrategy _text = const AstTextStrategy(
  includeLibraryNamesInTypes: true,
  includeLibraryNamesInMembers: true,
  includeAuxiliaryProperties: true,
  useMultiline: false,
  maxStatementDepth: null,
  maxExpressionDepth: null,
  maxConstantDepth: null,
);

/// Names the language looks up without writing them: no search finds who uses
/// them, so a change of one is wide. Operators are too, see [_identifier].
const Set<String> _implicit = const {
  'call', 'iterator', 'moveNext', 'current', 'hashCode', 'noSuchMethod', //
  'index', 'values', 'then', 'listen',
};

final RegExp _identifier = new RegExp(r'^[A-Za-z0-9_$]+$');

/// What other libraries can see of one declaration.
class _Declaration {
  /// Everything they can see, as text. Equal text is an unchanged declaration.
  final String text;
  final String name;

  /// The class it is, or is a member of.
  final Class? cls;

  /// Set if its value is copied into its users.
  final Reference? constant;

  /// Set if it can be torn off in a constant.
  final Reference? tearOff;

  /// What a user of it refers to. Empty if a constant can contain it or its
  /// value: what was computed from it no longer tells where it came from.
  final List<Reference> references;

  /// Whether a change of it is for everybody: no rule covers it.
  final bool header;

  _Declaration(
    this.text,
    this.name, {
    this.cls,
    this.constant,
    this.tearOff,
    this.references = const [],
    this.header = false,
  });
}

typedef _Declarations = Map<String, _Declaration>;

/// All of [node], a type or a constant, as text.
String _print(Node? node) {
  if (node == null) return '';
  String text = node.toText(_text);
  if (!text.contains('(')) return text;
  _RecordFlags records = new _RecordFlags();
  node.accept(records);
  return '$text${records.flags}';
}

/// What the printer leaves out of the type of a record: whether it can be null,
/// and a flag that the kernel has for each named field.
class _RecordFlags extends RecursiveVisitor {
  final StringBuffer flags = new StringBuffer();
  final Set<Constant> _seen = new Set.identity();
  @override
  void visitRecordType(RecordType node) {
    flags.write(node.declaredNullability.index);
    super.visitRecordType(node);
  }

  @override
  void visitNamedType(NamedType node) {
    flags.write(node.isRequired ? '!' : '?');
    super.visitNamedType(node);
  }

  @override
  void defaultConstantReference(Constant node) {
    if (_seen.add(node)) node.visitChildren(this);
  }

  @override
  void defaultConstant(Constant node) => defaultConstantReference(node);
}

String _typeParameters(List<TypeParameter> parameters) => [
  for (TypeParameter p in parameters)
    '${p.name}:${_print(p.bound)}:${_print(p.defaultType)}:${p.variance}',
].join(',');

String _parameter(FunctionParameter p) =>
    '${p.cosmeticName} ${_print(p.type)} ${p.flags} '
    '${_print(p.defaultValue)}';

String _function(FunctionNode f) =>
    '<${_typeParameters(f.typeParameters)}>${_print(f.returnType)}'
    '(${f.positionalParameters.map(_parameter).join(', ')}'
    '/${f.requiredParameterCount}'
    '/${f.namedParameters.map(_parameter).join(', ')})'
    '${f.redirectingFactoryTarget?.targetReference?.toStringInternal()}'
    '${f.redirectingFactoryTarget?.typeArguments?.map(_print)}';

_Declarations _declarationsOf(Library library) {
  _Declarations result = {};
  result['library'] = new _Declaration(
    [
      '${library.languageVersion}',
      for (LibraryDependency d in library.dependencies)
        '${d.flags & ~2} ${d.importedLibraryReference.asLibrary.importUri} '
            '${d.name} ${d.combinators.map((c) => '${c.isShow}${c.names}')}',
      for (LibraryPart p in library.parts) p.partUri,
    ].join('\n'),
    '',
    header: true,
  );
  void members(
    String prefix,
    Iterable<Procedure> procedures,
    Iterable<Field> fields,
    Class? cls,
  ) {
    for (Procedure p in procedures) {
      bool canBeTornOff =
          p.isStatic &&
          (p.kind == ProcedureKind.Method || p.kind == ProcedureKind.Factory);
      result['$prefix${p.kind.index}.${p.name.text}'] = new _Declaration(
        '${p.flags} ${p.stubKind.index} ${_function(p.function)}',
        p.name.text,
        cls: cls,
        constant: p.isConst ? p.reference : null,
        tearOff: canBeTornOff ? p.reference : null,
        references: canBeTornOff ? const [] : [p.reference],
      );
    }
    for (Field f in fields) {
      result['${prefix}field.${f.name.text}'] = new _Declaration(
        // A `late final` field has a setter only without an initializer.
        '${f.flags} ${f.hasSetter} ${_print(f.type)} '
        '${f.isConst ? _print(f.initializer) : ''}',
        f.name.text,
        cls: cls,
        constant: f.isConst ? f.getterReference : null,
        references: f.isConst
            ? const []
            : [f.fieldReference, f.getterReference, ?f.setterReference],
      );
    }
  }

  members('', library.procedures, library.fields, null);
  for (Class c in library.classes) {
    String prefix = '${c.name}.';
    bool sealedParent = c.supers.any(
      (s) => s.classNode.isSealed && s.classNode.enclosingLibrary == library,
    );
    result['class ${c.name}'] = new _Declaration(
      '${c.flags} <${_typeParameters(c.typeParameters)}> '
      '${_print(c.supertype)} ${_print(c.mixedInType)} '
      '${c.implementedTypes.map((t) => _print(t))} '
      '${c.onClause.map((t) => _print(t))} '
      '${c.isEnum ? [for (Field f in c.fields)
              if (f.isEnumElement) f.name.text] : ''}',
      c.name,
      cls: c,
      // Who switches over the sealed class need not name this one.
      header: sealedParent,
    );
    members(prefix, c.procedures, c.fields, c);
    String values = c.constructors.any((k) => k.isConst)
        ? [
            for (Field f in c.fields)
              if (f.isInstanceMember) '${f.name.text}=${_print(f.initializer)}',
          ].join(';')
        : '';
    for (Constructor k in c.constructors) {
      result['${prefix}new.${k.name.text}'] = new _Declaration(
        '${k.flags} ${_function(k.function)} '
        '${k.isConst ? '$values ${k.initializers.map((i) => _print(i))}' : ''}',
        k.name.text.isEmpty ? 'new ${c.name}' : k.name.text,
        cls: c,
        constant: k.isConst ? k.reference : null,
        tearOff: k.reference,
      );
    }
  }
  for (Typedef t in library.typedefs) {
    result['typedef ${t.name}'] = new _Declaration(
      '<${_typeParameters(t.typeParameters)}> ${_print(t.type!)}',
      t.name,
    );
  }
  for (Extension e in library.extensions) {
    result['extension ${e.name}'] = new _Declaration(
      '<${_typeParameters(e.typeParameters)}> ${_print(e.onType)}',
      e.name,
      header: true,
    );
  }
  for (ExtensionTypeDeclaration e in library.extensionTypeDeclarations) {
    result['extension type ${e.name}'] = new _Declaration(
      '<${_typeParameters(e.typeParameters)}> '
      '${_print(e.declaredRepresentationType)} ${e.implements.map(_print)}',
      e.name,
      header: true,
    );
  }
  return result;
}

/// The name as the source has it: an extension's member is `E|name`.
String _sourceName(String name) {
  name = name.substring(name.lastIndexOf('|') + 1);
  return name.substring(name.lastIndexOf('#') + 1);
}

/// The header of a class, a mixin, an enum, an extension or a typedef in an
/// outline, without its members. Null for another line.
String? _headerOf(String line) =>
    _header.hasMatch(line) ? line.split('{').first.trim() : null;
final RegExp _header = new RegExp(
  r'^\s*(?:[a-z]+ )*(?:class|mixin|enum|extension|typedef)\b',
);
final RegExp _directive = new RegExp(
  r'^\s*(?:(?:augment )?(?:import|export|part|library)\b|// @dart)',
);

/// Visits what other libraries can see of the constants of [library]: the
/// values of constants and of parameters, and what makes up the value of a
/// constant constructor.
void _visitConstants(Library library, Visitor visitor) {
  void function(FunctionNode f) {
    for (FunctionParameter p in f.positionalParameters) {
      p.defaultValue?.accept(visitor);
    }
    for (FunctionParameter p in f.namedParameters) {
      p.defaultValue?.accept(visitor);
    }
  }

  void members(Iterable<Procedure> procedures, Iterable<Field> fields) {
    for (Procedure p in procedures) {
      function(p.function);
    }
    for (Field f in fields) {
      if (f.isConst) f.initializer?.accept(visitor);
    }
  }

  members(library.procedures, library.fields);
  for (Class c in library.classes) {
    members(c.procedures, c.fields);
    for (Constructor k in c.constructors) {
      function(k.function);
      if (k.isConst) _visitValue(k, visitor);
    }
  }
}

void _visitValue(Constructor constructor, Visitor visitor) {
  for (Initializer i in constructor.initializers) {
    i.accept(visitor);
  }
  for (Field f in constructor.enclosingClass.fields) {
    if (f.isInstanceMember) f.initializer?.accept(visitor);
  }
}

/// Whether a tree has a tear-off of one of [wanted], in constants too.
class _TearOffs extends RecursiveVisitor {
  final Set<Reference> wanted;
  final Set<Constant> _seen = new Set.identity();
  bool found = false;
  _TearOffs(this.wanted);
  void _check(Reference target) {
    if (wanted.contains(target)) found = true;
  }

  @override
  void visitStaticTearOff(StaticTearOff node) => _check(node.targetReference);
  @override
  void visitConstructorTearOff(ConstructorTearOff node) =>
      _check(node.targetReference);
  @override
  void visitRedirectingFactoryTearOff(RedirectingFactoryTearOff node) =>
      _check(node.targetReference);

  @override
  void defaultConstantReference(Constant node) {
    if (node is TearOffConstant) _check(node.targetReference);
    if (_seen.add(node)) node.visitChildren(this);
  }

  @override
  void defaultConstant(Constant node) => defaultConstantReference(node);
}

/// Whether a tree uses one of [wanted]. A tear-off of a constructor is not a
/// use of what it makes.
class _Mentions extends RecursiveVisitor {
  final Set<Reference> wanted;
  bool found = false;
  _Mentions(this.wanted);
  @override
  void defaultMemberReference(Member node) {
    if (wanted.contains(node.reference) ||
        node is Field &&
            (wanted.contains(node.fieldReference) ||
                wanted.contains(node.getterReference))) {
      found = true;
    }
  }

  @override
  void visitConstructorTearOff(ConstructorTearOff node) {}
  @override
  void visitRedirectingFactoryTearOff(RedirectingFactoryTearOff node) {}
}

/// Finds whole identifiers in source bytes. `$` splits, so that the name in
/// an interpolation is found.
class _Names {
  final List<Uint8List> names = [];
  final Uint8List first = new Uint8List(256);
  static final Uint8List part = () {
    Uint8List t = new Uint8List(256);
    for (int c = 0; c < 256; c++) {
      if (c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122) {
        t[c] = 1;
      }
    }
    t[95] = 1;
    return t;
  }();

  void add(String name) {
    List<String> pieces = name.split(r'$')..sort((a, b) => b.length - a.length);
    names.add(new Uint8List.fromList(pieces.first.codeUnits));
    if (pieces.first.isNotEmpty) first[pieces.first.codeUnitAt(0)] = 1;
  }

  bool isIn(Uint8List source) {
    int end = source.length, i = 0;
    while (i < end) {
      int c = source[i];
      if (part[c] == 0) {
        i++;
        continue;
      }
      int start = i++;
      while (i < end && part[source[i]] != 0) {
        i++;
      }
      if (first[c] == 0) continue;
      search:
      for (Uint8List name in names) {
        if (name.length != i - start) continue;
        for (int k = 1; k < name.length; k++) {
          if (name[k] != source[start + k]) continue search;
        }
        return true;
      }
    }
    return false;
  }
}

/// A library as those know it that were not recompiled since.
class _Known {
  final Library library;
  final _Declarations declarations;
  _Known(this.library) : declarations = _declarationsOf(library);
}

/// The rounds of one incremental compiler. [start] begins an edit; after each
/// compilation [again] says whether there is another round.
class NarrowReload {
  /// Every rule, for the test: it leaves out each of them and has to notice.
  static const List<String> rules = const [
    'subtypes', 'names', 'used', 'constants', 'tear-offs', 'exports', //
    'mixins', 'circle', 'references', 'class', 'header', 'implicit',
    'unused',
  ];

  /// Only for the test: one of [rules] to leave out, or `throw`.
  static String? broken = 'constants';

  /// Where a fault of ours is reported.
  static void Function(String line) tell = stderr.writeln;

  /// A chain of libraries where each notices the one before is never this
  /// long; more rounds than this would be a fault of the rules.
  static const int _mostRounds = 50;

  final void Function(Uri importUri) _invalidate;
  final Uint8List? Function(Uri fileUri) _sourceOf;
  NarrowReload(this._invalidate, this._sourceOf);

  /// Whether this compilation follows our rules, not the stock compiler's.
  bool get active => _active;
  bool _active = false;

  /// Whether a compilation before this one did.
  bool get used => _used;
  bool _used = false;

  /// Why this edit is as wide as with the stock compiler, or null.
  String? wide;
  bool _wideNext = false;

  int _round = 0;

  /// Whether [together] took part in this round.
  bool _narrowed = false;

  /// Libraries as the others know them, until they are compared.
  final Map<Uri, _Known> _before = {};

  /// The constants that changed in the round before, or a constructor whose
  /// constants did.
  Set<Reference> _constants = {};

  /// What can be torn off and has changed in this edit.
  final Set<Reference> _tearOffs = {};

  /// Libraries whose last compilation had errors.
  final Set<Uri> _errors = {};

  /// Those of them that the coming compilation compiles again. One that it
  /// does not compile is not in the program any more.
  final Set<Uri> _askedAgain = {};

  /// What an edit with errors left behind: compiled, but not compared.
  final Set<Uri> _unfinished = {};

  /// What [_knot] had compiled together in this edit.
  Set<Uri> _tied = const {};

  List<Library> _compiled = const [];
  Map<Uri, Library> _others = {};

  /// The lines that an edit brought into the outline of a library: its
  /// declarations without the bodies of functions. Null if none did.
  List<String>? _newLines;

  /// Begins an edit. Without [narrow] it is compiled as the stock compiler
  /// does it.
  void start({required bool narrow}) {
    _active = narrow;
    if (narrow) _used = true;
    wide = null;
    _wideNext = false;
    _round = 0;
    _constants = {};
    _tearOffs.clear();
    _newLines = null;
    _tied = const {};
    if (_unfinished.isEmpty) {
      _before.clear();
      if (narrow && _errors.isNotEmpty) {
        // What is known of the classes is half of before the edit with errors
        // and half of after it.
        _goWide('errors in libraries that were not edited');
      }
    } else if (!narrow) {
      _goWide('a full compilation after errors');
    }
    if (narrow) _compileErrorsAgain();
    // Nobody was told yet what changed in these.
    _unfinished.forEach(_invalidate);
    _unfinished.clear();
  }

  void _compileErrorsAgain() {
    _errors.forEach(_invalidate);
    _askedAgain.addAll(_errors);
  }

  /// A library that nobody imports any more stays with the stock compiler
  /// until it is edited. Our rules would compile it when what it uses changes,
  /// and report its errors. So one wide compilation without it comes first.
  /// [all] are the libraries of the program so far. An import that comes or
  /// goes is wide, so this holds for all rounds of an edit.
  void dropUnused(List<Uri> entryPoints, Iterable<Library> all) {
    if (!_active || _round > 0 || broken == 'unused') return;
    Map<Uri, Library> unused = {};
    Map<Uri, Library> files = {};
    for (Library library in all) {
      if (library.importUri.isScheme('dart')) continue;
      unused[library.importUri] = files[library.fileUri] = library;
    }
    List<Library> todo = [];
    for (Uri uri in entryPoints) {
      Library? library = unused[uri] ?? files[uri];
      if (library == null) return _goWide('$uri is a new entry point');
      todo.add(library);
    }
    for (Library library in todo) {
      unused.remove(library.importUri);
    }
    while (todo.isNotEmpty) {
      for (LibraryDependency d in todo.removeLast().dependencies) {
        Library? library = unused.remove(
          d.importedLibraryReference.asLibrary.importUri,
        );
        if (library != null) todo.add(library);
      }
    }
    if (unused.isEmpty) return;
    unused.keys.forEach(_invalidate);
    _goWide('nobody imports ${unused.keys.first} any more');
  }

  void _goWide(String why) {
    wide = why;
    _wideNext = true;
    _active = false;
    _before.clear();
  }

  /// Whether the coming compilation has to be the stock compiler's. Ask once.
  bool takeWide() {
    bool result = _wideNext;
    _wideNext = false;
    return result;
  }

  /// The textual outline of an edited library changed. False if that is for
  /// the stock compiler.
  ///
  /// No rule covers what hangs on the header of a class or on a directive.
  /// That is known here already, and has to be: the edited library must not be
  /// compiled against classes that still extend one that is gone, or that
  /// would be above and below it now.
  bool outlineChanged(String before, String now) {
    Set<String> old = before.split('\n').toSet();
    Set<String> lines = now.split('\n').toSet();
    List<String> come = [
      for (String line in lines)
        if (!old.contains(line)) line,
    ];
    List<String> gone = [
      for (String line in old)
        if (!lines.contains(line)) line,
    ];
    if (broken != 'class') {
      Set<String?> headers = come.map(_headerOf).toSet();
      for (String line in gone) {
        String? header = _headerOf(line);
        if (header == null || headers.contains(header)) continue;
        _goWide('$header is gone');
        return false;
      }
    }
    if (broken != 'header') {
      for (String line in come.followedBy(gone)) {
        if (!_directive.hasMatch(line)) continue;
        _goWide(line);
        return false;
      }
    }
    // A line may be the inside of a long string with interpolations.
    bool strings = now.contains("'''") || now.contains('"""');
    (_newLines ??= []).addAll(strings ? come.map((line) => '= $line') : come);
    return true;
  }

  /// The version of [library] whose declarations the others refer to.
  ///
  /// After an edit with errors that is not the last one: a member that the
  /// edit took away and the next one brings back has to get its old
  /// [Reference] again, because nobody who holds it is recompiled for it.
  Library knownVersion(Library library) => _active && broken != 'references'
      ? _before[library.importUri]?.library ?? library
      : library;

  /// What has to be compiled together with [edited] in one round. [above] has
  /// all that the stock compiler would compile.
  Set<Library> together(Set<Library> edited, List<Library> above) {
    Set<Uri> uris = {for (Library library in edited) library.importUri};
    Set<Library> more = {};
    void close(bool Function(Library library) follows) {
      for (bool again = true; again;) {
        again = false;
        for (Library library in above) {
          if (uris.contains(library.importUri) || !follows(library)) continue;
          uris.add(library.importUri);
          more.add(library);
          again = true;
        }
      }
    }

    // The export list of a library names declarations that may be gone.
    if (_newLines != null && broken != 'exports') {
      close((Library library) => _exportsFrom(library, uris));
    }
    // The VM's kernel copies the members of a mixin into who applies it.
    close(
      (Library library) =>
          broken != 'mixins' &&
          library.classes.any(
            (Class c) =>
                (c.isAnonymousMixin || c.isEliminatedMixin) &&
                c.implementedTypes.any(
                  (Supertype t) =>
                      uris.contains(t.classNode.enclosingLibrary.importUri),
                ),
          ),
    );
    for (Library library in edited.followedBy(more)) {
      _before[library.importUri] ??= new _Known(library);
    }
    _others = {
      for (Library library in above)
        if (!uris.contains(library.importUri)) library.importUri: library,
    };
    _narrowed = true;
    return more;
  }

  static bool _exportsFrom(Library library, Set<Uri> uris) =>
      library.dependencies.any(
        (LibraryDependency d) =>
            d.isExport &&
            uris.contains(d.importedLibraryReference.asLibrary.importUri),
      );

  /// To be told after every compilation, narrow or not.
  void compiled(List<Library> libraries) {
    _compiled = libraries;
    _errors.removeAll(_askedAgain);
    _askedAgain.clear();
    for (Library library in libraries) {
      bool hasError = (library.problemsAsJson ?? const <String>[]).any(
        (String json) =>
            new DiagnosticMessageFromJson.fromJson(json).severity ==
            CfeSeverity.error,
      );
      hasError
          ? _errors.add(library.importUri)
          : _errors.remove(library.importUri);
    }
  }

  /// Whether there is another round. Invalidates what it has to compile.
  bool again() {
    if (!_narrowed) return false;
    _narrowed = false;
    if (broken == 'throw') throw new StateError('broken on purpose');
    bool first = _round++ == 0;
    if (first &&
        _compiled.any((Library l) => _errors.contains(l.importUri)) &&
        !_compiled.any(
          (Library l) => l.dependencies.any(
            (LibraryDependency d) => _others.containsKey(
              d.importedLibraryReference.asLibrary.importUri,
            ),
          ),
        )) {
      // The edit itself is broken, and everything it imports is up to date:
      // nobody else has to be asked. The next edit compiles these again and
      // compares them with what the others know.
      _unfinished.addAll(_compiled.map((Library l) => l.importUri));
      return false;
    }
    Set<Uri> edited = _before.keys.toSet();
    Set<Library> next = _next(first);
    // In which library of a circle an error is found hangs on the order.
    if (_tied.any(_errors.contains)) wide ??= 'errors in a circle';
    if (_round > _mostRounds) wide = 'no end after $_mostRounds rounds';
    if (wide != null) {
      _goWide(wide!);
      edited.forEach(_invalidate);
      _compileErrorsAgain();
      return true;
    }
    if (next.isEmpty) return false;
    for (Library library in next) {
      _invalidate(library.importUri);
    }
    // An error may come from a library that was not up to date yet.
    _compileErrorsAgain();
    return true;
  }

  /// The libraries that have to be recompiled because of what changed in
  /// [_compiled]. Sets [wide] if that cannot be said.
  Set<Library> _next(bool first) {
    _Names names = new _Names();
    _Names usedNames = new _Names();
    Set<Reference> used = {};
    Set<Class> classes = {};
    Set<Class> constructed = {};
    Set<ExtensionTypeDeclaration> extensionTypes = {};
    Set<Reference> constants = {};
    Set<String> gone = {};
    bool any = false;
    void changed(
      Library library,
      String key,
      _Declaration d, {
      _Declaration? was,
    }) {
      any = true;
      if (d.header && broken != 'header') {
        wide = '$key in ${library.importUri}';
        return;
      }
      if (d.cls != null) classes.add(d.cls!);
      if (d.constant != null) constants.add(d.constant!);
      if (was?.constant != null) constants.add(was!.constant!);
      if (was != null && d.tearOff != null) _tearOffs.add(d.tearOff!);
      String name = d.name;
      int bar = name.indexOf('|');
      if (bar > 0) {
        extensionTypes.addAll(
          library.extensionTypeDeclarations.where(
            (e) => e.name == name.substring(0, bar),
          ),
        );
      }
      if (name.startsWith('new ')) {
        names.add('new');
        name = name.substring(4);
        constructed.add(d.cls!);
      }
      name = _sourceName(name);
      if (broken != 'names' && name.replaceAll(r'$', '').isEmpty) {
        wide = '$key in ${library.importUri}'; // Nothing to search for.
        return;
      }
      if (name.startsWith('_')) return;
      if (!_identifier.hasMatch(name) || _implicit.contains(name)) {
        if (broken != 'implicit') wide = '$key in ${library.importUri}';
        return;
      }
      // A name that was not there before is a new meaning for whoever has it.
      if (was == null || was.references.isEmpty || d.references.isEmpty) {
        names.add(name);
      } else {
        usedNames.add(name);
        used.addAll(d.references);
        used.addAll(was.references);
      }
    }

    Map<Library, _Declarations> known = new Map.identity();
    for (Library library in _compiled) {
      _Declarations? old = _before.remove(library.importUri)?.declarations;
      if (old == null) continue; // It was not there before.
      _Declarations now = known[library] = _declarationsOf(library);
      now.forEach((String key, _Declaration d) {
        _Declaration? was = old[key];
        if (was == null) {
          changed(library, key, d);
        } else if (was.text != d.text) {
          if (key.startsWith('class ') && broken != 'class') {
            // What hangs on the header of a class has no rule yet.
            wide = '$key in ${library.importUri}';
          }
          changed(library, key, d, was: was);
        }
      });
      old.forEach((String key, _Declaration d) {
        if (now.containsKey(key)) return;
        gone.add(d.name);
        changed(library, key, d, was: d);
      });
    }
    if (broken != 'constants') {
      _followConstants(known, constants, names, changed);
    }
    _constants = constants;
    if (_tearOffs.isNotEmpty && broken != 'tear-offs') {
      // The text of a constant with a tear-off is the same when the type of
      // the function is not, and the constant can go on through many others.
      // All that name the function are compiled by now, so the first such
      // constant is found here.
      _TearOffs tearOffs = new _TearOffs(_tearOffs);
      for (Library library in _compiled) {
        _visitConstants(library, tearOffs);
        if (!tearOffs.found) continue;
        wide ??= 'a constant with a changed function in ${library.importUri}';
      }
    }
    if (wide != null) return const {};
    Set<Library> circle = first && broken != 'circle' ? _knot(gone) : const {};
    _newLines = null;
    if (first) _tied = {for (Library library in circle) library.importUri};
    if (!any) return circle;

    // Whether [c] is one of [classes] or below one. What it inherits, and what
    // it may override, hangs on them without a word in its source.
    Set<Reference> wanted = {for (Class c in classes) c.reference};
    Map<Class, bool> below = new Map.identity();
    bool isBelow(Class c) {
      bool? known = below[c];
      if (known != null) return known;
      below[c] = false;
      bool result = wanted.contains(c.reference);
      for (Supertype s in c.supers) {
        if (result) break;
        result = isBelow(s.classNode);
      }
      return below[c] = result;
    }

    bool isExtensionTypeBelow(ExtensionTypeDeclaration e) =>
        extensionTypes.contains(e) ||
        e.implements.any(
          (DartType t) =>
              t is InterfaceType && isBelow(t.classNode) ||
              t is ExtensionType &&
                  isExtensionTypeBelow(t.extensionTypeDeclaration),
        );

    // `T()` with `typedef T = C` is C's constructor.
    for (Library library in _others.values.followedBy(_compiled)) {
      for (Typedef t in library.typedefs) {
        DartType? type = t.type;
        if (type is InterfaceType &&
            constructed.any((c) => c.reference == type.classReference)) {
          names.add(t.name);
        }
      }
    }
    return {
      ...circle,
      for (Library library in _others.values)
        if (broken != 'subtypes' &&
                (classes.isNotEmpty && library.classes.any(isBelow) ||
                    library.extensionTypeDeclarations.any(
                      isExtensionTypeBelow,
                    )) ||
            broken != 'names' && _contains(library, names) ||
            broken != 'used' &&
                used.isNotEmpty &&
                _contains(library, usedNames) &&
                _refersTo(library, used))
          library,
    };
  }

  /// A constant constructor whose value hangs on a changed constant counts as
  /// changed too: its own text says nothing of it. That is one of [constants],
  /// which changed in this round, or one of the round before, for which this
  /// library was compiled. Until there is no other: a class may be looked at
  /// before the one it extends. In the next round the same constructor may
  /// count again, because what it hangs on may have changed once more.
  void _followConstants(
    Map<Library, _Declarations> known,
    Set<Reference> constants,
    _Names names,
    void Function(Library library, String key, _Declaration d) changed,
  ) {
    bool more = _constants.isNotEmpty || constants.isNotEmpty;
    while (more) {
      more = false;
      Set<Reference> wanted = {..._constants, ...constants};
      known.forEach((Library library, _Declarations now) {
        for (Class c in library.classes) {
          for (Constructor k in c.constructors) {
            if (!k.isConst || constants.contains(k.reference)) continue;
            _Mentions mentions = new _Mentions(wanted);
            _visitValue(k, mentions);
            if (!mentions.found) continue;
            more = true;
            String key = '${c.name}.new.${k.name.text}';
            changed(library, key, now[key]!);
          }
          for (Procedure p in c.procedures) {
            if (!p.isConst || constants.contains(p.reference)) continue;
            Reference? target =
                p.function.redirectingFactoryTarget?.targetReference;
            if (target == null || !wanted.contains(target)) continue;
            more = true;
            String key = '${c.name}.${p.kind.index}.${p.name.text}';
            changed(library, key, now[key]!);
            if (p.name.text.isEmpty) {
              names.add('new');
              names.add(c.name);
            }
          }
        }
      });
    }
  }

  static final RegExp _tail = new RegExp(r'^\s*enum\b|\btypedef\b|=>?|:');
  static final RegExp _word = new RegExp(r'[A-Za-z0-9_]+');

  /// The libraries that import each other with what was compiled, if the edit
  /// may have made declarations depend on each other in a circle.
  ///
  /// `final a = b;` here and `final b = a;` there is an error, and so are two
  /// constants like that. But compiled one after the other each finds a type
  /// or a value for the other from before the edit, so the error is missed, or
  /// the rounds never end. Without such a circle the order does not matter:
  /// the rounds end with what one compilation of all would have given.
  ///
  /// Only the initializer of a field or a constructor, an enum and a typedef
  /// depend on other declarations in this way; the type of a function is
  /// written down. So a new circle goes either through a word in the new lines
  /// behind a `=` or a `:`, or through a name that is gone, so that another
  /// declaration is found in its place. If no such word is the name of a field,
  /// a class or a typedef in these libraries, there is none.
  Set<Library> _knot(Set<String> gone) {
    if (_newLines == null) return const {};
    Map<Uri, Library> circle = _importCircle();
    if (circle.isEmpty) return const {};
    Set<String> words = {};
    void addWords(String text) =>
        words.addAll(_word.allMatches(text).map((Match m) => m[0]!));
    for (String line in _newLines!) {
      Match? tail = _tail.firstMatch(line);
      // `=>` comes first: only the body of a function.
      if (tail != null && tail[0] != '=>') {
        addWords(line.substring(tail.start));
      }
    }
    gone.forEach(addWords);
    if (words.isEmpty) return const {};
    bool isNamed(String name) {
      if (words.contains(name)) return true;
      if (!name.contains('|') && !name.contains(r'$')) return false;
      return _word.allMatches(name).any((m) => words.contains(m[0]));
    }

    for (Library library in circle.values.followedBy(_compiled)) {
      if (library.fields.any((Field f) => isNamed(f.name.text)) ||
          library.typedefs.any((Typedef t) => isNamed(t.name)) ||
          library.classes.any(
            (Class c) =>
                isNamed(c.name) ||
                c.fields.any((Field f) => isNamed(f.name.text)),
          )) {
        return {...circle.values, ..._compiled};
      }
    }
    return const {};
  }

  /// The [_others] on a way of imports from [_compiled] back to [_compiled].
  Map<Uri, Library> _importCircle() {
    // All others import what was compiled, directly or not: those on such a
    // way are those that [_compiled] imports.
    Map<Uri, Library> result = {};
    List<Library> todo = [..._compiled];
    while (todo.isNotEmpty) {
      for (LibraryDependency d in todo.removeLast().dependencies) {
        Uri uri = d.importedLibraryReference.asLibrary.importUri;
        Library? library = _others[uri];
        if (library == null || result.containsKey(uri)) continue;
        result[uri] = library;
        todo.add(library);
      }
    }
    return result;
  }

  bool _refersTo(Library library, Set<Reference> wanted) {
    _Mentions mentions = new _Mentions(wanted);
    library.accept(mentions);
    return mentions.found;
  }

  /// Whether the source of [library] has one of [names]; also if the source
  /// cannot be read.
  bool _contains(Library library, _Names names) {
    Uint8List? source = _sourceOf(library.fileUri);
    if (source == null || source.isEmpty || names.isIn(source)) return true;
    for (LibraryPart part in library.parts) {
      Uint8List? source = _sourceOf(library.fileUri.resolve(part.partUri));
      if (source == null || source.isEmpty || names.isIn(source)) return true;
    }
    return false;
  }

  /// Writes [component] to nowhere if the edit was compiled by our rules. Two
  /// versions of a declaration in it show only when it is written, and the
  /// server writes it when it is too late to answer otherwise.
  void tryToWrite(Component component) {
    if (!_active) return;
    new BinaryPrinter(
      new _Nowhere(),
      includeSources: false,
    ).writeComponentFile(component);
  }

  /// One line for the developer and for us; says what the edit was about.
  void reportFault(Object error) {
    String about = _compiled.map((Library l) => '${l.importUri}').join(', ');
    String what = '$error'.split('\n').first;
    tell(
      'The reload compiler failed in round $_round after $about '
      '($what). Everything was compiled again instead; please report this.',
    );
  }
}

class _Nowhere implements Sink<List<int>> {
  @override
  void add(List<int> data) {}
  @override
  void close() {}
}

/// Keeps the messages of a compilation that may not be the last one: only what
/// the last round says is true of the whole program.
class HeldMessages<T> {
  void Function(T message)? _report;
  List<T>? _held;

  /// What to give to the compiler in the place of [report].
  void Function(T message)? wrap(void Function(T message)? report) {
    _report = report;
    if (report == null) return null;
    return (T message) => _held == null ? report(message) : _held!.add(message);
  }

  /// Keeps what comes from now on, and forgets what was kept.
  void hold() => _held = [];

  void release() {
    List<T>? held = _held;
    _held = null;
    held?.forEach(_report!);
  }

  void drop() => _held = null;
}
