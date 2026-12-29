// Runs one package's build or link hook through `package:hooks_runner`, the
// library `dart build` and `flutter build` drive, and writes the app's
// native-assets manifest from the results.
//
// Nothing of the hook protocol is written here: the runner compiles nothing
// (the hook's kernel comes from its own action), writes the hook input,
// validates the output and reads the user defines. This program decides only
// what a launcher decides in a stock build: the target, the C toolchain, the
// package layout, where results go, and (for `manifest`) where each library
// lands in the app.
//
//   hook_runner compile  --dartaotruntime <exe> --gen-kernel <snapshot>
//                        --platform <dill> --scheme <scheme> --bin-root <dir>
//                        --record ... --script <scheme:///path> --out <dill>
//   hook_runner build    --dart <dart> --package <name> --hook-kernel <dill>
//                        --record <name|root|languageVersion>... --target-os <os>
//                        --target-arch <arch> [--cc <clang> --ar <ar> --ld <ld>
//                        [--developer-prompt <bat>]] [--pass-env <name>...]
//                        [--macos-version <x.y> | --ios-version <x.y>]
//                        [--minimum-os-check fail|warn]
//                        [--user-defines <json> --pubspec <path>] --out <dir>
//   hook_runner link     ... --build-assets <dir>... [--recorded-uses <json>]
//                        [--declare <name>=<file>...] --out <dir>
//   hook_runner manifest --target <os_arch> --assets <dir>... --manifest <file>
//                        [--bundle <dir> --style <style>]
//
// The output of `build` and `link` is one directory: `assets.json` (the
// runner's own `BuildResult` / `LinkResult` JSON, file paths relative to the
// directory) and the files the hook produced.
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:code_assets/code_assets.dart';
import 'package:data_assets/data_assets.dart';
import 'package:file/local.dart';
import 'package:hooks/hooks.dart';
import 'package:hooks_runner/hooks_runner.dart';
import 'package:logging/logging.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;

import '../test_runner_workspace.dart' show copyFollowingLinks;
import 'hook_apple_app.dart';
import 'hook_apple_min_os.dart';
import 'hook_bundle.dart';
import 'hook_c_compiler.dart';
import 'hook_file_system.dart';
import 'hook_network.dart';
import 'hook_unused_inputs.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) {
    stderr.writeln('usage: hook_runner build|link|manifest ...');
    exitCode = 64;
    return;
  }
  final String command = arguments.first;
  final List<String> rest = await _expandParamsFile(arguments.sublist(1));
  switch (command) {
    case 'build':
    case 'link':
      exitCode = await _runHook(command, _hookParser().parse(rest));
    case 'compile':
      exitCode = await _compileHook(_compileParser().parse(rest));
    case 'manifest':
      exitCode = writeManifest(_manifestParser().parse(rest));
    default:
      stderr.writeln('hook_runner: unknown command "$command"');
      exitCode = 64;
  }
}

/// Bazel passes long argument lists as `@file`, one argument per line.
Future<List<String>> _expandParamsFile(List<String> args) async {
  if (args.length == 1 && args.single.startsWith('@')) {
    return File(args.single.substring(1)).readAsLinesSync();
  }
  return args;
}

ArgParser _hookParser() => ArgParser()
  ..addOption('dart', mandatory: true)
  ..addOption('package', mandatory: true)
  ..addOption('hook-kernel', mandatory: true)
  ..addMultiOption('record', splitCommas: false)
  ..addOption('target-os')
  ..addOption('target-arch')
  ..addOption('android-api')
  ..addOption('ios-sdk')
  ..addOption('ios-version')
  ..addOption('macos-version')
  ..addOption('cc')
  ..addOption('ar')
  ..addOption('ld')
  ..addOption('developer-prompt')
  ..addOption('path', defaultsTo: '/nonexistent')
  ..addMultiOption('env', splitCommas: false)
  ..addMultiOption('pass-env', splitCommas: false)
  ..addOption('minimum-os-check', allowed: ['fail', 'warn'], defaultsTo: 'warn')
  ..addOption('user-defines')
  ..addOption('pubspec')
  ..addFlag('linking')
  ..addFlag('network')
  ..addMultiOption('build-assets', splitCommas: false)
  ..addOption('recorded-uses')
  ..addMultiOption('declare', splitCommas: false)
  ..addOption('out', mandatory: true)
  ..addOption('unused-inputs-list')
  ..addMultiOption('input', splitCommas: false);

ArgParser _compileParser() => ArgParser()
  ..addOption('dartaotruntime', mandatory: true)
  ..addOption('gen-kernel', mandatory: true)
  ..addOption('platform', mandatory: true)
  ..addOption('scheme', mandatory: true)
  ..addOption('bin-root', mandatory: true)
  ..addMultiOption('record', splitCommas: false)
  ..addOption('script', mandatory: true)
  ..addOption('out', mandatory: true)
  ..addOption('unused-inputs-list')
  ..addMultiOption('input', splitCommas: false);

