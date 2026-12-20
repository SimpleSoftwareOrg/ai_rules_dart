/// Platform configuration readers for `init` (Gradle, Xcode, CMake, plugins).
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:pbxproj/pbxproj.dart';

/// Inspected platform configs for a single Flutter project directory.
class PlatformConfigs {
  /// Creates a [PlatformConfigs].
  const PlatformConfigs({
    this.android,
    this.ios,
    this.macos,
    this.linux,
    this.windows,
    this.webPresent = false,
  });

  /// Android Gradle project details when `android` is active.
  final AndroidPlatformInfo? android;

  /// iOS Xcode / plugin details when `ios` is active.
  final ApplePlatformInfo? ios;

  /// macOS Xcode / plugin details when `macos` is active.
  final ApplePlatformInfo? macos;

  /// Linux CMake / runner details when `linux` is active.
  final LinuxPlatformInfo? linux;

  /// Windows CMake details when `windows` is active.
  final WindowsPlatformInfo? windows;

  /// Whether `web` is active.
  final bool webPresent;
}

/// Discovered Android settings from Gradle files (never executed).
class AndroidPlatformInfo {
  /// Creates an [AndroidPlatformInfo].
  const AndroidPlatformInfo({
    required this.hasModelJson,
    this.applicationId,
    this.flavors = const <String>[],
  });

  /// Whether `android_model.json` already exists in the project directory.
  final bool hasModelJson;

  /// Literal `applicationId` if present, or `null`.
  final String? applicationId;

  /// Declared `productFlavors` names, if any.
  final List<String> flavors;
}

/// Discovered Apple settings for `ios` or `macos`.
class ApplePlatformInfo {
  /// Creates an [ApplePlatformInfo].
  const ApplePlatformInfo({
    required this.platform,
    required this.hasPbxproj,
    required this.hasPlugins,
    required this.hasPodfile,
    required this.hasModelJson,
    this.summary,
  });

  /// `'ios'` or `'macos'`.
  final String platform;

  /// Whether `<platform>/Runner.xcodeproj/project.pbxproj` exists.
  final bool hasPbxproj;

  /// Whether `.flutter-plugins-dependencies` or `Podfile` shows Apple plugins.
  final bool hasPlugins;

  /// Whether `<platform>/Podfile` exists.
  final bool hasPodfile;

  /// Whether `apple_model.json` / `swiftpm_model*.json` already exists.
  final bool hasModelJson;

  /// Parsed `project.pbxproj` summary when [hasPbxproj] is `true`.
  final PbxProjectSummary? summary;
}

/// Discovered Linux settings from `linux/CMakeLists.txt` and runner sources.
class LinuxPlatformInfo {
  /// Creates a [LinuxPlatformInfo].
  const LinuxPlatformInfo({
    required this.hasCmakeLists,
    this.gtkAppId,
    this.gtkAppIdIssue,
    this.binaryName,
    this.usesGdkX11 = false,
  });

  /// Whether `linux/CMakeLists.txt` exists.
  final bool hasCmakeLists;

  /// Literal `APPLICATION_ID`, or `null` when missing or unresolved.
  final String? gtkAppId;

  /// Diagnostic explaining why [gtkAppId] could not be read.
  final String? gtkAppIdIssue;

  /// Literal `BINARY_NAME`, if concrete.
  final String? binaryName;

  /// Whether `linux/runner/my_application.cc` includes `<gdk/gdkx.h>`.
  final bool usesGdkX11;
}

/// Discovered Windows settings from `windows/CMakeLists.txt`.
class WindowsPlatformInfo {
  /// Creates a [WindowsPlatformInfo].
  const WindowsPlatformInfo({
    required this.hasCmakeLists,
    this.binaryName,
    this.binaryNameIssue,
  });

  /// Whether `windows/CMakeLists.txt` exists.
  final bool hasCmakeLists;

  /// Literal `BINARY_NAME`, or `null` when missing or unresolved.
  final String? binaryName;

  /// Diagnostic explaining why [binaryName] could not be read.
  final String? binaryNameIssue;
}

