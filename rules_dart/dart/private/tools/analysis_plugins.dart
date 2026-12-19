// Inspects merged `analysis_options.yaml` files for top-level `plugins:`
// entries, following `include:` chains (`package:` and relative URIs).
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// A user-owned `analysis_options.yaml` that configures top-level `plugins:`.
typedef PluginWarning = ({String optionsFile, List<String> plugins});

const String _optionsBasename = 'analysis_options.yaml';
const String _packageConfigRel = '.dart_tool/package_config.json';
const String _wrapperMarker = '# rules_dart: staged project root';

/// Finds every governing user `analysis_options.yaml` under [project] whose
/// merged options (following all `include:` chains) configure top-level
/// `plugins:`.
///
/// External pub packages' own options files are never inspected unless
/// explicitly reached through a user options file's `include:` chain.
List<PluginWarning> findAnalyzerPlugins({
  required String project,
  required List<String> sources,
  String? Function(String path)? readFile,
  bool Function(String path)? fileExists,
  p.Context? pathContext,
}) {
  final p.Context ctx = pathContext ?? p.context;
  bool existsCheck(String path) =>
      fileExists != null ? fileExists(path) : File(path).existsSync();
  String? read(String path) {
    if (readFile != null) return readFile(path);
    final file = File(path);
    if (!file.existsSync()) return null;
    try {
      return file.readAsStringSync();
    } on FileSystemException {
      return null;
    }
  }

  final String normProject = ctx.normalize(ctx.absolute(project));
  final String srcRoot = ctx.join(normProject, 'src');
  final List<String> dartSources = _resolveDartSources(
    normProject: normProject,
    srcRoot: srcRoot,
    sources: sources,
    ctx: ctx,
  );
  if (dartSources.isEmpty) return const [];

  final governingByDisplay = <String, String>{};
  for (final sourcePath in dartSources) {
    final String? optionsPath = _nearestOptionsFile(
      sourcePath: sourcePath,
      normProject: normProject,
      srcRoot: srcRoot,
      fileExists: existsCheck,
      readFile: read,
      ctx: ctx,
    );
    if (optionsPath != null) {
      final String display = _displayPath(normProject, optionsPath, ctx);
      governingByDisplay.putIfAbsent(display, () => optionsPath);
    }
  }
  if (governingByDisplay.isEmpty) return const [];

  final Map<String, Uri> packageLibUris = _readPackageLibUris(
    normProject: normProject,
    readFile: read,
    ctx: ctx,
  );

  final warnings = <PluginWarning>[];
  final List<String> sortedDisplays = governingByDisplay.keys.toList()..sort();
  for (final display in sortedDisplays) {
    final String optionsPath = governingByDisplay[display]!;
    final Set<String> plugins = _collectPlugins(
      optionsPath: optionsPath,
      packageLibUris: packageLibUris,
      readFile: read,
      ctx: ctx,
      visited: <String>{},
    );
    if (plugins.isNotEmpty) {
      warnings.add((optionsFile: display, plugins: plugins.toList()));
    }
  }
  return warnings;
}

/// Formats [warnings] into the diagnostic text printed and written to the
/// `dart_analyze` output file.
String formatPluginWarnings(List<PluginWarning> warnings) =>
    [for (final w in warnings) _formatWarning(w)].join('\n');

String _formatWarning(PluginWarning w) =>
    '${w.optionsFile} lists analyzer plugins: ${w.plugins.join(', ')}.\n'
    'rules_dart does not run analyzer plugins, so their diagnostics are '
    'missing here.\n'
    'Set dart_analysis_config(ignore_plugins = True) to hide this.\n';

/// Whether [content] defines a top-level `plugins:` key in YAML.
bool yamlHasTopLevelPlugins(String content) {
  final YamlNode? root = _parseYaml(content);
  return root is YamlMap && root.nodes.containsKey('plugins');
}