/// Compiles a hook to kernel as its own action: the kernel then depends only
/// on the hook's Dart closure and the SDK, not on the target or the toolchain,
/// and a cold hook run does not compile it again.
///
/// The compile is the one `dart compile kernel` (what the runner itself runs)
/// does, the product platform linked in, but through `gen_kernel` under the
/// stable [stablePackageConfigJson] scheme, rooted at the exec root and the
/// bin root. Every library is then named by its repository path, as in every
/// other compile of the rules, so the kernel holds no path of the sandbox,
/// output base or machine it was built on, and a shared cache can serve it.
Future<int> _compileHook(ArgResults args) async {
  final out = args['out'] as String;
  final unusedInputsList = args['unused-inputs-list'] as String?;
  final Directory work = _scratch(out);
  try {
    // Relative to the exec root (the working directory), as every path of
    // the command line is.
    final configPath = '$out.work/package_config.json';
    final String? depfilePath = unusedInputsList == null
        ? null
        : '$out.work/hook.d';
    File(configPath).writeAsStringSync(
      stablePackageConfigJson(
        args['record'] as List<String>,
        args['scheme'] as String,
      ),
    );
    final ProcessResult result = await Process.run(
      args['dartaotruntime'] as String,
      genKernelArguments(
        genKernel: args['gen-kernel'] as String,
        platform: args['platform'] as String,
        packages: configPath,
        scheme: args['scheme'] as String,
        binRoot: args['bin-root'] as String,
        out: out,
        script: args['script'] as String,
        depfile: depfilePath,
      ),
      environment: {'HOME': work.path},
      includeParentEnvironment: false,
    );
    if (result.exitCode != 0) {
      stderr
        ..write(result.stdout)
        ..write(result.stderr);
      return result.exitCode;
    }
    if (unusedInputsList != null) {
      final File? depFile = depfilePath == null ? null : File(depfilePath);
      final List<String> depfileReads = depFile != null && depFile.existsSync()
          ? parseDepfile(depFile.readAsStringSync())
          : const [];
      final List<String> unused = unusedCompileInputs(
        candidateInputs: args['input'] as List<String>,
        depfileReads: depfileReads,
        execRoot: Directory.current.absolute.path,
        resolvedExecRoot: _resolvedCurrentDirectory(),
        scheme: args['scheme'] as String,
        binRoot: args['bin-root'] as String,
        isDirectory: FileSystemEntity.isDirectorySync,
      );
      _writeUnusedInputsList(unusedInputsList, unused);
    }
    return 0;
  } finally {
    work.deleteSync(recursive: true);
  }
}

/// The `gen_kernel` command line of a hook compile: what `dart compile
/// kernel` runs (the product platform, `dart.vm.product`, the platform
/// linked in, sources embedded), with the stable scheme's two roots, the
/// exec root and then the bin root, as `gen_kernel_args` in `common.bzl`.
List<String> genKernelArguments({
  required String genKernel,
  required String platform,
  required String packages,
  required String scheme,
  required String binRoot,
  required String out,
  required String script,
  String? depfile,
}) => [
  genKernel,
  '--platform',
  platform,
  '--packages',
  packages,
  '--filesystem-scheme',
  scheme,
  '--filesystem-root',
  '.',
  '--filesystem-root',
  binRoot,
  if (depfile != null) ...['--depfile', depfile],
  '-Ddart.vm.product=true',
  '-o',
  out,
  script,
];

ArgParser _manifestParser() => ArgParser()
  ..addOption('target', mandatory: true)
  ..addMultiOption('assets', splitCommas: false)
  ..addOption('manifest', mandatory: true)
  ..addOption('bundle')
  // With --bundle: copy only the libraries build hooks built. A
  // `dart_code_asset`'s library is a File the app's rules embed themselves.
  ..addFlag('bundle-hook-libraries-only')
  // Include code assets routed to link hooks (`encodedAssetsForLinking`) when
  // writing a pre-link kernel manifest before link hooks run.
  ..addFlag('include-for-linking')
  // Verify every entry in the final JSON manifest matches the pre-link JSON
  // manifest embedded in the kernel (used on pre-3.50 Flutter lines).
  ..addOption('check-pre-link-manifest')
  ..addOption(
    'style',
    allowed: ['relative', 'basename', 'runfiles', 'framework'],
    defaultsTo: 'relative',
  )
  ..addOption('lib-dir', defaultsTo: '')
  ..addOption('format', allowed: ['dart', 'flutter'], defaultsTo: 'dart')
  ..addOption('relative-to')
  ..addOption('runfiles-prefix', defaultsTo: '');

/// A fresh scratch directory beside the action's declared output [out], as
/// the other tools of the repository derive theirs: its path is the same on
/// every run, and the caller deletes it.
Directory _scratch(String out) {
  final Directory dir = Directory('$out.work').absolute;
  if (dir.existsSync()) dir.deleteSync(recursive: true);
  return dir..createSync(recursive: true);
}

