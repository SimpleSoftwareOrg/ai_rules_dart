// The iOS app `flutter_dev` hands to the stock tool: a fresh copy whose file dates follow the content.
import 'dart:io';

import 'package:flutter_dev/src/ios_app.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('ios_app_test'));
  tearDown(() {
    Process.runSync('chmod', <String>['-R', 'u+w', tmp.path]);
    tmp.deleteSync(recursive: true);
  });

  File write(String path, String content) => File('${tmp.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  /// An iOS app as Bazel's tree output leaves it: read-only, every file of one date.
  String bundle(String dir, {String code = 'dart-A'}) {
    write('$dir/app.app/Info.plist', '<plist/>');
    write('$dir/app.app/app', 'native-A');
    write(
      '$dir/app.app/Frameworks/App.framework/flutter_assets/kernel_blob.bin',
      code,
    );
    for (final FileSystemEntity e in Directory(
      '${tmp.path}/$dir/app.app',
    ).listSync(recursive: true)) {
      if (e is File) e.setLastModifiedSync(DateTime.utc(1980));
    }
    Process.runSync('chmod', <String>['-R', 'a-w', '${tmp.path}/$dir/app.app']);
    return '${tmp.path}/$dir/app.app';
  }

  test('a date follows the content: the same bytes give the same date, one other byte another', () {
    final DateTime a = contentDate(write('a', 'dart-A'));
    expect(contentDate(write('b', 'dart-A')), a);
    expect(contentDate(write('c', 'dart-B')), isNot(a));
    expect(a.isBefore(DateTime.utc(2001)), isFalse);
    expect(
      a.isBefore(DateTime.utc(2001).add(const Duration(seconds: 1 << 30))),
      isTrue,
    );
  });

  test('an iOS .app is copied, writable, with the dates of its content; a file that changed gets another', () {
    final project = '${tmp.path}/project';
    final String? first = stageIosApp(bundle('out1'), project);
    expect(first, '$project/$iosAppDir/$pid/app.app');
    final kernel = File(
      '$first/Frameworks/App.framework/flutter_assets/kernel_blob.bin',
    );
    final binary = File('$first/app');
    expect(kernel.readAsStringSync(), 'dart-A');
    expect(kernel.lastModifiedSync().toUtc(), contentDate(kernel));
    final DateTime binaryDate = binary.lastModifiedSync().toUtc();
    final DateTime kernelDate = kernel.lastModifiedSync().toUtc();
    kernel.writeAsStringSync('dart-A', mode: FileMode.append); // writable
    File('$project/$iosAppDir/$pid/stale')
        .writeAsStringSync('of the run before');

    // The same size, one letter other, the same date in the build: the copy has another date.
    final String? second = stageIosApp(bundle('out2', code: 'dart-B'), project);
    expect(second, first);
    expect(kernel.readAsStringSync(), 'dart-B');
    expect(kernel.lastModifiedSync().toUtc(), isNot(kernelDate));
    expect(binary.lastModifiedSync().toUtc(), binaryDate);
    expect(File('$project/$iosAppDir/$pid/stale').existsSync(), isFalse);
  });

  test('an .ipa is unpacked: its Payload/<name>.app', () {
    if (Process.runSync('which', <String>['zip']).exitCode != 0) {
      markTestSkipped('no zip on this host to make an .ipa');
      return;
    }
    write('ipa/Payload/app.app/Info.plist', '<plist/>');
    write('ipa/Payload/app.app/app', 'native-A');
    final ProcessResult z = Process.runSync(
      'zip',
      <String>['-q', '-r', '-X', '${tmp.path}/app.ipa', 'Payload'],
      workingDirectory: '${tmp.path}/ipa',
    );
    expect(z.exitCode, 0, reason: '${z.stderr}');
    // The second is what `flutter_ios_device_debug_app` names it.
    for (final name in <String>['app.ipa', 'app_iphone.debug_ios_app.zip']) {
      if (name != 'app.ipa') {
        File('${tmp.path}/app.ipa').renameSync('${tmp.path}/$name');
      }
      final String? app = stageIosApp(
        '${tmp.path}/$name',
        '${tmp.path}/project',
      );
      expect(app, '${tmp.path}/project/$iosAppDir/$pid/Payload/app.app');
      final binary = File('$app/app');
      expect(binary.readAsStringSync(), 'native-A');
      expect(binary.lastModifiedSync().toUtc(), contentDate(binary));
    }
  });

  test('the copy is named after the program, which the stock tool looks for in the log', () {
    final project = '${tmp.path}/project';
    String? read;
    final String? app = stageIosApp(
      bundle('out1'),
      project,
      programName: (plist) {
        read = File(plist).readAsStringSync();
        return 'Runner';
      },
    );
    expect(read, '<plist/>');
    expect(app, '$project/$iosAppDir/$pid/Runner.app');
    expect(File('$app/app').readAsStringSync(), 'native-A');
    expect(Directory('$project/$iosAppDir/$pid/app.app').existsSync(), isFalse);
  });

  test('on a Mac the name comes from Info.plist', () {
    final String app = bundle('out1');
    Process.runSync('chmod', <String>['-R', 'u+w', app]);
    File('$app/Info.plist').writeAsStringSync(
      '<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict> '
      '<key>CFBundleExecutable</key><string>Größe</string></dict></plist>',
    );
    Process.runSync('plutil', <String>[
      '-convert',
      'binary1',
      '$app/Info.plist',
    ]);
    expect(
      stageIosApp(app, '${tmp.path}/project'),
      endsWith('/$pid/Größe.app'),
    );
  }, testOn: 'mac-os');

  test(
    'a read-only stage, left by a run that ended before its chmod, is replaced',
    () {
      final project = '${tmp.path}/project';
      final left = Directory('$project/$iosAppDir/$pid')
        ..createSync(recursive: true);
      final ProcessResult cp = Process.runSync('cp', <String>[
        '-R',
        bundle('out1'),
        left.path,
      ]);
      expect(cp.exitCode, 0, reason: '${cp.stderr}');
      final String? app = stageIosApp(bundle('out2', code: 'dart-B'), project);
      expect(app, '${left.path}/app.app');
      expect(
        File(
          '$app/Frameworks/App.framework/flutter_assets/kernel_blob.bin',
        ).readAsStringSync(),
        'dart-B',
      );
    },
  );

  test('each session has its own stage; one removes only the stages of ended sessions', () async {
    final project = '${tmp.path}/project';
    final Process running = await Process.start('sleep', <String>['60']);
    addTearDown(running.kill);
    final Process ended = await Process.start('true', const <String>[]);
    await ended.exitCode;

    final String? other = stageIosApp(
      bundle('out1'),
      project,
      session: running.pid,
    );
    final String? gone = stageIosApp(
      bundle('out2'),
      project,
      session: ended.pid,
    );
    // A stage left read-only, as by a run that ended before its chmod.
    Process.runSync('chmod', <String>['-R', 'a-w', gone!]);
    final String? own = stageIosApp(bundle('out3', code: 'dart-B'), project);

    expect(own, '$project/$iosAppDir/$pid/app.app');
    expect(other, '$project/$iosAppDir/${running.pid}/app.app');
    expect(
      File(
        '$other/Frameworks/App.framework/flutter_assets/kernel_blob.bin',
      ).readAsStringSync(),
      'dart-A',
    );
    expect(Directory('$project/$iosAppDir/${ended.pid}').existsSync(), isFalse);
  });

  test('an app for the simulator does not go to a real iPhone, when the id says it is one', () {
    String? why(String? device, {String? platform = 'iphonesimulator'}) =>
        simulatorAppForPhone(
          'app.app',
          '//:app',
          device,
          platformName: (_) => platform,
        );
    const phones = <String>[
      '00008110-0123456789ABCDEF',
      '0123456789abcdef0123456789abcdef01234567',
    ];
    for (final phone in phones) {
      expect(
        why(phone),
        '//:app was built for the simulator, and $phone is an iPhone or iPad. '
        'Name a flutter_ios_device_debug_app of it. Or build it with --bazel-arg=--ios_multi_cpus=arm64, and take out '
        'any other --ios_multi_cpus (.bazelrc, --bazel-arg): Bazel adds them up and the first one counts.',
      );
      expect(why(phone, platform: 'iphoneos'), isNull);
      expect(why(phone, platform: null), isNull);
    }
    // A name, a part of an id, a simulator, no device.
    for (final device in <String?>[
      "Ann's iPhone",
      '00008110',
      '01234567-89AB-CDEF-0123-456789ABCDEF',
      null,
    ]) {
      expect(why(device), isNull, reason: '$device');
    }
  });

  test('anything else goes to the stock tool as it is', () {
    write('mac/app.app/Contents/Info.plist', '<plist/>');
    expect(
      stageIosApp('${tmp.path}/mac/app.app', '${tmp.path}/project'),
      isNull,
    );
    expect(
      stageIosApp(
        '${tmp.path}/${write('app.apk', 'apk').uri.pathSegments.last}',
        '${tmp.path}/project',
      ),
      isNull,
    );
    expect(Directory('${tmp.path}/project').existsSync(), isFalse);
  });
}
