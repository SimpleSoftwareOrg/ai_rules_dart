/// Copies packaged Flutter build outputs and symbols into one distribution
/// directory with stable names, `manifest.json`, and `SHA256SUMS`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';

import 'chmod.dart' as chmodlib;
import 'sha256.dart' as sha256lib;
import 'user_path.dart';

/// Thrown when `flutter_dist` receives invalid arguments or paths.
class DistException implements Exception {
  /// Creates an error describing [message].
  DistException(this.message);

  /// Human-readable diagnostic printed to stderr.
  final String message;

  @override
  String toString() => message;
}

const _usage =
    'Usage:\n'
    '  bazel run -c opt //:dist -- --out dist '
    '[--add <key>=<path> ...]';

const _platformNames = <String>{
  'android',
  'ios',
  'linux',
  'macos',
  'symbols',
  'web',
  'windows',
};

/// Parsed CLI options for [runDist].
class DistCliOptions {
  /// Creates parsed CLI options.
  const DistCliOptions({
    required this.outDir,
    required this.adds,
    this.configPath,
    this.help = false,
  });

  /// Output distribution directory argument.
  final String outDir;

  /// Extra `key -> file/dir path` pairs supplied via `--add`.
  final Map<String, String> adds;

  /// Explicit config JSON file path (`--config`), or `null` to read env.
  final String? configPath;

  /// Whether `--help` / `-h` was requested.
  final bool help;
}

/// Parses command-line [args] for `flutter_dist`.
DistCliOptions parseDistArgs(List<String> args) {
  var outDir = 'dist';
  String? configPath;
  var help = false;
  final adds = <String, String>{};

  for (var i = 0; i < args.length; i++) {
    final String arg = args[i];
    if (arg == '-h' || arg == '--help') {
      help = true;
    } else if (arg == '--out') {
      if (i + 1 >= args.length) {
        throw DistException('--out requires a directory path');
      }
      outDir = args[++i];
    } else if (arg.startsWith('--out=')) {
      outDir = arg.substring('--out='.length);
    } else if (arg == '--config') {
      if (i + 1 >= args.length) {
        throw DistException('--config requires a file path');
      }
      configPath = args[++i];
    } else if (arg.startsWith('--config=')) {
      configPath = arg.substring('--config='.length);
    } else if (arg == '--add') {
      if (i + 1 >= args.length) {
        throw DistException('--add requires <key>=<path>');
      }
      _parseAddEntry(args[++i], adds);
    } else if (arg.startsWith('--add=')) {
      _parseAddEntry(arg.substring('--add='.length), adds);
    } else {
      throw DistException('unknown argument: $arg');
    }
  }

  return DistCliOptions(
    outDir: outDir,
    adds: adds,
    configPath: configPath,
    help: help,
  );
}

void _parseAddEntry(String entry, Map<String, String> adds) {
  final int eq = entry.indexOf('=');
  if (eq <= 0 || eq == entry.length - 1) {
    throw DistException(
      '--add must have the form <key>=<path>, got: "$entry"',
    );
  }
  final String key = entry.substring(0, eq);
  final String path = entry.substring(eq + 1);
  validateNameToken('add key', key);
  adds[key] = path;
}

