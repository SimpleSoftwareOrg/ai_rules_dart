/// What a compiler sent for a library, as text, and what differs between two
/// of them.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:convert' show utf8;
import 'dart:typed_data';

import 'package:kernel/ast.dart';
import 'package:kernel/src/printer.dart' show AstTextStrategy;
import 'package:kernel/text/ast_to_text.dart' show Printer;

const _names = AstTextStrategy(
  includeLibraryNamesInTypes: true,
  includeLibraryNamesInMembers: true,
  includeAuxiliaryProperties: true,
  useMultiline: false,
);

/// A library as it was sent.
///
/// It is taken when the library is sent, and not when it is compared: the app
/// keeps what it got, whatever the compiler later does to its own tree.
class LibraryImage {
  /// The image of [library]; [sources] are the texts sent with it.
  factory LibraryImage(Library library, Map<Uri, Source> sources) {
    final pieces = <String, String>{'': _head(library, sources)};
    final order = <String>[];
    final procedures = <String>[];
    void add(List<String> names, String name, String text) {
      // Two private names of different libraries can look the same.
      var key = name;
      for (var i = 2; pieces.containsKey(key); i++) {
        key = '$name #$i';
      }
      names.add(key);
      pieces[key] = text;
    }

    void addMembers(
      String prefix,
      List<Field> fields,
      List<Constructor> constructors,
      List<Procedure> methods,
    ) {
      for (final field in fields) {
        add(order, '${prefix}field ${_name(field)}', _member(field));
      }
      for (final constructor in constructors) {
        add(
          procedures,
          '${prefix}constructor ${_name(constructor)}',
          _member(constructor),
        );
      }
      for (final method in methods) {
        add(
          procedures,
          '$prefix${method.kind.name} ${_name(method)}',
          _member(method),
        );
      }
    }

    addMembers('', library.fields, const [], library.procedures);
    for (final Class c in library.classes) {
      add(order, 'class ${c.name}', _class(c));
      addMembers('${c.name}: ', c.fields, c.constructors, c.procedures);
    }
    for (final Typedef t in library.typedefs) {
      add(order, 'typedef ${t.name}', _printed(t));
    }
    for (final Extension e in library.extensions) {
      add(order, 'extension ${e.name}', _printed(e));
    }
    for (final ExtensionTypeDeclaration e
        in library.extensionTypeDeclarations) {
      add(order, 'extension type ${e.name}', _printed(e));
    }
    return LibraryImage._('${library.importUri}', pieces, order, procedures, [
      for (final d in library.dependencies)
        '${d.importedLibraryReference.asLibrary.importUri}',
    ]);
  }
  LibraryImage._(this.uri, this.pieces, this.order, this.procedures, this.uses);

  /// This image with its pieces in another order, to try the comparison.
  LibraryImage withOrder({List<String>? order, List<String>? procedures}) =>
      LibraryImage._(
        uri,
        pieces,
        order ?? this.order,
        procedures ?? this.procedures,
        uses,
      );

  final String uri;

  /// The text of the library's head, with an empty name, and of every class,
  /// member, typedef and extension by name.
  final Map<String, String> pieces;

  /// The names of the fields and classes in their order. That of fields is the
  /// order in which a constructor runs their initializers.
  final List<String> order;

  /// The names of the constructors and methods in their order, which means
  /// nothing in Dart.
  final List<String> procedures;

  /// The libraries that this one imports or exports.
  final List<String> uses;
}

/// The differences of two programs.
class Comparison {
  /// What the two differ in, for a person; the first line names the place.
  final List<String> differences = [];

  /// How many libraries have their methods, or the signatures in an extension
  /// type, in another order.
  int otherOrder = 0;

  /// How many forwarders to `noSuchMethod`, and signatures that nobody calls,
  /// have a default value in only one of the two. The stock compiler gives them
  /// one when the class that declares the member was not compiled with them, and
  /// none when it was; so it depends on what an edit compiles, in that compiler
  /// too.
  int forwarders = 0;

  /// How many pieces have a function type with the parameter that the tracking
  /// of widgets adds to constructors, in only one of the two. A type without
  /// one in the source that comes from a constructor gets it when that one's
  /// class was compiled before, in the stock compiler too.
  int trackedTypes = 0;

  /// How many pieces have a cast in the form that the VM's target gives it once
  /// in one of the two, and twice in the other. A mixin's method is copied into
  /// its application, and when the library of the mixin was not compiled with
  /// it, the copy has that form already, in the stock compiler too.
  int castsTwice = 0;

