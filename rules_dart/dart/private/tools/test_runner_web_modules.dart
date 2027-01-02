/// The part of the test launcher that a browser test on compiled web modules
/// uses: it lays out the directory that `package:test` serves.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'web_module_page.dart';

/// The program of a browser test, as `<name>.web_modules` lists it.
///
/// Every file and directory is a `short_path`.
typedef WebModulesSpec = ({
  String entry,
  List<String> modules,
  String moduleLoader,
  String dartSdk,
  String dartSdkMap,
  String stackTraceMapper,
  bool nativeNonNullAsserts,
});

/// Reads the `key=value` lines that `write_web_modules_spec` writes.
WebModulesSpec parseWebModulesSpec(List<String> lines) {
  final single = <String, String>{};
  final modules = <String>[];
  for (final line in lines) {
    if (line.isEmpty) continue;
    final int cut = line.indexOf('=');
    if (cut < 0) throw FormatException('no "=" in the line "$line"');
    final String key = line.substring(0, cut);
    final String value = line.substring(cut + 1);
    if (key == 'module') {
      modules.add(value);
    } else {
      single[key] = value;
    }
  }
  String required(String key) =>
      single[key] ?? (throw FormatException('no line "$key="'));
  return (
    entry: required('entry'),
    modules: modules,
    moduleLoader: required('module_loader'),
    dartSdk: required('dart_sdk'),
    dartSdkMap: required('dart_sdk_map'),
    stackTraceMapper: required('stack_trace_mapper'),
    nativeNonNullAsserts: single['native_non_null_asserts'] == 'true',
  );
}

/// Fills [directory] with what the page of [testPath] needs.
///
/// The page part lies where the page of `package:test` asks for the compiled
/// suite. The modules and the SDK's files are links to the runfiles, which the
/// server of `package:test` follows: nothing is copied. [locate] finds the
/// runfile of a `short_path`.
///
/// With [join], the page loads the files of the program as two scripts: one of
/// what the test depends on, and one of its own module. Asking for hundreds of
/// files costs the browser and the server more than what is in them.
///
/// Throws a [WebModulePageException] when the modules make no program.
void layOutWebModules({
  required WebModulesSpec spec,
  required Directory directory,
  required String testPath,
  required String Function(String shortPath) locate,
  bool join = true,
}) {
  final List<WebModule> modules = [
    for (final String path in spec.modules)
      WebModule.read(
        locate(path),
        name: path,
        url: 'modules/${_withoutUp(path)}',
      ),
  ];
  void link(String url, String shortPath) =>
      _linkOrCopy(locate(shortPath), '${directory.path}/$url');
  for (final String path in spec.modules) {
    link('modules/${_withoutUp(path)}', path);
  }
  link('sdk/ddc_module_loader.js', spec.moduleLoader);
  link('sdk/dart_sdk.js', spec.dartSdk);
  link('sdk/dart_sdk.js.map', spec.dartSdkMap);
  link('sdk/dart_stack_trace_mapper.js', spec.stackTraceMapper);
  final String script = webModulePageScript(
    modules: modules,
    entry: spec.entry,
    sdk: (
      moduleLoader: 'sdk/ddc_module_loader.js',
      dartSdk: 'sdk/dart_sdk.js',
      stackTraceMapper: 'sdk/dart_stack_trace_mapper.js',
    ),
    rootDepth: '/'.allMatches(testPath).length,
    nativeNonNullAsserts: spec.nativeNonNullAsserts,
    joined: join ? _joinScripts(modules, spec.entry, directory) : const [],
  );
  File('${directory.path}/$testPath.browser_test.dart.js')
    ..createSync(recursive: true)
    ..writeAsStringSync(script);
}

/// What every file of the compiler begins with. Another beginning could be a
/// `"use strict"`, which in a joined script would hold for the wrong files.
final Uint8List _fileStart = ascii.encode('dartDevEmbedder.');

