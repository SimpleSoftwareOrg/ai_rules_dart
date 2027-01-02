/// After a declaration of a library changed, recompile only the
/// libraries that can notice it.
///
/// A library M can notice a changed declaration d of another library when
/// * M (or something it declares) has the changed class among its supertypes,
/// * the source of M contains the name of d, or
/// * M exports the library and the set of its top level names changed.
/// Everything else (a class header, an enum's values, an operator, a name the
/// language calls by itself, a directive) is answered with `wide`: the caller
/// then recompiles as the stock compiler does. Recompiled libraries are
/// compared in the same way until no declaration changes.
library;

import 'dart:typed_data';

import 'package:kernel/ast.dart';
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

/// Names the language looks up without writing them.
const Set<String> _implicit = const {
  'call', 'iterator', 'moveNext', 'current', 'hashCode', 'noSuchMethod', //
  'index', 'values', 'then', 'listen',
};

final RegExp _identifier = new RegExp(r'^[A-Za-z0-9_$]+$');

class Declaration {
  final String text;
  final String name;
  final Class? cls;
  final Reference? constant;

  /// What a user of this member refers to; empty if that cannot be told.
  final List<Reference> references;

  /// Whether a change of it, its arrival or its removal is for everybody.
  final bool header, member;
  Declaration(
    this.text,
    this.name, {
    this.cls,
    this.constant,
    this.references = const [],
    this.header = false,
    this.member = false,
  });
}

typedef Declarations = Map<String, Declaration>;

String _type(DartType type) => type.toText(_text);

String _typeParameters(List<TypeParameter> parameters) => [
  for (TypeParameter p in parameters)
    '${p.name}:${_type(p.bound)}:${_type(p.defaultType)}:${p.variance}',
].join(',');

String _parameter(FunctionParameter p) =>
    '${p.cosmeticName} ${_type(p.type)} ${p.flags} '
    '${p.defaultValue?.toText(_text)}';

String _function(FunctionNode f) =>
    '<${_typeParameters(f.typeParameters)}>${_type(f.returnType)}'
    '(${f.positionalParameters.map(_parameter).join(', ')}'
    '/${f.requiredParameterCount}'
    '/${f.namedParameters.map(_parameter).join(', ')})'
    '${f.redirectingFactoryTarget?.targetReference?.toStringInternal()}';

/// What other libraries can see of [library].
Declarations declarationsOf(Library library) {
  Declarations result = {};
  result['library'] = new Declaration(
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
      result['$prefix${p.kind.index}.${p.name.text}'] = new Declaration(
        '${p.flags} ${p.stubKind.index} ${_function(p.function)}',
        p.name.text,
        cls: cls,
        constant: p.isConst ? p.reference : null,
        references: p.isConst ? const [] : [p.reference],
        member: cls != null,
      );
    }
    for (Field f in fields) {
      result['${prefix}field.${f.name.text}'] = new Declaration(
        '${f.flags} ${_type(f.type)} '
        '${f.isConst ? f.initializer?.toText(_text) : ''}',
        f.name.text,
        cls: cls,
        constant: f.isConst ? f.getterReference : null,
        references: f.isConst
            ? const []
            : [f.fieldReference, f.getterReference, ?f.setterReference],
        member: cls != null,
      );
    }
  }

  members('', library.procedures, library.fields, null);
  for (Class c in library.classes) {
    String prefix = '${c.name}.';
    bool sealedParent = c.supers.any(
      (s) => s.classNode.isSealed && s.classNode.enclosingLibrary == library,
    );
    result['class ${c.name}'] = new Declaration(
      '${c.flags} <${_typeParameters(c.typeParameters)}> '
      '${c.supertype?.toText(_text)} ${c.mixedInType?.toText(_text)} '
      '${c.implementedTypes.map((t) => t.toText(_text))} '
      '${c.onClause.map((t) => t.toText(_text))} '
      '${c.isEnum ? [for (Field f in c.fields) if (f.isEnumElement) f.name.text] : ''}',
      c.name,
      cls: c,
      header: sealedParent,
    );
    members(prefix, c.procedures, c.fields, c);
    bool constant = c.constructors.any((k) => k.isConst);
    String values = constant
        ? [
            for (Field f in c.fields)
              if (f.isInstanceMember)
                '${f.name.text}=${f.initializer?.toText(_text)}',
          ].join(';')
        : '';
    for (Constructor k in c.constructors) {
      result['${prefix}new.${k.name.text}'] = new Declaration(
        '${k.flags} ${_function(k.function)} '
        '${k.isConst ? '$values ${k.initializers.map((i) => i.toText(_text))}' : ''}',
        k.name.text.isEmpty ? 'new ${c.name}' : k.name.text,
        cls: c,
        constant: k.isConst ? k.reference : null,
        member: true,
      );
    }
  }
  for (Typedef t in library.typedefs) {
    result['typedef ${t.name}'] = new Declaration(
      '<${_typeParameters(t.typeParameters)}> ${_type(t.type!)}',
      t.name,
    );
  }
  for (Extension e in library.extensions) {
    result['extension ${e.name}'] = new Declaration(
      '<${_typeParameters(e.typeParameters)}> ${_type(e.onType)}',
      e.name,
      header: true,
    );
  }
  for (ExtensionTypeDeclaration e in library.extensionTypeDeclarations) {
    result['extension type ${e.name}'] = new Declaration(
      '<${_typeParameters(e.typeParameters)}> '
      '${_type(e.declaredRepresentationType)} ${e.implements.map(_type)}',
      e.name,
      header: true,
    );
  }
  return result;
}

