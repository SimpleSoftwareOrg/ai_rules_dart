/// Rewrites a debug application kernel's `org-dartlang-app:///` source-table URIs to `file:///`
/// workspace/output-base URIs and embeds source text for Android seed APKs (`FlutterSeedKernel`).
///
/// Matches the URI mapping `flutter_dev` writes into `.dart_tool/package_config.json` so the
/// Android app launches directly from the seed APK without a post-launch hot restart.
library;

import 'dart:convert';
import 'dart:io';

import 'package:rules_flutter_kernel_seed/kernel_seed.dart';

const String _appScheme = 'org-dartlang-app:///';

/// One source file input passed to `seed_kernel` via `--source`.
class SeedSourceInput {
  /// Creates a source input record.
  const SeedSourceInput({
    required this.isSource,
    required this.shortPath,
    required this.execPath,
  });

  /// Whether Bazel considers this a checked-in source (`File.is_source`).
  final bool isSource;

  /// `File.short_path` (`../<repo>/...` for external repositories).
  final String shortPath;

  /// `File.path` relative to the action's execution root.
  final String execPath;
}

/// Parsed command-line arguments for [runSeedKernel].
class SeedKernelArgs {
  /// Creates parsed arguments.
  const SeedKernelArgs({
    required this.kernelPath,
    required this.packageConfigPath,
    required this.outputPath,
    required this.appPackage,
    required this.pathPackages,
    required this.sources,
  });

  /// Input debug kernel `.dill`.
  final String kernelPath;

  /// Input Bazel `package_config.json`.
  final String packageConfigPath;

  /// Output seed kernel `.dill`.
  final String outputPath;

  /// App's workspace-relative project directory (empty for workspace root).
  final String appPackage;

  /// Hub `path:` packages (`name -> workspace-relative directory`).
  final Map<String, String> pathPackages;

  /// Declared `.dart` source inputs of the application closure.
  final List<SeedSourceInput> sources;
}

/// Expands `@paramfile` arguments (one argument per non-empty line, as Bazel writes multiline
/// param files) and parses [SeedKernelArgs]. Throws [FormatException] on invalid arguments.
SeedKernelArgs parseSeedKernelArgs(List<String> rawArgv) {
  final argv = <String>[];
  for (final arg in rawArgv) {
    if (arg.startsWith('@')) {
      final String path = arg.substring(1);
      for (final String line in File(path).readAsLinesSync()) {
        if (line.isNotEmpty) argv.add(line);
      }
    } else {
      argv.add(arg);
    }
  }

  String? kernelPath;
  String? packageConfigPath;
  String? outputPath;
  var appPackage = '';
  final pathPackages = <String, String>{};
  final sources = <SeedSourceInput>[];

  for (var i = 0; i < argv.length; i++) {
    final String token = argv[i];
    final int eqIdx = token.startsWith('--') ? token.indexOf('=') : -1;
    final String flag = eqIdx > 0 ? token.substring(0, eqIdx) : token;
    String nextValue() {
      if (eqIdx > 0) return token.substring(eqIdx + 1);
      if (i + 1 >= argv.length) {
        throw FormatException('missing value for $flag');
      }
      return argv[++i];
    }

    switch (flag) {
      case '--kernel':
        kernelPath = nextValue();
      case '--package-config':
        packageConfigPath = nextValue();
      case '--output':
        outputPath = nextValue();
      case '--app-package':
        appPackage = _normalizeRelPath(nextValue());
      case '--path-package':
        final String spec = nextValue();
        final int eq = spec.indexOf('=');
        if (eq <= 0) {
          throw FormatException('invalid --path-package "$spec"');
        }
        pathPackages[spec.substring(0, eq)] = spec.substring(eq + 1);
      case '--source':
        final String spec = nextValue();
        final List<String> parts = spec.split('\t');
        if (parts.length != 3) {
          throw FormatException('invalid --source "$spec"');
        }
        sources.add(
          SeedSourceInput(
            isSource: parts[0] == '1',
            shortPath: parts[1],
            execPath: parts[2],
          ),
        );
      default:
        throw FormatException('unknown option $flag');
    }
  }

  if (kernelPath == null || kernelPath.isEmpty) {
    throw const FormatException('missing required --kernel');
  }
  if (packageConfigPath == null || packageConfigPath.isEmpty) {
    throw const FormatException('missing required --package-config');
  }
  if (outputPath == null || outputPath.isEmpty) {
    throw const FormatException('missing required --output');
  }

  return SeedKernelArgs(
    kernelPath: kernelPath,
    packageConfigPath: packageConfigPath,
    outputPath: outputPath,
    appPackage: appPackage,
    pathPackages: pathPackages,
    sources: sources,
  );
}

