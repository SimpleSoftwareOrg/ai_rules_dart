/// One of the two compilers and the app it feeds.
library;

// The front end's own libraries: it has no others for this.
// ignore_for_file: implementation_imports
import 'dart:typed_data';

import 'package:front_end/src/api_prototype/file_system.dart';
import 'package:front_end/src/api_unstable/vm.dart'
    show
        CfeDiagnosticMessage,
        CfeSeverity,
        CompilerOptions,
        ExperimentalFlag,
        IncrementalCompilerResult,
        Verbosity;
import 'package:front_end/src/base/narrow_reload.dart' show NarrowReload;
import 'package:kernel/ast.dart';
import 'package:kernel/binary/ast_from_binary.dart' show BinaryBuilder;
import 'package:kernel/binary/ast_to_binary.dart' show BinaryPrinter;
import 'package:kernel/target/targets.dart' show Target, TargetFlags;
import 'package:kernel/text/ast_to_text.dart' show Printer;
import 'package:vm/incremental_compiler.dart';
import 'package:vm/kernel_front_end.dart' show sortComponent;
import 'package:vm/modular/target/vm.dart' show VmTarget;

import 'image.dart';

const _root = 'org-dartlang-test://';

/// The files that the compilers read. Files can go away here, which they
/// cannot in the front end's own file system for tests.
class TestFiles implements FileSystem {
  TestFiles(Uint8List platform, {this.tracksWidgets = false})
    : _files = {
        '/platform.dill': platform,
        '/packages.json': encoded(
          '{"configVersion": 2, "packages": ['
          '{"name": "core", "rootUri": "core/", "packageUri": "lib/"}, '
          '{"name": "app", "rootUri": "app/", "packageUri": "lib/"}, '
          '{"name": "flutter", "rootUri": "flutter/", '
          '"packageUri": "lib/"}]}',
        ),
        for (final MapEntry(:key, :value) in _flutter.entries)
          '/flutter/lib/src/widgets/$key.dart': encoded(value),
      };

  /// Of Flutter, what the compiler looks for to track where widgets are made.
  static const _flutter = {
    'framework': 'abstract class Widget { const Widget({this.key}); final Object? key; }',
    'widget_inspector':
        'abstract class _HasCreationLocation { _Location? get _location; } '
        'class _Location { const _Location({required this.file, '
        'required this.line, required this.column, this.name}); '
        'final String file; final int line; final int column; '
        'final String? name; } '
        'class _WidgetFactory { const _WidgetFactory(); } '
        'const widgetFactory = _WidgetFactory(); '
        'Object? where(Object o) => '
        'o is _HasCreationLocation ? o._location?.line : null;',
  };

  /// Whether the compilers add to each widget where it was made, as they do for
  /// an app in debug mode.
  final bool tracksWidgets;

  final Map<String, Uint8List> _files;

  /// The sources by path, as [replace] set them.
  Map<String, String> sources = const {};

  void write(String path, Uint8List bytes) => _files[path] = bytes;

  /// Makes [sources] the program's files, and gives the paths that changed.
  Set<String> replace(Map<String, String> sources) {
    final changed = <String>{};
    for (final String path in this.sources.keys) {
      if (sources.containsKey(path)) continue;
      _files.remove(path);
      changed.add(path);
    }
    for (final MapEntry(key: path, value: text) in sources.entries) {
      if (this.sources[path] == text) continue;
      _files[path] = encoded(text);
      changed.add(path);
    }
    this.sources = sources;
    return changed;
  }

  static Uri uri(String path) => Uri.parse('$_root$path');

  @override
  FileSystemEntity entityForUri(Uri uri) => _TestFile(this, uri);
}

class _TestFile implements FileSystemEntity {
  _TestFile(this._system, this.uri);

  final TestFiles _system;

  @override
  final Uri uri;

  Uint8List? get _bytes => _system._files[uri.path];

  @override
  Future<bool> exists() async => _bytes != null;

  @override
  Future<bool> existsAsyncIfPossible() => exists();

  @override
  Future<Uint8List> readAsBytes() async =>
      _bytes ?? (throw FileSystemException(uri, 'File $uri does not exist.'));

