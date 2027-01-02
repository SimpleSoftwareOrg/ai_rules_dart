/// Renders per-file Markdown API reference pages and `README.md` index from
/// `starlark_doc_extract` `ModuleInfo` extracts, including `@android_model//:defs.bzl`.
library;

import 'emit.dart';
import 'stardoc.dart';

const List<String> _attrTypes = [
  'UNKNOWN',
  'NAME',
  'INT',
  'LABEL',
  'STRING',
  'STRING_LIST',
  'INT_LIST',
  'LABEL_LIST',
  'BOOLEAN',
  'LABEL_STRING_DICT',
  'STRING_DICT',
  'STRING_LIST_DICT',
  'OUTPUT',
  'OUTPUT_LIST',
  'LABEL_DICT_UNARY',
  'LABEL_LIST_DICT',
];

const List<String> _canonicalFileOrder = [
  '//flutter:defs.bzl',
  '//flutter:extensions.bzl',
  '//flutter:providers.bzl',
  '//flutter:toolchain.bzl',
  '//flutter:android.bzl',
  '//flutter:ios.bzl',
  '//flutter:macos.bzl',
  '//flutter:linux.bzl',
  '//flutter:windows.bzl',
  '//flutter:web.bzl',
  '//flutter:native_assets.bzl',
  '//flutter:utils.bzl',
];

/// A rule, macro, or external target that receives `**kwargs` from a public macro.
class ForwardedRuleSpec {
  /// Creates a forwarding target reference.
  const new({
    required this.fileLabel,
    required this.symbolName,
    this.note = '',
  });

  /// The `.bzl` file label defining [symbolName], or empty when external/built-in.
  final String fileLabel;

  /// The rule, macro, or external rule name receiving `**kwargs`.
  final String symbolName;

  /// Optional description when [fileLabel] is empty (external/built-in rule).
  final String note;
}

/// Default forwarding map for `rules_flutter` public `**kwargs` macros.
const Map<String, List<ForwardedRuleSpec>> defaultFlutterForwardedRules = {
  '//flutter:defs.bzl#flutter_application': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_application.bzl',
      symbolName: 'flutter_application',
    ),
  ],
  '//flutter:defs.bzl#flutter_dist': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: '_flutter_dist_rule',
      note: 'Forwards common Bazel target attributes (such as `tags`, `visibility`, and `testonly`) to the distribution executable rule.',
    ),
  ],
  '//flutter:defs.bzl#flutter_library': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_library.bzl',
      symbolName: 'flutter_library',
    ),
  ],
  '//flutter:defs.bzl#flutter_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_test.bzl',
      symbolName: 'flutter_test',
    ),
  ],
  '//flutter:defs.bzl#flutter_test_group': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_test_group.bzl',
      symbolName: 'flutter_group_test',
    ),
  ],
  '//flutter:defs.bzl#flutter_integration_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_linux.bzl',
      symbolName: 'linux_integration_test_rule',
    ),
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_web.bzl',
      symbolName: 'web_integration_test_rule',
    ),
  ],
  '//flutter:linux.bzl#flutter_integration_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_linux.bzl',
      symbolName: 'linux_integration_test_rule',
    ),
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_web.bzl',
      symbolName: 'web_integration_test_rule',
    ),
  ],
  '//flutter:web.bzl#flutter_integration_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_linux.bzl',
      symbolName: 'linux_integration_test_rule',
    ),
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_integration_test_web.bzl',
      symbolName: 'web_integration_test_rule',
    ),
  ],
  '//flutter:android.bzl#flutter_android_pin': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'rdf_android_tool',
      note: 'Forwards common Bazel target attributes (such as `tags` and `visibility`) to the Android pin executable rule.',
    ),
  ],
  '//flutter:android.bzl#flutter_drive_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_drive_test.bzl',
      symbolName: 'flutter_drive_test_rule',
    ),
  ],
  '//flutter:ios.bzl#flutter_drive_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_drive_test.bzl',
      symbolName: 'flutter_drive_test_rule',
    ),
  ],
  '//flutter:ios.bzl#flutter_apple_pin': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: '_flutter_apple_pin',
      note: 'Forwards common Bazel target attributes (such as `tags` and `visibility`) to the Apple pin executable rule.',
    ),
  ],
  '//flutter:ios.bzl#flutter_swiftpm_pin': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: '_flutter_swiftpm_pin',
      note: 'Forwards common Bazel target attributes (such as `tags` and `visibility`) to the SwiftPM pin executable rule.',
    ),
  ],
  '//flutter:macos.bzl#flutter_swiftpm_pin': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: '_flutter_swiftpm_pin',
      note: 'Forwards common Bazel target attributes (such as `tags` and `visibility`) to the SwiftPM pin executable rule.',
    ),
  ],
  '//flutter:ios.bzl#flutter_apple_plugin_library': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'swift_library',
      note: 'Forwards additional Apple library attributes to `@rules_swift//swift:swift.bzl#swift_library` or `objc_library`.',
    ),
  ],
  '//flutter:macos.bzl#flutter_apple_plugin_library': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'swift_library',
      note: 'Forwards additional Apple library attributes to `@rules_swift//swift:swift.bzl#swift_library` or `objc_library`.',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_app': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'ios_application',
      note: 'Forwards additional `@rules_apple` bundle attributes to `@rules_apple//apple:ios.bzl#ios_application` (after macro validation).',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_engine': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'apple_dynamic_framework_import',
      note: 'Forwards additional attributes to `@rules_apple//apple:apple.bzl#apple_dynamic_framework_import`.',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_app': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'macos_application',
      note: 'Forwards additional `@rules_apple` bundle attributes to `@rules_apple//apple:macos.bzl#macos_application` (after macro validation).',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_engine': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'apple_dynamic_framework_import',
      note: 'Forwards additional attributes to `@rules_apple//apple:apple.bzl#apple_dynamic_framework_import`.',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_xcframeworks': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_ios_xcframework.bzl',
      symbolName: 'flutter_ios_xcframework',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_registrant_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_ios_registrant.bzl',
      symbolName: 'flutter_ios_registrant',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_native_frameworks_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_ios_application.bzl',
      symbolName: 'flutter_ios_native_frameworks',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_privacy_manifests_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_ios_application.bzl',
      symbolName: 'flutter_ios_privacy_manifests',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_framework_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_ios_application.bzl',
      symbolName: 'flutter_ios_framework',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_info_plist_gen': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'expand_template',
      note: 'Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_runner_lib_gen': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'swift_library',
      note: 'Forwards additional target attributes to `@rules_swift//swift:swift.bzl#swift_library`.',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_device_debug_app': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: '_ios_device_debug_app',
      note: 'Forwards common Bazel target attributes (such as `visibility` and `testonly`).',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_simulator_build': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:debug_build.bzl',
      symbolName: 'debug_build',
    ),
  ],
  '//flutter:ios.bzl#flutter_ios_simulator_build_test': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'build_test',
      note: 'Forwards common test attributes (such as `tags`, `size`, and `visibility`) to `@bazel_skylib//rules:build_test.bzl#build_test`.',
    ),
  ],
  '//flutter:ios.bzl#flutter_entitlements_merge': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_plist_merge.bzl',
      symbolName: 'flutter_plist_merge',
    ),
  ],
  '//flutter:macos.bzl#flutter_entitlements_merge': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_plist_merge.bzl',
      symbolName: 'flutter_plist_merge',
    ),
  ],
  '//flutter:linux.bzl#flutter_linux_runner_lib_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_linux_application.bzl',
      symbolName: 'flutter_linux_runner_lib',
    ),
  ],
  '//flutter:linux.bzl#flutter_linux_bundle': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_linux_application.bzl',
      symbolName: 'flutter_linux_bundle_rule',
    ),
  ],
  '//flutter:linux.bzl#flutter_linux_app': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_linux_application.bzl',
      symbolName: 'flutter_linux_bundle_rule',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_framework_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_macos_application.bzl',
      symbolName: 'flutter_macos_framework',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_kernel_blob_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_macos_application.bzl',
      symbolName: 'flutter_macos_kernel_blob',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_registrant_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_macos_registrant.bzl',
      symbolName: 'flutter_macos_registrant',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_native_libs_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_macos_application.bzl',
      symbolName: 'flutter_macos_native_libs',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_privacy_manifests_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_macos_application.bzl',
      symbolName: 'flutter_macos_privacy_manifests',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_info_plist_gen': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'expand_template',
      note: 'Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_menu_xib_gen': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'expand_template',
      note: 'Forwards common Bazel target attributes (such as `visibility` and `tags`) to `@bazel_skylib//rules:expand_template.bzl#expand_template`.',
    ),
  ],
  '//flutter:macos.bzl#flutter_macos_runner_lib_gen': [
    ForwardedRuleSpec(
      fileLabel: '',
      symbolName: 'swift_library',
      note: 'Forwards additional target attributes to `@rules_swift//swift:swift.bzl#swift_library`.',
    ),
  ],
  '//flutter:web.bzl#flutter_web_bundle': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_web_application.bzl',
      symbolName: 'flutter_web_bundle',
    ),
  ],
  '//flutter:web.bzl#flutter_web_app': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_web_application.bzl',
      symbolName: 'flutter_web_bundle',
    ),
  ],
  '//flutter:web.bzl#flutter_web_test': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_web_test.bzl',
      symbolName: 'flutter_web_test',
    ),
  ],
  '//flutter:windows.bzl#flutter_windows_runner_lib_gen': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_windows_application.bzl',
      symbolName: 'flutter_windows_runner_lib',
    ),
  ],
  '//flutter:windows.bzl#flutter_windows_bundle': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_windows_application.bzl',
      symbolName: 'flutter_windows_bundle_rule',
    ),
  ],
  '//flutter:windows.bzl#flutter_windows_app': [
    ForwardedRuleSpec(
      fileLabel: '//flutter/private:flutter_windows_application.bzl',
      symbolName: 'flutter_windows_bundle_rule',
    ),
  ],
};

