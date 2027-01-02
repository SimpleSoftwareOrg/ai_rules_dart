/// The folder from which `flutter_dev run` starts a desktop app instead of Bazel's output.
///
/// A debug bundle (`flutter_linux_bundle`, `flutter_windows_bundle`) loads its Dart kernel from
/// `data/flutter_assets/kernel_blob.bin` next to the executable. Bazel compiles that kernel with
/// `org-dartlang-app:///` URIs, which no file on disk matches, so breakpoints cannot bind until a
/// hot restart replaces it. With `seed.dill` in its place the app starts from the seed's `file:`
/// URIs without that hot restart.
///
/// On Linux the folder has a copy of the executable (so `/proc/self/exe` and `$ORIGIN/lib` resolve
/// inside of it) and links to the rest. On Windows, in every mode, it is a copy of the whole bundle:
/// Windows does not delete a file that a running program holds, not through a link either, and the
/// next build has to delete what it writes anew.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Where under the project `flutter_dev` builds the desktop launch directory: one directory per
/// session, named by its process id, so two sessions of one project do not delete each other's
/// launch tree.
const String desktopLaunchDir = '.dart_tool/flutter_dev/launch';

/// Makes the launch folder [desktopLaunchDir]`/<session>` in [projectDir] for the desktop app
/// [binary], with [seed] as its `kernel_blob.bin`; returns the path of the executable there.
///
/// Null when there is nothing to do: [binary] is not the program of a desktop bundle, or, not on
/// Windows, there is no [seed] or no kernel to replace. [session] defaults to this process's id;
/// the folders of ended sessions are removed.
String? stageDesktopLaunch(
  String binary,
  String projectDir, {
  String? seed,
  int? session,
}) {
  if (!FileSystemEntity.isFileSync(binary)) return null;
  final bundle = Directory(p.normalize(File(binary).absolute.parent.path));
  final String assets = p.join(bundle.path, 'data', 'flutter_assets');
  final String kernel = p.join(assets, 'kernel_blob.bin');
  final bool staged = Platform.isWindows
      ? FileSystemEntity.isDirectorySync(assets)
      : seed != null && File(kernel).existsSync();
  if (!staged || (seed != null && !File(seed).existsSync())) return null;

  final int own = session ?? pid;
  _removeEndedStages(Directory(p.join(projectDir, desktopLaunchDir)), own);
  final stage = Directory(p.join(projectDir, desktopLaunchDir, '$own'));

  final String program = p.basename(binary);
  for (var tries = 1; ; tries++) {
    try {
      final String? before = Platform.isWindows ? _state(bundle) : null;
      if (stage.existsSync()) _removeStage(stage);
      // An asset folder can have the program's name, so the program is named by its path.
      _stage(
        bundle,
        stage,
        copied: Platform.isWindows ? null : p.join(bundle.path, program),
        replaced: {if (seed != null) kernel: File(seed).absolute.path},
      );
      // A build empties the folder of the app first.
      final bool whole = File(p.join(stage.path, program)).existsSync();
      if (before == null || whole && before == _state(bundle)) break;
      throw FileSystemException(
        'A build wrote the app each time it was copied. Start again when that build has ended',
        bundle.path,
      );
    } on FileSystemException catch (e) {
      if (!Platform.isWindows) rethrow;
      const advice =
          'If another program, or an app left from an earlier session, uses one of these '
          'files, close it and start again';
      if (tries == 10) {
        if (e.osError == null) rethrow;
        throw FileSystemException('${e.message}. $advice', e.path, e.osError);
      }
      // A virus scanner or an indexer can hold a new file for a moment.
      sleep(const Duration(milliseconds: 500));
    }
  }
  final String result = p.join(stage.path, program);
  _makeExecutable(result);
  return result;
}

/// The names, sizes and times of the files of [app], which a build that writes it anew changes.
String _state(Directory app) => [
  for (final File f in app.listSync(recursive: true).whereType())
    '${f.path} ${f.lengthSync()} ${f.lastModifiedSync()}',
].join('\n');

/// Deletes the launch folder of this session, which has ended, on Windows, where it is a copy of the
/// app. It stays when the app still runs (`d` in the terminal detaches it), for a later session.
Future<void> removeDesktopLaunch(String projectDir) async {
  final stage = Directory(p.join(projectDir, desktopLaunchDir, '$pid'));
  if (!Platform.isWindows) return;
  // The app may need a moment to end after the stock tool.
  for (var i = 0; i < 10 && stage.existsSync(); i++) {
    try {
      _removeStage(stage);
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }
}

/// Puts what is in [source] into the new folder [dest], and for a path in [replaced] what it names.
/// Every file is copied when [copied] is null, else only the one with this path, and the rest is
/// linked. Folders on the way to a path in [replaced] are made; others are linked as a whole unless
/// [copied] is null.
void _stage(
  Directory source,
  Directory dest, {
  required String? copied,
  required Map<String, String> replaced,
}) {
  dest.createSync(recursive: true);
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String to = p.join(dest.path, p.basename(entity.path));
    final String from = replaced[entity.path] ?? entity.path;
    final bool folder = FileSystemEntity.isDirectorySync(from);
    if (folder &&
        (copied == null ||
            replaced.keys.any((k) => p.isWithin(entity.path, k)))) {
      _stage(
        Directory(from),
        Directory(to),
        copied: copied,
        replaced: replaced,
      );
    } else if (copied == null || copied == entity.path) {
      File(from).copySync(to);
    } else {
      Link(to).createSync(from);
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

/// Deletes the launch folder [stage]. On Windows it throws, with the folder still whole, while an app
/// runs from it.
void _removeStage(Directory stage) {
  if (Platform.isWindows) {
    // Windows deletes the files that a running program has not open now, so ask for the program first:
    // Windows does not open it for writing.
    for (final File file in stage.listSync(followLinks: false).whereType()) {
      if (!file.path.endsWith('.exe')) continue;
      Process.runSync(
        'attrib', // The copy of a read-only file is read-only, and does not open for writing either.
        <String>['-R', file.path],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      file.openSync(mode: FileMode.append).closeSync();
    }
  }
  _removeDir(stage);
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
  for (final FileSystemEntity e in ofEndedSessions(root, own)) {
    if (e is! Directory) continue;
    try {
      _removeStage(e);
    } on FileSystemException {
      // Removed by another session meanwhile, or its app still runs: a later run tries again.
    }
  }
}

/// What ended sessions left in [root], where the name of an entry, without its extension, is the
/// process id of its session. [own] is this session's.
List<FileSystemEntity> ofEndedSessions(Directory root, int own) {
  if (!root.existsSync()) return const <FileSystemEntity>[];
  return <FileSystemEntity>[
    for (final FileSystemEntity e in root.listSync(followLinks: false))
      if (int.tryParse(p.basenameWithoutExtension(e.path))
          case final int session when session != own && !_isRunning(session))
        e,
  ];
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
