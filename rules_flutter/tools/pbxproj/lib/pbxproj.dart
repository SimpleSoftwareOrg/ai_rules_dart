/// Small reader of Xcode `project.pbxproj` and `.xcconfig` files.
///
/// Extracts only the app-target settings needed to configure `flutter_ios_app`
/// and `flutter_macos_app` (bundle identifier, device families, deployment
/// target, product name, and app extension target names). Never executes Xcode.
library;

/// Summary of an Xcode project's main application target and extensions.
class PbxProjectSummary {
  /// Creates a [PbxProjectSummary].
  const PbxProjectSummary({
    required this.hasAppTarget,
    this.bundleId,
    this.bundleIdIssue,
    this.families,
    this.familiesIssue,
    this.minimumOsVersion,
    this.minimumOsVersionIssue,
    this.productName,
    this.extensionTargets = const <String>[],
  });

  /// Whether a `com.apple.product-type.application` (or `Runner`) target exists.
  final bool hasAppTarget;

  /// Resolved `PRODUCT_BUNDLE_IDENTIFIER`, or `null` when missing or ambiguous.
  final String? bundleId;

  /// Diagnostic explaining why [bundleId] could not be read, if any.
  final String? bundleIdIssue;

  /// Resolved `TARGETED_DEVICE_FAMILY` values (`['iphone']`, `['ipad']`, or both).
  final List<String>? families;

  /// Diagnostic explaining why [families] could not be read, if any.
  final String? familiesIssue;

  /// Resolved deployment target (`IPHONEOS_DEPLOYMENT_TARGET` / `MACOSX_DEPLOYMENT_TARGET`).
  final String? minimumOsVersion;

  /// Diagnostic explaining why [minimumOsVersion] could not be read, if any.
  final String? minimumOsVersionIssue;

  /// Resolved `PRODUCT_NAME` of the application target, if concrete.
  final String? productName;

  /// Names of app extension targets found in the project (not generated).
  final List<String> extensionTargets;
}

/// Parses `.xcconfig` `KEY = VALUE` lines, ignoring `//` comments and `#include`.
Map<String, String> parseXcconfig(String content) {
  final result = <String, String>{};
  for (final String rawLine in content.split('\n')) {
    final String stripped = _stripXcconfigComment(rawLine).trim();
    if (stripped.isEmpty || stripped.startsWith('#')) {
      continue;
    }
    final int eq = stripped.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final String rawKey = stripped.substring(0, eq).trim();
    // Strip optional build setting conditions like `[sdk=iphoneos*]`.
    final int bracket = rawKey.indexOf('[');
    final String key = (bracket >= 0 ? rawKey.substring(0, bracket) : rawKey)
        .trim();
    final String value = stripped.substring(eq + 1).trim();
    if (key.isNotEmpty) {
      result[key] = value;
    }
  }
  return result;
}

String _stripXcconfigComment(String line) {
  for (var i = 0; i < line.length - 1; i++) {
    if (line[i] == '/' && line[i + 1] == '/') {
      // Preserve URLs like `https://...` inside values.
      if (i > 0 && line[i - 1] == ':') {
        continue;
      }
      return line.substring(0, i);
    }
  }
  return line;
}