/// A runnable user-facing Bazel target documented on the index page.
class RunnableTargetDoc {
  /// Creates a runnable target entry.
  const new({
    required this.label,
    required this.summary,
    required this.example,
  });

  /// Full Bazel target label.
  final String label;

  /// Short description of what the target does.
  final String summary;

  /// Example `bazel run` invocation.
  final String example;
}

/// Default runnable targets documented on `rules_flutter/docs/api/README.md`.
const List<RunnableTargetDoc> defaultFlutterRunnableTargets = [
  RunnableTargetDoc(
    label: '@rules_flutter//flutter:pub',
    summary: 'Runs pub add, get, upgrade, or remove against a project pubspec and refreshes the lock.',
    example: 'bazel run @rules_flutter//flutter:pub -- upgrade',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//tools/doctor',
    summary: 'Checks host requirements (Bazel, Android SDK, and Xcode) without building user targets.',
    example: 'bazel run @rules_flutter//tools/doctor',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//tools/flutter_dev',
    summary: 'Launches a Flutter app in development mode with hot reload and DevTools.',
    example: 'bazel run @rules_flutter//tools/flutter_dev -- //app:linux_app',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//dart:dart',
    summary: 'Runs the Dart CLI bundled with the registered Flutter SDK.',
    example: 'bazel run @rules_flutter//dart:dart -- --version',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//tools/apple_pin:apple_pin',
    summary: 'Resolves CocoaPods dependencies via pod install and writes the apple_model pin.',
    example: 'bazel run @rules_flutter//tools/apple_pin -- --project-dir . --out apple_model.json',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//tools/swiftpm_pin:swiftpm_pin',
    summary: 'Resolves Swift Package Manager dependencies and writes the swiftpm_model pin.',
    example: 'bazel run @rules_flutter//tools/swiftpm_pin -- --project-dir . --out swiftpm_model.json',
  ),
  RunnableTargetDoc(
    label: '@rules_flutter//tools/update_goldens',
    summary: 'Updates the goldens of many Flutter test targets in one run.',
    example: 'bazel run @rules_flutter//tools/update_goldens -- //app/... //widgets/...',
  ),
];

