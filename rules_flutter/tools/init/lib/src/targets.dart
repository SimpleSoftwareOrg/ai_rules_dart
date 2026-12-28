/// Starlark platform app and pin target planning for `init`.
library;

import 'package:pbxproj/pbxproj.dart';
import 'package:rules_flutter_init/src/inspect.dart';
import 'package:rules_flutter_init/src/platforms.dart';

/// Minimum iOS deployment target accepted by `flutter_ios_app`.
const String _iosMinimumOsVersion = '15.0';

/// Minimum macOS deployment target accepted by `flutter_macos_app`.
const String _macosMinimumOsVersion = '12.0';

/// Keeps a target that compiles or links the whole app out of `//...`.
const String _manualTag = '    tags = ["manual"],\n';

/// Planned platform targets, loads, diagnostics, and follow-up commands.
class PlatformTargetsPlan {
  /// Creates a [PlatformTargetsPlan].
  const PlatformTargetsPlan({
    required this.loads,
    required this.blocks,
    required this.warnings,
    required this.pinCommands,
    required this.buildCommands,
    required this.releaseBuildCommands,
    this.application,
    this.addsApplication = false,
  });

  /// Map of Starlark bzl label to sorted symbol names to load.
  final Map<String, List<String>> loads;

  /// Formatted target blocks (`flutter_*_pin`, `flutter_*_app`) to add.
  final List<String> blocks;

  /// Actionable warnings or hints (`TODO` items, extensions, `gdk/gdkx.h`, etc.).
  final List<String> warnings;

  /// Pin commands (`bazel run //...`) needed before building, in order.
  final List<String> pinCommands;

  /// Arguments of the debug build of each active platform's app.
  final List<String> buildCommands;

  /// Arguments of the release builds, each a compile of the whole app.
  final List<String> releaseBuildCommands;

  /// Label of the `flutter_application`, or null when the project is no app.
  final String? application;

  /// Whether [blocks] has the `flutter_application`.
  final bool addsApplication;

  /// Renders [loads] and [blocks] as a Starlark snippet (omitting already loaded symbols).
  String renderSnippet({String? existingStripped}) {
    final buf = StringBuffer();
    final String existing = existingStripped ?? '';
    final List<String> sortedLabels = loads.keys.toList()..sort();
    var wroteLoads = false;
    for (final label in sortedLabels) {
      final List<String> symbols =
          loads[label]!
              .where((String sym) => !_isSymbolLoaded(existing, label, sym))
              .toList()
            ..sort();
      if (symbols.isEmpty) continue;
      final String args = symbols.map((String s) => '"$s"').join(', ');
      buf.writeln('load("$label", $args)');
      wroteLoads = true;
    }
    if (wroteLoads && blocks.isNotEmpty) {
      buf.writeln();
    }
    for (var i = 0; i < blocks.length; i++) {
      if (i > 0) buf.writeln();
      buf.write(blocks[i]);
      if (!blocks[i].endsWith('\n')) buf.writeln();
    }
    return buf.toString();
  }
}