  @override
  Future<Uint8List> readAsBytesAsyncIfPossible() => readAsBytes();

  @override
  Future<String> readAsString() async =>
      String.fromCharCodes(await readAsBytes());
}

/// A compiler, and what the app has that gets its output.
///
/// It is used as the server of the SDK uses it, and [accept], [reject] and
/// [restart] are what the tool tells that server: after errors it gets none
/// of them, and the app nothing.
class AppCompiler {
  AppCompiler(TestFiles files, {required bool stock, String? dill}) {
    final options = CompilerOptions()
      ..fileSystem = files
      ..sdkSummary = TestFiles.uri('/platform.dill')
      ..packagesFileUri = TestFiles.uri('/packages.json')
      ..target = target(
        TargetFlags(trackCreationLocations: files.tracksWidgets),
      )
      ..verbosity = Verbosity.error
      ..environmentDefines = {}
      ..explicitExperimentalFlags = {
        ExperimentalFlag.alternativeInvalidationStrategy: true,
      }
      ..onDiagnostic = _report;
    _compiler = IncrementalCompiler(
      options,
      [Uri.parse('package:app/main.dart')],
      initializeFromDillUri: dill == null ? null : TestFiles.uri(dill),
    )..stock = stock;
  }

  /// Whether [compile] reads what it gave, to compare it. Not for a count of
  /// what the compiler alone costs.
  static bool takesImages = true;

  /// How many libraries the last [compile] gave.
  int libraries = 0;

  /// What the programs are for: the VM, or Flutter.
  static Target Function(TargetFlags) target = VmTarget.new;

  late final IncrementalCompiler _compiler;

  /// The errors of the last [compile].
  final List<String> errors = [];

  /// The libraries that the app has, by URI.
  Map<String, LibraryImage> app = {};

  Map<String, LibraryImage> _sent = {};

  /// The kernel file of the last [compile], without the platform.
  Uint8List kernel = Uint8List(0);

  /// Whether the next [compile] gives the whole program.
  bool _isWhole = true;

  /// The libraries that the last [compile] gave.
  Iterable<String> get sent => _sent.keys;

  /// Why the last edit was compiled as the stock compiler does, or null.
  String? get wide => _compiler.lastWide;

  /// What the reload compiler said in the last [compile] of a fault of its own,
  /// which it answers by compiling everything again, or null.
  String? told;

  void _report(CfeDiagnosticMessage message) {
    if (message.severity == CfeSeverity.error) {
      errors.add(message.plainTextFormatted.join('\n'));
    }
  }

  void invalidate(Iterable<String> paths) {
    for (final path in paths) {
      _compiler.invalidate(TestFiles.uri(path));
    }
  }

  Future<void> compile() async {
    errors.clear();
    _sent = {};
    told = null;
    NarrowReload.tell = (line) => told = line;
    final IncrementalCompilerResult result = await _compiler.compile();
    final Component component = result.component;
    if (errors.isEmpty && takesImages) _sent = _images(component);
    libraries = component.libraries
        .where((library) => !library.importUri.isScheme('dart'))
        .length;
    kernel = _written(component);
  }

  /// What the debugger gets for [expression] in the library, or class, that
  /// [inside] names: `b.B`. Messages come after it.
  Future<String> evaluate(String inside, String expression) async {
    final List<String> parts = inside.split('.');
    final String? type = parts.length == 1 ? null : parts.last;
    errors.clear();
    final Procedure? made = await _compiler.compileExpression(
      expression,
      [],
      [],
      [],
      [],
      [],
      'package:app/${parts.first}.dart',
      type,
      null,
      -1,
      null,
      type == null,
    );
    final text = StringBuffer();
    if (made != null) Printer(text).writeNode(made);
    text.writeAll(errors, '\n');
    errors.clear();
    return '$text';
  }

  static Map<String, LibraryImage> _images(Component component) => {
    for (final Library library in component.libraries)
      if (!library.importUri.isScheme('dart'))
        '${library.importUri}': LibraryImage(library, component.uriToSource),
  };