/// Validates that [value] is safe to embed in a single filename component.
void validateNameToken(String field, String value) {
  if (value.isEmpty) {
    throw DistException('$field must not be empty');
  }
  if (value == '.' ||
      value == '..' ||
      value.contains('/') ||
      value.contains(r'\') ||
      value.contains('\x00')) {
    throw DistException('$field contains unsafe path characters: "$value"');
  }
}

/// Resolves and validates `--out` against [workspaceRoot] and [workingDir].
///
/// Relative `--out` paths that escape or equal [workspaceRoot] are refused, as
/// are filesystem roots, [workspaceRoot] itself, ancestors of [workspaceRoot],
/// and every `.git`.
String resolveOutDirectory(
  String rawOut, {
  required String workspaceRoot,
  required String workingDir,
}) {
  if (rawOut.trim().isEmpty) {
    throw DistException('--out path must not be empty');
  }
  final String normWs = normalizePath(workspaceRoot);
  final bool isAbs = _typed('--out', rawOut, isRooted);
  final String resolved = _typed(
    '--out',
    rawOut,
    (path) => resolveTypedPath(path, from: workingDir),
  );

  if (isTopFolder(resolved)) {
    throw DistException('refusing --out at filesystem root: "$resolved"');
  }
  if (isInFolder(normWs, resolved)) {
    throw DistException(
      'refusing --out at or above workspace root "$normWs": "$resolved"',
    );
  }
  if (!isAbs && !isInFolder(resolved, normWs)) {
    throw DistException(
      'refusing relative --out "$rawOut" that escapes workspace root '
      '"$normWs" (resolved: "$resolved")',
    );
  }
  final String realWs = followLinks(normWs);
  final String real = _typed('--out', resolved, followLinks);
  if (isTopOfDisk(real, workspace: realWs) || isInSameFolder(realWs, real)) {
    throw DistException(
      'refusing --out that is "$real": at or above workspace root "$realWs"',
    );
  }
  if ([resolved, real].any((out) => isInGitFolder(out, workspace: realWs))) {
    throw DistException('refusing --out in a .git directory: "$real"');
  }
  if (!isAbs && !isInSameFolder(real, realWs)) {
    throw DistException(
      'refusing relative --out resolving outside workspace root to "$real"',
    );
  }
  return resolved;
}

/// What [read] says about [path], with the name of its [option] in an error.
T _typed<T>(String option, String path, T Function(String path) read) {
  try {
    return read(path);
  } on FormatException catch (e) {
    throw DistException('$option: ${e.message}');
  }
}

/// Infers a platform name from an artifact key like `android-prod`.
String inferPlatformFromKey(String key) {
  final String first = key.split(RegExp('[-_]')).first.toLowerCase();
  if (_platformNames.contains(first)) return first;
  if (first == 'darwin') return 'macos';
  if (first == 'win' || first == 'win64') return 'windows';
  return key;
}

/// Sanitizes a version component, replacing `+` with `_` for filenames.
String sanitizeVersionPart(String value) {
  final String replaced = value.trim().replaceAll('+', '_');
  if (replaced.isEmpty) return '';
  validateNameToken('version', replaced);
  return replaced;
}

/// Returns the filename extension (keeping compound `.tar.*` extensions).
String fileExtension(String path, {required bool isDirectory}) {
  if (isDirectory) return '';
  final String base = path.split(RegExp(r'[/\\]')).last;
  for (final compound in const ['.tar.gz', '.tar.bz2', '.tar.xz', '.tar.zst']) {
    if (base.endsWith(compound)) return compound;
  }
  final int dot = base.lastIndexOf('.');
  if (dot <= 0) return '';
  return base.substring(dot);
}

/// Builds a stable distribution filename `<app>-<key>-<mode>[-<ver>][.<ext>]`.
String stableArtifactName({
  required String appName,
  required String key,
  required String mode,
  required String buildName,
  required String buildNumber,
  required String extension,
}) {
  validateNameToken('app_name', appName);
  validateNameToken('key', key);
  validateNameToken('mode', mode);
  final String cleanName = sanitizeVersionPart(buildName);
  final String cleanNum = sanitizeVersionPart(buildNumber);
  final String versionSuffix;
  if (cleanName.isNotEmpty && cleanNum.isNotEmpty) {
    versionSuffix = '-${cleanName}_$cleanNum';
  } else if (cleanName.isNotEmpty) {
    versionSuffix = '-$cleanName';
  } else if (cleanNum.isNotEmpty) {
    versionSuffix = '-$cleanNum';
  } else {
    versionSuffix = '';
  }
  return '$appName-$key-$mode$versionSuffix$extension';
}

class _ResolvedSource {
  const _ResolvedSource({
    required this.key,
    required this.platform,
    required this.mode,
    required this.buildName,
    required this.buildNumber,
    required this.sourcePath,
    required this.isDirectory,
    this.multiFiles,
  });

  final String key;
  final String platform;
  final String mode;
  final String buildName;
  final String buildNumber;
  final String sourcePath;
  final bool isDirectory;
  final List<String>? multiFiles;

  String get displayVersion {
    if (buildName.isNotEmpty && buildNumber.isNotEmpty) {
      return '$buildName+$buildNumber';
    }
    return buildName.isNotEmpty ? buildName : buildNumber;
  }
}

({String buildName, String buildNumber}) _readVersionJson(File file) {
  if (!file.existsSync()) {
    throw DistException('version file not found: ${file.path}');
  }
  final Object? decoded = jsonDecode(file.readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    throw DistException('expected JSON object in version file ${file.path}');
  }
  return (
    buildName:
        (decoded['build_name'] as String?) ??
        (decoded['short_version_string'] as String?) ??
        '',
    buildNumber:
        (decoded['build_number'] as String?) ??
        (decoded['build_version'] as String?) ??
        '',
  );
}

String _resolveRunfile(
  String raw,
  Runfiles? runfiles,
  String workingDir,
) {
  final String typed = resolveTypedPath(raw, from: workingDir);
  if (isRooted(raw) || raw.startsWith('.')) return typed;
  if (runfiles != null) {
    final String candidate = runfiles.rlocation(raw);
    if (FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound) {
      return candidate;
    }
  }
  return typed;
}

List<_ResolvedSource> _collectSources(
  Map<String, Object?> config,
  DistCliOptions options,
  Runfiles? runfiles,
  String workingDir,
) {
  final List<Object?> rawArtifacts =
      (config['artifacts'] as List<Object?>?) ?? const [];
  final byKey = <String, _ResolvedSource>{};

  for (final raw in rawArtifacts) {
    final entry = raw! as Map<String, Object?>;
    final key = entry['key']! as String;
    // `--add` with the same key puts another file in its place.
    final String refusal = entry['refusal'] as String? ?? '';
    if (refusal.isNotEmpty && !options.adds.containsKey(key)) {
      throw DistException(refusal);
    }
    final platform = entry['platform']! as String;
    final mode = entry['mode']! as String;
    String buildName = (entry['build_name'] as String?) ?? '';
    String buildNumber = (entry['build_number'] as String?) ?? '';
    final versionFileRaw = entry['version_file'] as String?;
    if (versionFileRaw != null && (buildName.isEmpty || buildNumber.isEmpty)) {
      final String versionPath = _resolveRunfile(
        versionFileRaw,
        runfiles,
        workingDir,
      );
      final ({String buildName, String buildNumber}) fromFile =
          _readVersionJson(File(versionPath));
      if (buildName.isEmpty) buildName = fromFile.buildName;
      if (buildNumber.isEmpty) buildNumber = fromFile.buildNumber;
    }
    final String bundlePath = _resolveRunfile(
      entry['bundle']! as String,
      runfiles,
      workingDir,
    );
    final FileSystemEntityType type = FileSystemEntity.typeSync(bundlePath);
    if (type == FileSystemEntityType.notFound) {
      throw DistException(
        'built output for "$key" not found at "$bundlePath"',
      );
    }
    final bool isDir =
        (entry['is_directory'] as bool?) ??
        (type == FileSystemEntityType.directory);
    byKey[key] = _ResolvedSource(
      key: key,
      platform: platform,
      mode: mode,
      buildName: buildName,
      buildNumber: buildNumber,
      sourcePath: bundlePath,
      isDirectory: isDir,
    );
  }

  final String commonMode =
      _commonValue(byKey.values.map((s) => s.mode)) ?? 'release';
  final String commonName =
      _commonValue(byKey.values.map((s) => s.buildName)) ?? '';
  final String commonNumber =
      _commonValue(byKey.values.map((s) => s.buildNumber)) ?? '';

  for (final MapEntry(key: addKey, value: addRawPath) in options.adds.entries) {
    final String resolvedPath = _typed(
      '--add $addKey',
      addRawPath,
      (path) => resolveTypedPath(path, from: workingDir),
    );
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(
      resolvedPath,
    );
    if (entityType == FileSystemEntityType.notFound) {
      throw DistException('--add path for "$addKey" not found: $resolvedPath');
    }
    final _ResolvedSource? existing = byKey[addKey];
    byKey[addKey] = _ResolvedSource(
      key: addKey,
      platform: existing?.platform ?? inferPlatformFromKey(addKey),
      mode: existing?.mode ?? commonMode,
      buildName: existing?.buildName ?? commonName,
      buildNumber: existing?.buildNumber ?? commonNumber,
      sourcePath: resolvedPath,
      isDirectory: entityType == FileSystemEntityType.directory,
    );
  }

  final List<Object?> rawSymbols =
      (config['symbols'] as List<Object?>?) ?? const [];
  if (rawSymbols.isNotEmpty) {
    if (byKey.containsKey('symbols')) {
      throw DistException(
        'output key "symbols" conflicts with the `symbols` attribute',
      );
    }
    final List<String> symbolPaths = rawSymbols
        .map((s) => _resolveRunfile(s! as String, runfiles, workingDir))
        .toList();
    for (final p in symbolPaths) {
      if (FileSystemEntity.typeSync(p) == FileSystemEntityType.notFound) {
        throw DistException('symbol output not found: $p');
      }
    }
    if (symbolPaths.length == 1) {
      final String p = symbolPaths.single;
      byKey['symbols'] = _ResolvedSource(
        key: 'symbols',
        platform: 'symbols',
        mode: commonMode,
        buildName: commonName,
        buildNumber: commonNumber,
        sourcePath: p,
        isDirectory:
            FileSystemEntity.typeSync(p) == FileSystemEntityType.directory,
      );
    } else {
      byKey['symbols'] = _ResolvedSource(
        key: 'symbols',
        platform: 'symbols',
        mode: commonMode,
        buildName: commonName,
        buildNumber: commonNumber,
        sourcePath: '',
        isDirectory: true,
        multiFiles: symbolPaths,
      );
    }
  }

  return byKey.values.toList()..sort((a, b) => a.key.compareTo(b.key));
}

String? _commonValue(Iterable<String> values) {
  final Set<String> list = values.where((v) => v.isNotEmpty).toSet();
  if (list.length == 1) return list.single;
  return null;
}

bool _isExecutable(String resolvedPath) {
  if (Platform.isWindows) return false;
  final int mode = FileStat.statSync(resolvedPath).mode;
  return (mode & 0x49) != 0;
}

void _copyFileWritable(File source, File destination) {
  final resolved = File(source.resolveSymbolicLinksSync());
  if (!resolved.existsSync()) {
    throw DistException('broken symlink or missing file: ${source.path}');
  }
  destination.parent.createSync(recursive: true);
  final tmp = File('${destination.path}.tmp.$pid');
  try {
    if (tmp.existsSync()) tmp.deleteSync();
    resolved.copySync(tmp.path);
    chmodlib.chmodFile(tmp.path, _isExecutable(resolved.path) ? 0x1ed : 0x1a4);
    _removeExistingNoFollow(destination.path);
    tmp.renameSync(destination.path);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync();
  }
}

void _copyDirectoryResolved(
  Directory source,
  Directory destination,
  Set<String> visitedCanonical,
) {
  final String resolvedRoot = source.resolveSymbolicLinksSync();
  if (!visitedCanonical.add(resolvedRoot)) {
    throw DistException('symlink cycle inside directory: ${source.path}');
  }
  destination.createSync(recursive: true);
  final List<FileSystemEntity> entries = Directory(
    resolvedRoot,
  ).listSync(followLinks: false)..sort((a, b) => a.path.compareTo(b.path));
  for (final entity in entries) {
    final String name = entity.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    final dstPath = '${destination.path}/$name';
    final FileSystemEntityType targetType = FileSystemEntity.typeSync(
      entity.path,
    );
    if (targetType == FileSystemEntityType.file) {
      final resolved = File(entity.resolveSymbolicLinksSync());
      resolved.copySync(dstPath);
      chmodlib.chmodFile(dstPath, _isExecutable(resolved.path) ? 0x1ed : 0x1a4);
    } else if (targetType == FileSystemEntityType.directory) {
      _copyDirectoryResolved(
        Directory(entity.path),
        Directory(dstPath),
        visitedCanonical,
      );
    } else {
      throw DistException(
        'broken symlink or unsupported entry inside bundle: ${entity.path}',
      );
    }
  }
  visitedCanonical.remove(resolvedRoot);
}

void _removeExistingNoFollow(String path) {
  final FileSystemEntityType existingType = FileSystemEntity.typeSync(
    path,
    followLinks: false,
  );
  switch (existingType) {
    case FileSystemEntityType.directory:
      Directory(path).deleteSync(recursive: true);
    case FileSystemEntityType.link:
      Link(path).deleteSync();
    case FileSystemEntityType.file:
      File(path).deleteSync();
    case FileSystemEntityType.unixDomainSock:
    case FileSystemEntityType.pipe:
    case FileSystemEntityType.notFound:
      break;
  }
}

void _swapDirectoryAtomic(
  Directory stagingDir,
  Directory destinationDir,
) {
  _removeExistingNoFollow(destinationDir.path);
  stagingDir.renameSync(destinationDir.path);
}

bool _isReservedMetadataName(String name) {
  if (Platform.isWindows) {
    final String lower = name.toLowerCase();
    return lower == 'manifest.json' || lower == 'sha256sums';
  }
  return name == 'manifest.json' || name == 'SHA256SUMS';
}

/// The names that the run before wrote for [appName], from its own manifest.
Set<String> _readPreviousManagedPaths(String outDirPath, String appName) {
  final manifestFile = File('$outDirPath/manifest.json');
  if (!manifestFile.existsSync()) return const {};
  try {
    final Object? decoded = jsonDecode(manifestFile.readAsStringSync());
    if (decoded is! Map<String, Object?> ||
        decoded['schema'] != 1 ||
        decoded['app_name'] != appName) {
      return const {};
    }
    final Object? artifacts = decoded['artifacts'];
    if (artifacts is! List<Object?>) return const {};
    final result = <String>{};
    for (final Object? item in artifacts) {
      if (item is Map<String, Object?>) {
        final Object? path = item['path'];
        if (path is String &&
            _isSafeRelativeChild(path) &&
            !_isReservedMetadataName(path)) {
          result.add(path);
        }
      }
    }
    return result;
  } on FormatException {
    return const {};
  }
}

bool _isSafeRelativeChild(String rel) {
  if (rel.isEmpty) return false;
  return !rel.contains(RegExp(r'[/\\]|[. ]$'));
}

({int size, String sha256, List<({String relPath, String sha256})> fileHashes})
_hashDirectory(Directory dir, String artifactName) {
  final files = <File>[];
  void collect(Directory d) {
    final List<FileSystemEntity> items = d.listSync(followLinks: false)
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final item in items) {
      if (item is File) {
        files.add(item);
      } else if (item is Directory) {
        collect(item);
      }
    }
  }

  collect(dir);
  final basePrefix = '${dir.path.replaceAll(r'\', '/')}/';
  final fileHashes = <({String relPath, String sha256})>[];
  var totalSize = 0;
  for (final file in files) {
    final String normFile = file.path.replaceAll(r'\', '/');
    final String relInside = normFile.substring(basePrefix.length);
    final String digest = sha256lib.sha256FileHex(file);
    totalSize += file.lengthSync();
    fileHashes.add((relPath: '$artifactName/$relInside', sha256: digest));
  }
  fileHashes.sort((a, b) => a.relPath.compareTo(b.relPath));
  final String aggregateInput = fileHashes
      .map((e) => '${e.relPath}:${e.sha256}\n')
      .join();
  final String aggregateHash = sha256lib.sha256Hex(utf8.encode(aggregateInput));
  return (size: totalSize, sha256: aggregateHash, fileHashes: fileHashes);
}

void _writeFileAtomic(File destination, String contents) {
  final tmp = File('${destination.path}.tmp.$pid');
  try {
    if (tmp.existsSync()) tmp.deleteSync();
    tmp.writeAsStringSync(contents);
    chmodlib.chmodFile(tmp.path, 0x1a4);
    _removeExistingNoFollow(destination.path);
    tmp.renameSync(destination.path);
  } finally {
    if (tmp.existsSync()) tmp.deleteSync();
  }
}

/// Runs `flutter_dist` cleanly and returns the written artifact entries.
List<Map<String, Object?>> runDist(
  DistCliOptions options, {
  String? workspaceRoot,
  String? workingDir,
  StringSink? outSink,
  Runfiles? runfiles,
}) {
  final StringSink log = outSink ?? stdout;
  final String wsRoot =
      workspaceRoot ??
      Platform.environment['BUILD_WORKSPACE_DIRECTORY'] ??
      Directory.current.path;
  final String cwd =
      workingDir ?? Platform.environment['BUILD_WORKING_DIRECTORY'] ?? wsRoot;

  final String outDirPath = resolveOutDirectory(
    options.outDir,
    workspaceRoot: wsRoot,
    workingDir: cwd,
  );

  final Map<String, Object?> config;
  if (options.configPath != null) {
    final configFile = File(options.configPath!);
    if (!configFile.existsSync()) {
      throw DistException('config file not found: ${configFile.path}');
    }
    config = jsonDecode(configFile.readAsStringSync())! as Map<String, Object?>;
  } else {
    final Runfiles rf = runfiles ?? Runfiles.create();
    final String? envConfig = Platform.environment['FLUTTER_DIST_CONFIG'];
    if (envConfig == null || envConfig.isEmpty) {
      throw DistException(
        'FLUTTER_DIST_CONFIG is not set; invoke via `bazel run` or pass '
        '--config',
      );
    }
    final String resolvedConfig = rf.rlocation(envConfig);
    config =
        jsonDecode(File(resolvedConfig).readAsStringSync())!
            as Map<String, Object?>;
  }

  final appName = config['app_name']! as String;
  final List<String> skipped =
      ((config['skipped'] as List<Object?>?) ?? const []).cast<String>();
  for (final msg in skipped) {
    log.writeln('flutter_dist: skipped $msg');
  }

  final Runfiles? rf = options.configPath == null
      ? (runfiles ?? Runfiles.create())
      : runfiles;
  final List<_ResolvedSource> sources = _collectSources(
    config,
    options,
    rf,
    cwd,
  );

  final plannedNames = <String, String>{};
  for (final src in sources) {
    final String ext = src.multiFiles != null
        ? ''
        : fileExtension(src.sourcePath, isDirectory: src.isDirectory);
    final String name = stableArtifactName(
      appName: appName,
      key: src.key,
      mode: src.mode,
      buildName: src.buildName,
      buildNumber: src.buildNumber,
      extension: ext,
    );
    if (plannedNames.containsKey(name)) {
      throw DistException(
        'output filename collision "$name" between "${plannedNames[name]}" '
        'and "${src.key}"',
      );
    }
    plannedNames[name] = src.key;
  }

  Directory(outDirPath).createSync(recursive: true);
  final Set<String> previousManaged = _readPreviousManagedPaths(
    outDirPath,
    appName,
  );

  final manifestArtifacts = <Map<String, Object?>>[];
  final checksumEntries = <({String relPath, String sha256})>[];
  final newPaths = <String>{};

  for (final src in sources) {
    final String ext = src.multiFiles != null
        ? ''
        : fileExtension(src.sourcePath, isDirectory: src.isDirectory);
    final String targetName = stableArtifactName(
      appName: appName,
      key: src.key,
      mode: src.mode,
      buildName: src.buildName,
      buildNumber: src.buildNumber,
      extension: ext,
    );
    newPaths.add(targetName);
    final dstPath = '$outDirPath/$targetName';

    if (src.isDirectory) {
      final stagingDir = Directory('$dstPath.tmp.$pid');
      try {
        if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
        if (src.multiFiles != null) {
          stagingDir.createSync(recursive: true);
          final seenNames = <String>{};
          for (final String filePath in src.multiFiles!) {
            final FileSystemEntityType entryType = FileSystemEntity.typeSync(
              filePath,
            );
            final String base = Uri.file(
              filePath,
            ).pathSegments.lastWhere((s) => s.isNotEmpty);
            if (!seenNames.add(base)) {
              throw DistException('duplicate symbol file name: $base');
            }
            if (entryType == FileSystemEntityType.directory) {
              _copyDirectoryResolved(
                Directory(filePath),
                Directory('${stagingDir.path}/$base'),
                <String>{},
              );
            } else {
              _copyFileWritable(
                File(filePath),
                File('${stagingDir.path}/$base'),
              );
            }
          }
        } else {
          _copyDirectoryResolved(
            Directory(src.sourcePath),
            stagingDir,
            <String>{},
          );
        }
        _swapDirectoryAtomic(stagingDir, Directory(dstPath));
      } finally {
        if (stagingDir.existsSync()) stagingDir.deleteSync(recursive: true);
      }
      final ({
        int size,
        String sha256,
        List<({String relPath, String sha256})> fileHashes,
      })
      hashed = _hashDirectory(Directory(dstPath), targetName);
      checksumEntries.addAll(hashed.fileHashes);
      manifestArtifacts.add(<String, Object?>{
        'key': src.key,
        'platform': src.platform,
        'mode': src.mode,
        'path': targetName,
        'is_directory': true,
        'size': hashed.size,
        'sha256': hashed.sha256,
        'version': src.displayVersion,
        'build_name': src.buildName,
        'build_number': src.buildNumber,
      });
    } else {
      final dstFile = File(dstPath);
      _copyFileWritable(File(src.sourcePath), dstFile);
      final String digest = sha256lib.sha256FileHex(dstFile);
      final int size = dstFile.lengthSync();
      checksumEntries.add((relPath: targetName, sha256: digest));
      manifestArtifacts.add(<String, Object?>{
        'key': src.key,
        'platform': src.platform,
        'mode': src.mode,
        'path': targetName,
        'size': size,
        'sha256': digest,
        'version': src.displayVersion,
        'build_name': src.buildName,
        'build_number': src.buildNumber,
      });
    }
    log.writeln('flutter_dist: ${src.key} -> $targetName');
  }

  manifestArtifacts.sort(
    (a, b) => (a['path']! as String).compareTo(b['path']! as String),
  );
  checksumEntries.sort((a, b) => a.relPath.compareTo(b.relPath));

  final manifestObj = <String, Object?>{
    'schema': 1,
    'app_name': appName,
    'artifacts': manifestArtifacts,
  };
  const encoder = JsonEncoder.withIndent('  ');
  _writeFileAtomic(
    File('$outDirPath/manifest.json'),
    '${encoder.convert(manifestObj)}\n',
  );

  final sumsBuf = StringBuffer();
  for (final item in checksumEntries) {
    sumsBuf.writeln('${item.sha256}  ${item.relPath}');
  }
  _writeFileAtomic(File('$outDirPath/SHA256SUMS'), sumsBuf.toString());

  for (final stale in previousManaged) {
    if (newPaths.contains(stale)) continue;
    _removeExistingNoFollow('$outDirPath/$stale');
  }
  log.writeln('flutter_dist: written to $outDirPath');

  return manifestArtifacts;
}

void main(List<String> args) {
  try {
    final DistCliOptions options = parseDistArgs(args);
    if (options.help) {
      stdout.writeln(_usage);
      return;
    }
    runDist(options);
  } on DistException catch (e) {
    stderr.writeln('flutter_dist: $e');
    exit(2);
  }
}