class _Mentions extends RecursiveVisitor {
  final Set<Reference> wanted;
  bool found = false;
  /// By name and place as well: after a compilation with errors a library can
  /// still refer to the object of an earlier version.
  late final Set<String> _places = {
    for (Reference r in wanted)
      if (r.node case Member member) _place(member),
  };
  _Mentions(this.wanted);
  static String _place(Member m) =>
      '${m.enclosingLibrary.importUri} ${m.enclosingClass?.name} '
      '${m.name.text}';
  @override
  void defaultMemberReference(Member node) {
    if (_places.contains(_place(node)) ||
        wanted.contains(node.reference) ||
        node is Field &&
            (wanted.contains(node.fieldReference) ||
                wanted.contains(node.getterReference))) {
      found = true;
    }
  }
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
    List<String> pieces = name.split(r'$')
      ..sort((a, b) => b.length - a.length);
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

class NarrowReload {
  /// Only for the test of the test: the rule to leave out.
  static String? broken;

  /// Declarations as the libraries that were not recompiled know them.
  final Map<Uri, Declarations> before = {};
  final Set<Reference> _constants = {};
  String? wide;

  /// What the last compilation left behind with errors.
  final Set<Uri> redo = {};

  void remember(Library library) {
    before[library.importUri] ??= declarationsOf(library);
  }