/// Computes platform pin and app targets for [ProjectLayout.localPlatforms].
PlatformTargetsPlan planPlatformTargets(
  ProjectLayout layout, {
  required String? existingBuildStripped,
}) {
  final loads = <String, Set<String>>{};
  final blocks = <String>[];
  final warnings = <String>[];
  final pinCommands = <String>[];
  final buildCommands = <String>[];
  final releaseBuildCommands = <String>[];

  for (final String missing in layout.missingRequestedPlatforms) {
    warnings.add(
      'Requested platform `$missing` has no `$missing/` directory in '
      '${layout.projectDir}; skipped.',
    );
  }

  final String existing = existingBuildStripped ?? '';
  final String pkg = _sanitizeTargetPrefix(layout.packageName);
  final String libTarget =
      _findExistingRuleName(existing, 'flutter_library') ?? pkg;
  final String appTarget =
      _findExistingRuleName(existing, 'flutter_application') ??
      '${pkg}_application';
  final targetPrefix = layout.isSubfolder ? '//${layout.packagePrefix}' : '//';
  String labelFor(String name) =>
      layout.isSubfolder ? '$targetPrefix:$name' : '//:$name';

  void addLoad(String bzl, String symbol) {
    loads.putIfAbsent(bzl, () => <String>{}).add(symbol);
  }

  final PlatformConfigs cfg = layout.platformConfigs;

  if (cfg.android != null) {
    final AndroidPlatformInfo android = cfg.android!;
    final appName = '${pkg}_android';
    final releaseName = '${appName}_release';
    if (!_hasRuleCall(existing, 'flutter_android_pin')) {
      addLoad('@rules_flutter//flutter:android.bzl', 'flutter_android_pin');
      blocks.add('flutter_android_pin(name = "android_pin")');
    }
    if (!android.hasModelJson) {
      pinCommands.add(labelFor('android_pin'));
    }
    if (!_hasRuleCall(existing, 'flutter_android_app')) {
      addLoad('@android_model//:defs.bzl', 'flutter_android_app');
      final buf = StringBuffer();
      if (android.flavors.isNotEmpty) {
        buf.writeln(
          '# Product flavors found (${_commentText(android.flavors.join(', '))}): building the default variants; add flutter_android_app(variant = "<flavor>Debug") or "<flavor>Release" for others.',
        );
        warnings.add(
          'android/app/build.gradle defines productFlavors (${android.flavors.join(', ')}); '
          'generated default flutter_android_app targets only.',
        );
      }
      buf.writeln('flutter_android_app(');
      buf.writeln('    name = "$appName",');
      buf.writeln('    application = ":$appTarget",');
      buf.writeln(')');
      buf.writeln();
      buf.writeln('flutter_android_app(');
      buf.writeln('    name = "$releaseName",');
      buf.writeln('    application = ":$appTarget",');
      buf.write(_manualTag);
      buf.writeln('    variant = "release",');
      buf.writeln(')');
      blocks.add(buf.toString());
    } else if (!_hasRuleCallNamed(
      existing,
      'flutter_android_app',
      releaseName,
    )) {
      addLoad('@android_model//:defs.bzl', 'flutter_android_app');
      blocks.add(
        'flutter_android_app(\n'
        '    name = "$releaseName",\n'
        '    application = ":$appTarget",\n'
        '$_manualTag'
        '    variant = "release",\n'
        ')',
      );
    }
    buildCommands.add(labelFor(appName));
    releaseBuildCommands.add(labelFor(releaseName));
  }

  if (cfg.ios != null) {
    final ApplePlatformInfo ios = cfg.ios!;
    final appName = '${pkg}_ios';
    final bool useCocoaPods = ios.hasPodfile;
    if (useCocoaPods) {
      if (!_hasRuleCall(existing, 'flutter_apple_pin')) {
        addLoad('@rules_flutter//flutter:ios.bzl', 'flutter_apple_pin');
        blocks.add('flutter_apple_pin(name = "apple_pin")');
      }
      if (!ios.hasModelJson) {
        pinCommands.add(labelFor('apple_pin'));
      }
    } else if (ios.hasPlugins) {
      if (!_hasIosSwiftpmPin(existing)) {
        addLoad('@rules_flutter//flutter:ios.bzl', 'flutter_swiftpm_pin');
        blocks.add('flutter_swiftpm_pin(name = "swiftpm_pin")');
      }
      if (!ios.hasModelJson) {
        pinCommands.add(labelFor('swiftpm_pin'));
      }
    }

    if (!_hasRuleCall(existing, 'flutter_ios_app')) {
      addLoad(
        useCocoaPods
            ? '@apple_model//:defs.bzl'
            : '@rules_flutter//flutter:ios.bzl',
        'flutter_ios_app',
      );
      blocks.add(
        _renderAppleAppTarget(
          ruleName: 'flutter_ios_app',
          targetName: appName,
          applicationTarget: appTarget,
          info: ios,
          minAllowedOsVersion: _iosMinimumOsVersion,
          platformLabel: 'iOS',
          warnings: warnings,
        ),
      );
    }
    buildCommands.add('-c dbg --ios_multi_cpus=sim_arm64 ${labelFor(appName)}');
  }

  if (cfg.macos != null) {
    final ApplePlatformInfo macos = cfg.macos!;
    final appName = '${pkg}_macos';
    if (macos.hasPodfile) {
      warnings.add(
        'macos/Podfile exists, but rules_flutter supports SwiftPM (not CocoaPods) '
        'for macOS plugins; consider migrating macOS plugins to SwiftPM.',
      );
    } else if (macos.hasPlugins) {
      if (!_hasMacosSwiftpmPin(existing)) {
        addLoad('@rules_flutter//flutter:macos.bzl', 'flutter_swiftpm_pin');
        blocks.add(
          'flutter_swiftpm_pin(\n'
          '    name = "swiftpm_pin_macos",\n'
          '    platform = "macos",\n'
          ')',
        );
      }
      if (!macos.hasModelJson) {
        pinCommands.add(labelFor('swiftpm_pin_macos'));
      }
    }

    if (!_hasRuleCall(existing, 'flutter_macos_app')) {
      addLoad('@rules_flutter//flutter:macos.bzl', 'flutter_macos_app');
      blocks.add(
        _renderAppleAppTarget(
          ruleName: 'flutter_macos_app',
          targetName: appName,
          applicationTarget: appTarget,
          info: macos,
          minAllowedOsVersion: _macosMinimumOsVersion,
          platformLabel: 'macOS',
          warnings: warnings,
        ),
      );
    }
    buildCommands.add('-c dbg ${labelFor(appName)}');
    releaseBuildCommands.add('-c opt ${labelFor(appName)}');
  }

  if (cfg.linux != null) {
    final LinuxPlatformInfo linux = cfg.linux!;
    final appName = '${pkg}_linux';
    if (linux.usesGdkX11) {
      warnings.add(
        'linux/runner/my_application.cc includes <gdk/gdkx.h>; if your Linux '
        'C++ toolchain lacks X11 headers or you target Wayland/modern GTK, '
        'remove unused X11 calls or update the runner template.',
      );
    }
    if (!_hasRuleCall(existing, 'flutter_linux_app')) {
      addLoad('@rules_flutter//flutter:linux.bzl', 'flutter_linux_app');
      final buf = StringBuffer();
      buf.writeln('flutter_linux_app(');
      buf.writeln('    name = "$appName",');
      if (linux.binaryName != null && linux.binaryName != appName) {
        buf.writeln('    app_name = "${_escapeStarlark(linux.binaryName!)}",');
      }
      buf.writeln('    application = ":$appTarget",');
      if (linux.gtkAppId != null) {
        buf.writeln('    gtk_app_id = "${_escapeStarlark(linux.gtkAppId!)}",');
      } else {
        final String issue =
            linux.gtkAppIdIssue ??
            'APPLICATION_ID not found in linux/CMakeLists.txt';
        buf.writeln(
          '    # TODO: set gtk_app_id = "..." (${_commentText(issue)})',
        );
        warnings.add(
          'Linux: could not read APPLICATION_ID ($issue); added TODO.',
        );
      }
      buf.write(_manualTag);
      buf.writeln(')');
      blocks.add(buf.toString());
    }
    buildCommands.add('-c dbg ${labelFor(appName)}');
    releaseBuildCommands.add('-c opt ${labelFor(appName)}');
  }

  if (cfg.windows != null) {
    final WindowsPlatformInfo windows = cfg.windows!;
    final appName = '${pkg}_windows';
    if (!_hasRuleCall(existing, 'flutter_windows_app')) {
      addLoad('@rules_flutter//flutter:windows.bzl', 'flutter_windows_app');
      final buf = StringBuffer();
      buf.writeln('flutter_windows_app(');
      buf.writeln('    name = "$appName",');
      if (windows.binaryName != null) {
        if (windows.binaryName != appName) {
          buf.writeln(
            '    app_name = "${_escapeStarlark(windows.binaryName!)}",',
          );
        }
      } else if (windows.binaryNameIssue != null) {
        buf.writeln(
          '    # TODO: set app_name = "..." (${_commentText(windows.binaryNameIssue!)})',
        );
        warnings.add(
          'Windows: could not read BINARY_NAME (${windows.binaryNameIssue}); added TODO.',
        );
      }
      buf.writeln('    application = ":$appTarget",');
      buf.write(_manualTag);
      buf.writeln(')');
      blocks.add(buf.toString());
    }
    buildCommands.add('-c dbg ${labelFor(appName)}');
    releaseBuildCommands.add('-c opt ${labelFor(appName)}');
  }

  if (cfg.webPresent) {
    final appName = '${pkg}_web';
    if (!_hasRuleCall(existing, 'flutter_web_app')) {
      addLoad('@rules_flutter//flutter:web.bzl', 'flutter_web_app');
      final buf = StringBuffer();
      buf.writeln('flutter_web_app(');
      buf.writeln('    name = "$appName",');
      buf.writeln(
        '    package_name = "${_escapeStarlark(layout.packageName)}",',
      );
      buf.write(_manualTag);
      buf.writeln('    deps = [":$libTarget"],');
      buf.writeln(')');
      blocks.add(buf.toString());
    }
    buildCommands.add('-c dbg ${labelFor(appName)}');
    releaseBuildCommands.add('-c opt ${labelFor(appName)}');
  }

  // Gazelle keeps this target and fills in the rest. It would tag a new one of
  // its own `manual`; this one has no tag, so `bazel test //...` compiles the
  // app in debug, one package at a time. An existing file that needs no target
  // of ours is left alone.
  final bool addsApplication =
      !_hasRuleCall(existing, 'flutter_application') &&
      (existingBuildStripped == null || blocks.isNotEmpty);
  if (addsApplication) {
    addLoad('@rules_flutter//flutter:defs.bzl', 'flutter_application');
    blocks.insert(
      0,
      'flutter_application(\n'
      '    name = "$appTarget",\n'
      '    package_name = "${_escapeStarlark(layout.packageName)}",\n'
      '    main = "lib/main.dart",\n'
      '    deps = [":$libTarget"],\n'
      ')',
    );
  }

  return PlatformTargetsPlan(
    loads: <String, List<String>>{
      for (final MapEntry<String, Set<String>> e in loads.entries)
        e.key: e.value.toList()..sort(),
    },
    blocks: blocks,
    warnings: warnings,
    pinCommands: pinCommands,
    buildCommands: buildCommands,
    releaseBuildCommands: releaseBuildCommands,
    application: labelFor(appTarget),
    addsApplication: addsApplication,
  );
}