/// Reads platform project metadata inside [projectDir] for [activePlatforms].
PlatformConfigs inspectPlatforms(
  String projectDir,
  List<String> activePlatforms,
) {
  final Map<String, bool> pluginPlatforms = _readPluginPlatforms(projectDir);
  return PlatformConfigs(
    android: activePlatforms.contains('android')
        ? _inspectAndroid(projectDir)
        : null,
    ios: activePlatforms.contains('ios')
        ? _inspectApple(
            projectDir,
            'ios',
            hasPluginsFromDeps: pluginPlatforms['ios'] ?? false,
          )
        : null,
    macos: activePlatforms.contains('macos')
        ? _inspectApple(
            projectDir,
            'macos',
            hasPluginsFromDeps: pluginPlatforms['macos'] ?? false,
          )
        : null,
    linux: activePlatforms.contains('linux') ? _inspectLinux(projectDir) : null,
    windows: activePlatforms.contains('windows')
        ? _inspectWindows(projectDir)
        : null,
    webPresent: activePlatforms.contains('web'),
  );
}

AndroidPlatformInfo _inspectAndroid(String projectDir) {
  final bool hasModelJson = File(
    p.join(projectDir, 'android_model.json'),
  ).existsSync();
  final String? gradleText =
      _readIfExists(p.join(projectDir, 'android', 'app', 'build.gradle.kts')) ??
      _readIfExists(p.join(projectDir, 'android', 'app', 'build.gradle'));
  if (gradleText == null) {
    return AndroidPlatformInfo(hasModelJson: hasModelJson);
  }
  final String stripped = _stripCComments(gradleText);
  final Match? appIdMatch = RegExp(
    r'\bapplicationId\s*(?:=|\s)\s*["\x27]([^"\x27]+)["\x27]',
  ).firstMatch(stripped);
  return AndroidPlatformInfo(
    hasModelJson: hasModelJson,
    applicationId: appIdMatch?.group(1),
    flavors: _extractAndroidFlavors(stripped),
  );
}

List<String> _extractAndroidFlavors(String strippedGradle) {
  final Match? match = RegExp(
    r'\bproductFlavors\s*\{',
  ).firstMatch(strippedGradle);
  if (match == null) return const <String>[];
  final String? body = _balancedBraceBody(strippedGradle, match.end - 1);
  if (body == null) return const <String>[];
  final names = <String>[];
  void addName(String name) {
    if (!names.contains(name)) names.add(name);
  }

  // Match only top-level flavor blocks at brace depth 0 so nested blocks such
  // as `ndk { ... }` or `manifestPlaceholders { ... }` are not misread.
  final ktsPattern = RegExp(
    r'^(?:create|register)\s*\(\s*["\x27]([A-Za-z0-9_]+)["\x27]\s*\)\s*\{',
  );
  final groovyPattern = RegExp(r'^([A-Za-z][A-Za-z0-9_]*)\s*\{');
  var i = 0;
  String? quote;
  while (i < body.length) {
    final int unit = body.codeUnitAt(i);
    if (quote != null) {
      if (unit == 0x5C && i + 1 < body.length) {
        i += 2;
        continue;
      }
      if (unit == quote.codeUnitAt(0)) quote = null;
      i++;
      continue;
    }
    if (unit == 0x22 || unit == 0x27) {
      quote = String.fromCharCode(unit);
      i++;
      continue;
    }
    final bool atBoundary =
        i == 0 || !_isFlavorPrefixChar(body.codeUnitAt(i - 1));
    if (atBoundary) {
      final String rest = body.substring(i);
      final Match? kts = ktsPattern.matchAsPrefix(rest);
      if (kts != null) {
        addName(kts.group(1)!);
        final int openBrace = i + kts.end - 1;
        final String? inner = _balancedBraceBody(body, openBrace);
        i = inner != null ? openBrace + inner.length + 2 : i + kts.end;
        continue;
      }
      final Match? groovy = groovyPattern.matchAsPrefix(rest);
      if (groovy != null) {
        final String name = groovy.group(1)!;
        if (name != 'create' && name != 'register') {
          addName(name);
        }
        final int openBrace = i + groovy.end - 1;
        final String? inner = _balancedBraceBody(body, openBrace);
        i = inner != null ? openBrace + inner.length + 2 : i + groovy.end;
        continue;
      }
    }
    if (unit == 0x7B) {
      final String? inner = _balancedBraceBody(body, i);
      i = inner != null ? i + inner.length + 2 : i + 1;
      continue;
    }
    i++;
  }
  return names;
}

bool _isFlavorPrefixChar(int ch) =>
    (ch >= 0x41 && ch <= 0x5A) || // A-Z
    (ch >= 0x61 && ch <= 0x7A) || // a-z
    (ch >= 0x30 && ch <= 0x39) || // 0-9
    ch == 0x5F || // _
    ch == 0x2E; // .