Future<int> _runHook(String hook, ArgResults args) async {
  final String cwd = Directory.current.absolute.path;
  String abs(String p) => absolute(p, cwd);
  final packageName = args['package'] as String;
  final Directory work = _scratch(args['out'] as String);
  final logs = <LogRecord>[];
  PrecompiledHookFileSystem? opened;
  try {
    // The runner keeps its state next to the package config and reads pub's
    // `package_graph.json` from there. The graph holds only this package, so
    // only its hook runs.
    final dartTool = Directory('${work.path}/.dart_tool')..createSync();
    final config = File('${dartTool.path}/package_config.json')
      ..writeAsStringSync(
        packageConfigJson(args['record'] as List<String>, cwd),
      );
    File('${dartTool.path}/package_graph.json').writeAsStringSync(
      jsonEncode({
        'roots': [packageName],
        'packages': [
          {'name': packageName, 'version': '0.0.0', 'dependencies': <String>[]},
        ],
      }),
    );

    final logger = Logger.detached('hook')
      ..level = Level.ALL
      ..onRecord.listen(logs.add);

    final pubspec = args['pubspec'] as String?;
    final userDefines = args['user-defines'] as String?;
    final Uri? pubspecUri = pubspec == null ? null : Uri.file(abs(pubspec));
    File? slice;
    if (pubspecUri != null && userDefines != null) {
      // The runner reads `hooks.user_defines` from the workspace pubspec and
      // resolves relative paths against its directory. Only this package's
      // slice is an input of the action (so an unrelated pubspec edit runs no
      // hook); it is served where the pubspec is. JSON is YAML.
      slice = File('${work.path}/user_defines.json')
        ..writeAsStringSync(
          jsonEncode({
            'hooks': {
              'user_defines': {
                packageName: jsonDecode(File(userDefines).readAsStringSync()),
              },
            },
          }),
        );
    }
    final hashes = File('${work.path}/$hookKernelHashesName')
      ..writeAsStringSync(
        jsonEncode({'file_system': <Object?>[], 'environment': <Object?>[]}),
      );
    final PrecompiledHookFileSystem fileSystem = opened =
        PrecompiledHookFileSystem(
          const LocalFileSystem(),
          kernel: abs(args['hook-kernel'] as String),
          kernelHashes: hashes.path,
          pubspec: pubspecUri?.toFilePath(),
          pubspecSlice: slice?.path,
        );

    final PackageConfig packageConfig = await loadPackageConfigUri(config.uri);
    final layout = PackageLayout.fromPackageConfig(
      fileSystem,
      packageConfig,
      config.uri,
      packageName,
      includeDevDependencies: false,
    );
    final tmp = Directory('${work.path}/tmp')..createSync();
    final environment = <String, String>{
      'PATH': args['path'] as String,
      'TMPDIR': tmp.path,
      // What a Dart process takes its temp directory from on Windows, and
      // what process invocations there need (as the runner's own default
      // environment has them).
      if (Platform.isWindows) ...{
        'TEMP': tmp.path,
        'TMP': tmp.path,
        if (Platform.environment['SYSTEMROOT'] case final String root)
          'SYSTEMROOT': root,
      },
      // For the generated compiler wrappers, which run Bazel's toolchain by
      // exec-root-relative path while the hook runs in its package root.
      'BAZEL_EXECROOT': cwd,
      for (final e in args['env'] as List<String>)
        e.substring(0, e.indexOf('=')): e.substring(e.indexOf('=') + 1),
      // What Bazel set for this action and the hook's tools need: on a Mac,
      // the developer directory and SDK of the Xcode Bazel is configured for;
      // for a hook that may use the network, the proxies the user set.
      ...passedEnvironment(
        args['pass-env'] as List<String>,
        Platform.environment,
        windows: Platform.isWindows,
      ),
    };
    final runner = NativeAssetsBuildRunner(
      logger: logger,
      dartExecutable: Uri.file(abs(args['dart'] as String)),
      fileSystem: fileSystem,
      packageLayout: layout,
      hookEnvironment: withHookProxies(
        environment,
        hookProxyEnvironment(
          windows: Platform.isWindows,
          networkAllowed: args['network'] as bool,
        ),
      ),
      userDefines: pubspecUri == null
          ? null
          : UserDefines(workspacePubspec: pubspecUri),
    );
    final List<ProtocolExtension> extensions = [
      if (args['target-os'] != null) _codeAssetExtension(args, abs),
      DataAssetsExtension(),
    ];

    final out = Directory(args['out'] as String)..createSync(recursive: true);
    final cc = args['cc'] as String?;
    final String? sandboxZigCache = hook == 'build' && cc != null
        ? defaultSandboxZigCacheDir
        : null;
    final bool hadSandboxZigCache =
        sandboxZigCache != null && Directory(sandboxZigCache).existsSync();
    final Object? failure;
    final Map<String, Object?> json;
    if (hook == 'build') {
      final Result<BuildResult, HooksRunnerFailure> result = await runner.build(
        extensions: extensions,
        linkingEnabled: args['linking'] as bool,
      );
      failure = result.isFailure ? result.failure : null;
      json = result.isFailure ? const {} : result.success.toJson();
    } else {
      final recordedUses = args['recorded-uses'] as String?;
      final Result<LinkResult, HooksRunnerFailure> result = await runner.link(
        extensions: extensions,
        recordUse: recordedUses == null
            ? null
            : RecordUseConfig(
                file: Uri.file(abs(recordedUses)),
                entryPoints: const [],
                compiler: 'dart2native',
              ),
        buildResult: _buildResultFor(
          packageName,
          (args['build-assets'] as List<String>).map(abs),
        ),
      );
      failure = result.isFailure ? result.failure : null;
      // The runner's one result type implements both interfaces; only the
      // build side has the JSON form.
      json = result.isFailure
          ? const {}
          : (result.success as BuildResult).toJson();
    }
    if (failure != null) {
      stderr.write(
        hookFailureMessage(
          packageName,
          hook,
          logs.map((r) => r.message).join('\n'),
          networkAllowed: args['network'] as bool,
        ),
      );
      return 1;
    }
    if (!fileSystem.kernelServed) {
      stderr.writeln(
        'hook_runner: package:hooks_runner did not ask for the precompiled '
        'kernel of $packageName\'s hook (it looks for "$hookKernelName" in '
        "its cache directory). The runner version in rules_dart's "
        'hook_runner/pubspec.yaml no longer matches this program.',
      );
      return 1;
    }
    // `--repo_env=HERMETIC_CC_TOOLCHAIN_CACHE_PREFIX=...` is baked into
    // `zig-wrapper` at repository fetch time rather than passed into action
    // environments, so `createdSandboxCache` being false suppresses the hint
    // there while `Platform.environment` guards against `--action_env`.
    final String? hint = zigCacheHint(
      cc: cc,
      environment: Platform.environment,
      createdSandboxCache:
          sandboxZigCache != null &&
          !hadSandboxZigCache &&
          Directory(sandboxZigCache).existsSync(),
    );
    if (hint != null) stderr.writeln(hint);
    final unusedInputsList = args['unused-inputs-list'] as String?;
    if (unusedInputsList != null && hook == 'build') {
      final List<Uri> declaredDependencies = _readBuildOutputDependencies(
        work,
        packageName,
      );
      final List<String> unused = unusedBuildHookInputs(
        ownDartInputs: args['input'] as List<String>,
        declaredDependencies: declaredDependencies,
        execRoot: cwd,
        resolvedExecRoot: _resolvedCurrentDirectory(),
        packageRoot: layout.packageRoot(packageName).toFilePath(),
        resolveSymlinks: _resolveSymlinksIfExists,
        isDirectory: FileSystemEntity.isDirectorySync,
      );
      _writeUnusedInputsList(unusedInputsList, unused);
    }
    _writeAssetDirectory(json, out, packageName);
    if (!_checkMinimumOs(args, out, packageName)) return 1;
    return _copyDeclaredDataAssets(
      json,
      packageName,
      args['declare'] as List<String>,
    );
  } finally {
    // The runner leaves each lock file it opened open; on Windows an open file
    // cannot be deleted, nor the directories that hold it.
    await opened?.closeLockFiles();
    work.deleteSync(recursive: true);
  }
}