String _renderAppleAppTarget({
  required String ruleName,
  required String targetName,
  required String applicationTarget,
  required ApplePlatformInfo info,
  required String minAllowedOsVersion,
  required String platformLabel,
  required List<String> warnings,
}) {
  final buf = StringBuffer();
  final PbxProjectSummary? summary = info.summary;
  if (!info.hasPbxproj || summary == null) {
    final missingFile = '${info.platform}/Runner.xcodeproj/project.pbxproj';
    buf.writeln(
      '# TODO: ${_commentText(missingFile)} not found; set bundle_id before building.',
    );
    buf.writeln('$ruleName(');
    buf.writeln('    name = "$targetName",');
    buf.writeln('    application = ":$applicationTarget",');
    buf.writeln('    # TODO: set bundle_id = "..."');
    buf.writeln(')');
    warnings.add(
      '$platformLabel: $missingFile not found; added TODO for bundle_id.',
    );
    return buf.toString();
  }

  if (summary.extensionTargets.isNotEmpty) {
    final String exts = summary.extensionTargets.join(', ');
    buf.writeln(
      '# App extension target(s) in Xcode project (${_commentText(exts)}): wire manually with ios_extension / macos_extension if needed.',
    );
    warnings.add(
      '$platformLabel: Xcode project defines app extension target(s) ($exts); '
      'not generated by init.',
    );
  }

  buf.writeln('$ruleName(');
  buf.writeln('    name = "$targetName",');
  if (summary.productName != null &&
      summary.productName != 'Runner' &&
      summary.productName != targetName) {
    buf.writeln('    app_name = "${_escapeStarlark(summary.productName!)}",');
  }
  buf.writeln('    application = ":$applicationTarget",');
  if (summary.bundleId != null) {
    buf.writeln('    bundle_id = "${_escapeStarlark(summary.bundleId!)}",');
  } else {
    final String issue =
        summary.bundleIdIssue ?? 'PRODUCT_BUNDLE_IDENTIFIER not set';
    buf.writeln('    # TODO: set bundle_id = "..." (${_commentText(issue)})');
    warnings.add(
      '$platformLabel: could not read bundle_id ($issue); added TODO.',
    );
  }

  if (info.platform == 'ios') {
    if (summary.families != null && summary.families!.isNotEmpty) {
      final String rendered = summary.families!
          .map((String f) => '"$f"')
          .join(', ');
      buf.writeln('    families = [$rendered],');
    } else if (summary.familiesIssue != null) {
      buf.writeln(
        '    # TODO: check families (${_commentText(summary.familiesIssue!)})',
      );
      warnings.add(
        '$platformLabel: could not read TARGETED_DEVICE_FAMILY '
        '(${summary.familiesIssue}); added TODO.',
      );
    }
  }

  if (summary.minimumOsVersion != null) {
    final String minOs = summary.minimumOsVersion!;
    if (!RegExp(r'^\d+(?:\.\d+)*$').hasMatch(minOs)) {
      buf.writeln(
        '    # TODO: check minimum_os_version (unrecognized value `${_commentText(minOs)}`)',
      );
      warnings.add(
        '$platformLabel: could not parse deployment target `$minOs`; added TODO.',
      );
    } else {
      final int cmp = _compareVersions(minOs, minAllowedOsVersion);
      if (cmp >= 0 && minOs != minAllowedOsVersion) {
        buf.writeln(
          '    minimum_os_version = "${_escapeStarlark(minOs)}",',
        );
      } else if (cmp < 0) {
        warnings.add(
          '$platformLabel: Xcode deployment target $minOs '
          'is below rules_flutter minimum $minAllowedOsVersion; omitted so the '
          'rule defaults to $minAllowedOsVersion.',
        );
      }
    }
  } else if (summary.minimumOsVersionIssue != null) {
    buf.writeln(
      '    # TODO: check minimum_os_version (${_commentText(summary.minimumOsVersionIssue!)})',
    );
    warnings.add(
      '$platformLabel: could not read deployment target '
      '(${summary.minimumOsVersionIssue}); added TODO.',
    );
  }
  buf.writeln(')');
  return buf.toString();
}

