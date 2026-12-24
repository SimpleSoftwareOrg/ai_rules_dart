/// Merges what `dump-package` and `describe --type json` say about one package into the model's
/// shape, as docs/swiftpm-model.md, "What each tool supplies", tabulates: `dump-package` supplies
/// settings, conditions, dependencies, resources as written, public headers path, binary `url` and
/// `checksum`; `describe` supplies the source files, `c99name` and the module type.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:swiftpm_pin/src/util.dart';

/// A package dependency whose package is not known by name yet: `byName` entries of `dump-package`.
const String byNameMarker = '_by_name';

/// The record of one evaluated package: every target the model can express, and the products, with
/// dependencies on other packages named by their display name (`_package`), which [assemble] turns
/// into identities.
///
/// [dump] and [describe] are the decoded outputs; [packageDir] is the real directory they were run in
/// (headers are listed from it; its path never enters the record).
Map<String, Object?> packageRecord({
  required Map<String, Object?> dump,
  required Map<String, Object?>? describe,
  required String packageDir,
}) {
  final name = '${dump['name']}';
  final described = <String, Map<String, Object?>>{
    for (final Object? t in (describe?['targets'] as List?) ?? const [])
      if (t is Map<String, Object?>) '${t['name']}': t,
  };
  final rawTargets = <String, Map<String, Object?>>{
    for (final Object? t in dump['targets'] as List? ?? const [])
      if (t is Map<String, Object?>) '${t['name']}': t,
  };
  final targets = <String, Object?>{};
  final skipped = <String, String>{};
  for (final MapEntry<String, Map<String, Object?>> e in rawTargets.entries) {
    final Map<String, Object?> t = e.value;
    final Object? type = t['type'];
    if (type == 'binary') {
      targets[e.key] = {
        'kind': 'binary',
        'url': _need(t, 'url', name, e.key),
        'checksum': _need(t, 'checksum', name, e.key),
      };
    } else if (type == 'regular') {
      targets[e.key] = _target(
        name,
        e.key,
        t,
        described[e.key],
        rawTargets.keys.toSet(),
        packageDir,
      );
    } else {
      skipped[e.key] = '$type';
    }
  }
  final products = <String, Object?>{};
  for (final Object? product in dump['products'] as List? ?? const []) {
    if (product is Map<String, Object?>) {
      products['${product['name']}'] = [
        for (final Object? t in product['targets'] as List? ?? const []) '$t',
      ];
    }
  }
  return {
    'name': name,
    if (dump['defaultLocalization'] != null)
      'default_localization': '${dump['defaultLocalization']}',
    'targets': targets,
    'skipped': skipped,
    'products': products,
    'traits': [
      for (final Object? t in dump['traits'] as List? ?? const [])
        if (t is Map && t['name'] != 'default') '${t['name']}',
    ],
  };
}

/// The plugin's own package for the model's `plugins.<name>.own` (schema 2): the targets of the
/// plugin's `Package.swift` that have resources, plus any reached `binary_targets`, in a model
/// package's shape.
///
/// Only resources and binary targets are modelled: the plugin's source code stays on the Apple
/// (pods) model, so a regular target's settings and dependencies are left out. Returns `null` when
/// no target has a resource and no binary target is reached.
Map<String, Object?>? ownPackage({
  required Map<String, Object?> dump,
  required Map<String, Object?>? describe,
  required String packageDir,
  String manifestText = '',
}) {
  final name = '${dump['name']}';
  final described = <String, Map<String, Object?>>{
    for (final Object? t in (describe?['targets'] as List?) ?? const [])
      if (t is Map<String, Object?>) '${t['name']}': t,
  };
  final rawTargets = <String, Map<String, Object?>>{};
  for (final Object? raw in dump['targets'] as List? ?? const []) {
    if (raw is Map<String, Object?> && raw['name'] != null) {
      rawTargets['${raw['name']}'] = raw;
    }
  }
  final targets = <String, Object?>{};
  for (final Object? raw in dump['targets'] as List? ?? const []) {
    if (raw is! Map<String, Object?> || raw['type'] != 'regular') continue;
    final Map<String, Object?>? d = described['${raw['name']}'];
    if (d == null || ((d['resources'] as List?) ?? const []).isEmpty) continue;
    targets['${raw['name']}'] = _target(
      name,
      '${raw['name']}',
      {...raw, 'settings': const [], 'dependencies': const []},
      d,
      const {},
      packageDir,
    );
  }
  final Map<String, Object?> binaryTargets = _ownBinaryTargets(
    package: name,
    dump: dump,
    rawTargets: rawTargets,
    packageDir: packageDir,
  );
  if (binaryTargets.isNotEmpty && manifestText.isNotEmpty) {
    checkOwnBinaryTargetManifest(
      plugin: name,
      manifestText: manifestText,
      binaryTargetNames: binaryTargets.keys.toSet(),
    );
  }
  if (targets.isEmpty && binaryTargets.isEmpty) return null;
  return {
    'name': name,
    if (dump['defaultLocalization'] != null)
      'default_localization': '${dump['defaultLocalization']}',
    'targets': targets,
    if (binaryTargets.isNotEmpty) 'binary_targets': binaryTargets,
    'products': <String, Object?>{},
    'traits': <Object?>[],
  };
}

