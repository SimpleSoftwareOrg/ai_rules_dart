/// Launch configurations that debug through this tool (W10-2).
///
/// VS Code: the Dart extension runs a `customTool` in place of `flutter`, with the stock
/// arguments (`run --machine --start-paused ... --target <program> -d <device>`) after the
/// ones the configuration gives. IntelliJ has no such setting: its Flutter plugin always runs
/// `<Flutter SDK>/bin/flutter`. So the tool writes an SDK shim whose `bin/flutter` is this tool and
/// whose other entries link to the real SDK; the project's Flutter SDK path is set to the shim.
/// Every command other than `run` and `attach` passes through to the real SDK.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_dev/src/stock_tool.dart';
import 'package:rules_dart_ide/rules_dart_ide.dart' show writeIfChanged;

/// Where `ide` puts its copy of this tool and the SDK shim, below the project.
const String toolDir = '.dart_tool/flutter_dev';

/// Description of one target for which `ide` writes launch configurations.
class IdeLaunchTarget {
  /// Creates launch metadata for [target].
  const IdeLaunchTarget({
    required this.target,
    required this.program,
    required this.flags,
    this.flavor,
  });

  /// Bazel target label.
  final String target;

  /// Project-relative Dart entry file.
  final String program;

  /// `--bazel*` flags for this target (including `--bazel-target=$target`).
  final List<String> flags;

  /// Effective Flutter flavor, or null when unflavored.
  final String? flavor;
}

/// Copies this tool to `.dart_tool/flutter_dev/flutter_dev`, a stable path for launch
/// configurations (a `bazel run` path is not), and returns that path.
String installTool(String projectDir, String self) {
  final dest = File('$projectDir/$toolDir/flutter_dev');
  dest.parent.createSync(recursive: true);
  if (File(self).absolute.path != dest.absolute.path) {
    final List<int> bytes = File(self).readAsBytesSync();
    if (!dest.existsSync() || !_bytesEqual(dest.readAsBytesSync(), bytes)) {
      if (dest.existsSync()) dest.deleteSync();
      // A copy keeps the mode, so the copy is executable too.
      File(self).copySync(dest.path);
    }
  }
  return dest.path;
}

/// The VS Code launch configurations for one target: debug run, profile run, and attach.
List<Map<String, Object?>> vscodeLaunchConfigsForTarget(IdeLaunchTarget spec) {
  final String? flavor = spec.flavor;
  final bool hasFlavor = flavor != null && flavor.isNotEmpty;
  Map<String, Object?> config({
    required String name,
    required String request,
    String? flutterMode,
    bool includeFlavor = false,
  }) => <String, Object?>{
    'name': name,
    'type': 'dart',
    'request': request,
    'flutterMode': ?flutterMode,
    'cwd': r'${workspaceFolder}',
    'program': spec.program,
    'customTool': '\${workspaceFolder}/$toolDir/flutter_dev',
    'customToolReplacesArgs': 0,
    'toolArgs': spec.flags,
    if (includeFlavor && hasFlavor) 'args': <String>['--flavor', flavor],
  };

  return <Map<String, Object?>>[
    config(
      name: 'flutter_dev run ${spec.target}',
      request: 'launch',
      includeFlavor: true,
    ),
    config(
      name: 'flutter_dev run ${spec.target} (profile)',
      request: 'launch',
      flutterMode: 'profile',
      includeFlavor: true,
    ),
    config(
      name: 'flutter_dev attach ${spec.target}',
      request: 'attach',
    ),
  ];
}

/// Builds the full `.vscode/launch.json` object for all [targets].
Map<String, Object?> vscodeLaunch(List<IdeLaunchTarget> targets) =>
    <String, Object?>{
      'version': '0.2.0',
      'configurations': <Object?>[
        for (final t in targets) ...vscodeLaunchConfigsForTarget(t),
      ],
    };