/// Reports each library in a build hook's output [out] whose lowest OS
/// version is above the app's (`--macos-version`, `--ios-version`), as an
/// error or a warning (`--minimum-os-check`). The library itself is left as
/// the hook made it. False when the build must fail.
bool _checkMinimumOs(ArgResults args, Directory out, String packageName) {
  final String? os = switch (args['target-os']) {
    'macos' => 'macOS',
    'ios' => 'iOS',
    _ => null,
  };
  final appMinimum =
      (os == 'macOS' ? args['macos-version'] : args['ios-version']) as String?;
  if (os == null || appMinimum == null || !out.existsSync()) return true;
  final fail = args['minimum-os-check'] == 'fail';
  var ok = true;
  final List<File> files =
      out.listSync(recursive: true).whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in files) {
    final String? message = minimumOsMessage(
      packageName: packageName,
      library: file.uri.pathSegments.last,
      os: os,
      appMinimum: appMinimum,
      slices: machOSlices(file.readAsBytesSync()),
      fail: fail,
    );
    if (message == null) continue;
    stderr.writeln(message);
    if (fail) ok = false;
  }
  return ok;
}

void _writeUnusedInputsList(String path, List<String> lines) {
  File(path).writeAsStringSync(lines.map((l) => '$l\n').join());
}

String? _resolvedCurrentDirectory() {
  try {
    return Directory.current.resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
}

String? _resolveSymlinksIfExists(String path) {
  try {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.notFound) {
      return null;
    }
    return File(path).resolveSymbolicLinksSync();
  } on FileSystemException {
    return null;
  }
}