Map<String, Object?> _ownBinaryTargets({
  required String package,
  required Map<String, Object?> dump,
  required Map<String, Map<String, Object?>> rawTargets,
  required String packageDir,
}) {
  final byLower = <String, String>{
    for (final String n in rawTargets.keys) n.toLowerCase(): n,
  };
  final reached = <String>{};
  final work = <String>[];
  final List<Object?> products = dump['products'] as List<Object?>? ?? const [];
  var hasLibraryProduct = false;
  for (final prod in products) {
    if (prod is! Map<String, Object?>) continue;
    final Object? pType = prod['type'];
    final bool isLib =
        pType == null || (pType is Map && pType.containsKey('library'));
    if (!isLib) continue;
    hasLibraryProduct = true;
    for (final Object? tName in prod['targets'] as List? ?? const []) {
      final String? resolved = byLower['$tName'.toLowerCase()];
      if (resolved != null && reached.add(resolved)) work.add(resolved);
    }
  }
  if (!hasLibraryProduct) {
    for (final MapEntry<String, Map<String, Object?>> e in rawTargets.entries) {
      final Object? type = e.value['type'];
      if (type == 'regular' && reached.add(e.key)) work.add(e.key);
    }
  }
  while (work.isNotEmpty) {
    final String cur = work.removeLast();
    final Map<String, Object?>? t = rawTargets[cur];
    if (t == null || t['type'] != 'regular') continue;
    for (final Object? dep in t['dependencies'] as List? ?? const []) {
      if (dep is! Map || dep.length != 1) continue;
      final kind = '${dep.keys.single}';
      final body = dep.values.single as List<Object?>;
      if ((kind == 'target' || kind == 'byName') && body.isNotEmpty) {
        final String? resolved = byLower['${body[0]}'.toLowerCase()];
        if (resolved != null && reached.add(resolved)) work.add(resolved);
      }
    }
  }
  final out = <String, Object?>{};
  for (final String name in rawTargets.keys) {
    if (!reached.contains(name)) continue;
    final Map<String, Object?> t = rawTargets[name]!;
    if (t['type'] != 'binary') continue;
    if (t['url'] != null) {
      out[name] = {
        'url': '${t['url']}',
        'checksum': '${_need(t, 'checksum', package, name)}',
      };
    } else if (t['path'] != null) {
      out[name] = {
        'path': _ownBinaryPath('${t['path']}', packageDir, package, name),
      };
    } else {
      throw PinException(
        'package $package, target $name: `dump-package` has neither `url` nor `path` for a binary target',
      );
    }
  }
  return out;
}