/// A public Bazel build setting parsed from `docs/api.txt`.
class FlagDoc {
  /// Creates a flag entry.
  const new({
    required this.label,
    required this.kind,
    required this.defaultValue,
    required this.status,
  });

  /// Target label of the build setting.
  final String label;

  /// Rule kind (for example `bool_flag` or `string_flag`).
  final String kind;

  /// Default value recorded in `api.txt`.
  final String defaultValue;

  /// Stability marker (`experimental`, `beta`, `deprecated`, or empty).
  final String status;
}

/// Parses `flag ...` lines from `docs/api.txt`.
List<FlagDoc> parseApiFlags(String apiText) {
  final flags = <FlagDoc>[];
  for (final String rawLine in apiText.split('\n')) {
    final String line = rawLine.trim();
    if (!line.startsWith('flag ')) continue;
    final List<String> parts = line.split(' ');
    if (parts.length < 4) continue;
    var status = '';
    String defaultPart = parts.sublist(3).join(' ');
    final RegExpMatch? statusMatch = RegExp(
      r' \[(experimental|beta|deprecated)\]$',
    ).firstMatch(defaultPart);
    if (statusMatch != null) {
      status = statusMatch.group(1)!;
      defaultPart = defaultPart.substring(0, statusMatch.start);
    }
    if (defaultPart.startsWith('default=')) {
      defaultPart = defaultPart.substring('default='.length);
    }
    flags.add(
      FlagDoc(
        label: parts[1],
        kind: parts[2],
        defaultValue: defaultPart,
        status: status,
      ),
    );
  }
  flags.sort((a, b) => a.label.compareTo(b.label));
  return flags;
}

/// Returns the Markdown filename for a public `.bzl` label such as `//flutter:defs.bzl`.
String pageNameForLabel(String label) {
  var rest = label;
  if (rest.startsWith('//')) {
    rest = rest.substring(2);
  }
  if (rest.startsWith('flutter:')) {
    rest = rest.substring('flutter:'.length);
  } else if (rest.startsWith('flutter/')) {
    rest = rest.substring('flutter/'.length);
  }
  rest = rest.replaceAll(':', '_').replaceAll('/', '_');
  if (rest.endsWith('.bzl')) {
    rest = '${rest.substring(0, rest.length - '.bzl'.length)}.md';
  }
  return rest;
}

