/// Desktop launch directory whose `kernel_blob.bin` points at `seed.dill`.
///
/// A debug desktop bundle (`flutter_linux_bundle`, `flutter_windows_bundle`) loads its Dart kernel
/// from `data/flutter_assets/kernel_blob.bin` next to the executable. Bazel compiles that kernel
/// with `org-dartlang-app:///` URIs, which no file on disk matches, so breakpoints cannot bind until
/// a hot restart replaces it. Staging a launch directory that copies the executable (so
/// `/proc/self/exe` and `$ORIGIN/lib` resolve inside the launch directory instead of into
/// `bazel-bin/`) and links `lib/`, `data/`, and `data/flutter_assets/kernel_blob.bin` -> `seed.dill`
/// lets the app start directly from the seed's `file:` URIs without a post-launch hot restart.
/// On Windows `kernel_blob.bin` is a copy.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Where under the project `flutter_dev` builds the desktop launch directory: one directory per
/// session, named by its process id, so two sessions of one project do not delete each other's
/// launch tree.
const String desktopLaunchDir = '.dart_tool/flutter_dev/launch';

/// Stages a launch directory under [projectDir]'s [desktopLaunchDir]`/<session>` for a debug
/// desktop [binary] whose bundle contains `data/flutter_assets/kernel_blob.bin`, replacing
/// `kernel_blob.bin` with [seed]; returns the staged executable path, or null when [binary] is
/// not a desktop bundle with `data/flutter_assets/kernel_blob.bin` or [seed] does not exist.
///
/// [session] defaults to this process's id; stages of ended sessions are removed while running
/// ones are left alone.
String? stageDesktopLaunch(
  String binary,
  String projectDir, {
  required String seed,
  int? session,
}) {
  if (binary.endsWith('.apk') ||
      binary.endsWith('.ipa') ||
      binary.endsWith('.zip') ||
      binary.endsWith('.app')) {
    return null;
  }
  if (!FileSystemEntity.isFileSync(binary)) return null;
  final seedFile = File(seed);
  if (!seedFile.existsSync()) return null;

  final Directory bundleDir = File(binary).absolute.parent;
  final String kernelBlob = p.join(
    bundleDir.path,
    'data',
    'flutter_assets',
    'kernel_blob.bin',
  );
  if (!File(kernelBlob).existsSync()) return null;

  final int own = session ?? pid;
  _removeEndedStages(Directory(p.join(projectDir, desktopLaunchDir)), own);
  final stage = Directory(p.join(projectDir, desktopLaunchDir, '$own'));
  if (stage.existsSync()) _removeDir(stage);
  stage.createSync(recursive: true);

  final String exeName = p.basename(binary);
  final String stagedExe = p.join(stage.path, exeName);
  final String resolvedSeed = seedFile.absolute.path;

  for (final FileSystemEntity entity in bundleDir.listSync(
    followLinks: false,
  )) {
    final String name = p.basename(entity.path);
    if (name == exeName) {
      File(entity.path).copySync(stagedExe);
      _makeExecutable(stagedExe);
    } else if (name == 'data' &&
        FileSystemEntity.isDirectorySync(entity.path)) {
      _stageDataDir(
        sourceData: Directory(entity.path),
        destData: Directory(p.join(stage.path, 'data')),
        seed: resolvedSeed,
      );
    } else {
      _linkOrCopy(entity.path, p.join(stage.path, name));
    }
  }
  return File(stagedExe).existsSync() ? stagedExe : null;
}

void _stageDataDir({
  required Directory sourceData,
  required Directory destData,
  required String seed,
}) {
  destData.createSync(recursive: true);
  for (final FileSystemEntity entity in sourceData.listSync(
    followLinks: false,
  )) {
    final String name = p.basename(entity.path);
    if (name == 'flutter_assets' &&
        FileSystemEntity.isDirectorySync(entity.path)) {
      _stageAssetsDir(
        sourceAssets: Directory(entity.path),
        destAssets: Directory(p.join(destData.path, 'flutter_assets')),
        seed: seed,
      );
    } else {
      _linkOrCopy(entity.path, p.join(destData.path, name));
    }
  }
}