ApplePlatformInfo _inspectApple(
  String projectDir,
  String platform, {
  required bool hasPluginsFromDeps,
}) {
  final String platformDir = p.join(projectDir, platform);
  final bool hasPodfile = File(p.join(platformDir, 'Podfile')).existsSync();
  final pinFileName = platform == 'macos'
      ? 'swiftpm_model_macos.json'
      : hasPodfile
      ? 'apple_model.json'
      : 'swiftpm_model.json';
  final bool hasModelJson = File(p.join(projectDir, pinFileName)).existsSync();
  final String pbxPath = p.join(
    platformDir,
    'Runner.xcodeproj',
    'project.pbxproj',
  );
  final String? pbxText = _readIfExists(pbxPath);
  if (pbxText == null) {
    return ApplePlatformInfo(
      platform: platform,
      hasPbxproj: false,
      hasPlugins: hasPluginsFromDeps || hasPodfile,
      hasPodfile: hasPodfile,
      hasModelJson: hasModelJson,
    );
  }

  final xcconfigs = <String, Map<String, String>>{};
  final configsDir = Directory(p.join(platformDir, 'Runner', 'Configs'));
  if (configsDir.existsSync()) {
    for (final FileSystemEntity entity in configsDir.listSync()) {
      if (entity is File && entity.path.endsWith('.xcconfig')) {
        final String name = p.basename(entity.path);
        final Map<String, String> parsed = parseXcconfig(
          entity.readAsStringSync(),
        );
        xcconfigs[name] = parsed;
        xcconfigs['Runner/Configs/$name'] = parsed;
      }
    }
  }

  return ApplePlatformInfo(
    platform: platform,
    hasPbxproj: true,
    hasPlugins: hasPluginsFromDeps || hasPodfile,
    hasPodfile: hasPodfile,
    hasModelJson: hasModelJson,
    summary: readPbxproj(
      pbxText,
      platform: platform,
      xcconfigsByName: xcconfigs,
    ),
  );
}

LinuxPlatformInfo _inspectLinux(String projectDir) {
  final String? cmake = _readIfExists(
    p.join(projectDir, 'linux', 'CMakeLists.txt'),
  );
  final String? myAppCc = _readIfExists(
    p.join(projectDir, 'linux', 'runner', 'my_application.cc'),
  );
  final bool usesGdkX11 =
      myAppCc != null &&
      RegExp(r'#\s*include\s*[<"]gdk/gdkx\.h[>"]').hasMatch(myAppCc);
  if (cmake == null) {
    return LinuxPlatformInfo(
      hasCmakeLists: false,
      gtkAppIdIssue: 'linux/CMakeLists.txt not found',
      usesGdkX11: usesGdkX11,
    );
  }
  final _CmakeVarResult appId = _readCmakeSetVar(cmake, 'APPLICATION_ID');
  final _CmakeVarResult binaryName = _readCmakeSetVar(cmake, 'BINARY_NAME');
  return LinuxPlatformInfo(
    hasCmakeLists: true,
    gtkAppId: appId.value,
    gtkAppIdIssue: appId.issue,
    binaryName: binaryName.value,
    usesGdkX11: usesGdkX11,
  );
}

WindowsPlatformInfo _inspectWindows(String projectDir) {
  final String? cmake = _readIfExists(
    p.join(projectDir, 'windows', 'CMakeLists.txt'),
  );
  if (cmake == null) {
    return const WindowsPlatformInfo(
      hasCmakeLists: false,
      binaryNameIssue: 'windows/CMakeLists.txt not found',
    );
  }
  final _CmakeVarResult binaryName = _readCmakeSetVar(cmake, 'BINARY_NAME');
  return WindowsPlatformInfo(
    hasCmakeLists: true,
    binaryName: binaryName.value,
    binaryNameIssue: binaryName.issue,
  );
}

class _CmakeVarResult {
  const _CmakeVarResult({this.value, this.issue});

  final String? value;
  final String? issue;
}

