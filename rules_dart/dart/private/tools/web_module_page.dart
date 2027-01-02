// The page part that loads and starts a Dart program compiled to web modules.
//
// A web module is a directory of JavaScript files in the SDK's library bundle
// format (`dartdevc --modules=ddc --canary`) with an `index.json`:
//
//   {"files": [{"path": "a.js",
//               "libraries": {"package:a/a.dart": ["package:b/b.dart"]}}]}
//
// Each library a file defines comes with the libraries it imports. The source
// map of `a.js` lies beside it as `a.js.map`.
//
// The module loader links libraries by name when they are first used, so a
// library that no file defines would fail in the middle of the program. It is
// reported here instead, before the page starts.
//
// A module that a flavour did not change can be a note that it is the same as
// the shared one (`lib/same_note.dart`). The page then loads the files of the
// shared one, which have to be those the note means.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'lib/same_note.dart';

/// How many scripts the page asks for at the same time.
///
/// Chrome can stop answering when a page asks for thousands at once
/// (flutter/flutter#169574); `flutter_tools` takes the same number in CI.
const int maxScriptRequests = 100;

/// The modules cannot be made into one page.
class WebModulePageException implements Exception {
  WebModulePageException(this.message);

  /// What is wrong, and where.
  final String message;

  @override
  String toString() => message;
}

/// One JavaScript file of a [WebModule].
class WebModuleFile {
  WebModuleFile({
    required this.url,
    required this.libraries,
    this.path = '',
    this.notes = const [],
  });

  /// Where the page finds the file, relative to the page's root.
  final String url;

  /// The URI of each library the file defines, with those it imports.
  final Map<String, List<String>> libraries;

  /// Where the file is in its module.
  final String path;

  /// The [WebModule.notes] of its module.
  final List<SharedDirectory> notes;

  /// Checks that the file is the one that each note means. Its source map has to
  /// be there and as long as it was: a page with another one only shows other
  /// lines. A worker gives the same [read] for each request.
  void check(NotedFiles read) => _inPage(() {
    if (notes.isEmpty) return;
    final NotedFile? found = read.at('${notes.first.shared}/$path');
    for (final SharedDirectory note in notes) {
      note
        ..check(path, found)
        ..checkLength('$path.map');
    }
  });
}

/// What [check] returns. A note that does not go with its shared directory is a
/// fault of the page.
T _inPage<T>(T Function() check) {
  try {
    return check();
  } on SharedDirectoryException catch (e) {
    throw WebModulePageException(e.message);
  }
}

/// The note in [directory], a module that a flavour may not have changed, which
/// means the module in [shared]; null when [directory] holds the module itself.
///
/// A worker gives the same [read] for each request.
SharedDirectory? webModuleNote(
  String directory,
  String shared,
  NotedFiles read,
) => _inPage(() => read.noteOf(directory, shared));

/// One module directory, read from its `index.json`.
class WebModule {
  WebModule({required this.name, required this.files, this.notes = const []});

  /// Reads the `index.json` of [directory], which the page finds at [url].
  ///
  /// The [notes] are those that mean [directory], whose index has to be the one
  /// that they list. Its other files are checked when they are read
  /// ([WebModuleFile.check]).
  factory WebModule.read(
    String directory, {
    required String name,
    required String url,
    List<SharedDirectory> notes = const [],
  }) {
    final index = File('$directory/index.json');
    final String text;
    try {
      if (notes.isEmpty) {
        text = index.readAsStringSync();
      } else {
        final Uint8List bytes = index.readAsBytesSync();
        final NotedFile found = notedFileOf(bytes);
        _inPage(() {
          for (final note in notes) {
            note.check('index.json', found);
          }
        });
        text = utf8.decode(bytes, allowMalformed: true);
      }
    } on FileSystemException catch (e) {
      _inPage(() => notes.firstOrNull?.check('index.json', null));
      throw WebModulePageException(
        'cannot read the index of web module $name: ${e.message} '
        '(${index.path})',
      );
    }
    return WebModule.parse(text, name: name, url: url, notes: notes);
  }