  /// The libraries of the program.
  Set<String> libraries = const {};
}

/// Compares what two apps run: the libraries that [entry] leads to, in
/// [expected] and in [actual], each by its URI.
Comparison compare(
  Map<String, LibraryImage> expected,
  Map<String, LibraryImage> actual,
  String entry,
) {
  final result = Comparison();
  final List<String> differences = result.differences;
  final Set<String> wanted = _reached(expected, entry);
  final Set<String> there = _reached(actual, entry);
  result.libraries = wanted;
  for (final String uri in there.difference(wanted)) {
    differences.add('$uri should not be in the program');
  }
  for (final uri in wanted) {
    final LibraryImage? a = expected[uri];
    final LibraryImage? b = actual[uri];
    if (a == null && b == null) continue;
    if (a == null || b == null) {
      differences.add('$uri is missing${a == null ? ' in the stock one' : ''}');
      continue;
    }
    var hasOtherOrder = false;
    for (final String name in {...a.pieces.keys, ...b.pieces.keys}) {
      final String? x = a.pieces[name];
      final String? y = b.pieces[name];
      if (x == y) continue;
      if (_forwarder(x) == _forwarder(y)) {
        result.forwarders++;
        continue;
      }
      if (name.startsWith('extension type ') && _sorted(x) == _sorted(y)) {
        hasOtherOrder = true;
        continue;
      }
      if (_oneCast(x) == _oneCast(y)) {
        result.castsTwice++;
        continue;
      }
      if (_untracked(x) == _untracked(y)) {
        result.trackedTypes++;
        continue;
      }
      differences.add('$uri, $name\n${_apart(x, y)}');
    }
    final bool sameOrder = _same(a.order, b.order);
    if (!sameOrder && _sameSet(a.order, b.order)) {
      differences.add(
        '$uri, order of fields and classes\n'
        '${_apart(a.order.join('\n'), b.order.join('\n'))}',
      );
    }
    if (hasOtherOrder ||
        !_same(a.procedures, b.procedures) &&
            _sameSet(a.procedures, b.procedures)) {
      result.otherOrder++;
    }
  }
  return result;
}

/// The lines of [text] by the alphabet: an extension type is one text, and has
/// the signatures of its interfaces' members in any order.
String? _sorted(String? text) =>
    text == null ? null : (text.split('\n')..sort()).join('\n');

/// The text of a forwarder to `noSuchMethod`, or of a signature that the
/// compiler adds, without the default values of its parameters; and any other
/// text as it is.
String? _forwarder(String? text) =>
    text == null ||
        !text.contains(' no-such-method-forwarder ') &&
            !text.contains('abstract synthetic member-signature ')
    ? text
    : text
          .replaceAll(' has-declared-initializer', '')
          .replaceAll(' = [-1] [-1] #C', '')
          .replaceAll(_constantLine, '');

final _constantLine = RegExp(r'\nconstant .*');

/// The text without the parameter for a widget's place in function types.
String? _untracked(String? text) =>
    text?.replaceAll(_onlyPlace, '()').replaceAll(_placeAfterOthers, '');

/// The text with every cast that was made into `t == null ? t as T : t` twice
/// as it is after once, and with the temporary variables in their order.
String? _oneCast(String? text) {
  if (text == null || !text.contains(' == null ?{')) return text;
  String result = text;
  for (var before = ''; before != result;) {
    before = result;
    result = result.replaceAllMapped(
      _castTwice,
      (m) => '${m[5]}#t${m[3]} ${m[6]}',
    );
  }
  final names = <String, String>{};
  return result.replaceAllMapped(
    _temporary,
    (m) => names[m[0]!] ??= '#t${names.length + 1}',
  );
}

final _temporary = RegExp(r'#t\d+');
final _castTwice = RegExp(
  r'(?:\[-1\] \[-1\] )?let \[-1, -1\] ([^#\n]+) #t(\d+) = \[-1\] \[-1\] #t(\d+) in '
  r'(?:\[-1\] )*#t\2 == null \?\{([^\n]+?)\} '
  r'((?:\[-?\d+\] )*)#t\2 (as(?:\{[\w,]*\})? [^\n]+?) : \[-1\] \[-1\] #t\2\{\4\}',
);

