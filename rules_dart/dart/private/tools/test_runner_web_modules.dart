/// The part of the test launcher that a browser test on compiled web modules
/// uses: it lays out the directory that `package:test` serves.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lib/same_note.dart';
import 'web_module_page.dart';

/// The program of a browser test, as `<name>.web_modules` lists it.
///
/// Every file and directory is a `short_path`. `shared` has, for each module
/// that a flavour fixed up, the shared one it may be a note of.
typedef WebModulesSpec = ({
  String entry,
  List<String> modules,
  Map<String, String> shared,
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
  final shared = <String, String>{};
  String? noted;
  for (final line in lines) {
    if (line.isEmpty) continue;
    final int cut = line.indexOf('=');
    if (cut < 0) throw FormatException('no "=" in the line "$line"');
    final String key = line.substring(0, cut);
    final String value = line.substring(cut + 1);
    if (key == 'module') {
      modules.add(value);
    } else if (key == 'noted') {
      noted = value;
    } else if (key == 'shared') {
      shared[noted ?? (throw const FormatException('no "noted=" before'))] =
          value;
      noted = null;
    } else {
      single[key] = value;
    }
  }
  String required(String key) =>
      single[key] ?? (throw FormatException('no line "$key="'));
  return (
    entry: required('entry'),
    modules: modules,
    shared: shared,
    moduleLoader: required('module_loader'),
    dartSdk: required('dart_sdk'),
    dartSdkMap: required('dart_sdk_map'),
    stackTraceMapper: required('stack_trace_mapper'),
    nativeNonNullAsserts: single['native_non_null_asserts'] == 'true',
  );
}

/// A browser test: where `package:test` looks for it, and its program.
typedef WebTestProgram = ({String testPath, WebModulesSpec spec});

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
}) => layOutWebModuleGroup(
  tests: [(testPath: testPath, spec: spec)],
  directory: directory,
  locate: locate,
  join: join,
);

/// Fills [directory] as [layOutWebModules] does, for [tests] that run one after
/// another in one browser.
///
/// The script of what the tests depend on is one for all of them, so that the
/// browser compiles it once. Where that cannot be, as two tests would find
/// other sources behind the same library, each page loads its files one by one.
///
/// Every page but that of a single test clears what the one before left in the
/// storage and the cookies.
void layOutWebModuleGroup({
  required List<WebTestProgram> tests,
  required Directory directory,
  required String Function(String shortPath) locate,
  bool join = true,
}) {
  // Where each module is, which is the shared one for a note of it. What is a
  // note of the same module in two tests is then one module.
  final checked = NotedFiles();
  final places = <String, String>{};
  final notes = <String, List<SharedDirectory>>{};
  for (final test in tests) {
    for (final String path in test.spec.modules) {
      if (places.containsKey(path)) continue;
      final String? shared = test.spec.shared[path];
      final SharedDirectory? note = shared == null
          ? null
          : webModuleNote(locate(path), locate(shared), checked);
      final String place = places[path] = note == null ? path : shared!;
      notes.putIfAbsent(place, () => []).addAll([?note]);
    }
  }
  final read = <String, WebModule>{};
  notes.forEach((path, notes) {
    final url = 'modules/${_withoutUp(path)}';
    read[path] = WebModule.read(
      locate(path),
      name: path,
      url: url,
      notes: notes,
    );
    _linkOrCopy(locate(path), '${directory.path}/$url');
  });
  final WebModulesSpec sdk = tests.first.spec;
  for (final (url, shortPath) in [
    ('sdk/ddc_module_loader.js', sdk.moduleLoader),
    ('sdk/dart_sdk.js', sdk.dartSdk),
    ('sdk/dart_sdk.js.map', sdk.dartSdkMap),
    ('sdk/dart_stack_trace_mapper.js', sdk.stackTraceMapper),
  ]) {
    _linkOrCopy(locate(shortPath), '${directory.path}/$url');
  }
  final List<_Program> programs = [
    for (final test in tests)
      _Program.of([
        for (final path in test.spec.modules) read[places[path]]!,
      ], test.spec.entry),
  ];
  for (final WebModuleFile file in {for (final p in programs) ...p.files}) {
    file.check(checked);
  }
  final List<WebModuleFile>? shared = join
      ? _sharedFiles(programs, directory)
      : null;
  final JoinedScript? sharedScript = shared == null || shared.isEmpty
      ? null
      : _writeJoined('joined/deps.js', shared, directory);
  for (final (i, test) in tests.indexed) {
    final _Program program = programs[i];
    final String script = webModulePageScript(
      files: shared == null ? program.files : [...shared, ...program.own],
      entry: test.spec.entry,
      sdk: (
        moduleLoader: 'sdk/ddc_module_loader.js',
        dartSdk: 'sdk/dart_sdk.js',
        stackTraceMapper: 'sdk/dart_stack_trace_mapper.js',
      ),
      rootDepth: '/'.allMatches(test.testPath).length,
      nativeNonNullAsserts: test.spec.nativeNonNullAsserts,
      joined: [
        if (shared != null) ...[
          ?sharedScript,
          _writeJoined(
            tests.length == 1 ? 'joined/main.js' : 'joined/$i/main.js',
            program.own,
            directory,
          ),
        ],
      ],
      clearStorage: tests.length > 1,
    );
    File('${directory.path}/${test.testPath}.browser_test.dart.js')
      ..createSync(recursive: true)
      ..writeAsStringSync(script);
  }
}

