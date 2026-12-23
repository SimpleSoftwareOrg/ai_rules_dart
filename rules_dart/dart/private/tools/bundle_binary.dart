// Assembles a standalone `dart_binary_bundle` directory with `bin/`, optional
// `lib/`, and optional `share/` subdirectories. Driven by `copy_tree` when
// the params file opens with `--binary-bundle`:
//
//   --out <dir>
//   --bin <src> <name>
//   --runtime <src> <name>       optional (`dartaotruntime` for `aot-snapshot`)
//   --runtime-file <src> <name>  repeatable (DLLs beside `dartaotruntime.exe`, to `bin/`)
//   --native-dir <dir>           optional (reads `<dir>/lib/*`)
//   --codesign                   optional (ad-hoc sign on macOS hosts)
//   --data <src> <rel_path>      repeatable (copies to `share/<rel_path>`)

import 'dart:io';

import 'test_runner_workspace.dart' show copyFollowingLinks;

/// The first line of a params file that asks for a binary bundle.
const String requestTag = '--binary-bundle';

/// A failure to parse or assemble a binary bundle. The message is for the log.
class BundleError implements Exception {
  /// Creates a [BundleError] with [message].
  BundleError(this.message);

  /// The diagnostic text written to stderr.
  final String message;

  @override
  String toString() => message;
}

/// One staged file entry inside the bundle.
class BundleEntry {
  /// Creates a [BundleEntry] mapping [srcPath] to [relPath].
  const BundleEntry({required this.srcPath, required this.relPath});

  /// Source file path in Bazel's execution root.
  final String srcPath;

  /// Relative destination: under `share/` for data, under `bin/` for runtime files.
  final String relPath;
}

/// Parsed bundle assembly request.
class BundleRequest {
  /// Creates a [BundleRequest] describing every file to copy.
  const BundleRequest({
    required this.outDir,
    required this.binSrc,
    required this.binName,
    this.runtimeSrc,
    this.runtimeName,
    this.runtimeFiles = const <BundleEntry>[],
    this.nativeDir,
    this.codesign = false,
    this.dataEntries = const <BundleEntry>[],
  });

  /// Destination bundle directory path.
  final String outDir;

  /// Compiled binary or `.aot` snapshot path.
  final String binSrc;

  /// Destination basename under `bin/`.
  final String binName;

  /// Optional `dartaotruntime` path.
  final String? runtimeSrc;

  /// Destination basename under `bin/` for [runtimeSrc].
  final String? runtimeName;

  /// Files the runtime loads from its own directory, copied under `bin/`.
  final List<BundleEntry> runtimeFiles;

  /// Optional native-assets staging directory (containing `lib/`).
  final String? nativeDir;

  /// Whether macOS targets should apply an ad-hoc `codesign`.
  final bool codesign;

  /// Optional `data` files copied under `share/`.
  final List<BundleEntry> dataEntries;
}

String _nextArg(List<String> lines, int index, String flag) {
  if (index >= lines.length) {
    throw BundleError('missing value after $flag');
  }
  return lines[index];
}

/// Parses `--binary-bundle` params lines (after [requestTag]).
BundleRequest parseBundleRequest(List<String> lines) {
  String? outDir;
  String? binSrc;
  String? binName;
  String? runtimeSrc;
  String? runtimeName;
  final runtimeFiles = <BundleEntry>[];
  String? nativeDir;
  var codesign = false;
  final dataEntries = <BundleEntry>[];

  var i = 0;
  while (i < lines.length) {
    final String flag = lines[i++];
    switch (flag) {
      case '--out':
        outDir = _nextArg(lines, i++, flag);
      case '--bin':
        binSrc = _nextArg(lines, i++, flag);
        binName = _nextArg(lines, i++, flag);
      case '--runtime':
        runtimeSrc = _nextArg(lines, i++, flag);
        runtimeName = _nextArg(lines, i++, flag);
      case '--runtime-file':
        final String src = _nextArg(lines, i++, flag);
        final String name = _nextArg(lines, i++, flag);
        runtimeFiles.add(BundleEntry(srcPath: src, relPath: name));
      case '--native-dir':
        nativeDir = _nextArg(lines, i++, flag);
      case '--codesign':
        codesign = true;
      case '--data':
        final String src = _nextArg(lines, i++, flag);
        final String rel = _nextArg(lines, i++, flag);
        dataEntries.add(BundleEntry(srcPath: src, relPath: rel));
      default:
        throw BundleError('unknown bundle flag: $flag');
    }
  }

  if (outDir == null || outDir.isEmpty) {
    throw BundleError('--out is required');
  }
  if (binSrc == null || binName == null || binSrc.isEmpty || binName.isEmpty) {
    throw BundleError('--bin <src> <name> is required');
  }

  return BundleRequest(
    outDir: outDir,
    binSrc: binSrc,
    binName: binName,
    runtimeSrc: runtimeSrc,
    runtimeName: runtimeName,
    runtimeFiles: runtimeFiles,
    nativeDir: nativeDir,
    codesign: codesign,
    dataEntries: dataEntries,
  );
}