final _onlyPlace = RegExp(r'\(\{\$creationLocation\w*: [^,{}]*\}\)');
final _placeAfterOthers = RegExp(
  r'(?:, )?\{\$creationLocation\w*: [^,{}]*\}(?=\) →)'
  r'|, \$creationLocation\w*: [^,{}]*(?=[,}])|(?<=\{)\$creationLocation\w*: [^,{}]*, ',
);

Set<String> _reached(Map<String, LibraryImage> program, String entry) {
  final reached = <String>{entry};
  final todo = <String>[entry];
  while (todo.isNotEmpty) {
    for (final String uri
        in program[todo.removeLast()]?.uses ?? const <String>[]) {
      if (!uri.startsWith('dart:') && reached.add(uri)) todo.add(uri);
    }
  }
  return reached;
}

bool _same(List<String> a, List<String> b) =>
    a.length == b.length &&
    Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);

bool _sameSet(List<String> a, List<String> b) =>
    a.length == b.length && a.toSet().containsAll(b);

/// The first line in which two texts differ.
String _apart(String? expected, String? actual) {
  final List<String> a = expected?.split('\n') ?? const ['(nothing)'];
  final List<String> b = actual?.split('\n') ?? const ['(nothing)'];
  var i = 0;
  while (i < a.length && i < b.length && a[i] == b[i]) {
    i++;
  }
  String line(List<String> text) => i < text.length ? text[i] : '(the end)';
  return '  stock:  ${line(a)}\n  reload: ${line(b)}';
}

String _name(Member member) => member.name.isPrivate
    ? '${member.name.text} of ${member.name.library!.importUri}'
    : member.name.text;

String _reference(Reference reference) => switch (reference.node) {
  final Class c => 'class ${c.enclosingLibrary.importUri} ${c.name}',
  final Member m =>
    '${m.runtimeType} ${m.enclosingLibrary.importUri} ${_name(m)} '
        '${m is Field && reference == m.setterReference ? 'set' : ''}',
  final Typedef t => 'typedef ${t.enclosingLibrary.importUri} ${t.name}',
  final Extension e => 'extension ${e.enclosingLibrary.importUri} ${e.name}',
  final ExtensionTypeDeclaration e =>
    'extension type ${e.enclosingLibrary.importUri} ${e.name}',
  final NamedNode? other =>
    'dangling ${other.runtimeType} ${reference.canonicalName}',
};

String _head(Library library, Map<Uri, Source> sources) {
  String source(Uri file) {
    final Source? source = sources[file];
    return source == null
        ? '$file without a source'
        : '$file ${source.lineStarts?.length} lines\n'
              '${utf8.decode(source.source)}';
  }

  return [
    'library ${library.importUri} ${library.name} '
        '${library.languageVersion} ${library.flags}',
    for (final e in library.annotations) '@${_text(e)}',
    for (final d in library.dependencies)
      'uses ${d.flags} ${d.importedLibraryReference.asLibrary.importUri} '
          '${d.name} '
          '${[for (final c in d.combinators) '${c.isShow} ${c.names}']}',
    for (final p in library.parts) 'part ${p.partUri}',
    ...[for (final r in library.additionalExports) 'exports ${_reference(r)}']
      ..sort(),
    for (final p in library.problemsAsJson ?? const <String>[]) 'problem $p',
    source(library.fileUri),
    for (final p in library.parts) source(library.fileUri.resolve(p.partUri)),
  ].join('\n');
}

String _class(Class c) => [
  for (final e in c.annotations) '@${_text(e)}',
  'class ${c.name} ${c.flags} ${c.fileUri} '
      '${c.startFileOffset} ${c.fileOffset} ${c.fileEndOffset}',
  for (final p in c.typeParameters)
    'type parameter ${p.name} ${_text(p.bound)} '
        '${_text(p.defaultType)} ${p.variance}',
  'extends ${_textOrNull(c.supertype)}',
  'with ${_textOrNull(c.mixedInType)}',
  for (final t in c.implementedTypes) 'implements ${_text(t)}',
  for (final t in c.onClause) 'on ${_text(t)}',
].join('\n');

String _member(Member member) {
  final constants = _Constants();
  member.accept(constants);
  final int flags = switch (member) {
    final Procedure p => p.flags,
    final Constructor c => c.flags,
    final Field f => f.flags,
  };
  return [
    _printed(member),
    '${member.fileUri} ${member.fileOffset} ${member.fileEndOffset} $flags',
    if (member case final Procedure p)
      '${p.stubKind} ${p.stubTarget == null ? '' : _reference(p.stubTargetReference!)}',
    ...constants.lines,
  ].join('\n');
}