String _ownBinaryPath(
  String rawPath,
  String packageDir,
  String package,
  String target,
) {
  final String normalized;
  if (p.isAbsolute(rawPath)) {
    normalized = _relative(rawPath, packageDir, package, target);
  } else {
    normalized = p.posix.normalize(rawPath.replaceAll(r'\', '/'));
    if (normalized.isEmpty ||
        normalized == '.' ||
        normalized == '..' ||
        normalized.startsWith('../')) {
      throw PinException(
        'package $package, target $target: binary target path `$rawPath` leaves the plugin SwiftPM directory',
      );
    }
  }
  return normalized;
}

/// Refuses a plugin manifest that declares a binary target inside `#if` or computes a binary
/// target's `url`, `checksum`, or `path` from `#if` or environment values (`ProcessInfo`).
void checkOwnBinaryTargetManifest({
  required String plugin,
  required String manifestText,
  required Set<String> binaryTargetNames,
}) {
  final String code = _stripSwiftCommentsKeepStrings(manifestText);
  final bool hasIfDirective = RegExp(
    r'^\s*#\s*if\b',
    multiLine: true,
  ).hasMatch(code);
  final bool hasEnvLookup =
      code.contains('ProcessInfo') && code.contains('environment');

  // Track `#if` / `#endif` nesting to detect `.binaryTarget(...)` inside `#if`.
  var ifDepth = 0;
  for (final String line in code.split('\n')) {
    final String trimmed = line.trimLeft();
    if (RegExp(r'^#\s*if\b').hasMatch(trimmed)) {
      ifDepth++;
    } else if (RegExp(r'^#\s*endif\b').hasMatch(trimmed) && ifDepth > 0) {
      ifDepth--;
    } else if (ifDepth > 0 && _containsBinaryTargetCall(trimmed)) {
      throw PinException(
        'plugin $plugin: `.binaryTarget` is inside `#if`, which cannot be pinned statically; '
        'declare it outside `#if` with literal values',
      );
    }
  }

  // Inspect each `.binaryTarget(...)` call's arguments.
  final callRegex = RegExp(r'\.\s*binaryTarget\s*\(');
  for (final RegExpMatch match in callRegex.allMatches(code)) {
    final String? argsText = _balancedParenBody(code, match.end);
    if (argsText == null) continue;
    final Map<String, String> args = _splitSwiftKwargs(argsText);
    final String btName = _unquotePlainSwiftString(args['name'] ?? '') ?? '';
    if (btName.isNotEmpty &&
        binaryTargetNames.isNotEmpty &&
        !binaryTargetNames.contains(btName)) {
      continue;
    }
    final label = btName.isEmpty ? 'binaryTarget' : 'binary target `$btName`';
    for (final key in const ['url', 'checksum', 'path']) {
      final String? value = args[key];
      if (value == null) continue;
      if (_isPlainSwiftStringLiteral(value)) continue;
      if (value.contains('ProcessInfo') ||
          value.contains('environment') ||
          hasEnvLookup) {
        throw PinException(
          'plugin $plugin: $label computes `$key` with environment values, which cannot be pinned statically',
        );
      }
      if (hasIfDirective) {
        throw PinException(
          'plugin $plugin: $label computes `$key` with `#if`, which cannot be pinned statically',
        );
      }
    }
  }
}

bool _containsBinaryTargetCall(String codeLine) =>
    RegExp(r'\.\s*binaryTarget\s*\(').hasMatch(_maskSwiftStrings(codeLine));

String _stripSwiftCommentsKeepStrings(String text) {
  final out = StringBuffer();
  var i = 0;
  var blockDepth = 0;
  while (i < text.length) {
    if (blockDepth > 0) {
      if (i + 1 < text.length && text[i] == '/' && text[i + 1] == '*') {
        blockDepth++;
        i += 2;
      } else if (i + 1 < text.length && text[i] == '*' && text[i + 1] == '/') {
        blockDepth--;
        i += 2;
      } else {
        if (text[i] == '\n') out.write('\n');
        i++;
      }
      continue;
    }
    if (i + 1 < text.length && text[i] == '/' && text[i + 1] == '/') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      continue;
    }
    if (i + 1 < text.length && text[i] == '/' && text[i + 1] == '*') {
      blockDepth = 1;
      i += 2;
      continue;
    }
    if (text[i] == '"') {
      final int end = _scanSwiftStringEnd(text, i);
      out.write(text.substring(i, end));
      i = end;
      continue;
    }
    out.write(text[i]);
    i++;
  }
  return out.toString();
}

int _scanSwiftStringEnd(String text, int start) {
  int i = start + 1;
  while (i < text.length) {
    if (text[i] == r'\') {
      if (i + 1 < text.length && text[i + 1] == '(') {
        // Scan past string interpolation `\(...)`.
        i += 2;
        var depth = 1;
        while (i < text.length && depth > 0) {
          if (text[i] == '(') {
            depth++;
          } else if (text[i] == ')') {
            depth--;
          } else if (text[i] == '"') {
            i = _scanSwiftStringEnd(text, i);
            continue;
          }
          i++;
        }
        continue;
      }
      i += 2;
      continue;
    }
    if (text[i] == '"') return i + 1;
    i++;
  }
  return text.length;
}

String _maskSwiftStrings(String text) {
  final out = StringBuffer();
  var i = 0;
  while (i < text.length) {
    if (text[i] == '"') {
      final int end = _scanSwiftStringEnd(text, i);
      out.write('""');
      i = end;
    } else {
      out.write(text[i]);
      i++;
    }
  }
  return out.toString();
}

String? _balancedParenBody(String text, int startAfterOpen) {
  var i = startAfterOpen;
  var depth = 1;
  while (i < text.length && depth > 0) {
    if (text[i] == '"') {
      i = _scanSwiftStringEnd(text, i);
      continue;
    }
    if (text[i] == '(') {
      depth++;
    } else if (text[i] == ')') {
      depth--;
      if (depth == 0) return text.substring(startAfterOpen, i);
    }
    i++;
  }
  return null;
}

Map<String, String> _splitSwiftKwargs(String args) {
  final out = <String, String>{};
  var i = 0;
  var partStart = 0;
  var depth = 0;
  void record(String part) {
    final String trimmed = part.trim();
    final int colon = trimmed.indexOf(':');
    if (colon <= 0) return;
    final String key = trimmed.substring(0, colon).trim();
    if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(key)) {
      out[key] = trimmed.substring(colon + 1).trim();
    }
  }

  while (i < args.length) {
    if (args[i] == '"') {
      i = _scanSwiftStringEnd(args, i);
      continue;
    }
    if (args[i] == '(' || args[i] == '[') {
      depth++;
    } else if ((args[i] == ')' || args[i] == ']') && depth > 0) {
      depth--;
    } else if (args[i] == ',' && depth == 0) {
      record(args.substring(partStart, i));
      partStart = i + 1;
    }
    i++;
  }
  record(args.substring(partStart));
  return out;
}