/// Writes the files of the program of [entry] into two scripts below
/// [directory], where the files themselves are: one ends before the first file
/// of the module that defines [entry], the other has the rest.
///
/// Returns nothing, and the page loads the files one by one, when a file does
/// not begin as the compiler writes it.
List<JoinedScript> _joinScripts(
  List<WebModule> modules,
  String entry,
  Directory directory,
) {
  final List<WebModuleFile> files = filesOfProgram(modules, entry);
  final contents = <Uint8List>[];
  for (final file in files) {
    final Uint8List bytes;
    try {
      bytes = File('${directory.path}/${file.url}').readAsBytesSync();
    } on FileSystemException catch (e) {
      throw WebModulePageException(
        'cannot read ${file.url}, which the index of its web module names: '
        '${e.message}',
      );
    }
    if (!_startsWith(bytes, _fileStart)) return const [];
    contents.add(bytes);
  }
  final WebModule own = modules.firstWhere(
    (module) => module.files.any((file) => file.libraries.containsKey(entry)),
  );
  final int cut = files.indexWhere(own.files.contains);
  Directory('${directory.path}/joined').createSync(recursive: true);
  return [
    for (final (url, part) in [
      ('joined/deps.js', contents.sublist(0, cut)),
      ('joined/main.js', contents.sublist(cut)),
    ])
      if (part.isNotEmpty)
        (url: url, lines: joinFiles(part, File('${directory.path}/$url'))),
  ];
}

bool _startsWith(Uint8List bytes, Uint8List start) {
  if (bytes.length < start.length) return false;
  for (var i = 0; i < start.length; i++) {
    if (bytes[i] != start[i]) return false;
  }
  return true;
}

/// Writes [files] one after another to [output], each from a line of its own
/// on, and returns these lines, counted from 1.
List<int> joinFiles(List<Uint8List> files, File output) {
  final lines = <int>[];
  var line = 1;
  final RandomAccessFile out = output.openSync(mode: FileMode.writeOnly);
  try {
    for (final file in files) {
      lines.add(line);
      out
        ..writeFromSync(file)
        ..writeByteSync(0x0a);
      line += lineEndsIn(file) + 1;
    }
  } finally {
    out.closeSync();
  }
  return lines;
}

/// How many lines end in [bytes], UTF-8 text, as JavaScript counts them: at
/// `\n`, `\r`, `\r\n`, U+2028 and U+2029.
///
/// A `\r` at the very end is left to the `\n` that follows it in a joined script.
int lineEndsIn(Uint8List bytes) {
  var count = 0;
  for (var i = 0; i < bytes.length; i++) {
    final int byte = bytes[i];
    if (byte == 0x0a) {
      count++;
    } else if (byte == 0x0d) {
      if (i + 1 < bytes.length && bytes[i + 1] != 0x0a) count++;
    } else if (byte == 0xe2 &&
        i + 2 < bytes.length &&
        bytes[i + 1] == 0x80 &&
        (bytes[i + 2] == 0xa8 || bytes[i + 2] == 0xa9)) {
      count++;
    }
  }
  return count;
}

/// Links [path] to [target], or copies it where the system allows no links: an
/// account of Windows needs a right for them.
void _linkOrCopy(String target, String path) {
  File(path).parent.createSync(recursive: true);
  try {
    Link(path).createSync(target);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
    _copy(target, path);
  }
}

void _copy(String source, String target) {
  if (!FileSystemEntity.isDirectorySync(source)) {
    File(source).copySync(target);
    return;
  }
  Directory(target).createSync(recursive: true);
  for (final FileSystemEntity entity in Directory(source).listSync()) {
    final String name = entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    _copy(entity.path, '$target/$name');
  }
}

/// The `short_path` of another repository's file without its `../`.
String _withoutUp(String path) =>
    path.startsWith('../') ? 'external/${path.substring(3)}' : path;
