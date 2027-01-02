/// Recompiles only the libraries that can notice an edit.
///
/// The stock compiler compiles an edited library and, when more than the
/// bodies of its functions changed, every library that imports it, directly or
/// not. Here the edited library is compiled alone, what it declares is compared
/// with what the others know of it, and only those follow that can notice a
/// difference. They are compared in the same way, round after round, until
/// nothing that a library declares has changed.
///
/// ## What counts as a change
///
/// Everything in the kernel of a declaration. The other libraries are compiled
/// against the kernel of this one, never against its source, so what is not in
/// the kernel cannot matter to them. Only the following is left out, each for
/// its reason. Whatever is not in this list counts, also what nobody thought
/// of: [_Kernel] is the SDK's writer of kernel files with just these gaps, and
/// [_declarationsOf] takes from a library, a class and a member all that a
/// kernel file has of them in the format [_formats]. With another format every
/// edit is the stock compiler's, until somebody has looked at what is new.
///
/// * Offsets and the URIs of files. They say where something is, and errors in
///   another library are about that library's places.
/// * The body of a function or of a constructor that is not constant, and the
///   initializers of such a constructor. Whoever calls it sees its type, which
///   is written down and is never found out from the body. Two cases do look
///   inside: a constant is evaluated from the body of a constant constructor,
///   which is therefore compared; and the VM's kernel copies the members of a
///   mixin, so who applies one always follows ([together]).
/// * The initializer of a field that is not constant. The type found out from
///   it is part of the field and is compared, and so is whether there is one.
///   A constant constructor puts the initializers of its class into its
///   constants; they are compared as a part of that constructor.
/// * The export list of a library. It names declarations of other libraries,
///   and a change there is a change of those.
/// * The errors and warnings of a library: they are reported with it.
///
/// ## Who notices a changed declaration
///
/// * Whose source contains its name. Nobody reaches a declaration without its
///   name but by the ways below, or by a name that the language looks up itself
///   ([_implicit]). Nobody else can write a private name.
///
///   Many classes share the names of their members, so there is one exception:
///   the member was there before, nothing but its type changed, and each place
///   of the name in the source is known to mean another declaration
///   ([_Meanings]). None of these places can mean this one now. What is found
///   for a name hangs on the names, the kinds and the order of the supertypes,
///   which are the same; only where a class has the name from two sides does it
///   hang on the types, and there is no exception for that ([_fromTwoSides]).
/// * Who has the class of it among the supertypes of a class or an extension
///   type: it inherits the declaration, or has to agree with it, without a
///   word.
/// * Who exports its library: it may have to name it in its export list.
/// * Who applies a mixin of its library, see above.
/// * Who imports it in a circle, if what they declare can hang on each other in
///   both directions ([_Source]): these are compiled together.
///
/// A kind of change that has no rule here, in the header of a class or in an
/// import for instance, sets [NarrowReload.wide], and the edit is compiled as
/// the stock compiler does it. So does what hangs on which libraries are
/// compiled together ([NarrowReload._hidesHalf]), and a declaration that got
/// another [Reference] than it had. In doubt the answer is wide: a needless
/// compilation costs time, a missing one is a wrong program.
///
/// Should a rule be wrong all the same, a hot restart puts it right: it
/// compiles what was left out since the last one, see [NarrowReload.start].
///
/// This file is ours and is shared by all Dart lines. What the SDK of a line
/// has to call is in `patches/<line>`.
library;

import 'dart:convert' show utf8;
import 'dart:io' show stderr;
import 'dart:typed_data';

import 'package:_fe_analyzer_shared/src/messages/codes.dart'
    show DiagnosticMessageFromJson;
import 'package:_fe_analyzer_shared/src/messages/severity.dart'
    show CfeSeverity;
import 'package:_fe_analyzer_shared/src/scanner/scanner.dart' show Token, scan;
import 'package:kernel/ast.dart';
import 'package:kernel/binary/ast_to_binary.dart';
import 'package:kernel/binary/tag.dart' show Tag;
import 'package:kernel/reference_from_index.dart';
import 'package:kernel/util/graph.dart';

/// The formats of kernel files that [_declarationsOf] knows.
const Set<int> _formats = const {138};

/// Names the language looks up without writing them: no search finds who uses
/// them, so a change of one is wide. Operators are too, see [_identifier].
const Set<String> _implicit = const {
  'call', 'iterator', 'moveNext', 'current', 'hashCode', 'noSuchMethod', //
  'index', 'values', 'then', 'listen', 'toString', 'length', 'sublist',
  'containsKey',
};

final RegExp _identifier = new RegExp(r'^[A-Za-z0-9_$]+$');

/// What other libraries can see of one declaration.
class _Declaration {
  /// Everything they can see. Equal text is an unchanged declaration.
  final String text;
  final String name;

  /// Of a member, everything but its type. If that is the same, whoever found
  /// another declaration of this name does not find this one now.
  final String? shape;

  /// The class it is, or is a member of.
  final Class? cls;

  /// Set if its value is copied into its users, or where a factory redirects.
  final Member? constant;

  /// Set if it can be torn off in a constant.
  final Reference? tearOff;

  /// What a user of a member refers to.
  final List<Reference> references;

  /// Whether a change of it is for everybody: no rule covers it.
  final bool header;

  _Declaration(
    this.text,
    this.name, {
    this.shape,
    this.cls,
    this.constant,
    this.tearOff,
    this.references = const [],
    this.header = false,
  });
}

typedef _Declarations = Map<String, _Declaration>;

/// Writes declarations as a kernel file has them, but for what cannot matter to
/// another library. The first comment says what that is, and why.
class _Kernel extends BinaryPrinter {
  final BytesBuilder _bytes = new BytesBuilder(copy: false);
  final Map<Constant, int> _constants = {};
  TreeNode? _hidden;

  /// Equal numbers stand for equal strings only with the same [strings].
  _Kernel(StringIndexer strings)
    : super(
        const _Nowhere(),
        stringIndexer: strings,
        includeOffsets: false,
        newVariableIndexerForTesting: _Variables.new,
      );

  /// What [write] writes, as text.
  String text(void Function() write) {
    _constants.clear();
    enterScope(memberScope: true);
    write();
    leaveScope(memberScope: true);
    return new String.fromCharCodes(_bytes.takeBytes());
  }