int _compareVersions(String a, String b) {
  List<int> parse(String v) =>
      v.split('.').map((String s) => int.tryParse(s.trim()) ?? 0).toList();
  final List<int> pa = parse(a);
  final List<int> pb = parse(b);
  final int len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final int va = i < pa.length ? pa[i] : 0;
    final int vb = i < pb.length ? pb[i] : 0;
    if (va != vb) return va.compareTo(vb);
  }
  return 0;
}

bool _hasRuleCall(String stripped, String ruleName) =>
    RegExp('\\b${RegExp.escape(ruleName)}\\s*\\(').hasMatch(stripped);

bool _hasIosSwiftpmPin(String stripped) {
  for (final Match m in RegExp(
    r'\bflutter_swiftpm_pin\s*\(',
  ).allMatches(stripped)) {
    final String? body = _balancedParen(stripped, m.end - 1);
    if (body == null) continue;
    final Match? plat = RegExp(
      r'platform\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    if (plat == null || plat.group(1) == 'ios') return true;
  }
  return false;
}

bool _hasMacosSwiftpmPin(String stripped) {
  for (final Match m in RegExp(
    r'\bflutter_swiftpm_pin\s*\(',
  ).allMatches(stripped)) {
    final String? body = _balancedParen(stripped, m.end - 1);
    if (body != null &&
        RegExp(r'platform\s*=\s*["\x27]macos["\x27]').hasMatch(body)) {
      return true;
    }
  }
  return false;
}

String? _findExistingRuleName(String stripped, String ruleName) {
  for (final Match m in RegExp(
    '\\b${RegExp.escape(ruleName)}\\s*\\(',
  ).allMatches(stripped)) {
    final String? body = _balancedParen(stripped, m.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(
      r'name\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    if (nameMatch != null) return nameMatch.group(1);
  }
  return null;
}

bool _hasRuleCallNamed(
  String stripped,
  String ruleName,
  String targetName,
) {
  for (final Match m in RegExp(
    '\\b${RegExp.escape(ruleName)}\\s*\\(',
  ).allMatches(stripped)) {
    final String? body = _balancedParen(stripped, m.end - 1);
    if (body == null) continue;
    final Match? nameMatch = RegExp(
      r'name\s*=\s*["\x27]([^"\x27]+)["\x27]',
    ).firstMatch(body);
    if (nameMatch?.group(1) == targetName) return true;
  }
  return false;
}

bool _isSymbolLoaded(String stripped, String bzlLabel, String symbol) {
  for (final Match m in RegExp(r'\bload\s*\(').allMatches(stripped)) {
    final String? body = _balancedParen(stripped, m.end - 1);
    if (body == null) continue;
    final literals = <String>[
      for (final Match s in RegExp(
        r'["\x27]([^"\x27]+)["\x27]',
      ).allMatches(body))
        s.group(1)!,
    ];
    if (literals.isNotEmpty &&
        literals.first == bzlLabel &&
        literals.skip(1).contains(symbol)) {
      return true;
    }
  }
  return false;
}

String? _balancedParen(String text, int openIndex) {
  var depth = 0;
  String? quote;
  var escaped = false;
  for (var i = openIndex; i < text.length; i++) {
    final int unit = text.codeUnitAt(i);
    if (quote != null) {
      if (escaped) {
        escaped = false;
      } else if (unit == 0x5C) {
        escaped = true;
      } else if (unit == quote.codeUnitAt(0)) {
        quote = null;
      }
      continue;
    }
    if (unit == 0x22 || unit == 0x27) {
      quote = String.fromCharCode(unit);
    } else if (unit == 0x28) {
      depth++;
    } else if (unit == 0x29) {
      depth--;
      if (depth == 0) return text.substring(openIndex + 1, i);
    }
  }
  return null;
}

String _sanitizeTargetPrefix(String raw) {
  final String lower = raw.toLowerCase().replaceAll(RegExp('[^a-z0-9_]'), '_');
  if (lower.isEmpty || RegExp('^[0-9_]').hasMatch(lower)) {
    return 'flutter_app';
  }
  return lower;
}

String _escapeStarlark(String raw) => raw
    .replaceAll(r'\', r'\\')
    .replaceAll('"', r'\"')
    .replaceAll('\n', r'\n')
    .replaceAll('\r', r'\r')
    .replaceAll('\t', r'\t');

String _commentText(String raw) => raw.replaceAll(RegExp(r'[\r\n]+'), ' ');