/// Discovers Bazel's real execution root (`<outputBase>/execroot/<workspace>`) from an output file
/// symlink in the sandbox, or [Directory.current] when not symlinked.
String detectExecRoot(String execRelativePath) {
  final String rel = _toPosix(execRelativePath);
  final String abs = _toPosix(File(rel).absolute.path);
  try {
    if (FileSystemEntity.typeSync(abs, followLinks: false) ==
        FileSystemEntityType.link) {
      final String target = _toPosix(Link(abs).targetSync());
      final suffix = '/$rel';
      if (_isAbsolutePath(target) && target.endsWith(suffix)) {
        return target.substring(0, target.length - suffix.length);
      }
    }
  } on FileSystemException {
    // Fall back to current working directory below.
  }
  return _toPosix(Directory.current.path);
}

/// Discovers the checkout workspace root by resolving one of the workspace source inputs.
///
/// Prefers the direct symlink inside [execRoot] so a symlinked workspace mount preserves the path
/// Bazel was invoked from, falling back to `resolveSymbolicLinksSync` on `execPath`. Returns null
/// when no workspace source input can be resolved.
String? detectWorkspaceRoot(
  List<SeedSourceInput> sources, {
  String? execRoot,
}) {
  for (final s in sources) {
    final String shortSlash = _toPosix(s.shortPath);
    if (!s.isSource || shortSlash.startsWith('../') || shortSlash.isEmpty) {
      continue;
    }
    if (execRoot != null && execRoot.isNotEmpty) {
      final String? fromExecRoot = _workspaceFromExecRoot(execRoot, shortSlash);
      if (fromExecRoot != null) return fromExecRoot;
    }
    try {
      final String resolved = _toPosix(
        File(s.execPath).resolveSymbolicLinksSync(),
      );
      final suffix = '/$shortSlash';
      if (resolved.endsWith(suffix) && resolved.length > suffix.length) {
        return resolved.substring(0, resolved.length - suffix.length);
      }
    } on FileSystemException {
      continue;
    }
  }
  return null;
}

String? _workspaceFromExecRoot(String execRoot, String shortSlash) {
  final filePath = '$execRoot/$shortSlash';
  try {
    if (FileSystemEntity.typeSync(filePath, followLinks: false) ==
        FileSystemEntityType.link) {
      final String target = _toPosix(Link(filePath).targetSync());
      final suffix = '/$shortSlash';
      if (_isAbsolutePath(target) &&
          target.endsWith(suffix) &&
          target.length > suffix.length) {
        return target.substring(0, target.length - suffix.length);
      }
    }
    final String top = shortSlash.split('/').first;
    final topPath = '$execRoot/$top';
    if (FileSystemEntity.typeSync(topPath, followLinks: false) ==
        FileSystemEntityType.link) {
      final String target = _toPosix(Link(topPath).targetSync());
      final suffix = '/$top';
      if (_isAbsolutePath(target) &&
          target.endsWith(suffix) &&
          target.length > suffix.length) {
        return target.substring(0, target.length - suffix.length);
      }
    }
  } on FileSystemException {
    return null;
  }
  return null;
}