  /// The libraries of [others] that have to be recompiled because of what
  /// changed in [compiled]. Sets [wide] if that cannot be said.
  List<Library> next(
    Iterable<Library> compiled,
    Iterable<Library> others,
    Uint8List? Function(Uri fileUri) sourceOf,
  ) {
    _Names names = new _Names();
    _Names usedNames = new _Names();
    Set<Reference> used = {};
    Set<Class> classes = {};
    Set<Library> exported = {};
    Set<Class> constantClasses = {};
    bool any = false;
    void changed(
      Library library,
      String key,
      Declaration d,
      bool comesOrGoes, {
      Declaration? was,
    }) {
      any = true;
      if (d.header) {
        wide = '$key in ${library.importUri}';
        return;
      }
      if (d.cls != null) classes.add(d.cls!);
      if (d.constant != null) _constants.add(d.constant!);
      if (was?.constant != null) _constants.add(was!.constant!);
      if (comesOrGoes && !d.member) exported.add(library);
      String name = d.name;
      if (name.startsWith('new ')) {
        names.add('new');
        name = name.substring(4);
        constantClasses.add(d.cls!);
      }
      if (name.contains('|')) {
        name = name.substring(name.lastIndexOf('|') + 1);
        name = name.substring(name.lastIndexOf('#') + 1);
      }
      if (name.startsWith('_')) return;
      if (!_identifier.hasMatch(name) || _implicit.contains(name)) {
        wide = '$key in ${library.importUri}';
        return;
      }
      // The value of a constant is folded into its users, so only its name
      // finds them; the same for a name that was not there before.
      if (was == null || was.references.isEmpty || d.references.isEmpty) {
        names.add(name);
      } else {
        usedNames.add(name);
        used.addAll(d.references);
        // After a compilation with errors the two can be different objects.
        used.addAll(was.references);
      }
    }

    Map<Library, Declarations> known = new Map.identity();
    for (Library library in compiled) {
      Declarations? old = before.remove(library.importUri);
      if (old == null) {
        // A library that was not there before, or a whole recompile.
        continue;
      }
      Declarations now = declarationsOf(library);
      now.forEach((String key, Declaration d) {
        Declaration? was = old[key];
        if (was == null) {
          changed(library, key, d, true);
        } else if (was.text != d.text) {
          if (key.startsWith('class ')) {
            wide = '$key in ${library.importUri}';
          }
          changed(library, key, d, false, was: was);
        }
      });
      old.forEach((String key, Declaration d) {
        if (!now.containsKey(key)) changed(library, key, d, true, was: d);
      });
      known[library] = now;
    }
    // Constant constructors whose value hangs on a changed constant, over all
    // that was compiled: a class may be looked at before the one it extends.
    if (_constants.isNotEmpty && broken != 'constants') {
      bool more = true;
      while (more) {
        more = false;
        known.forEach((Library library, Declarations now) {
          for (Class c in library.classes) {
            for (Constructor k in c.constructors) {
              if (!k.isConst || _constants.contains(k.reference)) continue;
              _Mentions mentions = new _Mentions(_constants);
              for (Initializer i in k.initializers) {
                i.accept(mentions);
              }
              for (Field f in c.fields) {
                if (f.isInstanceMember) f.initializer?.accept(mentions);
              }
              if (!mentions.found) continue;
              more = true;
              String key = '${c.name}.new.${k.name.text}';
              changed(library, key, now[key]!, false);
            }
            for (Procedure p in c.procedures) {
              if (!p.isConst || _constants.contains(p.reference)) continue;
              Reference? target =
                  p.function.redirectingFactoryTarget?.targetReference;
              if (target == null || !_constants.contains(target)) continue;
              more = true;
              String key = '${c.name}.${p.kind.index}.${p.name.text}';
              changed(library, key, now[key]!, false);
              if (p.name.text.isEmpty) {
                names.add('new');
                names.add(c.name);
              }
            }
          }
        });
      }
    }
    if (!any || wide != null) return const [];

    Map<Class, bool> below = new Map.identity();
    Set<Reference> wanted = {for (Class c in classes) c.reference};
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

    for (Library library in others) {
      for (Typedef t in library.typedefs) {
        DartType? type = t.type;
        if (type is InterfaceType &&
            constantClasses.any((c) => c.reference == type.classReference)) {
          names.add(t.name);
        }
      }
    }
    Set<Library> exporters = {...exported};
    if (exported.isNotEmpty) {
      bool more = true;
      while (more) {
        more = false;
        for (Library library in others) {
          if (exporters.contains(library)) continue;
          for (LibraryDependency d in library.dependencies) {
            if (!d.isExport) continue;
            Uri uri = d.importedLibraryReference.asLibrary.importUri;
            if (exporters.any((e) => e.importUri == uri)) {
              exporters.add(library);
              more = true;
              break;
            }
          }
        }
      }
    }
    return [
      for (Library library in others)
        if (exporters.contains(library) ||
            broken != 'subtypes' &&
                classes.isNotEmpty &&
                library.classes.any(isBelow) ||
            broken != 'names' && _mentions(library, names, sourceOf) ||
            broken != 'used' &&
                used.isNotEmpty &&
                _mentions(library, usedNames, sourceOf) &&
                _refersTo(library, used))
          library,
    ];
  }

  bool _refersTo(Library library, Set<Reference> wanted) {
    _Mentions mentions = new _Mentions(wanted);
    library.accept(mentions);
    return mentions.found;
  }

  bool _mentions(
    Library library,
    _Names names,
    Uint8List? Function(Uri fileUri) sourceOf,
  ) {
    Uint8List? source = sourceOf(library.fileUri);
    if (source == null || source.isEmpty || names.isIn(source)) return true;
    for (LibraryPart part in library.parts) {
      Uint8List? source = sourceOf(library.fileUri.resolve(part.partUri));
      if (source == null || source.isEmpty || names.isIn(source)) return true;
    }
    return false;
  }
}