bool _isPlainSwiftStringLiteral(String expr) =>
    _unquotePlainSwiftString(expr) != null;

String? _unquotePlainSwiftString(String expr) {
  final String trimmed = expr.trim();
  if (trimmed.length < 2 ||
      !trimmed.startsWith('"') ||
      !trimmed.endsWith('"')) {
    return null;
  }
  if (_scanSwiftStringEnd(trimmed, 0) != trimmed.length) return null;
  // Reject string interpolation `\(...)` inside the literal.
  final String body = trimmed.substring(1, trimmed.length - 1);
  var i = 0;
  while (i < body.length) {
    if (body[i] == r'\') {
      if (i + 1 < body.length && body[i + 1] == '(') return null;
      i += 2;
      continue;
    }
    i++;
  }
  return body;
}

Object _need(
  Map<String, Object?> t,
  String key,
  String package,
  String target,
) {
  final Object? value = t[key];
  if (value == null) {
    throw PinException(
      'package $package, target $target: `dump-package` has no `$key` for a binary target',
    );
  }
  return value;
}

Map<String, Object?> _target(
  String package,
  String name,
  Map<String, Object?> t,
  Map<String, Object?>? d,
  Set<String> own,
  String packageDir,
) {
  if (d == null) {
    throw PinException(
      'package $package, target $name: `describe` does not list it (`dump-package` does)',
    );
  }
  final String? kind = switch (d['module_type']) {
    'ClangTarget' => 'clang',
    'SwiftTarget' => 'swift',
    _ => null,
  };
  if (kind == null) {
    throw PinException(
      'package $package, target $name: module type ${d['module_type']} is not Clang or Swift',
    );
  }
  final String path = _relative(
    '${t['path'] ?? d['path']}',
    packageDir,
    package,
    name,
  );
  final entry = <String, Object?>{
    'kind': kind,
    'c99name': '${d['c99name']}',
    'path': path,
    'sources': [
      for (final Object? s in d['sources'] as List? ?? const [])
        _relative('$s', p.join(packageDir, path), package, name),
    ]..sort(),
    'settings': [
      for (final Object? s in t['settings'] as List? ?? const [])
        _setting(package, name, s),
    ],
    'deps': [
      for (final Object? dep in t['dependencies'] as List? ?? const [])
        _dependency(package, name, dep, own),
    ],
    // What `describe` resolved, not what the manifest declares: it lists the files SwiftPM finds by
    // itself (`.lproj` directories, a privacy manifest), expands a `process` directory to its files,
    // leaves out what `exclude` names, and gives each file its localization.
    'resources': [
      for (final Object? r in d['resources'] as List? ?? const [])
        _resource(package, name, r, p.join(packageDir, path), packageDir),
    ]..sort((a, b) => '${a['path']}'.compareTo('${b['path']}')),
  };
  if (kind == 'clang') {
    final headers = '${t['publicHeadersPath'] ?? 'include'}';
    entry['public_headers'] = headers;
    final String headerDir = p.join(packageDir, path, headers);
    entry['public_header_files'] = _headerFiles(headerDir);
    final String modulemap = p.join(headerDir, 'module.modulemap');
    if (File(modulemap).existsSync()) {
      entry['module_map'] = {
        'path': p.normalize(p.join(headers, 'module.modulemap')),
      };
    } else {
      final c99 = '${d['c99name']}';
      for (final String umbrella in [
        p.join(name, '$name.h'),
        '$name.h',
        p.join(c99, '$c99.h'),
        '$c99.h',
      ]) {
        if (File(p.join(headerDir, umbrella)).existsSync()) {
          entry['module_map'] = {
            'umbrella': p.normalize(p.join(headers, umbrella)),
          };
          break;
        }
      }
    }
  }
  return entry;
}