/// Builds the stock-style `file:` `package_config.json` from [bazelConfig] using [workspace],
/// [outputBase], [appPackage], [pathPackages], and [sources].
Map<String, Object?> buildStockPackageConfig(
  Map<String, Object?> bazelConfig, {
  required String? workspace,
  required String? outputBase,
  required String appPackage,
  required Map<String, String> pathPackages,
  required List<SeedSourceInput> sources,
}) {
  final bazelPackages = <Map<String, Object?>>[
    for (final Object? entry in (bazelConfig['packages']! as List<Object?>))
      Map<String, Object?>.of(entry! as Map<String, Object?>),
  ];

  final externalPackages = <({String name, String root})>[
    for (final pkg in bazelPackages)
      if ((pkg['rootUri']! as String).startsWith('${_appScheme}external/'))
        (
          name: pkg['name']! as String,
          root: _stripTrailingSlash(pkg['rootUri']! as String),
        ),
  ]..sort((a, b) => b.root.length.compareTo(a.root.length));

  final extGenPackages = <String>{};
  for (final s in sources) {
    final String shortSlash = _toPosix(s.shortPath);
    if (s.isSource || !shortSlash.startsWith('../')) continue;
    final appUri = '$_appScheme${_appSchemeRoot(shortSlash)}';
    for (final pkg in externalPackages) {
      if (appUri.startsWith('${pkg.root}/')) {
        extGenPackages.add(pkg.name);
        break;
      }
    }
  }

  final packageRoots = <String, String>{};
  if (workspace != null) {
    final String projectDir = appPackage.isEmpty
        ? workspace
        : '$workspace/$appPackage';
    for (final name in extGenPackages) {
      if (_isValidPackageName(name)) {
        packageRoots[name] =
            '$projectDir/.dart_tool/flutter_dev/packages/$name';
      }
    }

    final bazelRootByName = <String, String>{
      for (final pkg in externalPackages) pkg.name: pkg.root,
    };
    for (final MapEntry<String, String> entry in pathPackages.entries) {
      final String name = entry.key;
      if (packageRoots.containsKey(name)) continue;
      final String? bazelRoot = bazelRootByName[name];
      if (bazelRoot == null) continue;
      final String rawRel = entry.value;
      if (_isAbsolutePath(rawRel)) continue;
      final String relPath = _normalizeRelPath(rawRel);
      if (relPath.isEmpty) continue;
      final candidateDir = '$workspace/$relPath';
      if (_isUnpatchedPathSpoke(
        bazelRoot: bazelRoot,
        candidateDir: candidateDir,
        sources: sources,
      )) {
        packageRoots[name] = candidateDir;
      }
    }
  }

  final stockPackages = <Map<String, Object?>>[];
  for (final pkg in bazelPackages) {
    final copy = Map<String, Object?>.of(pkg);
    final name = copy['name']! as String;
    final String? override = packageRoots[name];
    if (override != null) {
      copy['rootUri'] = Uri.directory(override).toString();
      stockPackages.add(copy);
      continue;
    }
    final root = copy['rootUri']! as String;
    if (!root.startsWith(_appScheme)) {
      stockPackages.add(copy);
      continue;
    }
    final String rel = root.substring(_appScheme.length);
    if (rel.startsWith('external/')) {
      if (outputBase != null) {
        copy['rootUri'] = Uri.directory('$outputBase/$rel').toString();
      }
    } else if (workspace != null) {
      copy['rootUri'] = Uri.directory(
        rel.isEmpty ? workspace : '$workspace/$rel',
      ).toString();
    }
    stockPackages.add(copy);
  }

  return <String, Object?>{
    ...bazelConfig,
    'packages': stockPackages,
  };
}

