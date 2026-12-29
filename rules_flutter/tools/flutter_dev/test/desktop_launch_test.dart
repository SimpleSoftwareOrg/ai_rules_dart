// The folder from which `flutter_dev` starts a desktop app.
import 'dart:io';
import 'dart:isolate';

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

  test("links an asset folder with the program's name", () {
    final File seed = writeFile('project/seed.dill', 'seed');
    final File exe = writeFile('out/counter/counter', 'elf');
    const assets = 'data/flutter_assets';
    writeFile('out/counter/$assets/kernel_blob.bin', 'kernel');
    final File level = writeFile('out/counter/$assets/counter/level', '1');
    final String staged = stageDesktopLaunch(
      exe.path,
      p.join(tmp.path, 'project'),
      seed: seed.path,
    )!;
    expect(FileSystemEntity.isLinkSync(staged), isFalse);
    expect(File(staged).readAsStringSync(), 'elf');
    expect(
      Link(p.join(p.dirname(staged), assets, 'counter')).targetSync(),
      level.parent.path,
    );
  }, testOn: '!windows');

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

  test('Windows: the launch folder is a copy of the app, without a link', () {
    final String project = p.join(tmp.path, 'project');
    final File seed = writeFile('project/seed.dill', 'seed');
    final String exe = writeFile('win/app/app.exe', 'exe').path;
    const kernel = 'data/flutter_assets/kernel_blob.bin';
    writeFile('win/app/flutter_windows.dll', 'dll');
    writeFile('win/app/data/icudtl.dat', 'icu');
    writeFile('win/app/$kernel', 'bazel-kernel');
    writeFile('win/app/data/flutter_assets/fonts/font.ttf', 'font');
    // Bazel's program path has forward slashes.
    for (final String program in [exe, exe.replaceAll(r'\', '/')]) {
      for (final String? given in [null, seed.path]) {
        final String staged = stageDesktopLaunch(
          program,
          project,
          seed: given,
        )!;
        final launch = Directory(p.join(project, desktopLaunchDir, '$pid'));
        expect(staged, p.join(launch.path, 'app.exe'));
        expect(
          {
            for (final FileSystemEntity e in launch.listSync(
              recursive: true,
              followLinks: false,
            ))
              if (e is! Directory)
                p.relative(e.path, from: launch.path).replaceAll(r'\', '/'):
                    e is File ? e.readAsStringSync() : '$e',
          },
          {
            'app.exe': 'exe',
            'flutter_windows.dll': 'dll',
            'data/icudtl.dat': 'icu',
            kernel: given == null ? 'bazel-kernel' : 'seed',
            'data/flutter_assets/fonts/font.ttf': 'font',
          },
        );
      }
    }
    expect(
      File(p.join(tmp.path, 'win/app', kernel)).readAsStringSync(),
      'bazel-kernel',
    );
  }, testOn: 'windows');

  test('Windows: a release app has a launch folder too', () {
    final File exe = writeFile('win/app/app.exe', 'exe');
    writeFile('win/app/data/app.so', 'aot');
    writeFile('win/app/data/flutter_assets/AssetManifest.bin', 'manifest');
    final String staged = stageDesktopLaunch(exe.path, tmp.path)!;
    expect(
      File(p.join(p.dirname(staged), 'data', 'app.so')).readAsStringSync(),
      'aot',
    );
  }, testOn: 'windows');

  test(
    'Windows: the launch folder of an ended session goes when its app does',
    () async {
      final File seed = writeFile('project/seed.dill', 'seed');
      final String project = p.join(tmp.path, 'project');
      final ping = File(
        p.join(Platform.environment['SystemRoot']!, 'System32', 'PING.EXE'),
      );
      final String exe = writeFile('win/app/app.exe', '').path;
      ping.copySync(exe);
      writeFile('win/app/data/icudtl.dat', 'icu');
      writeFile('win/app/data/flutter_assets/kernel_blob.bin', 'kernel');
      Future<Process> start(String program) async {
        final Process app = await Process.start(
          program,
          ['-n', '60', '127.0.0.1'],
          environment: Platform.environment,
          includeParentEnvironment: false,
        );
        addTearDown(app.kill);
        return app;
      }

      final Process running = await start(ping.path);
      // Windows gives even numbers to processes, so these sessions have ended for sure.
      var number = 1000001;
      int ended() => number += 2;
      String stage([int? session]) =>
          stageDesktopLaunch(exe, project, seed: seed.path, session: session)!;
      // Windows can hold a program for a moment after it was copied or has ended.
      Future<bool> goes(String program) async {
        final folder = Directory(p.dirname(program));
        for (var i = 0; i < 25 && folder.existsSync(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          stage(ended());
        }
        return !folder.existsSync();
      }

      List<String> files(String program) => [
        for (final FileSystemEntity e in Directory(
          p.dirname(program),
        ).listSync(recursive: true))
          p.basename(e.path),
      ];
      final String other = stage(running.pid);
      final String left = stage(ended());
      final Process app = await start(left);
      final String gone = stage(ended());
      Process.runSync(
        'attrib',
        ['+R', gone],
        environment: Platform.environment,
        includeParentEnvironment: false,
      );
      final String own = stage();
      expect(await goes(gone), isTrue);
      expect(files(other), hasLength(5));
      expect(files(left), hasLength(5), reason: 'its app runs');

      final Process ownApp = await start(own);
      await removeDesktopLaunch(project);
      expect(files(own), hasLength(5), reason: 'its app runs');
      ownApp.kill();
      await ownApp.exitCode;
      await removeDesktopLaunch(project);
      expect(Directory(p.dirname(own)).existsSync(), isFalse);

      app.kill();
      await app.exitCode;
      expect(await goes(left), isTrue);
      expect(files(other), hasLength(5));
    },
    testOn: 'windows',
  );

  test('Windows: a file that another program holds is tried again', () async {
    final String exe = writeFile('win/app/app.exe', 'exe').path;
    writeFile('win/app/data/flutter_assets/AssetManifest.bin', 'manifest');
    final String project = tmp.path;
    final RandomAccessFile held = File(exe).openSync(mode: FileMode.append)
      ..lockSync();
    expect(
      () => stageDesktopLaunch(exe, project),
      throwsA(
        isA<FileSystemException>()
            .having((e) => e.path, 'path', p.normalize(exe))
            .having((e) => e.message, 'message', contains('close it and')),
      ),
    );
    final Future<String?> staged = Isolate.run(
      () => stageDesktopLaunch(exe, project),
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    held.closeSync();
    expect(File((await staged)!).readAsStringSync(), 'exe');
  }, testOn: 'windows');

  test(
    'Windows: an app folder that a build has emptied is not the app',
    () async {
      final String project = tmp.path;
      final String exe = p.join(project, 'win', 'app', 'app.exe');
      // The function can have a file open at this moment.
      Future<void> insist(void Function() step) async {
        for (var i = 0; ; i++) {
          try {
            return step();
          } on FileSystemException {
            if (i == 200) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        }
      }

      var started = 'old';
      // With the old app the copy was ready before the folder was empty, which proves nothing.
      for (var round = 0; round < 5 && started == 'old'; round++) {
        writeFile(exe, 'old');
        writeFile('win/app/data/flutter_assets/AssetManifest.bin', 'manifest');
        final RandomAccessFile held = File(exe).openSync(mode: FileMode.append)
          ..lockSync();
        final Future<String?> staged = Isolate.run(
          () => stageDesktopLaunch(exe, project),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1250));
        held.closeSync();
        await insist(() {
          final app = Directory(p.dirname(exe));
          if (app.existsSync()) app.deleteSync(recursive: true);
          app.createSync();
        });
        await Future<void>.delayed(const Duration(seconds: 1));
        await insist(() => writeFile('win/new', 'new').renameSync(exe));
        started = File((await staged)!).readAsStringSync();
      }
      expect(started, 'new');
    },
    testOn: 'windows',
  );

  test(
    'Windows: an app that a build writes all the time does not start',
    () async {
      final String exe = writeFile('win/app/app.exe', 'exe').path;
      final File changing = writeFile('win/app/data/flutter_assets/a', '');
      // The copy takes a moment.
      writeFile('win/app/data/filler', 'x' * (1 << 25));
      final String project = tmp.path;
      final Future<String?> staged = Isolate.run(
        () => stageDesktopLaunch(exe, project),
      );
      var ended = false;
      staged.whenComplete(() => ended = true).ignore();
      for (var n = 1; !ended; n++) {
        changing.setLastModifiedSync(DateTime(2000, 1, 1, 0, 0, n));
        await Future<void>.delayed(Duration.zero);
      }
      final Matcher message = contains('when that build has ended');
      await expectLater(
        staged,
        throwsA(
          isA<FileSystemException>().having((e) => e.message, '', message),
        ),
      );
    },
    testOn: 'windows',
  );

  test('Windows: a link in an old launch folder goes alone', () {
    final File seed = writeFile('project/seed.dill', 'seed');
    final File exe = writeFile('win/app/app.exe', 'exe');
    final File font = writeFile('win/app/data/flutter_assets/f/font', 'font');
    final old = Directory(
      p.join(tmp.path, 'project', desktopLaunchDir, '$pid'),
    )..createSync(recursive: true);
    // A junction needs no right to make links.
    final ProcessResult made = Process.runSync(
      'cmd',
      [
        '/c',
        'mklink',
        '/J',
        // It takes a forward slash for an option.
        p.normalize(p.join(old.path, 'f')),
        p.normalize(font.parent.path),
      ],
      environment: Platform.environment,
      includeParentEnvironment: false,
    );
    expect(made.exitCode, 0, reason: '${made.stderr}');
    stageDesktopLaunch(
      exe.path,
      p.join(tmp.path, 'project'),
      seed: seed.path,
    );
    expect(Directory(p.join(old.path, 'f')).existsSync(), isFalse);
    expect(font.readAsStringSync(), 'font');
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