List<String> _headerFiles(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return [];
  final files = <String>[
    for (final FileSystemEntity f in directory.listSync(
      recursive: true,
      followLinks: false,
    ))
      // A header that is a symlink to a file counts (`nanopb`'s `spm_headers/nanopb/pb.h`).
      if ((f is File || (f is Link && FileSystemEntity.isFileSync(f.path))) &&
          const {'.h', '.hh', '.hpp'}.contains(p.extension(f.path)))
        p.relative(f.path, from: dir),
  ];
  return files..sort();
}

/// [path] relative to [base] when `describe` wrote it absolute; a refusal when it is not under it.
String _relative(String path, String base, String package, String target) {
  if (!p.isAbsolute(path)) return path;
  if (p.isWithin(base, path)) return p.relative(path, from: base);
  if (p.equals(base, path)) return '.';
  // macOS reports a path under `/private/var` for a package that was given under `/var`.
  final String realBase = _real(base);
  final String realPath = _real(path);
  if (p.isWithin(realBase, realPath)) {
    return p.relative(realPath, from: realBase);
  }
  if (p.equals(realBase, realPath)) return '.';
  throw PinException(
    'package $package, target $target: `describe` reports $path, which is outside the package; '
    'the model keeps no absolute path',
  );
}

String _real(String path) {
  try {
    if (Directory(path).existsSync()) {
      return Directory(path).resolveSymbolicLinksSync();
    }
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return path;
  }
}

Map<String, Object?> _condition(
  String package,
  String target,
  Object? condition,
) {
  if (condition == null) return const {};
  if (condition is! Map) {
    throw PinException(
      'package $package, target $target: unreadable condition $condition',
    );
  }
  for (final Object? key in condition.keys) {
    if (key != 'platformNames' && key != 'traits' && key != 'config') {
      throw PinException(
        'package $package, target $target: condition key `$key` is not one the model can express',
      );
    }
  }
  if (condition['config'] != null) {
    throw PinException(
      'package $package, target $target: a build-configuration condition '
      '(`.when(configuration: ...)`) cannot be expressed by schema 1; the model would be silently '
      'wrong. Leave the package out of the app or file an issue',
    );
  }
  final Object? platforms = condition['platformNames'];
  final Object? traits = condition['traits'];
  final when = <String, Object?>{
    if (platforms is List && platforms.isNotEmpty)
      'platforms': [for (final Object? x in platforms) '$x']..sort(),
    if (traits is List && traits.isNotEmpty)
      'traits': [for (final Object? x in traits) '$x']..sort(),
  };
  return when.isEmpty ? const {} : {'when': when};
}