  /// Parses [text], the `index.json` of the module [name].
  factory WebModule.parse(
    String text, {
    required String name,
    required String url,
    List<SharedDirectory> notes = const [],
  }) {
    Never malformed(String what) => throw WebModulePageException(
      'the index.json of web module $name is malformed: $what',
    );
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException catch (e) {
      malformed(e.message);
    }
    final Object? files = json is Map<String, Object?> ? json['files'] : null;
    if (files is! List<Object?>) malformed('"files" is not a list');
    final result = <WebModuleFile>[];
    for (final Object? entry in files) {
      if (entry is! Map<String, Object?>) malformed('a file is not an object');
      final Object? path = entry['path'];
      if (path is! String || path.isEmpty) malformed('a file has no "path"');
      final Object? libraries = entry['libraries'];
      if (libraries is! Map<String, Object?>) {
        malformed('"libraries" of $path is not an object');
      }
      result.add(
        WebModuleFile(
          url: '$url/$path',
          path: path,
          notes: notes,
          libraries: {
            for (final MapEntry(key: library, value: imports)
                in libraries.entries)
              library:
                  imports is List<Object?> &&
                      imports.every((uri) => uri is String)
                  ? imports.cast<String>()
                  : malformed(
                      'the imports of $library are not a list of library URIs',
                    ),
          },
        ),
      );
    }
    return WebModule(name: name, files: result, notes: notes);
  }

  /// The name that messages call the module by.
  final String name;

  /// The module's files, in the order of its index.
  final List<WebModuleFile> files;

  /// The notes that led to the module.
  final List<SharedDirectory> notes;
}

/// The SDK files a page loads before its modules, relative to the page's root.
typedef WebModuleSdk = ({
  String moduleLoader,
  String dartSdk,
  String stackTraceMapper,
});

/// A script that holds several files of a program, one after another.
///
/// The `lines` are those, counted from 1, at which the files start.
typedef JoinedScript = ({String url, List<int> lines});

/// Whether [uri] names a library that `dart_sdk.js` defines.
bool _isSdkLibrary(String uri) => uri.startsWith('dart:') || uri == 'dartx';

/// The files of [modules] that the program of [entry] uses, in the given order.
///
/// A file is loaded when the program reaches one of its libraries. What its
/// other libraries import does not matter: the loader runs none of them, and a
/// whole-program compile does not look at them either. Throws a
/// [WebModulePageException] when two modules define the same library, or when
/// [entry] or a library that the program reaches is in no module.
List<WebModuleFile> filesOfProgram(List<WebModule> modules, String entry) {
  final definedBy = <String, (WebModule, WebModuleFile)>{};
  for (final module in modules) {
    for (final WebModuleFile file in module.files) {
      for (final String library in file.libraries.keys) {
        final (WebModule, WebModuleFile)? other = definedBy[library];
        if (other != null) {
          throw WebModulePageException(
            identical(other.$1, module)
                ? '$library is defined twice in ${module.name}: in '
                      '${other.$2.url} and in ${file.url}'
                : '$library is defined by two modules: ${other.$1.name} and '
                      '${module.name}. A source file can belong to one target '
                      'only.',
          );
        }
        definedBy[library] = (module, file);
      }
    }
  }

  final (WebModule, WebModuleFile)? start = definedBy[entry];
  if (start == null) {
    throw WebModulePageException(
      'none of the ${modules.length} web modules defines the entry library '
      '$entry',
    );
  }
  final used = <WebModuleFile>{start.$2};
  final reached = <String>{entry};
  final pending = <String>[entry];
  while (pending.isNotEmpty) {
    final String library = pending.removeLast();
    final (WebModule module, WebModuleFile file) = definedBy[library]!;
    for (final String import in file.libraries[library]!) {
      if (_isSdkLibrary(import) || !reached.add(import)) continue;
      final (WebModule, WebModuleFile)? target = definedBy[import];
      if (target == null) {
        throw WebModulePageException(
          '$import is in none of the ${modules.length} web modules. '
          '$library of ${module.name} imports it (${file.url}). Is a '
          'dependency missing?',
        );
      }
      used.add(target.$2);
      pending.add(import);
    }
  }
  return [
    for (final module in modules)
      for (final WebModuleFile file in module.files)
        if (used.contains(file)) file,
  ];
}

