// Turns a compiled library into the JavaScript the Dart development compiler
// (dartdevc) writes for it, and libraries into the files of a web module.
//
// Each library is compiled by itself, so its JavaScript follows from nothing
// but the library and the declarations it names: a worker that kept it writes
// the same again. A file of a module holds the JavaScript of consecutive
// libraries, one `dartDevEmbedder.defineLibrary` call each, with one flat
// source map beside it: what maps a browser's stack trace back reads no map of
// several sections.

import 'dart:collection';
import 'dart:convert';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:dev_compiler/src/command/options.dart' show Options;
import 'package:dev_compiler/src/compiler/js_names.dart' show ScopedNamer;
import 'package:dev_compiler/src/compiler/module_builder.dart'
    show ModuleFormat, transformModuleFormat;
import 'package:dev_compiler/src/js_ast/js_ast.dart' as js;
import 'package:dev_compiler/src/js_ast/source_map_printer.dart'
    show SourceMapPrintingContext;
import 'package:dev_compiler/src/kernel/compiler_new.dart'
    show LibraryBundleCompiler, LibraryCompiler;
import 'package:kernel/ast.dart';
import 'package:kernel/class_hierarchy.dart' show ClassHierarchy;
import 'package:kernel/core_types.dart' show CoreTypes;

/// How many consecutive libraries a file of a web module holds: a page loads
/// few files, and an edit of one library changes one of them.
const webLibrariesPerFile = 64;

/// The JavaScript of one library, and its source map.
class WebLibrary {
  WebLibrary._(this.code, this.lines, this.sources, this.names, this.map);

  /// The statement that defines the library, as UTF-8, without a last line end.
  final Uint8List code;

  /// How many line ends [code] has.
  final int lines;

  /// What [map] names by number.
  final List<String> sources;
  final List<String> names;
  final WebMappings map;
}

/// The `mappings` of a source map, which can follow those of another.
class WebMappings {
  WebMappings(this.text) {
    var field = 0;
    var value = 0;
    var shift = 0;
    void end() {
      if (field > 0) last[field - 1] += value;
    }

    for (var i = 0; i < text.length; i++) {
      final int unit = text.codeUnitAt(i);
      if (unit == _comma || unit == _semicolon) {
        field = 0;
        continue;
      }
      final int digit = _digits[unit];
      if (shift == 0) {
        value = 0;
        if (field == 1 && _source < 0) _source = i;
        if (field == 4 && _name < 0) _name = i;
      }
      value |= (digit & 31) << shift;
      shift += 5;
      if (digit & 32 != 0) continue;
      value = value & 1 == 0 ? value >> 1 : -(value >> 1);
      end();
      field++;
      shift = 0;
    }
  }

  final String text;

  /// Where the first segment with a source has it, and the first with a name.
  int _source = -1;
  int _name = -1;

  /// The source, line, column and name of the last segment that has them.
  final List<int> last = [0, 0, 0, 0];

  /// Writes the mappings to [out] so that they follow segments that ended at
  /// [from], with the number of each source and name [sources] and [names]
  /// higher. Moves [from] to where these end.
  void writeAfter(StringBuffer out, List<int> from, int sources, int names) {
    var at = 0;
    void shifted(int start, List<int> by) {
      if (start < 0) return;
      out.write(text.substring(at, start));
      at = start;
      for (final int add in by) {
        var value = 0;
        for (var shift = 0; ; shift += 5) {
          final int digit = _digits[text.codeUnitAt(at++)];
          value |= (digit & 31) << shift;
          if (digit & 32 == 0) break;
        }
        writeVlq(out, (value & 1 == 0 ? value >> 1 : -(value >> 1)) + add);
      }
    }

    final source = [sources - from[0], -from[1], -from[2]];
    final name = [names - from[3]];
    // A segment with a name has a source before it, so the first source comes
    // first.
    shifted(_source, source);
    shifted(_name, name);
    out.write(text.substring(at));
    if (_source >= 0) {
      from
        ..[0] = sources + last[0]
        ..[1] = last[1]
        ..[2] = last[2];
    }
    if (_name >= 0) from[3] = names + last[3];
  }
}

const _comma = 0x2c;
const _semicolon = 0x3b;
const _base64 =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
final Uint8List _digits = () {
  final digits = Uint8List(128);
  for (var i = 0; i < _base64.length; i++) {
    digits[_base64.codeUnitAt(i)] = i;
  }
  return digits;
}();

/// Writes [value] to [out] as a source map writes a number.
void writeVlq(StringBuffer out, int value) {
  var rest = value < 0 ? -value << 1 | 1 : value << 1;
  do {
    final int digit = rest & 31;
    rest >>= 5;
    out.write(_base64[rest > 0 ? digit | 32 : digit]);
  } while (rest > 0);
}