Map<String, Object?> _setting(String package, String target, Object? raw) {
  if (raw is! Map || raw['kind'] is! Map || (raw['kind'] as Map).length != 1) {
    throw PinException(
      'package $package, target $target: unreadable setting $raw',
    );
  }
  final Map<Object?, Object?> kinds = raw['kind'] as Map;
  final kind = '${kinds.keys.single}';
  final Object? body = kinds.values.single;
  final Object? value = body is Map ? body['_0'] : body;
  final out = <String, Object?>{'tool': '${raw['tool']}'};
  switch (kind) {
    case 'define':
      final text = '$value';
      final int eq = text.indexOf('=');
      out['kind'] = 'define';
      out['name'] = eq < 0 ? text : text.substring(0, eq);
      if (eq >= 0 && eq < text.length - 1) {
        out['value'] = text.substring(eq + 1);
      }
    case 'headerSearchPath':
      out
        ..['kind'] = 'header_search_path'
        ..['path'] = '$value';
    case 'unsafeFlags':
      out
        ..['kind'] = 'unsafe_flags'
        ..['flags'] = [for (final Object? f in value! as List) '$f'];
    case 'linkedFramework':
      out
        ..['kind'] = 'linked_framework'
        ..['name'] = '$value';
    case 'linkedLibrary':
      out
        ..['kind'] = 'linked_library'
        ..['name'] = '$value';
    case 'enableUpcomingFeature':
      out
        ..['kind'] = 'enable_upcoming_feature'
        ..['name'] = '$value';
    case 'swiftLanguageMode':
      out
        ..['kind'] = 'swift_language_mode'
        ..['name'] = '$value';
    default:
      throw PinException(
        'package $package, target $target: setting kind `$kind` is not one schema 1 has',
      );
  }
  out.addAll(_condition(package, target, raw['condition']));
  return out;
}

Map<String, Object?> _dependency(
  String package,
  String target,
  Object? raw,
  Set<String> own,
) {
  if (raw is! Map || raw.length != 1) {
    throw PinException(
      'package $package, target $target: unreadable dependency $raw',
    );
  }
  final kind = '${raw.keys.single}';
  final body = raw.values.single as List<Object?>;
  final Map<String, Object?> entry;
  final Object? condition;
  switch (kind) {
    case 'target':
      entry = {'target': '${body[0]}'};
      condition = body[1];
    case 'byName':
      final n = '${body[0]}';
      entry = own.contains(n)
          ? {'target': n}
          : {'product': n, byNameMarker: true};
      condition = body[1];
    case 'product':
      entry = {'product': '${body[0]}', '_package': '${body[1]}'};
      condition = body.length > 3 ? body[3] : null;
    default:
      throw PinException(
        'package $package, target $target: dependency kind `$kind` is unknown',
      );
  }
  return {...entry, ..._condition(package, target, condition)};
}

Map<String, Object?> _resource(
  String package,
  String target,
  Object? raw,
  String targetDir,
  String packageDir,
) {
  if (raw is! Map || raw['rule'] is! Map || (raw['rule'] as Map).length != 1) {
    throw PinException(
      'package $package, target $target: unreadable resource $raw',
    );
  }
  final rule = raw['rule'] as Map<Object?, Object?>;
  final String kind = switch ('${rule.keys.single}') {
    'embedInCode' || 'embed_in_code' => 'embed_in_code',
    final String other => other,
  };
  final Object? body = rule.values.single;
  final Object? localization = body is Map ? body['localization'] : null;
  return {
    'path': _resourcePath(
      '${raw['path']}',
      targetDir,
      packageDir,
      package,
      target,
    ),
    'rule': kind,
    if (kind == 'process' && localization != null)
      'localization': '$localization',
  };
}

/// A resource's path relative to its target; one that lies in the package but outside the target's
/// directory (`sentry-cocoa`'s test targets read `Tests/Resources`) keeps `..`, still no absolute path.
String _resourcePath(
  String path,
  String targetDir,
  String packageDir,
  String package,
  String target,
) {
  if (!p.isAbsolute(path)) return path;
  final String inPackage = _relative(path, packageDir, package, target);
  return p.relative(p.join(packageDir, inPackage), from: targetDir);
}