bool _isUnpatchedPathSpoke({
  required String bazelRoot,
  required String candidateDir,
  required List<SeedSourceInput> sources,
}) {
  if (!Directory(candidateDir).existsSync()) return false;
  final String realCandidate;
  try {
    realCandidate = _toPosix(
      Directory(candidateDir).resolveSymbolicLinksSync(),
    );
  } on FileSystemException {
    return false;
  }
  final prefix = '$bazelRoot/';
  var sawSource = false;
  for (final s in sources) {
    final appUri = '$_appScheme${_appSchemeRoot(_toPosix(s.shortPath))}';
    if (!appUri.startsWith(prefix)) continue;
    sawSource = true;
    if (!s.isSource) return false;
    try {
      final String resolved = _toPosix(
        File(s.execPath).resolveSymbolicLinksSync(),
      );
      if (!resolved.startsWith('$realCandidate/')) return false;
    } on FileSystemException {
      return false;
    }
  }
  return sawSource;
}

/// Generates the seed kernel for [parsed] and returns [SeedStats].
SeedStats runSeedKernel(SeedKernelArgs parsed) {
  final bazelConfig = jsonDecode(
    File(parsed.packageConfigPath).readAsStringSync(),
  ) as Map<String, Object?>;
  final String execRoot = detectExecRoot(parsed.packageConfigPath);
  final String outputBase = _toPosix(Directory(execRoot).parent.parent.path);
  final String? workspace = detectWorkspaceRoot(
    parsed.sources,
    execRoot: execRoot,
  );
  final Map<String, Object?> stockConfig = buildStockPackageConfig(
    bazelConfig,
    workspace: workspace,
    outputBase: outputBase,
    appPackage: parsed.appPackage,
    pathPackages: parsed.pathPackages,
    sources: parsed.sources,
  );
  final String? Function(String uri) mapUri = seedUriMap(
    bazelConfig,
    stockConfig,
  );
  final String? registrant = stockFileUri(stockConfig, registrantLookupLibrary);

  final sourceFilesByTargetUri = <String, String>{};
  for (final SeedSourceInput s in parsed.sources) {
    final oldUri = '$_appScheme${_appSchemeRoot(_toPosix(s.shortPath))}';
    final String? mapped = mapUri(oldUri);
    if (mapped != null && mapped.startsWith('file:') && mapped != registrant) {
      sourceFilesByTargetUri[mapped] = s.execPath;
    }
  }

  return writeKernelSeed(
    parsed.kernelPath,
    parsed.outputPath,
    mapUri: mapUri,
    dropSource: (String uri, _) => registrant != null && uri == registrant,
    sourceOf: (String uri) {
      final String? execPath = sourceFilesByTargetUri[uri];
      if (execPath == null) return null;
      try {
        return File(execPath).readAsBytesSync();
      } on FileSystemException {
        return null;
      }
    },
  );
}

String _appSchemeRoot(String shortPath) => shortPath.startsWith('../')
    ? 'external/${shortPath.substring(3)}'
    : shortPath;

String _stripTrailingSlash(String path) =>
    path.endsWith('/') ? path.substring(0, path.length - 1) : path;

String _toPosix(String path) => path.replaceAll(r'\', '/');

bool _isValidPackageName(String name) =>
    name.isNotEmpty &&
    name != '.' &&
    name != '..' &&
    !name.contains('/') &&
    !name.contains(r'\');

bool _isAbsolutePath(String raw) =>
    raw.isEmpty ||
    raw.startsWith('/') ||
    raw.startsWith(r'\') ||
    RegExp('^[A-Za-z]:').hasMatch(raw);

String _normalizeRelPath(String path) {
  final parts = <String>[
    for (final String part in _toPosix(path).split('/'))
      if (part.isNotEmpty && part != '.') part,
  ];
  if (parts.any((String part) => part == '..')) return '';
  return parts.join('/');
}

/// Entrypoint for `FlutterSeedKernel`.
void main(List<String> argv) {
  try {
    final SeedKernelArgs parsed = parseSeedKernelArgs(argv);
    runSeedKernel(parsed);
  } on FormatException catch (e) {
    stderr.writeln('seed_kernel: ${e.message}');
    exitCode = 64;
  } on KernelFormatException catch (e) {
    stderr.writeln('seed_kernel: $e');
    exitCode = 1;
  } on FileSystemException catch (e) {
    stderr.writeln('seed_kernel: $e');
    exitCode = 1;
  }
}
