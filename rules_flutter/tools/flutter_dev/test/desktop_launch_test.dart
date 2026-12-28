// The desktop launch directory `flutter_dev` builds when launching with a seed.
import 'dart:io';

import 'package:flutter_dev/src/desktop_launch.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('desktop_launch_test'));
  tearDown(() {
    if (!Platform.isWindows) {
      Process.runSync(
        'chmod',
        <String>['-R', 'u+w', tmp.path],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
    }
    tmp.deleteSync(recursive: true);
  });

  File writeFile(String relPath, String content, {bool executable = false}) {
    final file = File(p.join(tmp.path, relPath))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    if (executable) {
      Process.runSync(
        'chmod',
        <String>['755', file.path],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
    }
    return file;
  }

  /// Creates a read-only Linux desktop bundle mimicking Bazel's `flutter_linux_bundle`.
  String linuxBundle(
    String dir, {
    String exeName = 'app_linux',
    String exeBytes = 'elf-A',
    String kernelBytes = 'bazel-kernel',
  }) {
    final String bundleRoot = p.join(tmp.path, dir, exeName);
    writeFile(p.join(dir, exeName, exeName), exeBytes, executable: true);
    writeFile(
      p.join(dir, exeName, 'lib', 'libflutter_linux_gtk.so'),
      'engine-so',
    );
    writeFile(p.join(dir, exeName, 'data', 'icudtl.dat'), 'icu');
    writeFile(
      p.join(dir, exeName, 'data', 'flutter_assets', 'AssetManifest.bin'),
      'manifest',
    );
    writeFile(
      p.join(dir, exeName, 'data', 'flutter_assets', 'kernel_blob.bin'),
      kernelBytes,
    );
    Process.runSync(
      'chmod',
      <String>['-R', 'a-w', bundleRoot],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    return p.join(bundleRoot, exeName);
  }

  test(
    'stages Linux bundle with copied executable, linked data/lib, and kernel_blob.bin -> seed.dill',
    () {
      final String project = p.join(tmp.path, 'project');
      final File seed = writeFile(
        'project/.dart_tool/flutter_dev/seed.dill',
        'seed-A',
      );
      final String binary = linuxBundle('out1');

      final String? staged = stageDesktopLaunch(
        binary,
        project,
        seed: seed.path,
      );
      final String launchRoot = p.join(project, desktopLaunchDir, '$pid');
      expect(staged, p.join(launchRoot, 'app_linux'));

      // Executable must be a real copied file (not a symlink) so /proc/self/exe resolves here.
      expect(
        FileSystemEntity.typeSync(staged!, followLinks: false),
        FileSystemEntityType.file,
      );
      expect(File(staged).readAsStringSync(), 'elf-A');
      expect(
        File(staged).statSync().mode & 0x100,
        isNonZero,
        reason: 'user executable',
      );

      // lib/ and non-kernel data/ entries are symlinked to the Bazel bundle.
      final String sourceBundle = File(binary).parent.path;
      expect(
        Link(p.join(launchRoot, 'lib')).targetSync(),
        p.join(sourceBundle, 'lib'),
      );
      expect(
        Link(p.join(launchRoot, 'data', 'icudtl.dat')).targetSync(),
        p.join(sourceBundle, 'data', 'icudtl.dat'),
      );
      expect(
        Link(
          p.join(launchRoot, 'data', 'flutter_assets', 'AssetManifest.bin'),
        ).targetSync(),
        p.join(sourceBundle, 'data', 'flutter_assets', 'AssetManifest.bin'),
      );

      // data/ and data/flutter_assets/ are real directories so Bazel outputs stay untouched.
      expect(
        FileSystemEntity.typeSync(
          p.join(launchRoot, 'data'),
          followLinks: false,
        ),
        FileSystemEntityType.directory,
      );
      expect(
        FileSystemEntity.typeSync(
          p.join(launchRoot, 'data', 'flutter_assets'),
          followLinks: false,
        ),
        FileSystemEntityType.directory,
      );
      expect(
        Link(
          p.join(launchRoot, 'data', 'flutter_assets', 'kernel_blob.bin'),
        ).targetSync(),
        seed.path,
      );
      expect(
        File(
          p.join(launchRoot, 'data', 'flutter_assets', 'kernel_blob.bin'),
        ).readAsStringSync(),
        'seed-A',
      );
      expect(
        File(
          p.join(sourceBundle, 'data', 'flutter_assets', 'kernel_blob.bin'),
        ).readAsStringSync(),
        'bazel-kernel',
        reason: 'Bazel bundle output must never be modified',
      );
    },
    testOn: '!windows',
  );

  test('rebuilds cleanly on every launch without serving stale files', () {
    final String project = p.join(tmp.path, 'project');
    final File seed1 = writeFile(
      'project/.dart_tool/flutter_dev/seed.dill',
      'seed-1',
    );
    final String first = stageDesktopLaunch(
      linuxBundle('out1', exeBytes: 'elf-1'),
      project,
      seed: seed1.path,
    )!;
    final String launchRoot = p.dirname(first);
    writeFile(
      p.join('project', desktopLaunchDir, '$pid', 'stale.txt'),
      'stale',
    );
    writeFile(
      p.join('project', desktopLaunchDir, '$pid', 'data', 'stale_data'),
      'stale',
    );
    // Simulate a read-only file left from a previous launch.
    Process.runSync(
      'chmod',
      <String>['a-w', first],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );

    final File seed2 = writeFile(
      'project/.dart_tool/flutter_dev/seed.dill',
      'seed-2',
    );
    final String second = stageDesktopLaunch(
      linuxBundle('out2', exeBytes: 'elf-2'),
      project,
      seed: seed2.path,
    )!;
    expect(second, first);
    expect(File(second).readAsStringSync(), 'elf-2');
    expect(
      File(
        p.join(launchRoot, 'data', 'flutter_assets', 'kernel_blob.bin'),
      ).readAsStringSync(),
      'seed-2',
    );
    expect(File(p.join(launchRoot, 'stale.txt')).existsSync(), isFalse);
    expect(
      File(p.join(launchRoot, 'data', 'stale_data')).existsSync(),
      isFalse,
    );
  }, testOn: '!windows');

  test(
    'each session has its own launch directory and cleans up ended sessions',
    () async {
      final String project = p.join(tmp.path, 'project');
      final File seed = writeFile(
        'project/.dart_tool/flutter_dev/seed.dill',
        'seed',
      );
      final Process running = await Process.start(
        'sleep',
        <String>['60'],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      addTearDown(running.kill);
      final Process ended = await Process.start(
        'true',
        const <String>[],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      await ended.exitCode;

      final String? other = stageDesktopLaunch(
        linuxBundle('out1', exeBytes: 'elf-running'),
        project,
        seed: seed.path,
        session: running.pid,
      );
      final String? gone = stageDesktopLaunch(
        linuxBundle('out2', exeBytes: 'elf-ended'),
        project,
        seed: seed.path,
        session: ended.pid,
      );
      Process.runSync(
        'chmod',
        <String>['a-w', gone!],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );

      final String? own = stageDesktopLaunch(
        linuxBundle('out3', exeBytes: 'elf-own'),
        project,
        seed: seed.path,
      );
      expect(own, p.join(project, desktopLaunchDir, '$pid', 'app_linux'));
      expect(File(other!).readAsStringSync(), 'elf-running');
      expect(
        Directory(p.join(project, desktopLaunchDir, '${ended.pid}'))
            .existsSync(),
        isFalse,
      );
    },
    testOn: '!windows',
  );

  test('stages Windows .exe bundle layout with DLLs and kernel_blob.bin -> seed.dill', () {
    final String project = p.join(tmp.path, 'project');
    final File seed = writeFile(
      'project/.dart_tool/flutter_dev/seed.dill',
      'seed-win',
    );
    final File exe = writeFile(
      p.join('win', 'app_win', 'app_win.exe'),
      'pe-exe',
    );
    writeFile(p.join('win', 'app_win', 'flutter_windows.dll'), 'win-dll');
    writeFile(p.join('win', 'app_win', 'data', 'icudtl.dat'), 'icu');
    writeFile(
      p.join('win', 'app_win', 'data', 'flutter_assets', 'kernel_blob.bin'),
      'bazel-kernel',
    );

    final String? staged = stageDesktopLaunch(
      exe.path,
      project,
      seed: seed.path,
    );
    final String launchRoot = p.join(project, desktopLaunchDir, '$pid');
    expect(staged, p.join(launchRoot, 'app_win.exe'));
    expect(
      FileSystemEntity.typeSync(staged!, followLinks: false),
      FileSystemEntityType.file,
    );
    final String dll = p.join(launchRoot, 'flutter_windows.dll');
    final String kernel = p.join(
      launchRoot,
      'data',
      'flutter_assets',
      'kernel_blob.bin',
    );
    expect(File(dll).readAsStringSync(), 'win-dll');
    expect(File(kernel).readAsStringSync(), 'seed-win');
    if (Platform.isWindows) {
      // The engine does not start from a link.
      expect(
        FileSystemEntity.typeSync(kernel, followLinks: false),
        FileSystemEntityType.file,
      );
    } else {
      expect(
        Link(dll).targetSync(),
        p.join(tmp.path, 'win', 'app_win', 'flutter_windows.dll'),
      );
      expect(Link(kernel).targetSync(), seed.path);
    }
  });

  test('Windows: the launch folder of an ended session goes', () async {
    final String project = p.join(tmp.path, 'project');
    final File seed = writeFile('project/seed.dill', 'seed');
    final File exe = writeFile('win/app/app.exe', 'exe');
    final String assets = p.join('win', 'app', 'data', 'flutter_assets');
    writeFile(p.join(assets, 'kernel_blob.bin'), 'kernel');
    writeFile(p.join(assets, 'fonts', 'font.ttf'), 'font');
    final Process running = await Process.start('ping', [
      '-n',
      '60',
      '127.0.0.1',
    ]);
    addTearDown(running.kill);
    final Process ended = await Process.start('cmd', ['/c', 'exit']);
    await ended.exitCode;

    String stage([int? session]) => stageDesktopLaunch(
      exe.path,
      project,
      seed: seed.path,
      session: session,
    )!;
    final String other = stage(running.pid);
    final String gone = stage(ended.pid);
    final String own = stage();
    expect(File(own).existsSync(), isTrue);
    expect(File(other).existsSync(), isTrue);
    expect(Directory(p.dirname(gone)).existsSync(), isFalse);
    expect(
      File(
        p.join(tmp.path, assets, 'fonts', 'font.ttf'),
      ).existsSync(),
      isTrue,
      reason: 'the app that the folder linked to stays',
    );
  }, testOn: 'windows');

  test(
    'returns null for non-desktop bundles, bare executables, or missing seed',
    () {
      final String project = p.join(tmp.path, 'project');
      final File seed = writeFile(
        'project/.dart_tool/flutter_dev/seed.dill',
        'seed',
      );

      final File apk = writeFile('out/app.apk', 'apk');
      final File ipa = writeFile('out/app.ipa', 'ipa');
      final File zip = writeFile('out/app.zip', 'zip');
      writeFile('out/mac/app.app/Contents/Info.plist', '<plist/>');
      writeFile(
        'out/mac/app.app/Contents/Frameworks/App.framework/Resources/flutter_assets/kernel_blob.bin',
        'mac',
      );
      final File bareExe = writeFile('out/bare', 'elf', executable: true);
      final String realBundle = linuxBundle('real');

      expect(
        stageDesktopLaunch(apk.path, project, seed: seed.path),
        isNull,
      );
      expect(
        stageDesktopLaunch(ipa.path, project, seed: seed.path),
        isNull,
      );
      expect(
        stageDesktopLaunch(zip.path, project, seed: seed.path),
        isNull,
      );
      expect(
        stageDesktopLaunch(
          p.join(tmp.path, 'out', 'mac', 'app.app'),
          project,
          seed: seed.path,
        ),
        isNull,
      );
      expect(
        stageDesktopLaunch(bareExe.path, project, seed: seed.path),
        isNull,
      );
      expect(
        stageDesktopLaunch(
          realBundle,
          project,
          seed: p.join(tmp.path, 'missing_seed.dill'),
        ),
        isNull,
      );
      expect(
        Directory(p.join(project, desktopLaunchDir)).existsSync(),
        isFalse,
      );
    },
    testOn: '!windows',
  );
}