/// Reads [pbxprojContent] (and optional [xcconfigsByName] keyed by file basename
/// or relative path) for [platform] (`'ios'` or `'macos'`).
PbxProjectSummary readPbxproj(
  String pbxprojContent, {
  required String platform,
  Map<String, Map<String, String>> xcconfigsByName =
      const <String, Map<String, String>>{},
}) {
  final Object? parsed = _PbxParser(pbxprojContent).parseDocument();
  if (parsed is! Map<String, Object?>) {
    return const PbxProjectSummary(
      hasAppTarget: false,
      bundleIdIssue: 'could not parse project.pbxproj',
    );
  }
  final Object? objectsRaw = parsed['objects'];
  if (objectsRaw is! Map<String, Object?>) {
    return const PbxProjectSummary(
      hasAppTarget: false,
      bundleIdIssue: 'project.pbxproj has no objects table',
    );
  }

  Map<String, Object?>? projectObj;
  for (final Object? value in objectsRaw.values) {
    if (value is Map<String, Object?> && value['isa'] == 'PBXProject') {
      projectObj = value;
      break;
    }
  }

  final List<String> targetIds = _stringList(projectObj?['targets']);
  final targets = <Map<String, Object?>>[];
  if (targetIds.isNotEmpty) {
    for (final id in targetIds) {
      final Object? t = objectsRaw[id];
      if (t is Map<String, Object?>) targets.add(t);
    }
  } else {
    for (final Object? value in objectsRaw.values) {
      if (value is Map<String, Object?> && value['isa'] == 'PBXNativeTarget') {
        targets.add(value);
      }
    }
  }

  Map<String, Object?>? appTarget;
  final extensions = <String>[];
  for (final t in targets) {
    final String? productType = _asString(t['productType']);
    final String name = _asString(t['name']) ?? '';
    if (productType == 'com.apple.product-type.application' ||
        (appTarget == null && productType == null && name == 'Runner')) {
      appTarget ??= t;
    } else if (productType != null &&
        (productType.startsWith('com.apple.product-type.app-extension') ||
            productType.contains('extension'))) {
      if (name.isNotEmpty) extensions.add(name);
    }
  }

  if (appTarget == null) {
    return PbxProjectSummary(
      hasAppTarget: false,
      bundleIdIssue: 'no application target found in project.pbxproj',
      extensionTargets: extensions..sort(),
    );
  }

  final String targetName = _asString(appTarget['name']) ?? 'Runner';
  final List<Map<String, String>> projectConfigs = _resolveConfigurations(
    objectsRaw,
    _asString(projectObj?['buildConfigurationList']),
    xcconfigsByName: xcconfigsByName,
    targetName: targetName,
  );
  final List<Map<String, String>> targetConfigs = _resolveConfigurations(
    objectsRaw,
    _asString(appTarget['buildConfigurationList']),
    xcconfigsByName: xcconfigsByName,
    targetName: targetName,
  );

  final mergedConfigs = <Map<String, String>>[];
  if (targetConfigs.isEmpty) {
    mergedConfigs.addAll(projectConfigs);
  } else {
    for (final tc in targetConfigs) {
      final Map<String, String> projectBase = projectConfigs.firstWhere(
        (Map<String, String> pc) => pc['_configName'] == tc['_configName'],
        orElse: () => projectConfigs.isNotEmpty
            ? projectConfigs.first
            : const <String, String>{},
      );
      mergedConfigs.add(<String, String>{...projectBase, ...tc});
    }
  }

  final _SettingResolution bundleId = _resolveSetting(
    mergedConfigs,
    'PRODUCT_BUNDLE_IDENTIFIER',
  );

  final deployKey = platform == 'macos'
      ? 'MACOSX_DEPLOYMENT_TARGET'
      : 'IPHONEOS_DEPLOYMENT_TARGET';
  final _SettingResolution minOs = _resolveSetting(mergedConfigs, deployKey);
  final _SettingResolution productName = _resolveSetting(
    mergedConfigs,
    'PRODUCT_NAME',
  );

  List<String>? families;
  String? familiesIssue;
  if (platform == 'ios') {
    final _SettingResolution rawFamilies = _resolveSetting(
      mergedConfigs,
      'TARGETED_DEVICE_FAMILY',
    );
    if (rawFamilies.issue != null) {
      familiesIssue = rawFamilies.issue;
    } else if (rawFamilies.value != null) {
      final _ParsedFamilies parsedFamilies = _parseDeviceFamilies(
        rawFamilies.value!,
      );
      families = parsedFamilies.families;
      familiesIssue = parsedFamilies.issue;
    }
  }

  return PbxProjectSummary(
    hasAppTarget: true,
    bundleId: bundleId.value,
    bundleIdIssue: bundleId.issue,
    families: families,
    familiesIssue: familiesIssue,
    minimumOsVersion: minOs.value,
    minimumOsVersionIssue: minOs.issue,
    productName: productName.value,
    extensionTargets: extensions..sort(),
  );
}