/// Returns whether a `.bzl` file at [relativePath] with [source] is public API
/// requiring a documentation page (has `visibility("public")`, is not a shim,
/// and is outside `private/`, `internal/`, `tests/`, and `test/`).
bool isPublicBzlSource(String relativePath, String source) {
  final String normalized = relativePath.replaceAll(r'\', '/');
  final List<String> segments = normalized.split('/');
  if (segments.any(
    (s) => s == 'private' || s == 'internal' || s == 'tests' || s == 'test',
  )) {
    return false;
  }
  final List<String> lines = source.split('\n');
  if (lines.any((l) => l.trim() == '# public-api: shim')) {
    return false;
  }
  return RegExp(
    r'^visibility\(\s*"public"\s*\)',
    multiLine: true,
  ).hasMatch(source);
}

/// Converts a relative path like `flutter/defs.bzl` into `//flutter:defs.bzl`.
String labelFromRelativePath(String relativePath) {
  final String normalized = relativePath.replaceAll(r'\', '/');
  final int slash = normalized.lastIndexOf('/');
  if (slash < 0) return '//:$normalized';
  return '//${normalized.substring(0, slash)}:${normalized.substring(slash + 1)}';
}

/// Returns whether [label] is a public non-private `.bzl` file.
bool isPublicExtractFile(String label) {
  final String pkg = label.contains(':')
      ? label.substring(0, label.lastIndexOf(':'))
      : label;
  return !pkg
      .split('/')
      .any((folder) => folder == 'private' || folder == 'internal');
}

/// Checks that every non-native public attribute of [modules] and every
/// referenced forwarded rule has non-empty documentation text.
List<String> findMissingAttributeDocs(
  List<ModuleDoc> modules, {
  Map<String, List<ForwardedRuleSpec>> forwardedRules =
      defaultFlutterForwardedRules,
}) {
  final errors = <String>[];
  final Map<String, CallableDoc> allCallables = _indexCallables(modules);
  for (final m in modules) {
    if (!isPublicExtractFile(m.file)) continue;
    for (final CallableDoc c in m.callables) {
      if (c.name.startsWith('_')) continue;
      _checkCallableAttrDocs(m.file, c, errors);
    }
    for (final FuncDoc f in m.functions) {
      if (f.name.startsWith('_')) continue;
      final bool hasKwargs = f.params.any((p) => p.roleName == 'kwargs');
      if (!hasKwargs) continue;
      final key = '${m.file}#${f.name}';
      final List<ForwardedRuleSpec>? specs = forwardedRules[key];
      if (specs == null) {
        errors.add(
          '$key: macro takes **kwargs but has no forwarded rule mapping',
        );
        continue;
      }
      for (final ForwardedRuleSpec spec in specs) {
        if (spec.fileLabel.isEmpty) continue;
        final CallableDoc? target =
            allCallables['${spec.fileLabel}#${spec.symbolName}'];
        if (target == null) {
          errors.add(
            '$key: missing extract for forwarded rule ${spec.fileLabel}#${spec.symbolName}',
          );
          continue;
        }
        _checkCallableAttrDocs(spec.fileLabel, target, errors);
      }
    }
  }
  errors.sort();
  return errors;
}

void _checkCallableAttrDocs(
  String fileLabel,
  CallableDoc callable,
  List<String> errors,
) {
  for (final AttrDoc attr in callable.attrs) {
    if (attr.nativelyDefined || attr.name.startsWith('_')) continue;
    if (attr.doc.trim().isEmpty) {
      errors.add(
        '$fileLabel:${callable.name}.${attr.name}: missing attribute doc',
      );
    }
  }
  for (final CallableDoc tag in callable.children) {
    for (final AttrDoc attr in tag.attrs) {
      if (attr.nativelyDefined || attr.name.startsWith('_')) continue;
      if (attr.doc.trim().isEmpty) {
        errors.add(
          '$fileLabel:${callable.name}.${tag.name}.${attr.name}: missing tag attribute doc',
        );
      }
    }
  }
}

/// Renders all API reference files (`README.md`, per-file `.md` pages, and
/// `android_model.md` for `@android_model//:defs.bzl` when its extracts are present).
Map<String, String> renderApiDocs(
  List<ModuleDoc> modules, {
  required String repo,
  String apiText = '',
  List<RunnableTargetDoc> runnableTargets = defaultFlutterRunnableTargets,
  Map<String, List<ForwardedRuleSpec>> forwardedRules =
      defaultFlutterForwardedRules,
  String moduleTitle = 'rules_flutter',
}) {
  final List<String> missingDocs = findMissingAttributeDocs(
    modules,
    forwardedRules: forwardedRules,
  );
  if (missingDocs.isNotEmpty) {
    throw FormatException(
      'Documentation gaps in API reference:\n${missingDocs.join('\n')}',
    );
  }

  final List<ModuleDoc> publicModules = [
    for (final m in modules)
      if (isPublicExtractFile(m.file)) m,
  ]..sort((a, b) => a.file.compareTo(b.file));

  final Map<String, CallableDoc> allCallables = _indexCallables(modules);
  final Map<String, FuncDoc> allFuncs = _indexFunctions(modules);
  final Map<String, String> canonicalByIdentity = _resolveCanonicalFiles(
    publicModules,
  );

  final out = <String, String>{};
  final indexEntries = <_IndexEntry>[];
  final fileSummaries = <({String label, String page, String summary})>[];

  for (final module in publicModules) {
    final String page = pageNameForLabel(module.file);
    final displayLabel = '@$repo${module.file}';
    fileSummaries.add((
      label: displayLabel,
      page: page,
      summary: _firstSentence(module.doc),
    ));
    out[page] = _renderModulePage(
      module: module,
      repo: repo,
      displayLabel: displayLabel,
      page: page,
      allCallables: allCallables,
      canonicalByIdentity: canonicalByIdentity,
      forwardedRules: forwardedRules,
      indexEntries: indexEntries,
    );
  }

  final String? androidModelPage = _renderAndroidModelPage(
    allFuncs: allFuncs,
    indexEntries: indexEntries,
    fileSummaries: fileSummaries,
  );
  if (androidModelPage != null) {
    out['android_model.md'] = androidModelPage;
  }

  fileSummaries.sort((a, b) => a.label.compareTo(b.label));
  out['README.md'] = _renderIndexPage(
    moduleTitle: moduleTitle,
    fileSummaries: fileSummaries,
    indexEntries: indexEntries,
    runnableTargets: runnableTargets,
    flags: parseApiFlags(apiText),
  );
  return {
    for (final MapEntry<String, String> entry in out.entries)
      entry.key: '${entry.value.trimRight()}\n',
  };
}

Map<String, CallableDoc> _indexCallables(List<ModuleDoc> modules) {
  final map = <String, CallableDoc>{};
  for (final m in modules) {
    for (final CallableDoc c in m.callables) {
      map['${m.file}#${c.name}'] = c;
    }
  }
  return map;
}

Map<String, FuncDoc> _indexFunctions(List<ModuleDoc> modules) {
  final map = <String, FuncDoc>{};
  for (final m in modules) {
    for (final FuncDoc f in m.functions) {
      map['${m.file}#${f.name}'] = f;
    }
  }
  return map;
}

Map<String, String> _resolveCanonicalFiles(List<ModuleDoc> publicModules) {
  final Set<String> publicFiles = {for (final m in publicModules) m.file};
  final candidates = <String, Set<String>>{};
  final originFiles = <String, String>{};

  void record(
    String kindGroup,
    String name,
    String originFile,
    String moduleFile,
  ) {
    if (name.startsWith('_')) return;
    final key = '$kindGroup:$name';
    candidates.putIfAbsent(key, () => <String>{}).add(moduleFile);
    if (originFile.isNotEmpty && publicFiles.contains(originFile)) {
      originFiles.putIfAbsent(key, () => originFile);
    }
  }

  for (final m in publicModules) {
    for (final CallableDoc c in m.callables) {
      record('callable', c.name, c.file, m.file);
    }
    for (final ProviderDoc p in m.providers) {
      record('provider', p.name, p.file, m.file);
    }
    for (final FuncDoc f in m.functions) {
      record('function', f.name, f.file, m.file);
    }
  }

  final canonical = <String, String>{};
  for (final MapEntry<String, Set<String>> entry in candidates.entries) {
    final String key = entry.key;
    final Set<String> files = entry.value;
    final String? direct = originFiles[key];
    if (direct != null && files.contains(direct)) {
      canonical[key] = direct;
      continue;
    }
    String? chosen;
    for (final String preferred in _canonicalFileOrder) {
      if (files.contains(preferred)) {
        chosen = preferred;
        break;
      }
    }
    if (chosen == null) {
      final List<String> sorted = files.toList()..sort();
      chosen = sorted.first;
    }
    canonical[key] = chosen;
  }
  return canonical;
}

class _IndexEntry {
  const new({
    required this.name,
    required this.kind,
    required this.status,
    required this.fileLabel,
    required this.page,
    required this.anchor,
    required this.summary,
  });

  final String name;
  final String kind;
  final String status;
  final String fileLabel;
  final String page;
  final String anchor;
  final String summary;
}

String _renderModulePage({
  required ModuleDoc module,
  required String repo,
  required String displayLabel,
  required String page,
  required Map<String, CallableDoc> allCallables,
  required Map<String, String> canonicalByIdentity,
  required Map<String, List<ForwardedRuleSpec>> forwardedRules,
  required List<_IndexEntry> indexEntries,
}) {
  final buf = StringBuffer();
  buf.writeln('# `$displayLabel`');
  buf.writeln();
  buf.writeln('[API reference](README.md)');
  buf.writeln();
  if (module.doc.trim().isNotEmpty) {
    buf.writeln(module.doc.trim());
    buf.writeln();
  }

  final List<CallableDoc> callables = [
    for (final c in module.callables)
      if (!c.name.startsWith('_')) c,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final List<ProviderDoc> providers = [
    for (final p in module.providers)
      if (!p.name.startsWith('_')) p,
  ]..sort((a, b) => a.name.compareTo(b.name));
  final List<FuncDoc> functions = [
    for (final f in module.functions)
      if (!f.name.startsWith('_')) f,
  ]..sort((a, b) => a.name.compareTo(b.name));

  final tocNames = <String>[
    for (final c in callables) c.name,
    for (final p in providers) p.name,
    for (final f in functions) f.name,
  ];
  if (tocNames.isNotEmpty) {
    buf.writeln('## Contents');
    buf.writeln();
    for (final name in tocNames) {
      buf.writeln('- [`$name`](#${_githubAnchor(name)})');
    }
    buf.writeln();
  }

  for (final callable in callables) {
    final String canonicalFile =
        canonicalByIdentity['callable:${callable.name}']!;
    final String kindLabel = _callableKindDisplay(callable);
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: callable.name,
        kindLabel: kindLabel,
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(callable.doc);
    indexEntries.add(
      _IndexEntry(
        name: callable.name,
        kind: kindLabel.toLowerCase(),
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(callable.name),
        summary: _firstSentence(callable.doc),
      ),
    );
    _writeCallableSection(buf, callable, displayLabel, status);
  }

  for (final provider in providers) {
    final String canonicalFile =
        canonicalByIdentity['provider:${provider.name}']!;
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: provider.name,
        kindLabel: 'Provider',
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(provider.doc);
    indexEntries.add(
      _IndexEntry(
        name: provider.name,
        kind: 'provider',
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(provider.name),
        summary: _firstSentence(provider.doc),
      ),
    );
    _writeProviderSection(buf, provider, displayLabel, status);
  }

  for (final fn in functions) {
    final String canonicalFile = canonicalByIdentity['function:${fn.name}']!;
    final List<ForwardedRuleSpec>? specs =
        forwardedRules['${module.file}#${fn.name}'];
    final bool isMacro =
        specs != null || fn.params.any((p) => p.roleName == 'kwargs');
    final kindLabel = isMacro ? 'Macro' : 'Function';
    if (canonicalFile != module.file) {
      _writeReexport(
        buf,
        name: fn.name,
        kindLabel: kindLabel,
        repo: repo,
        canonicalFile: canonicalFile,
      );
      continue;
    }
    final String status = apiStatus(fn.doc);
    indexEntries.add(
      _IndexEntry(
        name: fn.name,
        kind: kindLabel.toLowerCase(),
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(fn.name),
        summary: _firstSentence(fn.doc),
      ),
    );
    _writeFunctionSection(
      buf,
      fn,
      displayLabel: displayLabel,
      kindLabel: kindLabel,
      status: status,
      forwardedSpecs: specs ?? const [],
      allCallables: allCallables,
    );
  }

  return buf.toString();
}

typedef _AndroidModelMacroSpec = ({
  String publicName,
  String sourceFile,
  String sourceFunc,
  Set<String> boundParams,
  String kwargsNote,
});

const List<_AndroidModelMacroSpec> _androidModelMacros = [
  (
    publicName: 'flutter_android_app',
    sourceFile: '//flutter/private/android_model:targets.bzl',
    sourceFunc: 'android_model_app',
    boundParams: {'model', 'info', 'hub'},
    kwargsNote: '',
  ),
  (
    publicName: 'flutter_android_apk_test',
    sourceFile: '//flutter/private/android_model/testing:apk_test.bzl',
    sourceFunc: 'android_apk_test',
    boundParams: {'hub'},
    kwargsNote: 'Forwards common `java_test` attributes (such as `size`, `tags`, `timeout`, and `visibility`).',
  ),
  (
    publicName: 'flutter_android_bundle_test',
    sourceFile: '//flutter/private/android_model/testing:apk_test.bzl',
    sourceFunc: 'android_bundle_test',
    boundParams: {'hub'},
    kwargsNote: 'Forwards common `java_test` attributes (such as `size`, `tags`, `timeout`, and `visibility`).',
  ),
  (
    publicName: 'flutter_android_sign_test',
    sourceFile: '//flutter/private/android_model/testing:apk_test.bzl',
    sourceFunc: 'android_sign_test',
    boundParams: {},
    kwargsNote: 'Forwards common `java_test` attributes (such as `size`, `tags`, `timeout`, and `visibility`).',
  ),
];

const Map<String, String> _androidModelParamTypes = {
  'name': 'NAME',
  'application': 'LABEL',
  'variant': 'STRING',
  'abis': 'STRING_LIST',
  'split_per_abi': 'BOOLEAN',
  'native_built_elsewhere': 'STRING_LIST',
  'native_above_min_sdk': 'STRING_LIST',
  'aars': 'LABEL_LIST',
  'manifest_values': 'STRING_DICT',
  'debug_key': 'LABEL',
  'page_size_check': 'STRING',
  'visibility': 'LABEL_LIST',
  'tags': 'STRING_LIST',
  'app': 'LABEL',
  'abi': 'STRING',
  'splits': 'STRING_LIST',
  'classes': 'STRING_LIST',
  'absent_classes': 'STRING_LIST',
  'entries': 'STRING_LIST',
  'absent_entries': 'STRING_LIST',
  'split_classes': 'STRING_DICT',
  'split_entries': 'STRING_DICT',
  'version_name': 'STRING',
  'version_code': 'INT',
  'badging': 'STRING_LIST',
  'strings': 'STRING_DICT',
  'string_files': 'LABEL_STRING_DICT',
  'signed': 'BOOLEAN',
  'certificate_sha256': 'STRING',
  'page_size': 'BOOLEAN',
};

String? _renderAndroidModelPage({
  required Map<String, FuncDoc> allFuncs,
  required List<_IndexEntry> indexEntries,
  required List<({String label, String page, String summary})> fileSummaries,
}) {
  final FuncDoc? appFn =
      allFuncs['//flutter/private/android_model:targets.bzl#android_model_app'];
  if (appFn == null) return null;

  const displayLabel = '@android_model//:defs.bzl';
  const page = 'android_model.md';
  const fileSummary =
      'Generated repository macros for building and testing pinned Gradle Android apps.';
  fileSummaries.add((
    label: displayLabel,
    page: page,
    summary: fileSummary,
  ));

  final buf = StringBuffer();
  buf.writeln('# `$displayLabel`');
  buf.writeln();
  buf.writeln('[API reference](README.md)');
  buf.writeln();
  buf.writeln(
    'Generated by the [`android_model`](extensions.md#android_model) module '
    'extension from the pinned Gradle model (`flutter_android_pin`). The hub '
    'pre-binds `model`, `info`, and `hub` to the generated repository targets.',
  );
  buf.writeln();

  final resolved = <(_AndroidModelMacroSpec, FuncDoc)>[];
  for (final _AndroidModelMacroSpec spec in _androidModelMacros) {
    final FuncDoc? fn = allFuncs['${spec.sourceFile}#${spec.sourceFunc}'];
    if (fn != null) {
      resolved.add((spec, fn));
    }
  }

  buf.writeln('## Contents');
  buf.writeln();
  for (final (spec, _) in resolved) {
    buf.writeln('- [`${spec.publicName}`](#${_githubAnchor(spec.publicName)})');
  }
  buf.writeln();

  for (final (spec, fn) in resolved) {
    final List<ParamDoc> visibleParams = [
      for (final ParamDoc p in fn.params)
        if (!spec.boundParams.contains(p.name)) p,
    ];
    final String status = apiStatus(fn.doc);
    indexEntries.add(
      _IndexEntry(
        name: spec.publicName,
        kind: 'macro',
        status: status,
        fileLabel: displayLabel,
        page: page,
        anchor: _githubAnchor(spec.publicName),
        summary: _firstSentence(fn.doc),
      ),
    );
    buf.writeln('## `${spec.publicName}`');
    buf.writeln();
    buf.writeln(_kindBadgeLine('Macro', status));
    buf.writeln();
    buf.writeln('```starlark');
    buf.writeln('load("$displayLabel", "${spec.publicName}")');
    buf.writeln();
    buf.writeln('${spec.publicName}(${_formatParamsSignature(visibleParams)})');
    buf.writeln('```');
    buf.writeln();
    if (fn.doc.trim().isNotEmpty) {
      buf.writeln(fn.doc.trim());
      buf.writeln();
    }
    if (spec.boundParams.isNotEmpty) {
      final String boundList = (spec.boundParams.toList()..sort())
          .map((p) => '`$p`')
          .join(', ');
      buf.writeln(
        'Backed by `${spec.sourceFunc}` (`${spec.sourceFile}`), with $boundList bound by the generated hub.',
      );
      buf.writeln();
    }
    buf.writeln('### Attributes');
    buf.writeln();
    buf.writeln('| Attribute | Type | Mandatory | Default | Description |');
    buf.writeln('| --- | --- | --- | --- | --- |');
    for (final p in visibleParams) {
      final String name = p.roleName == 'kwargs' ? '**${p.name}' : p.name;
      final String typeCell = p.roleName == 'kwargs'
          ? 'KWARGS'
          : _androidModelParamTypes[p.name] ?? _inferParamType(p);
      final mandatoryCell = p.mandatory ? 'Yes' : 'No';
      final defaultCell = p.mandatory || p.defaultValue.isEmpty
          ? '—'
          : '`${_oneLine(p.defaultValue)}`';
      buf.writeln(
        '| `$name` | `$typeCell` | $mandatoryCell | $defaultCell | ${_tableCell(p.doc)} |',
      );
    }
    buf.writeln();
    if (spec.kwargsNote.isNotEmpty) {
      buf.writeln(spec.kwargsNote);
      buf.writeln();
    }
    if (fn.returnDoc.trim().isNotEmpty) {
      buf.writeln('### Returns');
      buf.writeln();
      buf.writeln(fn.returnDoc.trim());
      buf.writeln();
    }
  }

  return buf.toString();
}

String _inferParamType(ParamDoc p) {
  final String d = _oneLine(p.defaultValue);
  if (d.startsWith('"')) return 'STRING';
  if (d == 'True' || d == 'False') return 'BOOLEAN';
  if (d.startsWith('[')) return 'LIST';
  if (d.startsWith('{')) return 'DICT';
  if (int.tryParse(d) != null) return 'INT';
  return 'VALUE';
}

void _writeReexport(
  StringBuffer buf, {
  required String name,
  required String kindLabel,
  required String repo,
  required String canonicalFile,
}) {
  final String canonicalPage = pageNameForLabel(canonicalFile);
  final String anchor = _githubAnchor(name);
  buf.writeln('## `$name`');
  buf.writeln();
  buf.writeln(
    '*$kindLabel* — Re-exported from [`@$repo$canonicalFile`]($canonicalPage#$anchor).',
  );
  buf.writeln();
}

void _writeCallableSection(
  StringBuffer buf,
  CallableDoc callable,
  String displayLabel,
  String status,
) {
  buf.writeln('## `${callable.name}`');
  buf.writeln();
  final String kindLabel = _callableKindDisplay(callable);
  buf.writeln(_kindBadgeLine(kindLabel, status));
  buf.writeln();
  buf.writeln('```starlark');
  if (callable.kind == 'module_extension') {
    buf.writeln(
      '${callable.name} = use_extension("$displayLabel", "${callable.name}")',
    );
  } else {
    buf.writeln('load("$displayLabel", "${callable.name}")');
  }
  buf.writeln('```');
  buf.writeln();
  if (callable.doc.trim().isNotEmpty) {
    buf.writeln(callable.doc.trim());
    buf.writeln();
  }
  if (callable.attrs.isNotEmpty) {
    _writeAttributeTable(buf, 'Attributes', callable.attrs);
  }
  for (final CallableDoc tag in callable.children) {
    buf.writeln('### `${callable.name}.${tag.name}`');
    buf.writeln();
    if (tag.doc.trim().isNotEmpty) {
      buf.writeln(tag.doc.trim());
      buf.writeln();
    }
    if (tag.attrs.isNotEmpty) {
      _writeAttributeTable(buf, 'Attributes', tag.attrs);
    }
  }
}

void _writeProviderSection(
  StringBuffer buf,
  ProviderDoc provider,
  String displayLabel,
  String status,
) {
  buf.writeln('## `${provider.name}`');
  buf.writeln();
  buf.writeln(_kindBadgeLine('Provider', status));
  buf.writeln();
  buf.writeln('```starlark');
  buf.writeln('load("$displayLabel", "${provider.name}")');
  buf.writeln('```');
  buf.writeln();
  if (provider.doc.trim().isNotEmpty) {
    buf.writeln(provider.doc.trim());
    buf.writeln();
  }
  if (provider.fields.isNotEmpty) {
    buf.writeln('### Fields');
    buf.writeln();
    buf.writeln('| Field | Description |');
    buf.writeln('| --- | --- |');
    for (final FieldDoc field in provider.fields) {
      buf.writeln('| `${field.name}` | ${_tableCell(field.doc)} |');
    }
    buf.writeln();
  }
}

void _writeFunctionSection(
  StringBuffer buf,
  FuncDoc fn, {
  required String displayLabel,
  required String kindLabel,
  required String status,
  required List<ForwardedRuleSpec> forwardedSpecs,
  required Map<String, CallableDoc> allCallables,
}) {
  buf.writeln('## `${fn.name}`');
  buf.writeln();
  buf.writeln(_kindBadgeLine(kindLabel, status));
  buf.writeln();
  buf.writeln('```starlark');
  buf.writeln('load("$displayLabel", "${fn.name}")');
  buf.writeln();
  buf.writeln('${fn.name}(${_formatParamsSignature(fn.params)})');
  buf.writeln('```');
  buf.writeln();
  if (fn.doc.trim().isNotEmpty) {
    buf.writeln(fn.doc.trim());
    buf.writeln();
  }
  if (fn.params.isNotEmpty) {
    buf.writeln('### Parameters');
    buf.writeln();
    buf.writeln('| Parameter | Required | Default | Description |');
    buf.writeln('| --- | --- | --- | --- |');
    for (final ParamDoc p in fn.params) {
      final String name = switch (p.roleName) {
        'varargs' => '*${p.name}',
        'kwargs' => '**${p.name}',
        _ => p.name,
      };
      final requiredCell = p.mandatory ? 'Yes' : 'No';
      final defaultCell = p.mandatory || p.defaultValue.isEmpty
          ? '—'
          : '`${_oneLine(p.defaultValue)}`';
      buf.writeln(
        '| `$name` | $requiredCell | $defaultCell | ${_tableCell(p.doc)} |',
      );
    }
    buf.writeln();
  }
  if (fn.returnDoc.trim().isNotEmpty) {
    buf.writeln('### Returns');
    buf.writeln();
    buf.writeln(fn.returnDoc.trim());
    buf.writeln();
  }
  if (forwardedSpecs.isNotEmpty) {
    final Set<String> paramNames = {for (final p in fn.params) p.name};
    final List<AttrDoc> merged = _mergeForwardedAttrs(
      forwardedSpecs,
      allCallables,
      excludeNames: paramNames,
    );
    final List<ForwardedRuleSpec> ruleSpecs = [
      for (final s in forwardedSpecs)
        if (s.fileLabel.isNotEmpty) s,
    ];
    final List<ForwardedRuleSpec> externalSpecs = [
      for (final s in forwardedSpecs)
        if (s.fileLabel.isEmpty) s,
    ];
    buf.writeln('### Attributes forwarded via `**kwargs`');
    buf.writeln();
    if (ruleSpecs.isNotEmpty) {
      final String targets = ruleSpecs
          .map((s) => '`${s.symbolName}`')
          .join(', ');
      buf.writeln('Forwards keyword arguments to $targets.');
      buf.writeln();
    }
    for (final ext in externalSpecs) {
      buf.writeln(
        ext.note.isNotEmpty
            ? ext.note
            : 'Forwards keyword arguments to `${ext.symbolName}`.',
      );
      buf.writeln();
    }
    if (merged.isNotEmpty) {
      _writeAttributeTable(buf, '', merged);
    }
  }
}

List<AttrDoc> _mergeForwardedAttrs(
  List<ForwardedRuleSpec> specs,
  Map<String, CallableDoc> allCallables, {
  required Set<String> excludeNames,
}) {
  final byName = <String, AttrDoc>{};
  for (final spec in specs) {
    final CallableDoc? target =
        allCallables['${spec.fileLabel}#${spec.symbolName}'];
    if (target == null) continue;
    for (final AttrDoc attr in target.attrs) {
      if (attr.name.startsWith('_')) continue;
      if (attr.nativelyDefined && attr.name != 'name') continue;
      if (excludeNames.contains(attr.name)) continue;
      byName.putIfAbsent(attr.name, () => attr);
    }
  }
  final List<AttrDoc> result = byName.values.toList()
    ..sort((a, b) {
      if (a.name == 'name' && b.name != 'name') return -1;
      if (b.name == 'name' && a.name != 'name') return 1;
      if (a.mandatory != b.mandatory) return a.mandatory ? -1 : 1;
      return a.name.compareTo(b.name);
    });
  return result;
}

void _writeAttributeTable(
  StringBuffer buf,
  String heading,
  List<AttrDoc> attrs,
) {
  final List<AttrDoc> visible =
      [
        for (final a in attrs)
          if (!a.name.startsWith('_') &&
              (!a.nativelyDefined || a.name == 'name'))
            a,
      ]..sort((a, b) {
        if (a.name == 'name' && b.name != 'name') return -1;
        if (b.name == 'name' && a.name != 'name') return 1;
        if (a.mandatory != b.mandatory) return a.mandatory ? -1 : 1;
        return a.name.compareTo(b.name);
      });
  if (visible.isEmpty) return;
  if (heading.isNotEmpty) {
    buf.writeln('### $heading');
    buf.writeln();
  }
  buf.writeln('| Attribute | Type | Mandatory | Default | Description |');
  buf.writeln('| --- | --- | --- | --- | --- |');
  for (final a in visible) {
    final String typeName = a.type < _attrTypes.length
        ? _attrTypes[a.type]
        : 'UNKNOWN';
    final mandatoryCell = a.mandatory ? 'Yes' : 'No';
    final defaultCell = a.mandatory || a.defaultValue.isEmpty
        ? '—'
        : '`${_oneLine(a.defaultValue)}`';
    buf.writeln(
      '| `${a.name}` | `$typeName` | $mandatoryCell | $defaultCell | ${_tableCell(a.doc)} |',
    );
  }
  buf.writeln();
}

String _renderIndexPage({
  required String moduleTitle,
  required List<({String label, String page, String summary})> fileSummaries,
  required List<_IndexEntry> indexEntries,
  required List<RunnableTargetDoc> runnableTargets,
  required List<FlagDoc> flags,
}) {
  final buf = StringBuffer();
  buf.writeln('# `$moduleTitle` API reference');
  buf.writeln();
  buf.writeln(
    'Generated from `starlark_doc_extract` metadata. [Back to $moduleTitle README](../../README.md).',
  );
  buf.writeln();
  buf.writeln(
    'Regenerate with `bazel run //docs:render_api_docs` inside `$moduleTitle/`.',
  );
  buf.writeln();

  buf.writeln('## Files');
  buf.writeln();
  buf.writeln('| File | Summary |');
  buf.writeln('| --- | --- |');
  for (final f in fileSummaries) {
    buf.writeln('| [`${f.label}`](${f.page}) | ${_tableCell(f.summary)} |');
  }
  buf.writeln();

  if (runnableTargets.isNotEmpty) {
    buf.writeln('## Runnable targets');
    buf.writeln();
    buf.writeln('| Target | Purpose | Example |');
    buf.writeln('| --- | --- | --- |');
    for (final t in runnableTargets) {
      buf.writeln(
        '| `${t.label}` | ${_tableCell(t.summary)} | `${t.example}` |',
      );
    }
    buf.writeln();
  }

  if (flags.isNotEmpty) {
    buf.writeln('## Flags');
    buf.writeln();
    buf.writeln('| Flag | Kind | Default | Status |');
    buf.writeln('| --- | --- | --- | --- |');
    for (final f in flags) {
      final String status = f.status.isEmpty ? 'stable' : f.status;
      buf.writeln(
        '| `${f.label}` | `${f.kind}` | `${f.defaultValue}` | $status |',
      );
    }
    buf.writeln();
  }

  final sortedSymbols = [...indexEntries]
    ..sort((a, b) {
      final int byName = a.name.compareTo(b.name);
      return byName != 0 ? byName : a.fileLabel.compareTo(b.fileLabel);
    });
  buf.writeln('## Symbols');
  buf.writeln();
  buf.writeln('| Symbol | Kind | File | Summary |');
  buf.writeln('| --- | --- | --- | --- |');
  for (final s in sortedSymbols) {
    final String kindCell = s.status.isEmpty
        ? s.kind
        : '${s.kind} (${s.status})';
    buf.writeln(
      '| [`${s.name}`](${s.page}#${s.anchor}) | $kindCell | `${s.fileLabel}` | ${_tableCell(s.summary)} |',
    );
  }
  buf.writeln();
  return buf.toString();
}

String _callableKindDisplay(CallableDoc c) => switch (c.kind) {
  'test_rule' => 'Test rule',
  'executable_rule' => 'Executable rule',
  'rule' => 'Rule',
  'macro' => 'Macro',
  'aspect' => 'Aspect',
  'repository_rule' => 'Repository rule',
  'module_extension' => 'Module extension',
  _ => c.kind,
};

String _kindBadgeLine(String kindLabel, String status) {
  if (status.isEmpty) return '*$kindLabel*';
  final String label = switch (status) {
    'experimental' => 'Experimental',
    'beta' => 'Beta',
    'deprecated' => 'Deprecated',
    _ => status,
  };
  return '*$kindLabel* · **$label**';
}

String _formatParamsSignature(List<ParamDoc> params) {
  final parts = <String>[];
  for (final p in params) {
    if (p.roleName == 'varargs') {
      parts.add('*${p.name}');
    } else if (p.roleName == 'kwargs') {
      parts.add('**${p.name}');
    } else if (p.mandatory || p.defaultValue.isEmpty) {
      parts.add(p.name);
    } else {
      parts.add('${p.name} = ${_oneLine(p.defaultValue)}');
    }
  }
  return parts.join(', ');
}

String _oneLine(String value) => value.trim().replaceAll(RegExp(r'\s+'), ' ');

String _tableCell(String value) {
  final String collapsed = _oneLine(value);
  if (collapsed.isEmpty) return '—';
  return collapsed.replaceAll('|', r'\|');
}

String _githubAnchor(String name) =>
    name.toLowerCase().replaceAll(RegExp('[^a-z0-9_-]+'), '-');

String _firstSentence(String doc) {
  final String trimmed = doc.trim();
  if (trimmed.isEmpty) return '';
  final String firstPara = trimmed.split(RegExp(r'\r?\n\s*\r?\n')).first;
  String oneLine = _oneLine(firstPara);
  final RegExpMatch? prefix = RegExp(
    r'^(?:Experimental|Beta|Deprecated)\.\s+',
    caseSensitive: false,
  ).firstMatch(oneLine);
  if (prefix != null) {
    oneLine = oneLine.substring(prefix.end);
  }
  var inBackticks = false;
  for (var i = 0; i < oneLine.length; i++) {
    final int code = oneLine.codeUnitAt(i);
    if (code == 96) {
      inBackticks = !inBackticks;
      continue;
    }
    if (!inBackticks && code == 46) {
      final atEnd = i + 1 == oneLine.length;
      final bool beforeSpace = !atEnd && oneLine.codeUnitAt(i + 1) == 32;
      if (atEnd || beforeSpace) {
        final String prefix = oneLine.substring(0, i + 1);
        if (!prefix.endsWith('e.g.') && !prefix.endsWith('i.e.')) {
          return prefix;
        }
      }
    }
  }
  return oneLine;
}
