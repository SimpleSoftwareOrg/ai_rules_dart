/// The part of the test launcher that a browser test on compiled web modules
/// uses: it lays out the directory that `package:test` serves.
library;

import 'dart:io';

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
/// Throws a [WebModulePageException] when the modules make no program.
void layOutWebModules({
  required WebModulesSpec spec,
  required Directory directory,
  required String testPath,
  required String Function(String shortPath) locate,
}) {
  final List<WebModule> modules = [
    for (final String path in spec.modules)
      WebModule.read(
        locate(path),
        name: path,
        url: 'modules/${_withoutUp(path)}',
      ),
  ];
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
  );
  File('${directory.path}/$testPath.browser_test.dart.js')
    ..createSync(recursive: true)
    ..writeAsStringSync(script);
  void link(String url, String shortPath) =>
      _linkOrCopy(locate(shortPath), '${directory.path}/$url');
  for (final String path in spec.modules) {
    link('modules/${_withoutUp(path)}', path);
  }
  link('sdk/ddc_module_loader.js', spec.moduleLoader);
  link('sdk/dart_sdk.js', spec.dartSdk);
  link('sdk/dart_sdk.js.map', spec.dartSdkMap);
  link('sdk/dart_stack_trace_mapper.js', spec.stackTraceMapper);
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