List<Map<String, String>> _resolveConfigurations(
  Map<String, Object?> objects,
  String? listId, {
  required Map<String, Map<String, String>> xcconfigsByName,
  required String targetName,
}) {
  if (listId == null) return const <Map<String, String>>[];
  final Object? listObj = objects[listId];
  if (listObj is! Map<String, Object?>) return const <Map<String, String>>[];

  final configs = <Map<String, String>>[];
  for (final String configId in _stringList(listObj['buildConfigurations'])) {
    final Object? cfg = objects[configId];
    if (cfg is! Map<String, Object?>) continue;
    final settings = <String, String>{
      '_configName': _asString(cfg['name']) ?? '',
      'TARGET_NAME': targetName,
    };
    final String? baseRefId = _asString(cfg['baseConfigurationReference']);
    if (baseRefId != null) {
      final Object? ref = objects[baseRefId];
      if (ref is Map<String, Object?>) {
        final String? refPath =
            _asString(ref['path']) ?? _asString(ref['name']);
        if (refPath != null) {
          final String baseName = refPath.split('/').last;
          final Map<String, String>? xc =
              xcconfigsByName[refPath] ?? xcconfigsByName[baseName];
          if (xc != null) {
            settings.addAll(xc);
          }
        }
      }
    }
    final Object? buildSettings = cfg['buildSettings'];
    if (buildSettings is Map<String, Object?>) {
      for (final MapEntry<String, Object?> e in buildSettings.entries) {
        final String? s = _asString(e.value);
        if (s != null) {
          final int bracket = e.key.indexOf('[');
          final String key =
              (bracket >= 0 ? e.key.substring(0, bracket) : e.key).trim();
          settings[key] = s;
        }
      }
    }
    configs.add(settings);
  }
  return configs;
}

class _SettingResolution {
  const _SettingResolution({this.value, this.issue});

  final String? value;
  final String? issue;
}

_SettingResolution _resolveSetting(
  List<Map<String, String>> configs,
  String key,
) {
  final values = <String>{};
  for (final cfg in configs) {
    final String? raw = cfg[key];
    if (raw == null || raw.trim().isEmpty) continue;
    final String resolved = _expandBuildVars(raw.trim(), cfg);
    if (resolved.contains(r'$(') || resolved.contains(r'${')) {
      return _SettingResolution(
        issue: '$key uses unresolved variable `$resolved`',
      );
    }
    values.add(resolved);
  }
  if (values.isEmpty) {
    return const _SettingResolution();
  }
  if (values.length > 1) {
    final List<String> sorted = values.toList()..sort();
    return _SettingResolution(
      issue: '$key differs across configurations (${sorted.join(', ')})',
    );
  }
  return _SettingResolution(value: values.first);
}

String _expandBuildVars(String input, Map<String, String> vars) {
  var current = input;
  final pattern = RegExp(
    r'\$\(([^():}]+)(:[^)]*)?\)|\$\{([^}:]+)(:[^}]*)?\}',
  );
  for (var hop = 0; hop < 8; hop++) {
    var changed = false;
    current = current.replaceAllMapped(pattern, (Match m) {
      final String name = (m.group(1) ?? m.group(3))!.trim();
      final String? modifier = m.group(2) ?? m.group(4);
      // Leave `$(inherited)` and modified references (`:rfc1034identifier`, ...)
      // unresolved so callers emit a placeholder rather than a guessed value.
      if (name == 'inherited' || modifier != null) return m.group(0)!;
      final String? replacement = vars[name];
      if (replacement == null) return m.group(0)!;
      changed = true;
      return replacement;
    });
    if (!changed) break;
  }
  return current.trim();
}

class _ParsedFamilies {
  const _ParsedFamilies({this.families, this.issue});

  final List<String>? families;
  final String? issue;
}