/// A package of the model under construction.
class Evaluated {
  /// A package of [identity] whose [record] came from [packageRecord].
  Evaluated({
    required this.identity,
    required this.url,
    required this.version,
    required this.revision,
    required this.archive,
    required this.archiveSha256,
    required this.traits,
    required this.manifest,
    required this.record,
  });

  /// The SwiftPM identity (lower case).
  final String identity;

  /// The package's URL.
  final String url;

  /// The resolved version.
  final String version;

  /// The git revision of `Package.resolved`.
  final String revision;

  /// The archive Bazel fetches.
  final String archive;

  /// Its sha256.
  final String archiveSha256;

  /// The resolved traits (`show-dependencies`), without `default`.
  final List<String> traits;

  /// The `Package@swift-*.swift` SwiftPM chose, or `null` for `Package.swift`.
  final String? manifest;

  /// What [packageRecord] returned.
  final Map<String, Object?> record;

  /// Every target the model can express, by name.
  Map<String, Object?> get targets =>
      record['targets']! as Map<String, Object?>;

  /// The products, to their target names.
  Map<String, Object?> get products =>
      record['products']! as Map<String, Object?>;

  /// The name the manifest gives the package (`name:`), which dependencies use.
  String get displayName => '${record['name']}';
}

/// What [assemble] returns: the model's `packages` and `plugins`.
typedef Assembled = ({
  Map<String, Object?> packages,
  Map<String, Object?> plugins,
});