  /// [function] without its body, unless it is [visible].
  void writeFunction(FunctionNode function, {required bool visible}) {
    _hidden = visible ? null : function.body;
    writeFunctionNode(function);
    _hidden = null;
  }

  @override
  void writeOptionalNode(Node? node) => node != null && identical(node, _hidden)
      ? writeByte(1)
      : super.writeOptionalNode(node);

  // Which variables the closures of a body hold.
  @override
  void writeScopeSize(Scope? scope) {}
  @override
  void writeOptionalScope(Scope? scope) {}
  @override
  void writeOptionalCapturedContexts(List<VariableContext>? contexts) {}

  @override
  void writeUriReference(Uri uri) {}
  @override
  int getBufferOffset() => 0;

  @override
  void writeByte(int byte) => _bytes.addByte(byte);
  @override
  void writeBytes(List<int> bytes) => _bytes.add(bytes);
  @override
  void writeUInt30(int value) {
    for (; value >= 128; value >>= 7) {
      _bytes.addByte(value & 127 | 128);
    }
    _bytes.addByte(value);
  }

  @override
  void writeUInt32(int value) => writeUInt30(value);
  @override
  void writeDouble(double value) =>
      _bytes.add(new Uint8List.sublistView(new Float64List.fromList([value])));

  @override
  void visitSupertype(Supertype node) => writeNode(node.asInterfaceType);

  /// A constant with all that is in it, once in each declaration. Whether two
  /// equal ones are also identical hangs on what was compiled together.
  @override
  void writeConstantReference(Constant constant) {
    int? known = _constants[constant];
    writeUInt30(known ?? _constants.length);
    if (known != null) return;
    _constants[constant] = _constants.length;
    writeConstantTableEntry(constant);
  }

  @override
  void writeLibraryDependencyReference(LibraryDependency node) =>
      writeStringReference(node.name ?? '');

  @override
  void writeNonNullReference(Reference reference) => _write(reference);
  @override
  void writeNullAllowedReference(Reference? reference) => _write(reference);
  @override
  void writeNonNullCanonicalNameReference(Reference reference) =>
      _write(reference);
  @override
  void writeNullAllowedCanonicalNameReference(Reference? reference) =>
      _write(reference);

  /// The way to a declaration from the URI of its library: two libraries can
  /// have the same name.
  void _write(Reference? reference) {
    NamedNode? node = reference?.node;
    if (node is Library) return writeStringReference('${node.importUri}');
    if (node == null)
      return writeStringReference('${reference?.canonicalName}');
    _write((node.parent as NamedNode?)?.reference);
    switch (node) {
      case Member():
        writeByte(
          node is Procedure
              ? node.kind.index
              : node is Constructor
              ? 10
              : reference == (node as Field).setterReference
              ? 11
              : 12,
        );
        writeName(node.name);
      case Class():
        writeStringReference(node.name);
      case Typedef():
        writeStringReference(node.name);
      case Extension():
        writeStringReference(node.name);
      case ExtensionTypeDeclaration():
        writeStringReference(node.name);
      default:
        throw new StateError('a reference to ${node.runtimeType}');
    }
  }
}

/// Numbers that are not used again: the initializers of a constructor come
/// after the scope of its parameters, and use them.
class _Variables extends VariableIndexer {
  @override
  void declare(Variable node) => (index ??= {})[node] = index!.length;
}