/// Compiles [library] of [component] to JavaScript, with assertions.
///
/// [nameOf] gives the name a file has in the source map. Each file whose lines
/// or text the JavaScript took something from is added to [seen]. The library's
/// parent is another component after: the caller sets it back.
WebLibrary compileWebLibrary(
  Component component,
  Library library,
  CoreTypes coreTypes,
  ClassHierarchy hierarchy, {
  required String Function(Uri file) nameOf,
  required Set<Uri> seen,
}) {
  final part = Component(
    nameRoot: component.root,
    libraries: [library],
    uriToSource: _SeenSources(component.uriToSource, seen),
  );
  final compiled = LibraryBundleCompiler(
    part,
    hierarchy,
    Options(
      moduleName: '${library.importUri}',
      moduleFormats: const [ModuleFormat.ddc],
      canaryFeatures: true,
      summarizeApi: false,
    ),
    const _Summaries(),
    const _Modules(),
    coreTypes: coreTypes,
  ).emitModule(part) as js.LibraryBundle;
  // Without the header, which names the machine's Dart VM, and without the
  // last statement, which gives the page a source map it has as a file.
  final js.Program tree = transformModuleFormat(
    ModuleFormat.ddcLibraryBundle,
    js.LibraryBundle(compiled.libraries, name: compiled.name, header: const []),
  );
  final body = js.Program(tree.body.sublist(0, tree.body.length - 1));
  final printer = SourceMapPrintingContext();
  body.accept(
    js.Printer(
      js.JavaScriptPrintingOptions(
        allowKeywordsInProperties: true,
        allowSingleLineIfStatements: true,
      ),
      printer,
      localNamer: ScopedNamer(body),
    ),
  );
  final String code = printer
      .getText()
      .replaceAll(LibraryCompiler.metricsLocationID, '0')
      .trimRight();
  final Map<String, dynamic> map = printer.sourceMap.build('');
  return WebLibrary._(
    utf8.encode(code),
    '\n'.allMatches(code).length,
    [
      for (final String source in (map['sources'] as List).cast<String>())
        nameOf(Uri.parse(source)),
    ],
    (map['names'] as List).cast<String>(),
    WebMappings(map['mappings'] as String),
  );
}

/// The files of a web module of [libraries], in order: each `<i>.js` holds the
/// next [webLibrariesPerFile], and `<i>.js.map` is its source map.
Map<String, Uint8List> webModuleFiles(List<WebLibrary> libraries) {
  final files = <String, Uint8List>{};
  for (var i = 0; i * webLibrariesPerFile < libraries.length; i++) {
    final int first = i * webLibrariesPerFile;
    final code = BytesBuilder(copy: false);
    final mappings = StringBuffer();
    final sources = <String>[];
    final names = <String>[];
    final from = [0, 0, 0, 0];
    for (final WebLibrary library in libraries.sublist(
      first,
      min(first + webLibrariesPerFile, libraries.length),
    )) {
      code
        ..add(library.code)
        ..addByte(0x0a);
      library.map.writeAfter(mappings, from, sources.length, names.length);
      // A map has no line after the last one it maps.
      final int mapped = ';'.allMatches(library.map.text).length;
      mappings.write(';' * (library.lines + 1 - mapped));
      sources.addAll(library.sources);
      names.addAll(library.names);
    }
    code.add(utf8.encode('//# sourceMappingURL=$i.js.map\n'));
    files['$i.js'] = code.takeBytes();
    files['$i.js.map'] = utf8.encode(
      jsonEncode({
        'version': 3,
        'sources': sources,
        'names': names,
        'mappings': '$mappings',
      }),
    );
  }
  return files;
}

/// The source table, recording each file looked up in it.
class _SeenSources extends MapView<Uri, Source> {
  _SeenSources(super.map, this._seen);

  final Set<Uri> _seen;

  @override
  Source? operator [](Object? key) {
    _seen.add(key! as Uri);
    return super[key];
  }
}

/// The compiler takes the name of a library's module from the summary that has
/// the library. A page loads a library by its own name, so that is the name of
/// its module too.
class _Summaries extends UnmodifiableMapBase<Library, Component> {
  const _Summaries();

  @override
  Iterable<Library> get keys => const [];

  @override
  Component? operator [](Object? library) =>
      _Summary('${(library! as Library).importUri}');
}

class _Summary extends Component {
  _Summary(this.module);

  final String module;
}

class _Modules extends UnmodifiableMapBase<Component, String> {
  const _Modules();

  @override
  Iterable<Component> get keys => const [];

  @override
  String? operator [](Object? summary) => (summary! as _Summary).module;
}