/// The printer's text; the numbers it gives to constants depend on the order
/// in which it meets them, and their values are in [_Constants].
String _printed(TreeNode node) {
  final text = StringBuffer();
  _SentPrinter(text).writeNode(node);
  return '$text'.replaceAll(_constantNumber, '#C');
}

/// Prints what a kernel file holds: arguments and type parameters have an offset
/// in the compiler's tree that is not written, so a program read from a file is
/// without it.
class _SentPrinter extends Printer {
  _SentPrinter(super.sink)
    : super(showOffsets: true, showLibraryForNames: true);

  /// Two libraries can have the same name.
  @override
  String getLibraryReference(Reference reference) =>
      '${reference.asLibrary.importUri}';

  @override
  void writeNode(Node? node) =>
      node is Arguments ||
          node is NamedExpression ||
          node is MapLiteralEntry ||
          node is TypeParameter
      ? node!.accept(this)
      : super.writeNode(node);
}

/// The text of a type, an annotation or a constant. The SDK's own leaves out
/// what a record type has besides its fields, whether it can be null and the
/// flag of a named field; and it takes two libraries of one name for the same.
String _text(Node node) {
  final details = _Details();
  node is Constant ? node.visitChildren(details) : node.accept(details);
  return '${node.toText(_names)}${details.marks}';
}

String? _textOrNull(Node? node) => node == null ? null : _text(node);

class _Details extends RecursiveVisitor {
  final marks = StringBuffer();
  final Set<Constant> _seen = Set.identity();

  @override
  void visitRecordType(RecordType node) {
    marks.write(' ${node.declaredNullability.name}');
    for (final NamedType field in node.named) {
      marks.write(field.isRequired ? '!' : '.');
    }
    super.visitRecordType(node);
  }

  @override
  void defaultConstantReference(Constant node) {
    if (_seen.add(node)) node.visitChildren(this);
  }

  void _library(Library library) {
    if (library.name == null || library.importUri.isScheme('dart')) return;
    marks.write(' ${library.importUri}');
  }

  @override
  void visitClassReference(Class node) => _library(node.enclosingLibrary);

  @override
  void visitTypedefReference(Typedef node) => _library(node.enclosingLibrary);

  @override
  void visitExtensionTypeDeclarationReference(ExtensionTypeDeclaration node) =>
      _library(node.enclosingLibrary);

  @override
  void defaultMemberReference(Member node) => _library(node.enclosingLibrary);
}

final _constantNumber = RegExp(r'#C\d+');

/// The value of every constant in a member, in the order of the expressions.
class _Constants extends RecursiveVisitor {
  final List<String> lines = [];

  @override
  void visitConstantExpression(ConstantExpression node) {
    lines.add('constant ${_value(node.constant)} of ${_text(node.type)}');
    super.visitConstantExpression(node);
  }

  static String _value(Constant constant) => switch (constant) {
    final InstanceConstant c =>
      '${c.classNode.enclosingLibrary.importUri} ${c.classNode.name}'
          '<${c.typeArguments.map(_text).join(',')}>'
          '{${_fields(c).join(',')}}',
    final ListConstant c =>
      '<${_text(c.typeArgument)}>[${c.entries.map(_value).join(',')}]',
    final SetConstant c =>
      '<${_text(c.typeArgument)}>{${c.entries.map(_value).join(',')}}',
    final MapConstant c =>
      '<${_text(c.keyType)},${_text(c.valueType)}>{'
          '${[for (final e in c.entries) '${_value(e.key)}:${_value(e.value)}'].join(',')}}',
    final RecordConstant c =>
      '(${[
        for (final v in c.positional) _value(v), //
        for (final e in c.named.entries) '${e.key}:${_value(e.value)}',
      ].join(',')})',
    _ => '${constant.runtimeType} ${_text(constant)}',
  };

  static List<String> _fields(InstanceConstant constant) => [
    for (final MapEntry(:key, :value) in constant.fieldValues.entries)
      '${key.asMember.enclosingClass?.name}.${_name(key.asMember)}=${_value(value)}',
  ]..sort();
}

/// The bytes of [text], for the file system of the test.
Uint8List encoded(String text) => utf8.encode(text);