/// The script that loads [files] and runs the `main` of [entry].
///
/// The files are those of [filesOfProgram]. Others can be among them: the page
/// runs no library that the program does not reach.
///
/// Every URL is relative to the page's root, which is [rootDepth] directories
/// above the one the script is served from.
///
/// With [joined], the page loads these scripts instead of the files. Together
/// they hold [files], in that order. Stack traces and load errors name the files
/// all the same.
///
/// With [clearStorage], the page first clears `localStorage`, `sessionStorage`
/// and the cookies that it can see.
///
/// A failure to load is written to the console and sent as the
/// `dartLoadException` event that `package:test`'s page reports to the runner.
String webModulePageScript({
  required List<WebModuleFile> files,
  required String entry,
  required WebModuleSdk sdk,
  int rootDepth = 0,
  bool nativeNonNullAsserts = false,
  List<JoinedScript> joined = const [],
  bool clearStorage = false,
}) {
  final String config = const JsonEncoder.withIndent('  ').convert({
    'entry': entry,
    'root': rootDepth == 0 ? './' : '../' * rootDepth,
    'moduleLoader': _asUrl(sdk.moduleLoader),
    'stackTraceMapper': _asUrl(sdk.stackTraceMapper),
    'dartSdk': _asUrl(sdk.dartSdk),
    'files': [for (final file in files) _asUrl(file.url)],
    'joined': [
      for (final script in joined)
        {'url': _asUrl(script.url), 'lines': script.lines},
    ],
    'options': {if (nativeNonNullAsserts) 'nativeNonNullAsserts': true},
    'maxRequests': maxScriptRequests,
    if (clearStorage) 'clearStorage': true,
  });
  return '$_scriptHead${_asciiOnly(config)}$_scriptTail';
}