/// Recommended `.vscode/settings.json` keys keeping VS Code's Dart/Flutter tooling compatible
/// with Bazel.
Map<String, Object?> vscodeRecommendedSettings(String flutterRoot) =>
    <String, Object?>{
      'dart.runPubGetOnPubspecChanges': 'never',
      'dart.flutterSdkPath': flutterRoot,
      'files.watcherExclude': <String, Object?>{'**/bazel-*/**': true},
      'search.exclude': <String, Object?>{'**/bazel-*/**': true},
    };

/// Relative path under the project directory for [target]'s IntelliJ run configuration.
String intellijRunConfigPath(String target) {
  final String name = target.replaceAll(RegExp('[^A-Za-z0-9_.-]+'), '_');
  return '.run/flutter_dev$name.run.xml';
}

/// The IntelliJ run configuration (`.run/*.run.xml`) of the Flutter plugin for [target].
///
/// The target label (`--bazel-target=...`) goes into `additionalArgs` so the shared SDK shim does
/// not pin a single target.
String intellijRunConfiguration({
  required String target,
  required String program,
  String? flavor,
}) {
  String attr(String s) =>
      const HtmlEscape(HtmlEscapeMode.attribute).convert(s);
  final args = <String>[
    '--bazel-target=$target',
    if (flavor != null && flavor.isNotEmpty) ...<String>['--flavor', flavor],
  ];
  return '''
<component name="ProjectRunConfigurationManager">
  <configuration default="false" name="${attr('flutter_dev run $target')}" type="FlutterRunConfigurationType" factoryName="Flutter">
    <option name="additionalArgs" value="${attr(args.join(' '))}" />
    <option name="filePath" value="\$PROJECT_DIR\$/${attr(program)}" />
    <method v="2" />
  </configuration>
</component>
''';
}

/// Writes the SDK shim for IntelliJ at `.dart_tool/flutter_dev/sdk` and returns its path.
///
/// [sharedFlags] holds shared `--bazel*` options only (no `--bazel-target`), since each `.run/`
/// configuration supplies its own `--bazel-target`.
String writeSdkShim({
  required String projectDir,
  required String tool,
  required String flutterRoot,
  required List<String> sharedFlags,
}) {
  final shim = Directory('$projectDir/$toolDir/sdk');
  final bin = Directory('${shim.path}/bin')..createSync(recursive: true);
  final flutter = File('${bin.path}/flutter');
  final List<int> toolBytes = File(tool).readAsBytesSync();
  if (!flutter.existsSync() ||
      !_bytesEqual(flutter.readAsBytesSync(), toolBytes)) {
    if (flutter.existsSync()) flutter.deleteSync();
    File(tool).copySync(flutter.path);
  }
  writeIfChanged(
    '${bin.path}/$shimConfigName',
    const JsonEncoder.withIndent('  ').convert(
      <String, Object?>{'flutterRoot': flutterRoot, 'flags': sharedFlags},
    ),
  );
  void link(String rel) {
    final real = '$flutterRoot/$rel';
    if (FileSystemEntity.typeSync(real) == FileSystemEntityType.notFound) {
      return;
    }
    final l = Link('${shim.path}/$rel');
    if (l.existsSync() && l.targetSync() == real) return;
    if (l.existsSync()) l.deleteSync();
    l.createSync(real, recursive: true);
  }

  <String>[
    'bin/cache',
    'bin/internal',
    'bin/dart',
    'packages',
    'version',
    '.git',
  ].forEach(link);
  return shim.path;
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The flags an SDK shim adds when this tool runs as its `bin/flutter`.
List<String> shimFlags(String self) {
  final config = File('${File(self).parent.path}/$shimConfigName');
  if (!config.existsSync()) return const <String>[];
  final json = jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
  return ((json['flags'] as List<Object?>?) ?? const <Object?>[])
      .cast<String>();
}

/// Writes [content] to [path] when there is no file there yet; returns whether it did.
bool writeNew(String path, String content) {
  final f = File(path);
  if (f.existsSync()) return false;
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content);
  return true;
}