/// The model's `packages` and the plugins' product lists: the targets reachable from [wanted]
/// (plugin name to `{package display name, product}`), with their packages.
///
/// Throws a [PinException] naming the plugin, product or target when a name cannot be resolved or a
/// reached target is of a kind the model cannot hold.
Assembled assemble(
  List<Evaluated> evaluated,
  Map<String, List<({String package, String product})>> wanted, [
  Map<String, Map<String, Object?>> own = const {},
  Map<String, String> versions = const {},
  Map<String, List<String>> extraProducts = const {},
]) {
  final Map<String, Evaluated> byIdentity = {
    for (final Evaluated e in evaluated) e.identity: e,
  };
  final byDisplay = <String, Evaluated>{};
  for (final e in evaluated) {
    byDisplay[e.displayName] = e;
    byDisplay[e.displayName.toLowerCase()] = e;
    byDisplay[e.identity] = e;
  }
  Evaluated find(String display, String context) {
    final Evaluated? e = byDisplay[display] ?? byDisplay[display.toLowerCase()];
    if (e == null) {
      throw PinException(
        '$context names package `$display`, which `show-dependencies` does not list',
      );
    }
    return e;
  }

  final closure = <String, Set<String>>{};
  final neededProducts = <String, Set<String>>{};
  final work = <(Evaluated, String, String)>[];
  void addProduct(Evaluated e, String product, String context) {
    final Object? members = e.products[product];
    if (members == null) {
      throw PinException(
        '$context needs product `$product`, which package ${e.identity} does not have '
        '(known products: ${_knownProducts(e)})',
      );
    }
    if (neededProducts.putIfAbsent(e.identity, () => {}).add(product)) {
      for (final Object? t in members as List) {
        work.add((e, '$t', '$context -> ${e.identity}:$product'));
      }
    }
  }

  final plugins = <String, Object?>{};
  for (final MapEntry<String, List<({String package, String product})>> w
      in wanted.entries) {
    final refs = <Map<String, Object?>>[];
    for (final ({String package, String product}) ref in w.value) {
      final Evaluated e;
      if (ref.package.isEmpty) {
        // `.product`-less `byName` dependency of the plugin: the package that offers the product.
        final List<Evaluated> owners = [
          for (final Evaluated o in evaluated)
            if (o.products.containsKey(ref.product)) o,
        ];
        if (owners.length != 1) {
          throw PinException(
            'plugin ${w.key} depends on `${ref.product}` by name, which '
            '${owners.isEmpty ? 'no' : 'more than one'} package offers',
          );
        }
        e = owners.single;
      } else {
        e = find(ref.package, 'plugin ${w.key}');
      }
      addProduct(e, ref.product, 'plugin ${w.key}');
      refs.add({'package': e.identity, 'name': ref.product});
    }
    refs.sort(
      (a, b) => '${a['package']}/${a['name']}'.compareTo(
        '${b['package']}/${b['name']}',
      ),
    );
    plugins[w.key] = {
      'products': refs,
      if (versions[w.key] != null) 'version': versions[w.key],
      if (own[w.key] != null) 'own': own[w.key],
    };
  }
  for (final String id in extraProducts.keys.toList()..sort()) {
    final Evaluated? e = byIdentity[id.toLowerCase()];
    if (e == null) {
      final List<String> known = byIdentity.keys.toList()..sort();
      throw PinException(
        'extra_products names package `$id`, which no plugin of this app brings in and which is not '
        "in the app's Package.resolved "
        '(known packages: ${known.isEmpty ? '(none)' : known.join(', ')})',
      );
    }
    for (final String product in extraProducts[id]!) {
      addProduct(e, product, 'extra_products');
    }
  }
  while (work.isNotEmpty) {
    final (Evaluated e, String target, String context) = work.removeLast();
    if (!closure.putIfAbsent(e.identity, () => {}).add(target)) continue;
    final Object? t = e.targets[target];
    if (t == null) {
      final Object? kind = (e.record['skipped']! as Map)[target];
      throw PinException(
        '$context reaches target `$target` of ${e.identity}, '
        '${kind == null ? 'which the package does not have' : 'a `$kind` target, which schema 2 cannot hold'}',
      );
    }
    for (final Object? dep
        in (t as Map<String, Object?>)['deps'] as List? ?? const []) {
      final dm = dep! as Map<String, Object?>;
      if (dm.containsKey('target')) {
        work.add((e, '${dm['target']}', context));
      } else if (dm[byNameMarker] == true) {
        final List<Evaluated> owners = [
          for (final Evaluated o in evaluated)
            if (o.identity != e.identity &&
                o.products.containsKey(dm['product']))
              o,
        ];
        if (owners.length != 1) {
          throw PinException(
            '$context: target $target of ${e.identity} depends on `${dm['product']}` by name, which '
            '${owners.isEmpty ? 'no' : 'more than one'} package offers',
          );
        }
        addProduct(owners.single, '${dm['product']}', '$context -> $target');
      } else {
        addProduct(
          find('${dm['_package']}', '$context -> $target'),
          '${dm['product']}',
          '$context -> $target',
        );
      }
    }
  }

  final packages = <String, Object?>{};
  for (final String identity in closure.keys) {
    final Evaluated e = byIdentity[identity]!;
    final targets = <String, Object?>{};
    for (final String name in closure[identity]!) {
      final t = Map<String, Object?>.of(
        e.targets[name]! as Map<String, Object?>,
      );
      if (t['deps'] is List) {
        t['deps'] = [
          for (final Object? dep in t['deps']! as List)
            _finishDep(dep! as Map<String, Object?>, find, evaluated, identity),
        ];
      }
      targets[name] = t;
    }
    packages[identity] = {
      'name': e.displayName,
      if (e.record['default_localization'] != null)
        'default_localization': e.record['default_localization'],
      'source': {
        'url': e.url,
        'version': e.version,
        'revision': e.revision,
        'archive': e.archive,
        'sha256': e.archiveSha256,
      },
      'traits': e.traits,
      'targets': targets,
      'products': {
        for (final String product in neededProducts[identity] ?? <String>{})
          product: e.products[product],
      },
    };
  }
  return (packages: packages, plugins: plugins);
}

Map<String, Object?> _finishDep(
  Map<String, Object?> dep,
  Evaluated Function(String, String) find,
  List<Evaluated> evaluated,
  String owner,
) {
  if (dep.containsKey('target')) return dep;
  final out = Map<String, Object?>.of(dep);
  if (out.remove(byNameMarker) == true) {
    out['package'] = evaluated
        .firstWhere(
          (e) => e.identity != owner && e.products.containsKey(dep['product']),
        )
        .identity;
  } else {
    out['package'] = find(
      '${out.remove('_package')}',
      'package $owner',
    ).identity;
  }
  return out;
}

String _knownProducts(Evaluated e) {
  if (e.products.isEmpty) return '(none)';
  final List<String> keys = e.products.keys.toList()..sort();
  return keys.join(', ');
}