String _joinPath(String a, String b) {
  final String sep = Platform.pathSeparator;
  final String cleanA = a.endsWith(sep) || a.endsWith('/')
      ? a.substring(0, a.length - 1)
      : a;
  final String cleanB = b.startsWith(sep) || b.startsWith('/')
      ? b.substring(1)
      : b;
  return '$cleanA$sep$cleanB';
}

String _relativeToDir(String rootPath, String childPath) {
  final String normRoot = rootPath.replaceAll(r'\', '/');
  final String normChild = childPath.replaceAll(r'\', '/');
  final prefix = normRoot.endsWith('/') ? normRoot : '$normRoot/';
  if (!normChild.startsWith(prefix)) {
    throw BundleError('expected $normChild under $prefix');
  }
  return normChild.substring(prefix.length);
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void _copyFile(String srcPath, String dstPath, {bool executable = false}) {
  final dst = File(dstPath);
  dst.parent.createSync(recursive: true);
  if (dst.existsSync()) {
    dst.deleteSync();
  }
  copyFollowingLinks(srcPath, dstPath);
  if (!Platform.isWindows) {
    final mode = executable ? '0755' : '0644';
    final ProcessResult res = Process.runSync(
      'chmod',
      <String>[mode, dstPath],
      environment: <String, String>{
        'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
      },
      includeParentEnvironment: false,
    );
    if (res.exitCode != 0) {
      throw BundleError('chmod $mode $dstPath failed: ${res.stderr}');
    }
  }
}

void _adHocCodesign(String filePath) {
  final ProcessResult res = Process.runSync(
    '/usr/bin/codesign',
    <String>['--force', '--sign', '-', filePath],
    environment: const <String, String>{},
    includeParentEnvironment: false,
  );
  if (res.exitCode != 0) {
    throw BundleError('codesign of $filePath failed: ${res.stderr}');
  }
}

/// Writes the bundle directory described by [lines].
void writeBinaryBundle(List<String> lines, {bool? isMacOsOverride}) {
  final BundleRequest request = parseBundleRequest(lines);
  final outRoot = Directory(request.outDir)..createSync(recursive: true);
  final toSign = <String>[];

  final String binPath = _joinPath(
    _joinPath(outRoot.path, 'bin'),
    request.binName,
  );
  _copyFile(request.binSrc, binPath, executable: true);
  toSign.add(binPath);

  final String? runtimeSrc = request.runtimeSrc;
  final String? runtimeName = request.runtimeName;
  if (runtimeSrc != null && runtimeName != null) {
    final String runtimePath = _joinPath(
      _joinPath(outRoot.path, 'bin'),
      runtimeName,
    );
    _copyFile(runtimeSrc, runtimePath, executable: true);
    toSign.add(runtimePath);
  }
  for (final BundleEntry entry in request.runtimeFiles) {
    _copyFile(
      entry.srcPath,
      _joinPath(_joinPath(outRoot.path, 'bin'), entry.relPath),
    );
  }

  final String? nativeDir = request.nativeDir;
  if (nativeDir != null) {
    final srcLibDir = Directory(_joinPath(nativeDir, 'lib'));
    if (srcLibDir.existsSync()) {
      final List<File> nativeFiles =
          srcLibDir.listSync(recursive: true).whereType<File>().toList()
            ..sort((File a, File b) => a.path.compareTo(b.path));
      final seenLibs = <String, String>{};
      for (final srcFile in nativeFiles) {
        final String rel = _relativeToDir(srcLibDir.path, srcFile.path);
        final String? prev = seenLibs[rel];
        if (prev != null) {
          throw BundleError(
            'Two native libraries share bundle path lib/$rel: $prev and '
            '${srcFile.path}',
          );
        }
        seenLibs[rel] = srcFile.path;
        final String dstLibPath = _joinPath(
          _joinPath(outRoot.path, 'lib'),
          rel.replaceAll('/', Platform.pathSeparator),
        );
        _copyFile(srcFile.path, dstLibPath, executable: true);
        if (rel.endsWith('.dylib')) {
          toSign.add(dstLibPath);
        }
      }
    }
  }

  final seenData = <String, String>{};
  for (final BundleEntry entry in request.dataEntries) {
    final String normRel = entry.relPath.replaceAll(r'\', '/');
    if (normRel.isEmpty ||
        normRel.startsWith('/') ||
        normRel.split('/').contains('..')) {
      throw BundleError('invalid bundle data path: ${entry.relPath}');
    }
    final String? prev = seenData[normRel];
    if (prev != null) {
      final List<int> a = File(prev).readAsBytesSync();
      final List<int> b = File(entry.srcPath).readAsBytesSync();
      if (_bytesEqual(a, b)) {
        continue;
      }
      throw BundleError(
        'Two data files share bundle path share/$normRel: $prev and '
        '${entry.srcPath}',
      );
    }
    seenData[normRel] = entry.srcPath;
    final String dstDataPath = _joinPath(
      _joinPath(outRoot.path, 'share'),
      normRel.replaceAll('/', Platform.pathSeparator),
    );
    _copyFile(entry.srcPath, dstDataPath);
  }

  final bool isMacOs = isMacOsOverride ?? Platform.isMacOS;
  if (request.codesign && isMacOs) {
    toSign.forEach(_adHocCodesign);
  }
}