_Declarations _declarationsOf(Library library, StringIndexer strings) {
  _Declarations result = {};
  _Kernel kernel = new _Kernel(strings);
  void add(
    String key,
    String name,
    void Function() write, {
    void Function()? shape,
    Class? cls,
    Member? constant,
    Reference? tearOff,
    List<Reference> references = const [],
    bool header = false,
  }) {
    // Two with one key, as in a library with errors: nothing is known of them.
    _Declaration? twin = result[key];
    String? outside = shape == null ? null : kernel.text(shape);
    result[key] = new _Declaration(
      '${twin?.text ?? ''}${outside ?? ''}${kernel.text(write)}',
      name,
      shape: outside,
      cls: cls,
      constant: constant,
      tearOff: tearOff,
      references: references,
      header: header || twin != null,
    );
  }

  String keyOf(Name name) => name.isPrivate && name.library != library
      ? '${name.text} of ${name.library?.importUri}'
      : name.text;

  add('library', '', header: true, () {
    kernel.writeByte(library.flags);
    kernel.writeUInt30(library.languageVersion.major);
    kernel.writeUInt30(library.languageVersion.minor);
    kernel.writeStringReference(library.name ?? '');
    kernel.writeAnnotationList(library.annotations);
    kernel.writeList(library.dependencies, kernel.writeLibraryDependency);
    kernel.writeList(library.parts, kernel.writeLibraryPart);
  });

  // What an extension says of a member is a part of that member.
  Set<Reference> topLevel = {
    for (Procedure p in library.procedures) p.reference,
    for (Field f in library.fields) f.fieldReference,
  };
  Map<Reference, void Function()> described = {};
  void describe(
    List<void Function()> rest,
    Name name,
    int kind,
    int flags,
    Reference? member,
    Reference? tearOff,
  ) {
    void write() {
      kernel.writeName(name);
      kernel.writeByte(kind);
      kernel.writeByte(flags);
      kernel.writeNullAllowedReference(tearOff);
    }

    topLevel.contains(member) && !described.containsKey(member)
        ? described[member!] = write
        : rest.add(() {
            write();
            kernel.writeNullAllowedReference(member);
          });
  }

  void writeShape(Procedure p) {
    kernel.writeByte(p.kind.index);
    kernel.writeByte(p.stubKind.index);
    kernel.writeUInt30(p.flags);
    kernel.writeName(p.name);
    kernel.writeAnnotationList(p.annotations);
    kernel.writeNullAllowedReference(p.stubTargetReference);
    kernel.writeOptionalNode(p.signatureType);
    described[p.reference]?.call();
  }

  void writeFunction(Procedure p) =>
      kernel.writeFunction(p.function, visible: p.isConst);

  void members(
    Iterable<Procedure> procedures,
    Iterable<Field> fields, [
    Class? cls,
  ]) {
    String prefix = cls == null ? '' : '${cls.name}.';
    for (Procedure p in procedures) {
      add(
        '$prefix${p.kind.index}.${keyOf(p.name)}',
        p.isFactory && p.name.text.isEmpty ? 'new ${cls!.name}' : p.name.text,
        () => writeFunction(p),
        shape: () => writeShape(p),
        cls: cls,
        constant: p.isConst || p.function.redirectingFactoryTarget != null
            ? p
            : null,
        tearOff:
            p.isStatic &&
                (p.kind == ProcedureKind.Method ||
                    p.kind == ProcedureKind.Factory)
            ? p.reference
            : null,
        references: [p.reference],
      );
    }
    for (Field f in fields) {
      add(
        '${prefix}field.${keyOf(f.name)}',
        f.name.text,
        () {
          kernel.writeNode(f.type);
          f.isConst
              ? kernel.writeOptionalNode(f.initializer)
              : kernel.writeByte(f.initializer == null ? 0 : 1);
        },
        shape: () {
          kernel.writeUInt30(f.flags);
          // A `late final` field has a setter only without an initializer.
          kernel.writeByte(f.hasSetter ? 1 : 0);
          kernel.writeName(f.name);
          kernel.writeAnnotationList(f.annotations);
          described[f.fieldReference]?.call();
        },
        cls: cls,
        constant: f.isConst ? f : null,
        references: [f.fieldReference, f.getterReference, ?f.setterReference],
      );
    }
  }

  for (Extension e in library.extensions) {
    List<void Function()> rest = [];
    for (ExtensionMemberDescriptor d in e.memberDescriptors) {
      describe(
        rest,
        d.name,
        d.kind.index,
        d.flags,
        d.memberReference,
        d.tearOffReference,
      );
    }
    add('extension ${e.name}', e.name, header: true, () {
      kernel.writeByte(e.flags);
      kernel.writeAnnotationList(e.annotations);
      kernel.enterScope(typeParameters: e.typeParameters);
      kernel.writeNodeList(e.typeParameters);
      kernel.writeNode(e.onType);
      kernel.leaveScope(typeParameters: e.typeParameters);
      kernel.writeList(rest, (write) => write());
    });
  }
  for (ExtensionTypeDeclaration e in library.extensionTypeDeclarations) {
    List<void Function()> rest = [];
    for (ExtensionTypeMemberDescriptor d in e.memberDescriptors) {
      describe(
        rest,
        d.name,
        d.kind.index,
        d.flags,
        d.memberReference,
        d.tearOffReference,
      );
    }
    add('extension type ${e.name}', e.name, header: true, () {
      kernel.writeByte(e.flags);
      kernel.writeAnnotationList(e.annotations);
      kernel.enterScope(typeParameters: e.typeParameters);
      kernel.writeNodeList(e.typeParameters);
      kernel.writeNode(e.declaredRepresentationType);
      kernel.writeStringReference(e.representationName);
      kernel.writeNodeList(e.implements);
      kernel.writeList(e.procedures, (Procedure p) {
        writeShape(p);
        writeFunction(p);
      });
      kernel.leaveScope(typeParameters: e.typeParameters);
      kernel.writeList(rest, (write) => write());
    });
  }
  members(library.procedures, library.fields);
  for (Class c in library.classes) {
    kernel.enterScope(typeParameters: c.typeParameters);
    add(
      'class ${c.name}',
      c.name,
      () {
        kernel.writeUInt30(c.flags);
        kernel.writeAnnotationList(c.annotations);
        kernel.writeNodeList(c.typeParameters);
        kernel.writeOptionalNode(c.supertype);
        kernel.writeOptionalNode(c.mixedInType);
        kernel.writeNodeList(c.implementedTypes);
        // Who switches over an enum names some of its elements, not all.
        kernel.writeList([
          for (Field f in c.fields)
            if (f.isEnumElement) f.name,
        ], kernel.writeName);
      },
      cls: c,
      // Who switches over the sealed class need not name this one.
      header: c.supers.any(
        (s) => s.classNode.isSealed && s.classNode.enclosingLibrary == library,
      ),
    );
    members(c.procedures, c.fields, c);
    for (Constructor k in c.constructors) {
      add(
        '${c.name}.new.${keyOf(k.name)}',
        k.name.text.isEmpty ? 'new ${c.name}' : k.name.text,
        () {
          kernel.writeByte(k.flags);
          kernel.writeName(k.name);
          kernel.writeAnnotationList(k.annotations);
          kernel.writeFunction(k.function, visible: k.isConst);
          if (!k.isConst) return;
          kernel.writeNodeList(k.initializers);
          for (Field f in c.fields) {
            if (!f.isInstanceMember) continue;
            kernel.writeName(f.name);
            kernel.writeOptionalNode(f.initializer);
          }
        },
        cls: c,
        constant: k.isConst ? k : null,
        tearOff: k.reference,
      );
    }
    kernel.leaveScope(typeParameters: c.typeParameters);
  }
  for (Typedef t in library.typedefs) {
    add('typedef ${t.name}', t.name, () {
      kernel.writeAnnotationList(t.annotations);
      kernel.enterScope(typeParameters: t.typeParameters, variableScope: true);
      kernel.writeNodeList(t.typeParameters);
      kernel.writeNode(t.type!);
      kernel.leaveScope(typeParameters: t.typeParameters, variableScope: true);
    });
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
/// values of constants, of parameters and of annotations, and what makes up the
/// value of a constant constructor.
void _visitConstants(Library library, Visitor visitor) {
  void members(Iterable<Member> members) {
    for (Member member in members) {
      FunctionNode? function = member.function;
      for (Variable p in [
        ...?function?.positionalParameters,
        ...?function?.namedParameters,
      ]) {
        (p as FunctionParameter).defaultValue?.accept(visitor);
      }
      member.annotations.forEach((Expression e) => e.accept(visitor));
      _visitValue(member, visitor);
    }
  }

  members(library.procedures);
  members(library.fields);
  for (Class c in library.classes) {
    members(c.procedures);
    members(c.fields);
    members(c.constructors);
  }
}

/// What refers to the value of [member].
Reference _valueOf(Member member) =>
    member is Field ? member.getterReference : member.reference;

/// Visits what a constant is evaluated from, if [member] is constant.
void _visitValue(Member member, Visitor visitor) {
  switch (member) {
    case Constructor(isConst: true):
      for (Initializer i in member.initializers) {
        i.accept(visitor);
      }
      for (Field f in member.enclosingClass.fields) {
        if (f.isInstanceMember) f.initializer?.accept(visitor);
      }
    case Procedure(isConst: true):
      member.function.body?.accept(visitor);
    case Field(isConst: true):
      member.initializer?.accept(visitor);
    default:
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

/// Whether a tree uses one of [wanted].
class _Mentions extends RecursiveVisitor {
  final Set<Reference> wanted;
  bool found = false;
  _Mentions(this.wanted);
  @override
  void defaultMemberReference(Member node) {
    if (wanted.contains(node.reference) ||
        node is Field && wanted.contains(node.getterReference)) {
      found = true;
    }
  }
}

/// Whether each place where one of some names stands in the source is known to
/// mean something else than [wanted]. That is so if the kernel has a node at
/// that place which says what the name means there. It has none for a constant,
/// which is only a value there, or for code that was left out because it cannot
/// run.
class _Meanings extends _Mentions {
  /// By file, the places for which no other meaning was found yet.
  final Map<Uri, Map<int, String>> places;
  Map<int, String>? _here;
  _Meanings(super.wanted, this.places);

  bool get allOther => !found && places.values.every((here) => here.isEmpty);

  @override
  void defaultNode(Node node) {
    if (found) return;
    Map<int, String>? outside = _here;
    if (node is FileUriNode) _here = places[node.fileUri];
    if (node is TreeNode) {
      String? name = _here?[node.fileOffset];
      if (name != null && name == _nameOf(node)) _here!.remove(node.fileOffset);
    }
    super.defaultNode(node);
    _here = outside;
  }

  /// The name that [node] gives a meaning to, or that it declares. One of
  /// [wanted] is found by what the node refers to.
  static String? _nameOf(TreeNode node) => switch (node) {
    InstanceGet() => node.name.text,
    InstanceSet() => node.name.text,
    InstanceTearOff() => node.name.text,
    InstanceInvocation() => node.name.text,
    InstanceGetterInvocation() => node.name.text,
    SuperPropertyGet() => node.name.text,
    SuperPropertySet() => node.name.text,
    SuperMethodInvocation() => node.name.text,
    DynamicGet() => node.name.text,
    DynamicSet() => node.name.text,
    DynamicInvocation() => node.name.text,
    StaticGet() => _sourceName(node.target.name.text),
    StaticSet() => _sourceName(node.target.name.text),
    StaticInvocation() => _sourceName(node.target.name.text),
    VariableGet() => node.variable.cosmeticName,
    VariableSet() => node.variable.cosmeticName,
    LocalFunctionInvocation() => node.variable.cosmeticName,
    Variable() => node.cosmeticName,
    NamedExpression() => node.name,
    Member() => _sourceName(node.name.text),
    _ => null,
  };
}

/// Finds whole identifiers in source bytes. `$` splits, so that the name in
/// an interpolation is found.
class _Names {
  final List<Uint8List> names = [];
  final Uint8List starts = new Uint8List(256);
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
    if (pieces.first.isNotEmpty) starts[pieces.first.codeUnitAt(0)] = 1;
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
      if (starts[c] == 0) continue;
      search:
      for (Uint8List name in names) {
        if (name.length != i - start) continue;
        for (int k = 0; k < name.length; k++) {
          if (name[k] != source[start + k]) continue search;
        }
        return true;
      }
    }
    return false;
  }
}

/// Where one of [names] stands in the code of [source]; not in its comments and
/// strings.
Map<int, String> _placesOf(Set<String> names, Uint8List source) {
  Map<int, String> places = {};
  for (Token t = scan(source).tokens; !t.isEof; t = t.next!) {
    if (t.isKeywordOrIdentifier && names.contains(t.lexeme)) {
      places[t.offset] = t.lexeme;
    }
  }
  return places;
}

/// A declaration whose type or value is found out from others: a field, a
/// constructor or a typedef. Everything else has its type written down, or gets
/// it from a supertype, where it has the same name.
///
/// `final a = b;` in one library and `final b = a;` in another is an error, and
/// so are two constants like that. But compiled one after the other each finds
/// a type or a value for the other from before the edit, so the error is
/// missed, or the rounds never end. Without such a circle the order does not
/// matter: the rounds end with what one compilation of all would have given.
///
/// To be sure, each name in the text is taken to mean every declaration of
/// that name.
class _Source {
  final Library library;
  final Set<String> names;
  final Set<String> words = {};
  List<_Source> others = const [];
  _Source(this.library, this.names);

  bool has(Set<String> wanted) =>
      names.any(wanted.contains) || words.any(wanted.contains);
}

class _Sources implements Graph<_Source> {
  @override
  final List<_Source> vertices = [];
  final Uint8List? Function(Uri fileUri) _sourceOf;
  final Map<Uri, String?> _texts = {};

  /// Whether the source of something could not be read.
  bool unknown = false;

  _Sources(List<Library> libraries, this._sourceOf) {
    for (Library library in libraries) {
      _addLibrary(library);
    }
    Map<String, List<_Source>> named = {};
    for (_Source s in vertices) {
      for (String name in s.names) {
        (named[name] ??= []).add(s);
      }
    }
    for (_Source s in vertices) {
      s.others = [for (String word in s.words) ...?named[word]];
    }
  }

  @override
  Iterable<_Source> neighborsOf(_Source source) => source.others;

  void _addLibrary(Library library) {
    void field(Field f, [Class? cls]) {
      if (f.initializer == null) return;
      _Source s = new _Source(library, {_sourceName(f.name.text)});
      vertices.add(s);
      f.isEnumElement
          ? _read(s, f.fileUri, cls!.fileOffset, cls.fileEndOffset)
          : _read(s, f.fileUri, f.fileOffset, f.fileEndOffset);
    }

    void constant(Procedure p, Set<String> names) {
      if (!p.isConst) return;
      _Source s = new _Source(library, names);
      vertices.add(s);
      _read(s, p.fileUri, p.fileStartOffset, p.fileEndOffset);
    }

    library.fields.forEach(field);
    for (Procedure p in library.procedures) {
      // A constructor of an extension type is `E|constructor#name`.
      Set<String> names = {'new'};
      _addWords(p.name.text, 0, p.name.text.length, names);
      constant(p, names);
    }
    for (Class c in library.classes) {
      for (Field f in c.fields) {
        field(f, c);
      }
      Set<String> names(Name name) => {
        c.name,
        name.text.isEmpty ? 'new' : name.text,
      };
      for (Procedure p in c.procedures) {
        constant(p, names(p.name));
      }
      for (Constructor k in c.constructors) {
        _Source s = new _Source(library, names(k.name));
        vertices.add(s);
        // `this.a` and `super.a` take their types from elsewhere.
        for (Variable p in [
          ...k.function.positionalParameters,
          ...k.function.namedParameters,
        ]) {
          s.words.add(p.cosmeticName ?? '');
        }
        for (Class? above = c.superclass; above != null;) {
          s.words.add(above.name);
          above = above.isAnonymousMixin ? above.superclass : null;
        }
        if (!k.isConst) continue;
        _read(s, k.fileUri, k.startFileOffset, k.fileEndOffset);
        for (Field f in c.fields) {
          if (f.isInstanceMember) s.words.add(_sourceName(f.name.text));
        }
      }
    }
    for (Typedef t in library.typedefs) {
      _Source s = new _Source(library, {t.name});
      vertices.add(s);
      _read(s, t.fileUri, t.fileOffset, -1);
    }
  }

  /// Takes the words of a declaration, up to a `;` if its end is not known.
  void _read(_Source s, Uri fileUri, int start, int end) {
    String? text = _texts.putIfAbsent(fileUri, () {
      Uint8List? source = _sourceOf(fileUri);
      return source == null || source.isEmpty
          ? null
          : utf8.decode(source, allowMalformed: true);
    });
    if (text == null || start < 0 || start >= text.length) {
      unknown = true;
      return;
    }
    if (end <= start) end = text.indexOf(';', start);
    if (end < 0 || end >= text.length) end = text.length - 1;
    _addWords(text, start, end + 1, s.words);
  }
}

void _addWords(String text, int start, int end, Set<String> words) {
  for (int i = start; i < end; i++) {
    int from = i;
    while (i < end && _isPart(text.codeUnitAt(i))) {
      i++;
    }
    if (i > from) words.add(text.substring(from, i));
  }
}

bool _isPart(int c) => c < 128 && _Names.part[c] != 0;

/// A library as those know it that were not recompiled since.
class _Known {
  final Library library;
  final _Declarations declarations;
  _Known(this.library, StringIndexer strings)
    : declarations = _declarationsOf(library, strings);
}

/// The rounds of one incremental compiler. [start] begins an edit; after each
/// compilation [again] says whether there is another round.
class NarrowReload {
  /// Every rule, for the test: it leaves out each of them and has to notice.
  static const List<String> rules = const [
    'subtypes', 'names', 'constants', 'tear-offs', 'exports', 'mixins', //
    'circle', 'class', 'header', 'implicit', 'unused',
    'halves', 'identity', 'twins',
  ];

  /// Only for the test: one of [rules] to leave out, or `throw`, or `throw`
  /// and how many calls of the compiler to this class go well before one in
  /// the same edit throws.
  static String? broken;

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
  int _calls = 0;

  /// Whether [together] took part in this round.
  bool _narrowed = false;

  /// Libraries as the others know them, until they are compared.
  final Map<Uri, _Known> _before = {};

  StringIndexer _strings = new StringIndexer();

  /// The constants and constant constructors that changed in this edit, with
  /// the last round in which they did.
  final Map<Reference, int> _constants = {};

  /// What can be torn off and has changed in this edit.
  final Set<Reference> _tearOffs = {};

  /// Libraries whose last compilation had errors.
  final Set<Uri> _errors = {};

  /// Those of them that the coming compilation compiles again. One that it
  /// does not compile is not in the program any more.
  final Set<Uri> _askedAgain = {};

  /// What an edit with errors left behind: compiled, but not compared.
  final Set<Uri> _unfinished = {};

  /// Libraries of this edit that hang on each other in a circle. Until its end
  /// each of them is compiled with the others: two circles could ask for each
  /// other for ever, if compiling the one brings a part of the other.
  final List<Set<Uri>> _circles = [];

  /// Whether more than the bodies of functions may have changed.
  bool _outline = false;

  /// The names of all that changed in this edit, and the words of the new lines
  /// in the outlines of the edited libraries.
  final Set<String> _words = {};

  /// Edited libraries since the last full compilation for which the stock
  /// compiler would have compiled everything above them, and we did not.
  final Set<Uri> _owed = {};

  /// Those of them that only this edit has added.
  final Set<Uri> _owedNow = {};

  /// Compiled as the stock compiler does it since, but the program may still be
  /// rejected. Then the one before it is back, which lacks them.
  final Set<Uri> _paid = {};

  final Map<Library, _Offer> _offers = new Map.identity();

  /// How often each text of a declaration came up in this edit.
  final Map<(Uri, String, String), int> _texts = {};

  /// What the coming declarations get their references from.
  final List<_Index> _indexes = [];

  List<Library> _compiled = const [];
  Map<Uri, Library> _others = {};

  /// Begins an edit, or a compilation that gives the whole program, as a hot
  /// restart asks for, and that is the stock compiler's: not [narrow].
  ///
  /// Such a one also compiles what was left out since the last one. So whatever
  /// our rules may have missed, after a restart the program is the one that the
  /// stock compiler would have made.
  void start({required bool narrow}) {
    narrow = narrow && _formats.contains(Tag.BinaryFormatVersion);
    _active = narrow;
    if (narrow) _used = true;
    wide = null;
    _wideNext = false;
    _round = _calls = 0;
    _indexes.clear();
    _constants.clear();
    _tearOffs.clear();
    _circles.clear();
    _offers.clear();
    _texts.clear();
    _outline = false;
    _words.clear();
    _owedNow.clear();
    if (_unfinished.isEmpty) {
      _before.clear();
      _strings = new StringIndexer();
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
    if (narrow || _owed.isEmpty) return;
    _goWide('a full compilation after edits');
    _owed.forEach(_invalidate);
    _pay();
  }

  /// Gives all in [program] its canonical names anew, whatever a compilation
  /// that was given up has left of them.
  static void nameAgain(Component program) {
    for (Library library in program.libraries) {
      if (library.importUri.isScheme('dart')) continue; // Is never compiled.
      for (NamedNode node in _nodesOf(library)) {
        node.reference.canonicalName = null;
        if (node is Class) node.dirty = true;
        if (node is! Field) continue;
        node.fieldReference.canonicalName = null;
        node.getterReference.canonicalName = null;
        node.setterReference?.canonicalName = null;
      }
      program.root.removeChild('${library.importUri}');
      library.ensureCanonicalNames(program.root);
    }
  }

  static Iterable<NamedNode> _nodesOf(Library library) => [
    library,
    ...library.members,
    for (Class c in library.classes) ...[c, ...c.members],
    ...library.typedefs,
    ...library.extensions,
    for (ExtensionTypeDeclaration e in library.extensionTypeDeclarations) ...[
      e,
      ...e.procedures,
    ],
  ];

  void _pay() {
    _paid.addAll(_owed);
    _owed.clear();
  }

  /// To be told when the program is accepted: no older one comes back.
  void accepted() => _paid.clear();

  /// The compiler of [before] was given up, and the last accepted program is
  /// back. If [anew], everything was compiled again in its place.
  void continueFrom(NarrowReload before, {required bool anew}) {
    _owed.addAll(before._owed);
    _owed.addAll(before._paid);
    if (anew) _pay();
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

  void _called() {
    if (_active && broken == 'throw ${_calls++}') {
      throw new StateError('broken on purpose');
    }
  }

  void _goWide(String why) {
    wide = why;
    _wideNext = true;
    _active = false;
    _before.clear();
  }

  /// Whether the coming compilation has to be the stock compiler's. Ask once.
  bool takeWide() {
    _called();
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
    _called();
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
    _outline = true;
    for (String line in come) {
      _addWords(line, 0, line.length, _words);
    }
    return true;
  }

  /// The references that the declarations of [library] had, for its next
  /// version: of the version whose declarations the others refer to.
  ///
  /// After an edit with errors that is not the last one: a member that the
  /// edit took away and the next one brings back has to get its old
  /// [Reference] again. With another one the edit would be wide.
  IndexedLibrary indexOf(Library library) {
    _called();
    if (!_active) return new IndexedLibrary(library);
    _Index index = new _Index(_before[library.importUri]?.library ?? library);
    if (broken != 'twins') _indexes.add(index);
    return index;
  }

  /// What has to be compiled together with [edited] in one round. [above] has
  /// all that the stock compiler would compile. Null if that is to be done.
  Set<Library>? together(Set<Library> edited, List<Library> above) {
    _called();
    Set<Uri> uris = {for (Library library in edited) library.importUri};
    Set<Library> more = {};
    void add(Library library) {
      if (uris.add(library.importUri)) more.add(library);
    }

    if (edited.any((Library library) => library.problemsAsJson != null)) {
      _outline = true;
    }
    if (_round == 0 && _outline && broken != 'halves') {
      for (Library library in above) {
        if (!_hidesHalf(library, imports: false)) continue;
        _goWide('${library.importUri} hides half of an export');
        _wideNext = false; // It is this compilation already.
        return null;
      }
    }
    for (int size = -1; size != uris.length;) {
      size = uris.length;
      for (Library library in above) {
        if (uris.contains(library.importUri)) continue;
        // The export list of a library names declarations that may be gone.
        if (_outline && broken != 'exports' && _exportsFrom(library, uris) ||
            broken != 'mixins' && _appliesMixinOf(library, uris) ||
            _circles.any(
              (Set<Uri> c) =>
                  c.contains(library.importUri) && c.any(uris.contains),
            )) {
          add(library);
        }
      }
    }
    for (Library library in edited.followedBy(more)) {
      _before[library.importUri] ??= new _Known(library, _strings);
    }
    _others = {
      for (Library library in above)
        if (!uris.contains(library.importUri)) library.importUri: library,
    };
    // Of bodies alone the stock compiler tells others only if they copy them.
    // This asks for that itself: it has to hold whatever a rule above misses.
    Set<Uri> own = {for (Library library in edited) library.importUri};
    if (_round == 0 &&
        above.any((Library l) => !own.contains(l.importUri)) &&
        (_outline || above.any((Library l) => _appliesMixinOf(l, own)))) {
      _owedNow.addAll(
        edited.map((Library library) => library.importUri).where(_owed.add),
      );
    }
    _narrowed = true;
    return more;
  }

  static bool _exportsFrom(Library library, Set<Uri> uris) =>
      library.dependencies.any(
        (LibraryDependency d) =>
            d.isExport &&
            uris.contains(d.importedLibraryReference.asLibrary.importUri),
      );

  /// Whether [library] exports, or [imports], a library with a setter, and has
  /// the name of it from another side too.
  ///
  /// Of a library that is compiled in the same round the setter and the getter
  /// of a name are hidden each for itself, and of one that is not, both or
  /// none. So what such a name means, and whether it is an error, hangs on what
  /// is compiled together. Of exports the users of [library] see it too.
  bool _hidesHalf(Library library, {required bool imports}) {
    Map<String?, Set<Library>> sides = {};
    for (LibraryDependency d in library.dependencies) {
      if (d.isExport) {
        (sides[' export'] ??= {library}).add(d.targetLibrary);
      } else if (imports) {
        (sides[d.name] ??= {}).add(d.targetLibrary);
      }
    }
    return sides.values.any((Set<Library> libraries) {
      Iterable<_Offer> offers = libraries.map(
        (Library l) => _offers[l] ??= new _Offer(l),
      );
      return offers.any(
        (_Offer a) => a.setters.any(
          (String name) => offers.any(
            (_Offer b) =>
                b.twice.contains(name) ||
                b.owners.containsKey(name) && b.owners[name] != a.owners[name],
          ),
        ),
      );
    });
  }

  /// The VM's kernel copies the members of a mixin into who applies it.
  static bool _appliesMixinOf(Library library, Set<Uri> uris) =>
      library.classes.any(
        (Class c) =>
            (c.isAnonymousMixin || c.isEliminatedMixin) &&
            c.implementedTypes.any(
              (Supertype t) =>
                  uris.contains(t.classNode.enclosingLibrary.importUri),
            ),
      );

  /// To be told when [libraries] have all their declarations, and no bodies.
  ///
  /// Of two members of one name, which is an error, both got the reference that
  /// the one before them had. It leads to the last one, but the first one is in
  /// the library.
  void outlinesBuilt(List<Library> libraries) {
    _called();
    if (!_active || broken == 'twins') return;
    for (_Index index in _indexes) {
      index._given = null;
    }
    _indexes.clear();
    for (Library library in libraries.where(_hasTwins)) {
      library.relink();
      for (Class c in library.classes) {
        c.dirty = true; // Has no canonical names yet.
      }
    }
  }

  /// To be told after every compilation, narrow or not.
  void compiled(List<Library> libraries) {
    _called();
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
    _called();
    if (_compiled.any(_hasTwins)) wide = 'two declarations of one name';
    if (_outline &&
        broken != 'halves' &&
        _compiled.any((Library l) => _hidesHalf(l, imports: true))) {
      wide ??= 'half of a name is hidden';
    }
    if (_round++ == 0 &&
        wide == null &&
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
    Set<Library> next = wide == null ? _next() : const {};
    // In which library of a circle an error is found hangs on the order.
    if (_circles.any((Set<Uri> c) => c.any(_errors.contains))) {
      wide ??= 'errors in a circle';
    }
    if (_round > _mostRounds) wide = 'no end after $_mostRounds rounds';
    if (wide != null) {
      _goWide(wide!);
      // Later the rules may have missed somebody in an earlier round.
      if (_round == 1) _owed.removeAll(_owedNow);
      edited.forEach(_invalidate);
      _compileErrorsAgain();
      return true;
    }
    if (next.isEmpty) return false;
    _outline = true;
    for (Library library in next) {
      _invalidate(library.importUri);
    }
    // An error may come from a library that was not up to date yet.
    _compileErrorsAgain();
    return true;
  }

  static bool _isSame(List<Reference> a, List<Reference> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  /// Whether [library] has a node that its own reference does not lead to.
  static bool _hasTwins(Library library) => _nodesOf(library).any(
    (NamedNode n) =>
        !identical(n.reference.node, n) ||
        n is Field &&
            (!identical(n.getterReference.node, n) ||
                n.hasSetter && !identical(n.setterReference!.node, n)),
  );

  /// The libraries that have to be recompiled because of what changed in
  /// [_compiled]. Sets [wide] if that cannot be said.
  Set<Library> _next() {
    _Names names = new _Names();
    Map<String, Set<Reference>> types = {};
    Set<Class> classes = {};
    Set<Class> constructed = {};
    Set<ExtensionTypeDeclaration> extensionTypes = {};
    bool any = false;
    void changed(
      Library library,
      String key,
      _Declaration d, {
      _Declaration? was,
    }) {
      any = true;
      if ((d.header || was != null && was.header) && broken != 'header') {
        wide = '$key in ${library.importUri}';
        return;
      }
      if (d.cls != null) classes.add(d.cls!);
      if (d.constant != null) _constants[_valueOf(d.constant!)] = _round;
      if (was?.constant != null) _constants[_valueOf(was!.constant!)] = _round;
      if (was != null && d.tearOff != null) _tearOffs.add(d.tearOff!);
      String name = d.name;
      _addWords(name, 0, name.length, _words);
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
      // A declaration that is gone comes as its own [was].
      if (was != null &&
          !identical(was, d) &&
          d.shape != null &&
          d.shape == was.shape &&
          bar < 0 &&
          !name.contains(r'$')) {
        (types[name] ??= {}).addAll(d.references);
      } else {
        names.add(name);
      }
    }

    // What hangs on which libraries are compiled together can change for ever.
    // Otherwise the rounds end: each has a new text or a new circle.
    void note(Library library, String key, String text) {
      int times = _texts[(library.importUri, key, text)] ??= 0;
      _texts[(library.importUri, key, text)] = times + 1;
      if (times < 2) return;
      wide = '$key in ${library.importUri} hangs on what is compiled with it';
    }

    Map<Library, _Declarations> known = new Map.identity();
    for (Library library in _compiled) {
      _Declarations? old = _before.remove(library.importUri)?.declarations;
      if (old == null) continue; // It was not there before.
      _Declarations now = known[library] = _declarationsOf(library, _strings);
      now.forEach((String key, _Declaration d) {
        _Declaration? was = old[key];
        if (was == null) {
          note(library, key, d.text);
          changed(library, key, d);
        } else if (_outline &&
            broken != 'identity' &&
            d.shape == was.shape &&
            !key.contains('._extension#') &&
            !_isSame(d.references, was.references)) {
          // Made anew by a transformation that does not look for the one before
          // it. Who refers to that one has to be compiled, changed or not. The
          // members of an extension without a name are always made anew, but no
          // other library can name them. A mixin that uses them is copied, and
          // who applies it always follows.
          wide = 'another $key in ${library.importUri}';
        } else if (was.text != d.text) {
          if (key.startsWith('class ') && broken != 'class') {
            // What hangs on the header of a class has no rule yet.
            wide = '$key in ${library.importUri}';
          }
          note(library, key, d.text);
          changed(library, key, d, was: was);
        }
      });
      old.forEach((String key, _Declaration d) {
        if (now.containsKey(key)) return;
        note(library, key, '');
        changed(library, key, d, was: d);
      });
    }
    if (broken != 'constants') {
      _followConstants(known, changed);
    }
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
    Set<Library> circle = _knot();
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

    List<Library> all = [..._others.values, ..._compiled];
    _Names typed = new _Names();
    Set<Reference> wantedMembers = {};
    types.forEach((String name, Set<Reference> references) {
      if (_fromTwoSides(name, all, isBelow)) {
        names.add(name);
      } else {
        typed.add(name);
        wantedMembers.addAll(references);
      }
    });

    // `T()` with `typedef T = C` is C's constructor.
    for (Library library in all) {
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
            broken != 'names' &&
                (_contains(library, names) ||
                    wantedMembers.isNotEmpty &&
                        _contains(library, typed) &&
                        _canMean(library, types.keys.toSet(), wantedMembers)))
          library,
    };
  }

  /// A constant constructor whose value hangs on a changed constant counts as
  /// changed too: its own kernel says nothing of it. Until there is no other: a
  /// class may be looked at before the one it extends. In a later round the
  /// same one counts again only if what it hangs on changed once more.
  void _followConstants(
    Map<Library, _Declarations> known,
    void Function(Library library, String key, _Declaration d) changed,
  ) {
    for (bool more = _constants.isNotEmpty; more;) {
      more = false;
      known.forEach((Library library, _Declarations now) {
        now.forEach((String key, _Declaration d) {
          Member? member = d.constant;
          if (member == null || member is Field) return;
          int last = _constants[_valueOf(member)] ?? 0;
          _Mentions mentions = new _Mentions({
            for (MapEntry<Reference, int> e in _constants.entries)
              if (e.value > last) e.key,
          });
          _visitValue(member, mentions);
          Reference? target =
              member.function?.redirectingFactoryTarget?.targetReference;
          if (!mentions.found && !mentions.wanted.contains(target)) return;
          more = true;
          changed(library, key, d);
        });
      });
    }
  }

  /// Whether a class or an extension type has [name] from more than one of its
  /// supertypes, and one of these [isBelow] what changed.
  static bool _fromTwoSides(
    String name,
    List<Library> all,
    bool Function(Class c) isBelow,
  ) {
    Map<Class, bool> known = new Map.identity();
    bool has(Class c) => known[c] ??=
        c.fields.any((Field f) => f.name.text == name) ||
        c.procedures.any((Procedure p) => p.name.text == name) ||
        c.supers.any((Supertype s) => has(s.classNode));
    bool two(Iterable<Class> supers) =>
        supers.any(isBelow) && supers.where(has).length > 1;
    for (Library library in all) {
      for (Class c in library.classes) {
        if (two(c.supers.map((Supertype s) => s.classNode))) return true;
      }
      for (ExtensionTypeDeclaration e in library.extensionTypeDeclarations) {
        if (two(_classesAbove(e).toSet())) return true;
      }
    }
    return false;
  }

  static Iterable<Class> _classesAbove(ExtensionTypeDeclaration e) => [
    for (DartType t in e.implements)
      if (t is InterfaceType)
        t.classNode
      else if (t is ExtensionType)
        ..._classesAbove(t.extensionTypeDeclaration),
  ];

  /// The libraries that import what was compiled and are imported by it, if the
  /// edit may have made declarations in them hang on each other in a circle.
  ///
  /// Such a circle has a new link. So it goes through a declaration that is new
  /// or has the name of something that changed: one with a word in [_words].
  Set<Library> _knot() {
    if (broken == 'circle' || _words.isEmpty) return const {};
    Set<Library> libraries = {..._compiled, ..._importCircle().values};
    if (libraries.length == _compiled.length) return const {};
    Set<Library> result = {};
    for (List<Library> circle in computeStrongComponents(
      new _Imports(libraries),
    )) {
      if (circle.any(_compiled.contains) &&
          circle.any((l) => _others.containsKey(l.importUri)) &&
          _mayHangOnEachOther(circle)) {
        result.addAll(circle);
        _circles.add({for (Library library in circle) library.importUri});
      }
    }
    return result;
  }

  bool _mayHangOnEachOther(List<Library> circle) {
    _Sources sources = new _Sources(circle, _sourceOf);
    return sources.unknown ||
        sources.vertices.any((_Source s) => s.has(_words)) &&
            computeStrongComponents(sources).any(
              (List<_Source> c) =>
                  c.any((_Source s) => s.library != c.first.library) &&
                  c.any((_Source s) => s.has(_words)),
            );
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

  /// Whether the source of [library] has one of [names]; also if the source
  /// cannot be read.
  bool _contains(Library library, _Names names) => _filesOf(library).any((uri) {
    Uint8List? source = _sourceOf(uri);
    return source == null || source.isEmpty || names.isIn(source);
  });

  /// Whether one of the names [types] in the source of [library] can mean one
  /// of [wanted].
  bool _canMean(Library library, Set<String> types, Set<Reference> wanted) {
    Map<Uri, Map<int, String>> places = {};
    for (Uri uri in _filesOf(library)) {
      Uint8List? source = _sourceOf(uri);
      if (source == null || source.isEmpty) return true;
      places[uri] = _placesOf(types, source);
    }
    _Meanings meanings = new _Meanings(wanted, places);
    library.accept(meanings);
    return !meanings.allOther;
  }

  static Iterable<Uri> _filesOf(Library library) => [
    library.fileUri,
    for (LibraryPart part in library.parts)
      library.fileUri.resolve(part.partUri),
  ];

  /// Writes [component] to nowhere if the edit was compiled by our rules. Two
  /// versions of a declaration in it show only when it is written, and the
  /// server writes it when it is too late to answer otherwise.
  void tryToWrite(Component component) {
    if (!_active) return;
    new BinaryPrinter(
      const _Nowhere(),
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

/// An index that gives the reference of a type only once while the outlines are
/// built. Two types of one name are an error, but both are in the library.
class _Index extends IndexedLibrary {
  Set<(int, String)>? _given = {};
  _Index(super.library);

  bool _isFirst(int kind, String name) => _given?.add((kind, name)) ?? true;

  @override
  Reference? lookupTypedef(String name) =>
      _isFirst(0, name) ? super.lookupTypedef(name) : null;
  @override
  IndexedClass? lookupIndexedClass(String name) =>
      _isFirst(1, name) ? super.lookupIndexedClass(name) : null;
  @override
  Reference? lookupExtension(String name) =>
      _isFirst(2, name) ? super.lookupExtension(name) : null;
  @override
  IndexedExtensionTypeDeclaration? lookupIndexedExtensionTypeDeclaration(
    String name,
  ) => _isFirst(3, name)
      ? super.lookupIndexedExtensionTypeDeclaration(name)
      : null;
}

class _Nowhere implements Sink<List<int>> {
  const _Nowhere();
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

/// The names that a library gives to those that import or export it.
class _Offer {
  /// The library that each of them comes from.
  final Map<String, Uri> owners = {};

  /// Those that come from two.
  final Set<String> twice = {};
  final Set<String> setters = {};

  _Offer(Library library) {
    library.members.forEach(_add);
    library.classes.forEach(_add);
    library.typedefs.forEach(_add);
    library.extensions.forEach(_add);
    library.extensionTypeDeclarations.forEach(_add);
    for (Reference r in library.additionalExports) {
      _add(r.node);
    }
  }

  void _add(NamedNode? node) {
    TreeNode? owner = node?.parent;
    if (owner is! Library) return;
    String name = switch (node) {
      Class() => node.name,
      Typedef() => node.name,
      Extension() => node.name,
      ExtensionTypeDeclaration() => node.name,
      Member() => node.name.text,
      _ => '',
    };
    if (owners.putIfAbsent(name, () => owner.importUri) != owner.importUri) {
      twice.add(name);
    }
    if (node is Procedure && node.isSetter || node is Field && node.hasSetter) {
      setters.add(name);
    }
  }
}

class _Imports implements Graph<Library> {
  @override
  final Set<Library> vertices;
  _Imports(this.vertices);
  @override
  Iterable<Library> neighborsOf(Library library) => [
    for (LibraryDependency d in library.dependencies)
      if (vertices.contains(d.targetLibrary)) d.targetLibrary,
  ];
}