/// Removes any top-level `plugins:` section from YAML [content], preserving
/// line numbers of subsequent lines for stock `dart analyze` diagnostics.
String stripTopLevelPlugins(String content) {
  final YamlNode? root = _parseYaml(content);
  if (root is! YamlMap) return content;
  final YamlNode? keyNode = _mapKeyNode(root, 'plugins');
  final YamlNode? valueNode = root.nodes['plugins'];
  if (keyNode == null || valueNode == null) return content;
  if (keyNode.span.start.column != 0) return content;

  final int startLine = keyNode.span.start.line;
  final int rawEndLine = valueNode.span.end.line;
  final int endLine = valueNode.span.end.column == 0 && rawEndLine > startLine
      ? rawEndLine - 1
      : rawEndLine;

  final bool trailingNewline = content.endsWith('\n');
  final List<String> lines = content.split('\n');
  if (trailingNewline && lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  for (var i = startLine; i <= endLine && i < lines.length; i++) {
    lines[i] = '';
  }
  return trailingNewline ? '${lines.join('\n')}\n' : lines.join('\n');
}

YamlNode? _parseYaml(String content) {
  try {
    return loadYamlNode(content);
  } on YamlException {
    return null;
  }
}

YamlNode? _mapKeyNode(YamlMap map, String keyName) {
  for (final Object? key in map.nodes.keys) {
    if (key is YamlScalar && key.value == keyName) {
      return key;
    }
  }
  return null;
}

List<String> _resolveDartSources({
  required String normProject,
  required String srcRoot,
  required List<String> sources,
  required p.Context ctx,
}) {
  if (sources.isNotEmpty) {
    return [
      for (final raw in sources)
        if (raw.endsWith('.dart'))
          if (ctx.isAbsolute(raw))
            ctx.normalize(raw)
          else
            ctx.normalize(ctx.join(normProject, raw)),
    ];
  }
  final searchDir = Directory(srcRoot).existsSync()
      ? Directory(srcRoot)
      : Directory(normProject);
  if (!searchDir.existsSync()) return const [];
  final found = <String>[];
  for (final FileSystemEntity entity in searchDir.listSync(recursive: true)) {
    final String path = ctx.normalize(entity.absolute.path);
    if (ctx.split(path).contains('.dart_tool')) continue;
    if (path.endsWith('.dart') && FileSystemEntity.isFileSync(path)) {
      found.add(path);
    }
  }
  return found..sort();
}

String? _nearestOptionsFile({
  required String sourcePath,
  required String normProject,
  required String srcRoot,
  required bool Function(String path) fileExists,
  required String? Function(String path) readFile,
  required p.Context ctx,
}) {
  final bool underSrc = ctx.isWithin(srcRoot, sourcePath);
  final stopRoot = underSrc ? srcRoot : normProject;
  if (!underSrc &&
      !ctx.equals(normProject, sourcePath) &&
      !ctx.isWithin(normProject, sourcePath)) {
    return null;
  }

  String dir = ctx.dirname(sourcePath);
  while (true) {
    final String candidate = ctx.join(dir, _optionsBasename);
    if (fileExists(candidate)) {
      if (ctx.equals(dir, normProject)) {
        final String? content = readFile(candidate);
        if (content != null && content.startsWith(_wrapperMarker)) {
          return null;
        }
      }
      return candidate;
    }
    if (ctx.equals(dir, stopRoot) || ctx.equals(dir, normProject)) {
      break;
    }
    final String parent = ctx.dirname(dir);
    if (parent == dir) break;
    dir = parent;
  }

  if (underSrc) {
    final String rootCandidate = ctx.join(normProject, _optionsBasename);
    if (fileExists(rootCandidate)) {
      final String? content = readFile(rootCandidate);
      if (content != null && !content.startsWith(_wrapperMarker)) {
        return rootCandidate;
      }
    }
  }
  return null;
}

String _displayPath(String normProject, String path, p.Context ctx) {
  final String relative = ctx
      .relative(path, from: normProject)
      .replaceAll(r'\', '/');
  return relative.startsWith('src/') ? relative.substring(4) : relative;
}

Map<String, Uri> _readPackageLibUris({
  required String normProject,
  required String? Function(String path) readFile,
  required p.Context ctx,
}) {
  final String configPath = ctx.join(normProject, _packageConfigRel);
  final String? text = readFile(configPath);
  if (text == null) return const {};

  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return const {};
  }
  if (decoded is! Map<Object?, Object?>) return const {};
  final Object? rawPackages = decoded['packages'];
  if (rawPackages is! List<Object?>) return const {};

  final String configDir = ctx.dirname(configPath);
  final Uri configDirUri = ctx.toUri(
    configDir.endsWith(ctx.separator)
        ? configDir
        : '$configDir${ctx.separator}',
  );

  final result = <String, Uri>{};
  for (final Object? entry in rawPackages) {
    if (entry is! Map<Object?, Object?>) continue;
    final Object? name = entry['name'];
    final Object? rootUri = entry['rootUri'];
    final Object? packageUri = entry['packageUri'];
    if (name is! String || rootUri is! String) continue;

    final Uri? parsedRoot = Uri.tryParse(rootUri.replaceAll(r'\', '/'));
    if (parsedRoot == null) continue;
    final Uri resolvedRoot = _ensureTrailingSlash(
      configDirUri.resolveUri(parsedRoot),
    );
    final Uri libUri = packageUri is String && packageUri.isNotEmpty
        ? _ensureTrailingSlash(
            resolvedRoot.resolve(packageUri.replaceAll(r'\', '/')),
          )
        : resolvedRoot;
    result[name] = libUri;
  }
  return result;
}

Uri _ensureTrailingSlash(Uri uri) =>
    uri.path.endsWith('/') ? uri : uri.replace(path: '${uri.path}/');

Set<String> _collectPlugins({
  required String optionsPath,
  required Map<String, Uri> packageLibUris,
  required String? Function(String path) readFile,
  required p.Context ctx,
  required Set<String> visited,
}) {
  final String normPath = ctx.normalize(ctx.absolute(optionsPath));
  if (!visited.add(normPath)) return <String>{};

  final String? content = readFile(normPath);
  if (content == null) return <String>{};

  final YamlNode? root = _parseYaml(content);
  if (root is! YamlMap) return <String>{};

  final plugins = <String>{};
  final List<String> includes = _extractIncludes(root.nodes['include']);
  for (final includeRef in includes) {
    final String? resolved = _resolveInclude(
      includeRef: includeRef,
      fromFile: normPath,
      packageLibUris: packageLibUris,
      ctx: ctx,
    );
    if (resolved == null) continue;
    plugins.addAll(
      _collectPlugins(
        optionsPath: resolved,
        packageLibUris: packageLibUris,
        readFile: readFile,
        ctx: ctx,
        visited: visited,
      ),
    );
  }

  final YamlNode? pluginsNode = root.nodes['plugins'];
  if (pluginsNode is YamlScalar && pluginsNode.value == null) {
    plugins.clear();
  } else if (pluginsNode is YamlMap) {
    for (final Object? key in pluginsNode.nodes.keys) {
      final Object? name = key is YamlScalar ? key.value : key;
      if (name is String && name.isNotEmpty && name != 'dependency_overrides') {
        plugins.add(name);
      }
    }
  }
  return plugins;
}

List<String> _extractIncludes(YamlNode? includeNode) {
  if (includeNode is YamlScalar) {
    final Object? value = includeNode.value;
    if (value is String && value.isNotEmpty) return [value];
  } else if (includeNode is YamlList) {
    return [
      for (final YamlNode item in includeNode.nodes)
        if (item case YamlScalar(:final String value) when value.isNotEmpty)
          value,
    ];
  }
  return const [];
}

String? _resolveInclude({
  required String includeRef,
  required String fromFile,
  required Map<String, Uri> packageLibUris,
  required p.Context ctx,
}) {
  final Uri? uri = Uri.tryParse(includeRef.replaceAll(r'\', '/'));
  if (uri != null && uri.isScheme('package')) {
    final List<String> segments = uri.pathSegments;
    if (segments.length < 2) return null;
    final String pkgName = segments.first;
    final Uri? libUri = packageLibUris[pkgName];
    if (libUri == null) return null;
    final String rel = segments.sublist(1).join('/');
    return ctx.normalize(ctx.fromUri(libUri.resolve(rel)));
  }
  if (uri != null && uri.isScheme('file')) {
    return ctx.normalize(ctx.fromUri(uri));
  }
  final List<String> parts = p.posix.split(includeRef.replaceAll(r'\', '/'));
  return ctx.normalize(ctx.joinAll([ctx.dirname(fromFile), ...parts]));
}