List<Uri> _readBuildOutputDependencies(Directory work, String packageName) {
  final pkgDir = Directory('${work.path}/.dart_tool/hooks_runner/$packageName');
  if (!pkgDir.existsSync()) return const [];
  for (final FileSystemEntity entry in pkgDir.listSync(recursive: true)) {
    if (entry is File && p.basename(entry.path) == 'output.json') {
      final Object? decoded = jsonDecode(entry.readAsStringSync());
      if (decoded is Map<String, Object?>) {
        final output = BuildOutputMaybeFailure(decoded);
        if (output is BuildOutput) {
          return output.dependencies;
        }
      }
    }
  }
  return const [];
}

CodeAssetExtension _codeAssetExtension(
  ArgResults args,
  String Function(String) abs,
) {
  final os = OS.fromString(args['target-os'] as String);
  final androidApi = args['android-api'] as String?;
  final iosSdk = args['ios-sdk'] as String?;
  final macosVersion = args['macos-version'] as String?;
  return CodeAssetExtension(
    targetArchitecture: Architecture.fromString(args['target-arch'] as String),
    targetOS: os,
    linkModePreference: LinkModePreference.dynamic,
    android: androidApi == null
        ? null
        : AndroidCodeConfig(targetNdkApi: int.parse(androidApi)),
    iOS: iosSdk == null
        ? null
        : IOSCodeConfig(
            targetSdk: IOSSdk.fromString(iosSdk),
            targetVersion: majorVersion(args['ios-version'] as String),
          ),
    macOS: macosVersion == null
        ? null
        : MacOSCodeConfig(targetVersion: majorVersion(macosVersion)),
    cCompiler: cCompilerConfig(
      targetOS: os,
      cc: args['cc'] as String?,
      ld: args['ld'] as String?,
      ar: args['ar'] as String?,
      developerPrompt: args['developer-prompt'] as String?,
      absolute: abs,
    ),
  );
}

/// The `package_config.json` of the hook's closure, from Bazel's package
/// records (`name|root|languageVersion`, the root relative to [execRoot]).
/// The first record of a name wins, as in every other package config the
/// rules write.
String packageConfigJson(List<String> records, String execRoot) =>
    _packageConfig(
      records,
      (path) =>
          Uri.directory(path.isEmpty ? execRoot : '$execRoot/$path').toString(),
    );

/// The `package_config.json` of a hook compile: [packageConfigJson] with each
/// root named under [scheme] by its exec-root-relative path, which the
/// compile's `--filesystem-root`s resolve (`org-dartlang-root:///pkg/a/`).
/// Nothing in it, and so nothing in the kernel, names the exec root.
String stablePackageConfigJson(List<String> records, String scheme) =>
    _packageConfig(
      records,
      (path) => Uri(
        scheme: scheme,
        host: '',
        path: path.isEmpty ? '/' : '/$path/',
      ).toString(),
    );

String _packageConfig(List<String> records, String Function(String) rootUri) {
  final seen = <String>{};
  final packages = <Map<String, Object?>>[];
  for (final record in records) {
    final List<String> parts = record.split('|');
    if (!seen.add(parts[0])) continue;
    // A package from another repository has the short path `../repo/x` and
    // lives at `external/repo/x` under the exec root.
    final String path = parts[1].startsWith('../')
        ? 'external/${parts[1].substring(3)}'
        : parts[1];
    packages.add({
      'name': parts[0],
      'rootUri': rootUri(path),
      'packageUri': 'lib/',
      if (parts.length > 2 && parts[2].isNotEmpty) 'languageVersion': parts[2],
    });
  }
  return const JsonEncoder.withIndent('  ')
      .convert({'configVersion': 2, 'packages': packages});
}

/// The build result a link hook sees: every build hook's assets routed to
/// [package] for linking, read from their asset directories.
BuildResult _buildResultFor(String package, Iterable<String> directories) {
  final forLinking = <EncodedAsset>[];
  for (final dir in directories) {
    final Map<String, Object?> json = readAssetDirectory(dir);
    final Object? routed = (json['encodedAssetsForLinking'] as Map?)?[package];
    for (final Object? asset in (routed as List?) ?? const <Object?>[]) {
      forLinking.add(EncodedAsset.fromJson(asset! as Map<String, Object?>));
    }
  }
  return BuildResult.fromJson({
    'encodedAssetsForLinking': {
      package: [for (final a in forLinking) a.toJson()],
    },
  });
}

/// Reads the assets of a hook's output directory (its `assets.json`), or of
/// a `*.assets.json` file a `dart_code_asset` writes, with each file path made
/// absolute against the JSON file's directory.
Map<String, Object?> readAssetDirectory(String path) {
  final index = File(path.endsWith('.json') ? path : '$path/assets.json');
  final Uri base = index.absolute.parent.uri;
  final json = jsonDecode(index.readAsStringSync()) as Map<String, Object?>;
  return _mapFiles(json, (file) => base.resolve(file).toFilePath());
}