_CmakeVarResult _readCmakeSetVar(String cmakeContent, String varName) {
  final strippedLines = <String>[
    for (final String line in cmakeContent.split('\n'))
      _stripCmakeComment(line),
  ];
  final String stripped = strippedLines.join('\n');
  final List<RegExpMatch> matches = RegExp(
    '\\bset\\s*\\(\\s*${RegExp.escape(varName)}\\s+([^)]+?)\\s*\\)',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(stripped).toList();
  if (matches.isEmpty) {
    return _CmakeVarResult(issue: '$varName not set in CMakeLists.txt');
  }
  if (matches.length > 1) {
    return _CmakeVarResult(issue: 'multiple $varName values in CMakeLists.txt');
  }
  String raw = matches.single.group(1)!.trim();
  // Drop trailing CACHE/FORCE clauses if any and unquote literal string.
  if (raw.startsWith('"')) {
    final Match? q = RegExp('^"([^"]*)"').firstMatch(raw);
    if (q != null) raw = q.group(1)!;
  } else {
    raw = raw.split(RegExp(r'\s+')).first;
  }
  if (raw.isEmpty) {
    return _CmakeVarResult(issue: '$varName is empty');
  }
  if (RegExp(r'\$(?:\{|ENV\{|CACHE\{|<)').hasMatch(raw)) {
    return _CmakeVarResult(
      issue: '$varName uses CMake variable `$raw`',
    );
  }
  return _CmakeVarResult(value: raw);
}

String _stripCmakeComment(String line) {
  var inQuotes = false;
  for (var i = 0; i < line.length; i++) {
    final int ch = line.codeUnitAt(i);
    if (ch == 0x22 /* " */ && (i == 0 || line.codeUnitAt(i - 1) != 0x5C)) {
      inQuotes = !inQuotes;
    } else if (!inQuotes && ch == 0x23 /* # */ ) {
      return line.substring(0, i);
    }
  }
  return line;
}

Map<String, bool> _readPluginPlatforms(String projectDir) {
  final String? text = _readIfExists(
    p.join(projectDir, '.flutter-plugins-dependencies'),
  );
  if (text == null) return const <String, bool>{};
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return const <String, bool>{};
  }
  if (decoded is! Map<String, Object?>) return const <String, bool>{};
  final Object? plugins = decoded['plugins'];
  if (plugins is! Map<String, Object?>) return const <String, bool>{};
  final result = <String, bool>{};
  for (final platform in const <String>['ios', 'macos']) {
    final Object? list = plugins[platform];
    result[platform] = list is List<Object?> && list.isNotEmpty;
  }
  return result;
}

String _stripCComments(String src) {
  final buf = StringBuffer();
  String? quote;
  var i = 0;
  while (i < src.length) {
    final int ch = src.codeUnitAt(i);
    if (quote != null) {
      buf.writeCharCode(ch);
      if (ch == 0x5C && i + 1 < src.length) {
        buf.writeCharCode(src.codeUnitAt(i + 1));
        i += 2;
        continue;
      }
      if (ch == quote.codeUnitAt(0)) quote = null;
      i++;
      continue;
    }
    if (ch == 0x22 || ch == 0x27) {
      quote = String.fromCharCode(ch);
      buf.writeCharCode(ch);
      i++;
      continue;
    }
    if (ch == 0x2F && i + 1 < src.length) {
      final int next = src.codeUnitAt(i + 1);
      if (next == 0x2F) {
        i += 2;
        while (i < src.length && src.codeUnitAt(i) != 0x0A) {
          i++;
        }
        continue;
      }
      if (next == 0x2A) {
        i += 2;
        while (i + 1 < src.length &&
            !(src.codeUnitAt(i) == 0x2A && src.codeUnitAt(i + 1) == 0x2F)) {
          i++;
        }
        i = (i + 2 <= src.length) ? i + 2 : src.length;
        continue;
      }
    }
    buf.writeCharCode(ch);
    i++;
  }
  return buf.toString();
}

String? _balancedBraceBody(String text, int openIndex) {
  var depth = 0;
  String? quote;
  for (var i = openIndex; i < text.length; i++) {
    final int unit = text.codeUnitAt(i);
    if (quote != null) {
      if (unit == 0x5C && i + 1 < text.length) {
        i++;
      } else if (unit == quote.codeUnitAt(0)) {
        quote = null;
      }
      continue;
    }
    if (unit == 0x22 || unit == 0x27) {
      quote = String.fromCharCode(unit);
    } else if (unit == 0x7B) {
      depth++;
    } else if (unit == 0x7D) {
      depth--;
      if (depth == 0) return text.substring(openIndex + 1, i);
    }
  }
  return null;
}

String? _readIfExists(String path) {
  final file = File(path);
  return file.existsSync() ? file.readAsStringSync() : null;
}