void _stageAssetsDir({
  required Directory sourceAssets,
  required Directory destAssets,
  required String seed,
}) {
  destAssets.createSync(recursive: true);
  for (final FileSystemEntity entity in sourceAssets.listSync(
    followLinks: false,
  )) {
    final String name = p.basename(entity.path);
    final String dest = p.join(destAssets.path, name);
    if (name == 'kernel_blob.bin' && Platform.isWindows) {
      // The engine asks for a file there, and on Windows a link is none for it (`fml::IsFile`).
      // It opens everything else in the bundle without asking, and Windows follows the links.
      File(seed).copySync(dest);
    } else if (name == 'kernel_blob.bin') {
      _linkOrCopy(seed, dest);
    } else {
      _linkOrCopy(entity.path, dest);
    }
  }
}

void _linkOrCopy(String target, String dest) {
  try {
    Link(dest).createSync(target);
  } on FileSystemException {
    if (!Platform.isWindows) rethrow;
    if (FileSystemEntity.isDirectorySync(target)) {
      _copyDirectory(Directory(target), Directory(dest));
    } else {
      File(target).copySync(dest);
    }
  }
}

void _copyDirectory(Directory source, Directory dest) {
  dest.createSync(recursive: true);
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String name = p.basename(entity.path);
    final String destPath = p.join(dest.path, name);
    if (FileSystemEntity.isDirectorySync(entity.path)) {
      _copyDirectory(Directory(entity.path), Directory(destPath));
    } else {
      File(entity.path).copySync(destPath);
    }
  }
}

void _makeExecutable(String path) {
  if (Platform.isWindows) return;
  final ProcessResult r = Process.runSync(
    'chmod',
    <String>['u+rwx,go+rx', path],
    environment: Platform.environment,
    includeParentEnvironment: false,
  );
  if (r.exitCode != 0) {
    throw FileSystemException('chmod u+rwx,go+rx failed: ${r.stderr}', path);
  }
}

void _removeDir(Directory dir) {
  try {
    dir.deleteSync(recursive: true);
  } on FileSystemException {
    _deleteReadOnlyTree(dir);
  }
}

/// Deletes [dir] without following symlinks into Bazel outputs, making any read-only regular files
/// or subdirectories inside [dir] writable first.
void _deleteReadOnlyTree(Directory dir) {
  if (!dir.existsSync()) return;
  if (!Platform.isWindows) {
    Process.runSync(
      'chmod',
      <String>['u+rwx', dir.path],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
  }
  for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      entity.path,
      followLinks: false,
    );
    switch (type) {
      case FileSystemEntityType.link:
        Link(entity.path).deleteSync();
      case FileSystemEntityType.directory:
        _deleteReadOnlyTree(Directory(entity.path));
      case FileSystemEntityType.file:
        if (!Platform.isWindows) {
          Process.runSync(
            'chmod',
            <String>['u+w', entity.path],
            environment: Platform.environment,
            includeParentEnvironment: false,
          );
        }
        File(entity.path).deleteSync();
      case FileSystemEntityType.notFound:
      case FileSystemEntityType.unixDomainSock:
      case FileSystemEntityType.pipe:
        break;
    }
  }
  dir.deleteSync();
}

void _removeEndedStages(Directory root, int own) {
  if (!root.existsSync()) return;
  for (final FileSystemEntity e in root.listSync(followLinks: false)) {
    final int? session = int.tryParse(p.basename(e.path));
    if (e is! Directory || session == null || session == own) continue;
    if (_isRunning(session)) continue;
    try {
      _removeDir(e);
    } on FileSystemException {
      // Removed by another session meanwhile, or not removable now: a later run tries again.
    }
  }
}

bool _isRunning(int session) {
  try {
    if (Platform.isWindows) {
      final ProcessResult tasks = Process.runSync(
        'tasklist',
        <String>['/FI', 'PID eq $session', '/NH'],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      return tasks.exitCode != 0 || '${tasks.stdout}'.contains(' $session ');
    }
    return Process.runSync(
          'kill',
          <String>['-0', '$session'],
          environment: Platform.environment,
          includeParentEnvironment: false,
        ).exitCode ==
        0;
  } on ProcessException {
    return true;
  }
}