/// Copies the files [json] names into [out] and writes `assets.json` with
/// paths relative to [out]. Files are numbered so two assets with one file
/// name cannot collide; the original name is kept.
///
/// A hook may name a file of its package, and Bazel links those at the root of
/// the workspace into the exec root.
void _writeAssetDirectory(
  Map<String, Object?> json,
  Directory out,
  String packageName,
) {
  var n = 0;
  final copied = <String, String>{};
  final Map<String, Object?> relative = _mapFiles(json, (file) {
    final String? existing = copied[file];
    if (existing != null) return existing;
    final source = File(file);
    final rel = '${n++}/${source.uri.pathSegments.last}';
    final target = File('${out.path}/$rel')..parent.createSync(recursive: true);
    copyFollowingLinks(source.path, target.path);
    return copied[file] = rel;
  });
  // The runner's dependency list names absolute sandbox paths: Bazel tracks
  // the inputs itself, and the paths would make the output differ per build.
  relative.remove('dependencies');
  File('${out.path}/assets.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(relative));
}

/// Copies each data asset [json] holds to the file its name is declared at
/// (`--declare <name>=<file>`): Bazel names every output before the action
/// runs. An asset emitted but not declared, or declared but not emitted,
/// fails the run and lists both sets.
int _copyDeclaredDataAssets(
  Map<String, Object?> json,
  String packageName,
  List<String> declarations,
) {
  if (declarations.isEmpty) return 0;
  final Map<String, String> declared = {
    for (final d in declarations)
      d.substring(0, d.indexOf('=')): d.substring(d.indexOf('=') + 1),
  };
  final emitted = <String, DataAsset>{
    for (final raw in (json['encodedAssets'] as List?) ?? const [])
      if (EncodedAsset.fromJson(raw as Map<String, Object?>).isDataAsset)
        DataAsset.fromEncoded(EncodedAsset.fromJson(raw))
            .name: DataAsset.fromEncoded(
          EncodedAsset.fromJson(raw),
        ),
  };
  final List<String> missing =
      declared.keys.where((n) => !emitted.containsKey(n)).toList()..sort();
  final List<String> extra =
      emitted.keys.where((n) => !declared.containsKey(n)).toList()..sort();
  if (missing.isNotEmpty || extra.isNotEmpty) {
    stderr.writeln(
      'The link hook of package:$packageName emitted the data assets '
      '${(emitted.keys.toList()..sort()).map((n) => 'package:$packageName/$n')}, '
      'but ${(declared.keys.toList()..sort()).map((n) => 'package:$packageName/$n')} '
      'are declared in `data_assets`.'
      '${missing.isEmpty ? '' : ' Not emitted: ${missing.join(', ')}.'}'
      '${extra.isEmpty ? '' : ' Not declared: ${extra.join(', ')}.'}',
    );
    return 1;
  }
  for (final MapEntry<String, String> entry in declared.entries) {
    copyFollowingLinks(
      File.fromUri(emitted[entry.key]!.file).path,
      entry.value,
    );
  }
  return 0;
}

/// Rewrites the `file` of every encoded asset in a `BuildResult` /
/// `LinkResult` JSON.
Map<String, Object?> _mapFiles(
  Map<String, Object?> json,
  String Function(String) map,
) {
  Object? asset(Object? a) {
    final m = Map<String, Object?>.from(a! as Map);
    final Object? encoding = m['encoding'];
    if (encoding is Map && encoding['file'] is String) {
      m['encoding'] = <String, Object?>{
        ...encoding.cast<String, Object?>(),
        'file': map(encoding['file'] as String),
      };
    }
    return m;
  }

  return {
    ...json,
    if (json['encodedAssets'] is List)
      'encodedAssets': [
        for (final a in json['encodedAssets']! as List) asset(a),
      ],
    if (json['encodedAssetsForLinking'] is Map)
      'encodedAssetsForLinking': {
        for (final e in (json['encodedAssetsForLinking']! as Map).entries)
          e.key: [for (final a in e.value as List) asset(a)],
      },
  };
}

/// Words that mean a hook tried the network. The action has none unless the
/// package was opted in ([hookProxyEnvironment] on Windows), so the attempt
/// fails in one of these ways.
const _networkSignals = [
  'Failed host lookup',
  'SocketException',
  'HandshakeException',
  'Network is unreachable',
  'ClientException',
  'HttpException',
];

/// The message of a failed hook: the runner's log, then what to do.
String hookFailureMessage(
  String package,
  String hook,
  String log, {
  required bool networkAllowed,
}) {
  final out = StringBuffer()
    ..writeln(log.trimRight())
    ..writeln();
  final bool triedNetwork = _networkSignals.any(log.contains);
  if (triedNetwork && !networkAllowed) {
    out
      ..writeln(
        'The $hook hook of package:$package tried to download at build time. '
        'Build hooks run offline in a sandbox, so this download is refused.',
      )
      ..writeln(
        'Either make the hook build without the network: many packages that '
        'download a prebuilt library offer a user define that compiles it '
        'from source or uses a system library instead (set it under '
        '`hooks: user_defines: $package:` in the pubspec.yaml next to your '
        "pubspec.lock; the hook's own message above says which).",
      )
      ..writeln(
        'Or let this one hook use the network: list "$package" in '
        '`hook_network` of your `pub.from_lock` (or `flutter.pub`) tag. That '
        'action then fetches whatever the hook asks for at build time, which '
        'Bazel neither pins nor caches by content.',
      );
  } else {
    out
      ..writeln(
        'The $hook hook of package:$package failed (log above). Hooks run in a '
        'sandbox: no network${networkAllowed ? ' (allowed for this package)' : ''}, '
        "no HOME, a PATH with no tools, only the package's own files, the C "
        'toolchain Bazel resolved and the files listed in `hook_data`.',
      )
      ..write(hookDownloadHint(package, networkAllowed: networkAllowed));
  }
  return out.toString();
}

/// Writes the native-assets manifest the compiler embeds, and copies each
/// bundled library to where the app loads it from. Fails, naming both
/// packages, for two different libraries with one name in the bundle
/// ([BundledNames]), and, naming the package, for an iOS app (no `--bundle`)
/// that a hook built a library for ([appleAppHookRefusal]).
int writeManifest(ArgResults args) {
  final target = Target.fromString(args['target'] as String);
  final style = args['style'] as String;
  final bundle = args['bundle'] as String?;
  final hookLibrariesOnly = args['bundle-hook-libraries-only'] as bool;
  final includeForLinking = args['include-for-linking'] as bool;
  final checkPreLinkPath = args['check-pre-link-manifest'] as String?;
  final format = args['format'] as String;
  final libDir = args['lib-dir'] as String;
  final relativeTo = args['relative-to'] as String?;
  if (includeForLinking && style == 'relative' && bundle == null) {
    stderr.writeln(
      'hook_runner: --include-for-linking with --style relative requires '
      '--bundle.',
    );
    return 1;
  }
  if (checkPreLinkPath != null && format != 'flutter') {
    stderr.writeln(
      'hook_runner: --check-pre-link-manifest requires --format flutter.',
    );
    return 1;
  }
  if (bundle != null) Directory(bundle).createSync(recursive: true);
  final assets = <KernelAsset>[];
  final owners = <String, String>{};
  final hookAssets = <CodeAsset>[];
  final bundled = BundledNames();
  final assetJsons = <Map<String, Object?>>[];
  for (final dir in args['assets'] as List<String>) {
    final Map<String, Object?> json = readAssetDirectory(dir);
    assetJsons.add(json);
    for (final Object? raw
        in (json['encodedAssets'] as List?) ?? const <Object?>[]) {
      final encoded = EncodedAsset.fromJson(raw! as Map<String, Object?>);
      if (!encoded.isCodeAsset) continue;
      final CodeAsset asset = encoded.asCodeAsset;
      // A hook's output is a directory; a `dart_code_asset`'s index a file.
      final bool fromHook = !dir.endsWith('.json');
      if (fromHook) hookAssets.add(asset);
      final String? unsupported = unsupportedLinkMode(asset);
      if (unsupported != null) {
        stderr.write(unsupported);
        return 1;
      }
      final String? previous = owners[asset.id];
      if (previous != null) {
        stderr.writeln(
          'Duplicate code asset id "${asset.id}", from $previous and $dir. '
          'The Dart VM resolves an id to exactly one library.',
        );
        return 1;
      }
      owners[asset.id] = dir;
      if (bundle != null && asset.linkMode is DynamicLoadingBundled) {
        final source = File.fromUri(asset.file!);
        final String name = source.uri.pathSegments.last;
        final String? clash = bundled.add(
          bundledName(name, style: style, libDir: libDir),
          source.absolute.path,
          asset.id,
        );
        if (clash != null) {
          stderr.write(clash);
          return 1;
        }
      }
      assets.add(
        KernelAsset(
          id: asset.id,
          target: target,
          path: _kernelPath(
            asset,
            style: style,
            bundle: bundle,
            copy: !hookLibrariesOnly || fromHook,
            libDir: libDir,
            relativeTo: relativeTo,
            runfilesPrefix: args['runfiles-prefix'] as String,
          ),
        ),
      );
    }
  }
  if (includeForLinking) {
    final forLinkingAssets = <String, KernelAsset>{};
    final forLinkingPathJson = <String, String>{};
    final ambiguousForLinking = <String>{};
    for (final json in assetJsons) {
      final Object? forLinkingRaw = json['encodedAssetsForLinking'];
      if (forLinkingRaw is! Map<Object?, Object?>) continue;
      for (final Object? routed in forLinkingRaw.values) {
        if (routed is! List<Object?>) continue;
        for (final Object? raw in routed) {
          if (raw is! Map<String, Object?>) continue;
          final encoded = EncodedAsset.fromJson(raw);
          if (!encoded.isCodeAsset) continue;
          final CodeAsset asset = encoded.asCodeAsset;
          if (owners.containsKey(asset.id) ||
              ambiguousForLinking.contains(asset.id)) {
            continue;
          }
          // A link hook may convert a static input into a dynamic library; the
          // post-link manifest validates the final link mode and path.
          if (unsupportedLinkMode(asset) != null) continue;
          final candidate = KernelAsset(
            id: asset.id,
            target: target,
            path: _kernelPath(
              asset,
              style: style,
              bundle: null,
              copy: false,
              libDir: libDir,
              relativeTo: relativeTo,
              runfilesPrefix: args['runfiles-prefix'] as String,
            ),
          );
          final String pathJson = jsonEncode(candidate.path.toJson());
          final String? existingPathJson = forLinkingPathJson[asset.id];
          if (existingPathJson != null) {
            if (existingPathJson != pathJson) {
              forLinkingAssets.remove(asset.id);
              forLinkingPathJson.remove(asset.id);
              ambiguousForLinking.add(asset.id);
            }
            continue;
          }
          forLinkingAssets[asset.id] = candidate;
          forLinkingPathJson[asset.id] = pathJson;
        }
      }
    }
    assets.addAll(forLinkingAssets.values);
  }
  final String? refusal = appleAppHookRefusal(
    targetOS: target.os,
    bundles: bundle != null || includeForLinking,
    hookAssets: hookAssets,
  );
  if (refusal != null) {
    stderr.write(refusal);
    return 1;
  }
  final String manifestContents = format == 'flutter'
      ? flutterNativeAssetsJson(assets)
      : '${KernelAssets(assets).toNativeAssetsFile()}\n';
  if (checkPreLinkPath != null) {
    final String? mismatch = preLinkManifestMismatch(
      File(checkPreLinkPath).readAsStringSync(),
      manifestContents,
    );
    if (mismatch != null) {
      stderr.write(mismatch);
      return 1;
    }
  }
  File(args['manifest'] as String).writeAsStringSync(manifestContents);
  return 0;
}

/// The manifest as the Flutter tool writes it (`native_assets.json`, bundled
/// as `NativeAssetsManifest.json`): compact JSON, the assets grouped by
/// target in their order. The engine reads the bundled copy as it is.
String flutterNativeAssetsJson(List<KernelAsset> assets) {
  final perTarget = <String, Map<String, List<String>>>{};
  for (final asset in assets) {
    (perTarget[asset.target.toString()] ??= {})[asset.id] = asset.path.toJson();
  }
  return jsonEncode({
    'format-version': const [1, 0, 0],
    'native-assets': perTarget,
  });
}

KernelAssetPath _kernelPath(
  CodeAsset asset, {
  required String style,
  required String? bundle,
  required bool copy,
  required String libDir,
  required String? relativeTo,
  required String runfilesPrefix,
}) {
  switch (asset.linkMode) {
    case DynamicLoadingSystem(:final Uri uri):
      return KernelAssetSystemPath(uri);
    case LookupInExecutable():
      return KernelAssetInExecutable();
    case LookupInProcess():
      return KernelAssetInProcess();
    case DynamicLoadingBundled():
      break;
    default:
      throw StateError(
        'Code asset "${asset.id}" has link mode ${asset.linkMode}, which an '
        'app cannot load. Only dynamic libraries are supported.',
      );
  }
  final source = File.fromUri(asset.file!);
  final String name = source.uri.pathSegments.last;
  final inBundle = libDir.isEmpty ? name : '$libDir/$name';
  if (bundle != null && copy) {
    final target = File('$bundle/$inBundle')
      ..parent.createSync(recursive: true);
    // The `prebuilt` file of a `dart_code_asset` is a link where a symlink
    // action made it.
    if (!target.existsSync()) copyFollowingLinks(source.path, target.path);
  }
  switch (style) {
    case 'basename':
      return KernelAssetAbsolutePath(Uri.file(name));
    case 'framework':
      final String framework = frameworkName(name);
      return KernelAssetAbsolutePath(
        Uri.file('$framework.framework/$framework'),
      );
    case 'runfiles':
      return KernelAssetAbsolutePath(Uri.file('$runfilesPrefix$inBundle'));
    default:
      final List<String> from = Directory(relativeTo!).absolute.uri.pathSegments
          .where((s) => s.isNotEmpty)
          .toList();
      final List<String> to = File('${bundle!}/$inBundle')
          .absolute
          .uri
          .pathSegments
          .where((s) => s.isNotEmpty)
          .toList();
      var common = 0;
      while (common < from.length &&
          common < to.length - 1 &&
          from[common] == to[common]) {
        common++;
      }
      final String rel = [
        for (var i = common; i < from.length; i++) '..',
        ...to.sublist(common),
      ].join('/');
      return KernelAssetRelativePath(Uri.file(rel));
  }
}