  /// Writes [component] as the server does, which also writes it when there are
  /// errors: with the packages that it keeps in their written form.
  Uint8List _written(Component component) {
    final bytes = BytesBuilder(copy: false);
    final sink = _Sink(bytes);
    sortComponent(component);
    _compiler.incrementalSerializer?.writePackagesToSinkAndTrimComponent(
      component,
      sink,
    );
    BinaryPrinter(
      sink,
      libraryFilter: (library) => !library.importUri.isScheme('dart'),
    ).writeComponentFile(component);
    return bytes.takeBytes();
  }

  /// The references in the app's program to declarations that are not in it
  /// any more, by what has them. The program means the same with them, until
  /// it is written as a whole.
  ///
  /// Libraries that [reached] does not name are left out.
  Set<String> dangling(Set<String> reached) {
    final Component? component = _compiler.lastKnownGoodResult?.component;
    if (component == null) return const {};
    final visitor = _Dangling(component);
    for (final Library library in component.libraries) {
      if (reached.contains('${library.importUri}')) library.accept(visitor);
    }
    return visitor.found;
  }

  static Component? _platform;

  /// The program in [kernel], which has to be whole, read by itself.
  Map<String, LibraryImage> read(Uint8List platform) {
    Component? sdk = _platform;
    if (sdk == null) {
      sdk = _platform = Component();
      BinaryBuilder(platform).readComponent(sdk);
    }
    final program = Component(nameRoot: sdk.root);
    // A program that cannot be read leaves names in the platform.
    _platform = null;
    BinaryBuilder(kernel, disableLazyReading: true).readComponent(program);
    final Map<String, LibraryImage> images = _images(program);
    for (final String uri in images.keys) {
      sdk.root.removeChild(uri);
    }
    _platform = sdk;
    return images;
  }

  /// What the app has once it takes what the last [compile] gave.
  Map<String, LibraryImage> get next => _isWhole ? _sent : {...app, ..._sent};

  void accept() {
    app = next;
    _compiler.accept();
    _isWhole = false;
  }

  /// The app could not take it, and runs what it ran.
  Future<void> reject() async {
    await _compiler.reject();
    errors.clear();
    _isWhole = false;
  }

  /// The app starts again: the next [compile] gives the whole program.
  void restart() {
    _compiler.resetDeltaState();
    _isWhole = true;
  }
}

class _Sink implements Sink<List<int>> {
  _Sink(this._bytes);

  final BytesBuilder _bytes;

  @override
  void add(List<int> data) => _bytes.add(data);

  @override
  void close() {}
}

class _Dangling extends RecursiveVisitor {
  _Dangling(Component component) {
    for (final Library library in component.libraries) {
      _there
        ..addAll(library.members)
        ..addAll(library.typedefs)
        ..addAll(library.extensions)
        ..addAll(library.extensionTypeDeclarations);
      for (final Class c in library.classes) {
        _there
          ..add(c)
          ..addAll(c.members);
      }
    }
  }

  final Set<NamedNode> _there = Set.identity();
  final Set<Constant> _seen = Set.identity();
  final Set<String> found = {};
  Uri? _library;

  void _check(NamedNode node, String name, Library library) {
    if (library.importUri.isScheme('dart') || _there.contains(node)) return;
    found.add('$_library names $name of ${library.importUri}');
  }

  @override
  void visitLibrary(Library node) {
    _library = node.importUri;
    super.visitLibrary(node);
  }

  @override
  void defaultMemberReference(Member node) => _check(
    node,
    '${node.enclosingClass?.name ?? ''} ${node.name.text}',
    node.enclosingLibrary,
  );

  @override
  void visitClassReference(Class node) =>
      _check(node, node.name, node.enclosingLibrary);

  @override
  void visitTypedefReference(Typedef node) =>
      _check(node, node.name, node.enclosingLibrary);

  @override
  void visitExtensionReference(Extension node) =>
      _check(node, node.name, node.enclosingLibrary);

  @override
  void visitExtensionTypeDeclarationReference(ExtensionTypeDeclaration node) =>
      _check(node, node.name, node.enclosingLibrary);

  @override
  void defaultConstantReference(Constant node) {
    if (_seen.add(node)) node.visitChildren(this);
  }
}