/// The files of a program: those before the first file of the module that
/// defines its entry, and the rest.
class _Program {
  _Program(this.dependencies, this.own);

  factory _Program.of(List<WebModule> modules, String entry) {
    final List<WebModuleFile> files = filesOfProgram(modules, entry);
    final WebModule module = modules.firstWhere(
      (module) => module.files.any((file) => file.libraries.containsKey(entry)),
    );
    final int cut = files.indexWhere(module.files.contains);
    return _Program(files.sublist(0, cut), files.sublist(cut));
  }

  final List<WebModuleFile> dependencies;
  final List<WebModuleFile> own;

  List<WebModuleFile> get files => [...dependencies, ...own];
}

/// What every file of the compiler begins with. Another beginning could be a
/// `"use strict"`, which in a joined script would hold for the wrong files.
final Uint8List _fileStart = ascii.encode('dartDevEmbedder.');

/// The files that any of [programs] depends on, for one script, or null when
/// the files cannot be joined.
///
/// That is when a file does not begin as the compiler writes it, and when a page
/// would get two files that define the same library.
List<WebModuleFile>? _sharedFiles(
  List<_Program> programs,
  Directory directory,
) {
  final Set<WebModuleFile> shared = {
    for (final program in programs) ...program.dependencies,
  };
  final definedBy = <String, WebModuleFile>{};
  for (final file in shared) {
    for (final String library in file.libraries.keys) {
      if (definedBy.putIfAbsent(library, () => file) != file) return null;
    }
  }
  for (final program in programs) {
    for (final WebModuleFile file in program.own) {
      if (file.libraries.keys.any(definedBy.containsKey)) return null;
    }
  }
  for (final WebModuleFile file in {
    ...shared,
    for (final p in programs) ...p.own,
  }) {
    if (!_startsWith(_read(file, directory), _fileStart)) return null;
  }
  return shared.toList();
}

Uint8List _read(WebModuleFile file, Directory directory) {
  try {
    return File('${directory.path}/${file.url}').readAsBytesSync();
  } on FileSystemException catch (e) {
    throw WebModulePageException(
      'cannot read ${file.url}, which the index of its web module names: '
      '${e.message}',
    );
  }
}

/// Writes [files] into the script [url] below [directory], where the files
/// themselves are.
JoinedScript _writeJoined(
  String url,
  List<WebModuleFile> files,
  Directory directory,
) {
  final output = File('${directory.path}/$url')..createSync(recursive: true);
  return (
    url: url,
    lines: joinFiles([for (final f in files) _read(f, directory)], output),
  );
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