_ParsedFamilies _parseDeviceFamilies(String raw) {
  final List<String> parts = raw
      .split(RegExp(r'[,\s]+'))
      .where((String p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) {
    return const _ParsedFamilies();
  }
  final out = <String>[];
  for (final part in parts) {
    if (part == '1') {
      if (!out.contains('iphone')) out.add('iphone');
    } else if (part == '2') {
      if (!out.contains('ipad')) out.add('ipad');
    } else {
      return _ParsedFamilies(
        issue: 'unsupported TARGETED_DEVICE_FAMILY value `$raw`',
      );
    }
  }
  return _ParsedFamilies(families: out);
}

List<String> _stringList(Object? value) {
  if (value is! List<Object?>) return const <String>[];
  return <String>[
    for (final Object? item in value)
      if (item is String) item,
  ];
}

String? _asString(Object? value) => value is String ? value : null;

/// Minimal OpenStep plist parser for `project.pbxproj`.
class _PbxParser {
  _PbxParser(this._src);

  final String _src;
  int _pos = 0;

  Object? parseDocument() {
    _skipWsAndComments();
    if (_pos >= _src.length) return null;
    if (_src.startsWith('//', _pos)) {
      // Skip `// !$*UTF8*$!` header if present.
      _skipWsAndComments();
    }
    return _parseValue();
  }

  Object? _parseValue() {
    _skipWsAndComments();
    if (_pos >= _src.length) return null;
    final int ch = _src.codeUnitAt(_pos);
    if (ch == 0x7B /* { */ ) return _parseMap();
    if (ch == 0x28 /* ( */ ) return _parseList();
    if (ch == 0x22 /* " */ ) return _parseQuotedString();
    return _parseBareAtom();
  }

  Map<String, Object?> _parseMap() {
    _pos++; // skip '{'
    final map = <String, Object?>{};
    while (true) {
      _skipWsAndComments();
      if (_pos >= _src.length) break;
      if (_src.codeUnitAt(_pos) == 0x7D /* } */ ) {
        _pos++;
        break;
      }
      final Object? key = _parseValue();
      if (key == null) break;
      _skipWsAndComments();
      if (_pos < _src.length && _src.codeUnitAt(_pos) == 0x3D /* = */ ) {
        _pos++;
      } else {
        break;
      }
      final Object? val = _parseValue();
      if (key is String) {
        map[key] = val;
      }
      _skipWsAndComments();
      if (_pos < _src.length && _src.codeUnitAt(_pos) == 0x3B /* ; */ ) {
        _pos++;
      }
    }
    return map;
  }

  List<Object?> _parseList() {
    _pos++; // skip '('
    final list = <Object?>[];
    while (true) {
      _skipWsAndComments();
      if (_pos >= _src.length) break;
      if (_src.codeUnitAt(_pos) == 0x29 /* ) */ ) {
        _pos++;
        break;
      }
      final Object? item = _parseValue();
      if (item == null) break;
      list.add(item);
      _skipWsAndComments();
      if (_pos < _src.length && _src.codeUnitAt(_pos) == 0x2C /* , */ ) {
        _pos++;
      }
    }
    return list;
  }

  String _parseQuotedString() {
    _pos++; // skip '"'
    final buf = StringBuffer();
    while (_pos < _src.length) {
      final int ch = _src.codeUnitAt(_pos++);
      if (ch == 0x22 /* " */ ) break;
      if (ch == 0x5C /* \ */ && _pos < _src.length) {
        final int next = _src.codeUnitAt(_pos++);
        switch (next) {
          case 0x6E /* n */ :
            buf.write('\n');
          case 0x72 /* r */ :
            buf.write('\r');
          case 0x74 /* t */ :
            buf.write('\t');
          default:
            buf.writeCharCode(next);
        }
      } else {
        buf.writeCharCode(ch);
      }
    }
    return buf.toString();
  }

  String? _parseBareAtom() {
    final int start = _pos;
    while (_pos < _src.length) {
      final int ch = _src.codeUnitAt(_pos);
      if (_isSpace(ch) ||
          ch == 0x3D /* = */ ||
          ch == 0x3B /* ; */ ||
          ch == 0x2C /* , */ ||
          ch == 0x7D /* } */ ||
          ch == 0x29 /* ) */ ||
          ch == 0x7B /* { */ ||
          ch == 0x28 /* ( */ ) {
        break;
      }
      if (ch == 0x2F /* / */ &&
          _pos + 1 < _src.length &&
          (_src.codeUnitAt(_pos + 1) == 0x2A ||
              _src.codeUnitAt(_pos + 1) == 0x2F)) {
        break;
      }
      _pos++;
    }
    return _pos > start ? _src.substring(start, _pos) : null;
  }

  void _skipWsAndComments() {
    while (_pos < _src.length) {
      final int ch = _src.codeUnitAt(_pos);
      if (_isSpace(ch)) {
        _pos++;
        continue;
      }
      if (ch == 0x2F /* / */ && _pos + 1 < _src.length) {
        final int next = _src.codeUnitAt(_pos + 1);
        if (next == 0x2A /* * */ ) {
          _pos += 2;
          while (_pos + 1 < _src.length &&
              !(_src.codeUnitAt(_pos) == 0x2A &&
                  _src.codeUnitAt(_pos + 1) == 0x2F)) {
            _pos++;
          }
          _pos = (_pos + 2 <= _src.length) ? _pos + 2 : _src.length;
          continue;
        }
        if (next == 0x2F /* / */ ) {
          _pos += 2;
          while (_pos < _src.length && _src.codeUnitAt(_pos) != 0x0A) {
            _pos++;
          }
          continue;
        }
      }
      break;
    }
  }

  static bool _isSpace(int ch) =>
      ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D;
}