/// [json] with escapes for what is not ASCII, so that no charset changes it.
String _asciiOnly(String json) => json.replaceAllMapped(
  RegExp(r'[^\x00-\x7f]'),
  (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
);

/// [path] as a relative URL: `%`, `#`, `?` and blanks in a path are names here.
String _asUrl(String path) =>
    path.split('/').map(Uri.encodeComponent).join('/');

const String _scriptHead = r'''
// Generated by rules_dart: loads a Dart program from its compiled modules and
// starts it.
(function (config) {
  'use strict';
  const self_ = document.currentScript;
  const root = new URL(config.root, self_.src);
  const urlOf = (path) => new URL(path, root).href;
  const policy = window.trustedTypes
      ? trustedTypes.createPolicy('rules_dart#modules', {createScriptURL: (url) => url})
      : {createScriptURL: (url) => url};

  if (config.clearStorage) {
    localStorage.clear();
    sessionStorage.clear();
    // A cookie goes only under the path it was set for. The page sees those of
    // its own directory and of each one above.
    const parts = location.pathname.split('/').slice(0, -1);
    for (const cookie of document.cookie.split('; ')) {
      for (let i = 1; i <= parts.length; i++) {
        const path = parts.slice(0, i).join('/');
        for (const at of [path, path + '/']) {
          if (at) document.cookie = cookie.split('=')[0] + '=; max-age=0; path=' + at;
        }
      }
    }
  }

  let failed = false;
  function fail(message) {
    if (failed) return;
    failed = true;
    console.error(message);
    window.dispatchEvent(new CustomEvent('dartLoadException', {detail: message}));
  }

  // Where a line of a joined script comes from: the file, and the line in it.
  const joined = new Map();
  let first = 0;
  for (const {url, lines} of config.joined) {
    joined.set(urlOf(url), {files: config.files.slice(first, first += lines.length), lines});
  }
  function originOf(url, line) {
    const script = joined.get(url);
    if (!script) return [url, line];
    let low = 0;
    let high = script.lines.length - 1;
    while (low < high) {
      const middle = Math.ceil((low + high) / 2);
      if (script.lines[middle] <= line) low = middle;
      else high = middle - 1;
    }
    return [urlOf(script.files[low]), line - script.lines[low] + 1];
  }
  function withOrigins(trace) {
    for (const url of joined.keys()) {
      trace = trace.split(url + ':').map((part, i) => {
        const line = i == 0 ? null : /^\d+/.exec(part);
        if (line == null) return i == 0 ? part : url + ':' + part;
        return originOf(url, Number(line[0])).join(':') + part.slice(line[0].length);
      }).join('');
    }
    return trace;
  }

  const onError = (event) => fail('A compiled Dart module failed to load: ' + event.message +
      ' (' + originOf(event.filename, event.lineno)[0] + ')');
  window.addEventListener('error', onError);

  // Loads scripts, which run in the order of `urls`, and then calls `done`.
  function load(urls, done) {
    let next = 0;
    let open = urls.length;
    function one() {
      if (failed || next == urls.length) return;
      const script = document.createElement('script');
      const url = urls[next++];
      script.async = false;
      // The compiler writes UTF-8 and says so nowhere. A page without a charset
      // would read `dart_sdk.js` wrongly, and `Uri.parse` would fail in it.
      script.charset = 'utf-8';
      if (self_.nonce) script.nonce = self_.nonce;
      script.onload = () => {
        if (--open == 0 && !failed) done();
        else one();
      };
      script.onerror = () => fail('Failed to load script at ' + url + '.');
      script.src = policy.createScriptURL(url);
      document.head.appendChild(script);
    }
    for (let i = 0; i < config.maxRequests; i++) one();
  }

  // The SDK's mapper asks for the source map of a script when a stack trace
  // that names the script is turned into text, and not before.
  const mapped = new Set([config.dartSdk, ...config.files].map(urlOf));
  function sourceMapOf(url) {
    if (!mapped.has(url)) return null;
    try {
      const request = new XMLHttpRequest();
      request.open('GET', url + '.map', false);
      request.send();
      if (request.status != 200) return null;
      if (url != urlOf(config.dartSdk)) return request.responseText;
      // The SDK's own map names files of the SDK's source tree.
      const map = JSON.parse(request.responseText);
      map.sources = map.sources.map((source) =>
          source.replace(/^.*?lib\/(_internal\/)?/, 'dart:$1'));
      return JSON.stringify(map);
    } catch (_) {
      return null;
    }
  }

  // The SDK's mapper takes the sources of a map for paths beside the script,
  // and they are URIs: what it puts before a URI goes, and a file of the
  // workspace is named by its path in it.
  function dartStackTrace(mapper, trace) {
    const frames = mapper(trace).split('\n').map((line) => {
      const frame = /^(\S+ \d+:\d+) +(\S.*)$/.exec(line);
      return frame == null ? [line] : [
        frame[1].replace(/^.*?(?=(package|dart|org-dartlang-[a-z]+):)/, '')
            .replace(/^org-dartlang-root:\/+/, ''),
        frame[2],
      ];
    });
    const width = Math.max(...frames.map((frame) => frame.length == 2 ? frame[0].length : 0));
    return frames.map((frame) =>
        frame.length == 2 ? frame[0].padEnd(width + 2) + frame[1] : frame[0]).join('\n');
  }

  const scripts = joined.size == 0 ? config.files : config.joined.map((script) => script.url);
  load([config.moduleLoader, config.stackTraceMapper, config.dartSdk, ...scripts].map(urlOf), () => {
    const traces = window.$dartStackTraceUtility;
    const mapper = traces.mapper;
    traces.ready = true;
    traces.setSourceMapProvider(sourceMapOf);
    traces.mapper = (trace) => dartStackTrace(mapper, withOrigins(trace));
    window.removeEventListener('error', onError);
    try {
      dartDevEmbedder.runMain(config.entry, config.options);
    } catch (error) {
      fail('Failed to start ' + config.entry + ': ' + withOrigins(String(error && error.stack || error)));
      throw error;
    }
  });
})(''';

const String _scriptTail = ');\n';
