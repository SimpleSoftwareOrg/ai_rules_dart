// The whole tool against a fake `bazel` and a fake stock `flutter`, both shell scripts this test
// writes. The fake Bazel copies a prepared build event file to where it is asked to write one;
// the outputs it names are files this test creates. The fake flutter records its arguments and
// speaks enough of the `--machine` protocol (or of the pid-file and SIGUSR2 contract) to start an
// app and answer one restart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_dev/flutter_dev.dart';
import 'package:flutter_dev/src/bazel.dart' show reloadCompilerTarget;
import 'package:flutter_dev/src/reload_compiler.dart';
import 'package:flutter_dev/src/reload_compiler_versions.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'kernel_fixture.dart';

late Directory tmp;
late String ws;
late String execRoot;
late String sdk;
late Map<(String, String), List<String>> appGroups;

String get _log => '${tmp.path}/log';

/// What a fake Bazel does when the tool builds the file that says the mode: `$execRoot/mode`.
String get _answersMode =>
    '''
case "\$*" in *:session_mode)
  echo "\$*" >> ${tmp.path}/asked
  for a in "\$@"; do case "\$a" in --build_event_json_file=*) cp ${tmp.path}/bep_mode.json "\${a#*=}";; esac; done
  exit;;
esac''';

/// The arguments of the builds of a session, and of its questions for the mode, without those that
/// every session has.
typedef _Session = ({List<String> builds, List<String> asked, String err});

/// How `flutter_dev ide` ended, and the apps of its configurations.
typedef _Ide = ({int code, String err, List<String> apps});

/// A session's exit code, the stock tool's command line, what flutter_dev said of the compiler, and
/// whether it asked Bazel for it.
typedef _Reload = ({
  int code,
  String stock,
  List<String> said,
  bool asked,
  String err,
});

/// The `--dart-define`s that give the stock tool the fixture app's defines.
const String _appDefines =
    '--dart-define=API_URL=https://dev.example.com --dart-define=APP_ENV=dev';

void _write(String path, String content, {bool executable = false}) {
  File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
  if (executable) Process.runSync('chmod', <String>['+x', path]);
}

void _put16(BytesBuilder out, int value) {
  out.add(<int>[value & 0xff, (value >> 8) & 0xff]);
}

void _put32(BytesBuilder out, int value) {
  out.add(<int>[
    value & 0xff,
    (value >> 8) & 0xff,
    (value >> 16) & 0xff,
    (value >> 24) & 0xff,
  ]);
}

int _crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 1) != 0 ? (crc >>> 1) ^ 0xedb88320 : crc >>> 1;
    }
  }
  return crc ^ 0xffffffff;
}

/// Writes a ZIP archive of stored [entries] to [path], without the `zip` tool.
void _writeZip(String path, Map<String, List<int>> entries) {
  final local = BytesBuilder(copy: false);
  final central = BytesBuilder(copy: false);
  var offset = 0;
  for (final MapEntry<String, List<int>> entry in entries.entries) {
    final List<int> name = utf8.encode(entry.key);
    final List<int> data = entry.value;
    final int crc = _crc32(data);
    _put32(local, 0x04034b50);
    _put16(local, 20);
    _put16(local, 0);
    _put16(local, 0);
    _put16(local, 0);
    _put16(local, 0x0021);
    _put32(local, crc);
    _put32(local, data.length);
    _put32(local, data.length);
    _put16(local, name.length);
    _put16(local, 0);
    local.add(name);
    local.add(data);
    _put32(central, 0x02014b50);
    _put16(central, 20);
    _put16(central, 20);
    _put16(central, 0);
    _put16(central, 0);
    _put16(central, 0);
    _put16(central, 0x0021);
    _put32(central, crc);
    _put32(central, data.length);
    _put32(central, data.length);
    _put16(central, name.length);
    _put16(central, 0);
    _put16(central, 0);
    _put16(central, 0);
    _put16(central, 0);
    _put32(central, 0);
    _put32(central, offset);
    central.add(name);
    offset += 30 + name.length + data.length;
  }
  final Uint8List directory = central.takeBytes();
  final end = BytesBuilder(copy: false);
  _put32(end, 0x06054b50);
  _put16(end, 0);
  _put16(end, 0);
  _put16(end, entries.length);
  _put16(end, entries.length);
  _put32(end, directory.length);
  _put32(end, offset);
  _put16(end, 0);
  File(path)
    ..createSync(recursive: true)
    ..writeAsBytesSync(<int>[
      ...local.takeBytes(),
      ...directory,
      ...end.takeBytes(),
    ]);
}

Map<String, Object?> _file(String path) {
  if (path.contains(r'\')) {
    return <String, Object?>{'name': path};
  }
  final List<String> parts = path.split('/');
  return <String, Object?>{
    'name': parts.last,
    'pathPrefix': parts.sublist(0, parts.length - 1),
  };
}

/// A build event file: [groups] maps a label and output group to its files.
String _events(Map<(String, String), List<String>> groups) {
  final lines = <Map<String, Object?>>[
    <String, Object?>{
      'id': <String, Object?>{'workspace': <String, Object?>{}},
      'workspaceInfo': <String, Object?>{'localExecRoot': execRoot},
    },
  ];
  var n = 0;
  groups.forEach(((String, String) key, List<String> files) {
    n++;
    lines.add(<String, Object?>{
      'id': <String, Object?>{
        'namedSet': <String, Object?>{'id': '$n'},
      },
      'namedSetOfFiles': <String, Object?>{'files': files.map(_file).toList()},
    });
    lines.add(<String, Object?>{
      'id': <String, Object?>{
        'targetCompleted': <String, Object?>{
          'label': key.$1,
          if (key.$2 != 'default') 'aspect': 'a',
        },
      },
      'completed': <String, Object?>{
        'success': true,
        'outputGroup': <Object?>[
          <String, Object?>{
            'name': key.$2,
            'fileSets': <Object?>[
              <String, Object?>{'id': '$n'},
            ],
          },
        ],
      },
    });
  });
  return lines.map(jsonEncode).join('\n');
}

/// What Bazel 9 writes for a target that it leaves out because of [cause], a target below it.
List<String> _leftOut(String target, String cause, String description) =>
    <String>[
      for (final event in <Map<String, Object?>>[
        {
          'id': {
            'configuredLabel': {
              'label': cause,
              'configuration': {'id': '4f73'},
            },
          },
          'aborted': {
            'reason': 'ANALYSIS_FAILURE',
            'description': description,
          },
        },
        {
          'id': {
            'targetConfigured': {'label': target},
          },
          'aborted': {'reason': 'ANALYSIS_FAILURE'},
        },
        {
          'id': {
            'targetConfigured': {'label': target},
          },
          'children': [
            {
              'configuredLabel': {
                'label': cause,
                'configuration': {'id': '4f73'},
              },
            },
          ],
          'aborted': {'reason': 'ANALYSIS_FAILURE'},
        },
      ])
        jsonEncode(event),
    ];

void main() {
  setUp(() {
    tmp = Directory.systemTemp
        .createTempSync('flutter_dev_test')
        .resolveSymbolicLinksSync()
        .let(Directory.new);
    ws = '${tmp.path}/ws';
    execRoot = '${tmp.path}/ob/execroot/_main';
    sdk = '${tmp.path}/sdk';
    _write('$ws/MODULE.bazel', '');
    _write('$ws/pubspec.yaml', 'name: counter\n');
    _write(
      '$sdk/bin/cache/flutter.version.json',
      jsonEncode(<String, Object?>{'flutterVersion': '3.47.7'}),
    );
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';
    _write(
      '$execRoot/$st/app_flutter.flutter_stock_dev.json',
      jsonEncode(<String, Object?>{
        'flutterVersion': '3.47.7',
        'label': '@@//:app_flutter',
        'main': 'lib/main.dart',
        'package': 'counter',
        'packageConfig': '$st/app_flutter.package_config.json',
        'kernel': '$st/app_flutter.dill',
        'trackWidgetCreation': true,
        // The app's defines: its own and its flavor's, after its `dart_defines` file.
        'defines': <String>['APP_ENV=dev', 'FLUTTER_APP_FLAVOR=dev'],
        'definesFile': '$st/app_flutter.dart_defines',
      }),
    );
    _write(
      '$execRoot/$st/app_flutter.dart_defines',
      '-DAPI_URL=https://dev.example.com\n-DAPP_ENV=overridden\n',
    );
    // The debug kernel: a component of the app's main library, which the seed gets the text of.
    File('$execRoot/$st/app_flutter.dill').writeAsBytesSync(
      writeComponent(
        Component(
          sources: <Source>[Source('org-dartlang-app:///lib/main.dart')],
        ),
      ),
    );
    _write('$ws/lib/main.dart', 'void main() {}\n');
    File(
      '$ws/lib/main.dart',
    ).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    _write(
      '$execRoot/$st/app_flutter.package_config.json',
      jsonEncode(<String, Object?>{
        'configVersion': 2,
        'packages': <Object?>[
          <String, Object?>{
            'name': 'flutter',
            'rootUri': 'org-dartlang-app:///external/hub__flutter',
            'packageUri': 'lib/',
          },
          <String, Object?>{
            'name': 'counter',
            'rootUri': 'org-dartlang-app:///',
            'packageUri': 'lib/',
          },
        ],
      }),
    );
    _write('$execRoot/$st/lib/l10n/x.dart', '// in the app configuration');
    _write(
      '$execRoot/$top/lib/l10n/x.dart',
      '// in the top-level configuration',
    );
    _write(
      '$execRoot/$st/app_flutter.flutter_stock_dev_generated.json',
      jsonEncode(<String, Object?>{
        'sources': <String, Object?>{'lib/l10n/x.dart': '@@//:l10n'},
      }),
    );
    _write(
      '$execRoot/$st/l10n.flutter_stock_dev_generated.json',
      jsonEncode(<String, Object?>{
        'stockGenerator': 'gen-l10n',
        'label': '@@//:l10n',
      }),
    );
    _write('$execRoot/$top/app.apk', 'apk');
    appGroups = <(String, String), List<String>>{
      ('//:app', 'default'): <String>['$top/app.apk'],
      ('//:app', 'flutter_stock_dev'): <String>[
        '$st/app_flutter.flutter_stock_dev.json',
        '$st/app_flutter.package_config.json',
        '$st/app_flutter.dart_defines',
      ],
      ('//:app', 'flutter_stock_dev_seed'): <String>['$st/app_flutter.dill'],
      ('//:app', 'flutter_stock_dev_generated'): <String>[
        '$st/l10n.flutter_stock_dev_generated.json',
        '$st/lib/l10n/x.dart',
        '$st/app_flutter.flutter_stock_dev_generated.json',
      ],
    };
    _write('$execRoot/mode', 'debug\n\n');
    _write(
      '${tmp.path}/bep_mode.json',
      _events(<(String, String), List<String>>{
        ('@@rules+//flutter/private:session_mode', 'default'): <String>['mode'],
      }),
    );
    _write('${tmp.path}/bep_app.json', _events(appGroups));
    _write(
      '${tmp.path}/bep_gen.json',
      _events(<(String, String), List<String>>{
        ('//:l10n', 'default'): <String>['$top/lib/l10n/x.dart'],
      }),
    );
    _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
if [ -f ${tmp.path}/bazel_fails ]; then exit 3; fi
case "\$*" in *--aspects*) cp ${tmp.path}/bep_app.json "\$out";; *) cp ${tmp.path}/bep_gen.json "\$out";; esac
''', executable: true);
    _write('$sdk/bin/flutter', '''
#!/bin/sh
echo "flutter \$*" >> $_log
[ "\$1" = --version ] && exit 0
case "\$*" in
  *--machine*)
    echo 'Launching'
    echo '[{"event":"app.start","params":{"appId":"a1"}}]'
    echo '[{"event":"app.started","params":{"appId":"a1"}}]'
    read request
    echo "request \$request" >> $_log
    echo '[{"id":"flutter_dev.restart","result":{"code":0,"message":""}}]'
    echo '[{"event":"app.stop","params":{"appId":"a1"}}]'
    ;;
  *)
    while [ \$# -gt 0 ]; do [ "\$1" = --pid-file ] && pidfile="\$2"; shift; done
    [ -z "\$pidfile" ] && exit 0
    trap 'echo "signal USR2" >> $_log; exit 0' USR2
    echo \$\$ > "\$pidfile"
    i=0; while [ \$i -lt 100 ]; do sleep 0.1; i=\$((i+1)); done
    exit 9
    ;;
esac
''', executable: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Map<String, String> env() => <String, String>{
    'BUILD_WORKING_DIRECTORY': ws,
    'BUILD_WORKSPACE_DIRECTORY': ws,
    'BAZEL': '${tmp.path}/bazel',
    'FLUTTER_ROOT': sdk,
    'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
  };
  List<String> log() =>
      File(_log).existsSync() ? File(_log).readAsLinesSync() : <String>[];

  test('run --machine: builds, writes the project files, links, runs the stock tool, restarts once', () async {
    final input = StreamController<List<int>>();
    final outFile = File('${tmp.path}/stdout');
    final IOSink output = outFile.openWrite();
    final int code = await flutterDev(
      <String>[
        'run',
        '--machine',
        '--bazel-target=//:app',
        '-d',
        'emulator-5584',
      ],
      self: '${tmp.path}/flutter_dev',
      environment: env(),
      input: input.stream,
      output: output,
    );
    await output.close();
    await input.close();
    expect(code, 0);

    final List<String> lines = log();
    expect(
      lines[0],
      allOf(
        startsWith('bazel build --aspects='),
        contains(
          '--output_groups=+flutter_stock_dev,+flutter_stock_dev_generated,'
          '+flutter_stock_dev_seed',
        ),
        endsWith('-- //:app'),
      ),
    );
    // The generator was not known yet, so it gets a build of its own in the top-level configuration.
    expect(
      lines[1],
      allOf(
        startsWith('bazel build --build_event_json_file='),
        isNot(contains('--aspects')),
        endsWith('-- //:l10n'),
      ),
    );
    expect(
      lines[2],
      'flutter run --no-pub --use-application-binary $execRoot/bazel-out/k8-dbg/bin/app.apk '
      '--target lib/main.dart --flavor dev --initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill '
      '$_appDefines --machine -d emulator-5584',
    );
    // The stock compiler starts from Bazel's kernel, with the stock tool's URI and the text.
    final Component seed = readComponent(
      File('$ws/.dart_tool/flutter_dev/seed.dill').readAsBytesSync(),
    );
    expect(seed.sources.single.uri, Uri.file('$ws/lib/main.dart').toString());
    expect(seed.sources.single.text, 'void main() {}\n');
    expect(
      lines[3],
      allOf(contains('"app.restart"'), contains('"fullRestart":true')),
    );

    // The client never sees the injected request's answer, and sees app.started after it.
    expect(outFile.readAsLinesSync(), <String>[
      'Launching',
      '[{"event":"app.start","params":{"appId":"a1"}}]',
      '[{"event":"app.started","params":{"appId":"a1"}}]',
      '[{"event":"app.stop","params":{"appId":"a1"}}]',
    ]);

    final config = jsonDecode(
      File('$ws/.dart_tool/package_config.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final roots = <String, Object?>{
      for (final p
          in (config['packages']! as List<Object?>)
              .cast<Map<String, Object?>>())
        p['name']! as String: p['rootUri'],
    };
    expect(roots['counter'], Uri.directory(ws).toString());
    expect(
      roots['flutter'],
      Uri.directory('${tmp.path}/ob/external/hub__flutter').toString(),
    );
    expect(
      roots['sky_engine'],
      Uri.directory('$sdk/bin/cache/pkg/sky_engine').toString(),
    );
    expect(File('$ws/.dart_tool/package_graph.json').existsSync(), isTrue);
    // Linked at the source path, to the top-level output a `bazel build //:l10n` rewrites.
    expect(
      Link('$ws/lib/l10n/x.dart').targetSync(),
      '$execRoot/bazel-out/k8-dbg/bin/lib/l10n/x.dart',
    );

    // The next run builds the known generator together with the app, in one invocation.
    File(_log).deleteSync();
    await flutterDev(
      <String>['run', '--machine', '--bazel-target=//:app'],
      self: '${tmp.path}/flutter_dev',
      environment: env(),
      input: const Stream<List<int>>.empty(),
      output: File('${tmp.path}/stdout2').openWrite(),
    );
    expect(log().where((String l) => l.startsWith('bazel ')), <Matcher>[
      endsWith('-- //:app //:l10n'),
    ]);
  });

  test('run in a terminal: the restart is SIGUSR2 once the stock tool wrote its pid file', () async {
    final int code = await flutterDev(
      <String>['run', '--bazel-target=//:app'],
      self: '${tmp.path}/flutter_dev',
      environment: env(),
    );
    expect(code, 0, reason: 'the fake exits 0 on SIGUSR2 and 9 without it');
    expect(log(), contains('signal USR2'));
    expect(
      log().firstWhere((String l) => l.startsWith('flutter ')),
      contains('--pid-file $ws/.dart_tool/flutter_dev/flutter.pid'),
    );
  });

  test(
    'with l10n.yaml the stock tool generates: no link, no generator build',
    () async {
      _write('$ws/l10n.yaml', 'arb-dir: lib/l10n\n');
      await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
      );
      expect(log().where((String l) => l.startsWith('bazel ')), hasLength(1));
      expect(
        FileSystemEntity.typeSync('$ws/lib/l10n/x.dart', followLinks: false),
        FileSystemEntityType.notFound,
      );
    },
  );

  test('web: no app binary, only the aspect groups, and no restart', () async {
    await flutterDev(
      <String>['run', '--machine', '--bazel-target=//:app', '-d', 'chrome'],
      self: '${tmp.path}/flutter_dev',
      environment: env(),
      input: Stream<List<int>>.value(utf8.encode('{}\n')),
      output: File('${tmp.path}/stdout').openWrite(),
    );
    final List<String> lines = log();
    expect(
      lines[0],
      contains(
        '--output_groups=flutter_stock_dev,flutter_stock_dev_generated ',
      ),
    );
    expect(
      lines.firstWhere((String l) => l.startsWith('flutter ')),
      'flutter run --no-pub --target lib/main.dart --flavor dev $_appDefines --machine -d chrome',
    );
    expect(
      lines.where((String l) => l.startsWith('request ')),
      hasLength(1),
      reason: 'the input line, not a restart',
    );
    expect(
      lines.firstWhere((String l) => l.startsWith('request ')),
      'request {}',
    );
  });

  group("the app's defines", () {
    Future<String> flutterLine(List<String> args, {StringSink? err}) async {
      if (File(_log).existsSync()) File(_log).deleteSync();
      await flutterDev(
        <String>[...args, '--bazel-target=//:app', '--bazel-no-restart'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
        error: err,
      );
      return log().firstWhere((String l) => l.startsWith('flutter '));
    }

    const seed = '--initialize-from-dill=';

    test('no flags: the stock tool gets the defines and --flavor, and starts from the seed', () async {
      final String line = await flutterLine(<String>['run', '--machine']);
      expect(
        line,
        contains(
          '--flavor dev $seed$ws/.dart_tool/flutter_dev/seed.dill $_appDefines --machine',
        ),
      );
      expect(line, isNot(contains('FLUTTER_APP_FLAVOR')));
      expect('--flavor'.allMatches(line), hasLength(1));
    });

    test("a user's define overrides the app's and adds to them, and there is no seed", () async {
      expect(
        await flutterLine(<String>[
          'run',
          '--machine',
          '--dart-define=APP_ENV=prod',
          '-DEXTRA=1',
        ]),
        allOf(
          endsWith(
            '--flavor dev --dart-define=API_URL=https://dev.example.com --machine --dart-define=APP_ENV=prod -DEXTRA=1',
          ),
          isNot(contains(seed)),
        ),
      );
    });

    test("a user's matching --flavor is accepted without duplication and keeps the seed", () async {
      final String twoArg = await flutterLine(<String>[
        'run',
        '--machine',
        '--flavor',
        'dev',
      ]);
      expect(
        twoArg,
        allOf(contains(seed), endsWith('$_appDefines --machine --flavor dev')),
      );
      expect('--flavor'.allMatches(twoArg), hasLength(1));

      final String eqArg = await flutterLine(<String>[
        'run',
        '--machine',
        '--flavor=dev',
      ]);
      expect(
        eqArg,
        allOf(contains(seed), endsWith('$_appDefines --machine --flavor=dev')),
      );
      expect('--flavor'.allMatches(eqArg), hasLength(1));
    });

    test('attach omits --flavor, notes the limitation, and starts from the seed', () async {
      if (File(_log).existsSync()) File(_log).deleteSync();
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[
          'attach',
          '--machine',
          '--bazel-target=//:app',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout_attach').openWrite(),
        error: err,
      );
      expect(code, 0);
      final String line = log().firstWhere(
        (String l) => l.startsWith('flutter '),
      );
      expect(
        line,
        'flutter attach --target lib/main.dart $seed$ws/.dart_tool/flutter_dev/seed.dill $_appDefines --machine',
      );
      expect(
        err.toString(),
        allOf(contains('flutter attach'), contains('default-flavor')),
      );

      // Matching --flavor on attach is accepted, stripped from stock args, and keeps the seed.
      for (final flavorFlag in <List<String>>[
        <String>['--flavor', 'dev'],
        <String>['--flavor=dev'],
      ]) {
        File(_log).deleteSync();
        final err2 = StringBuffer();
        final int code2 = await flutterDev(
          <String>[
            'attach',
            '--machine',
            ...flavorFlag,
            '--bazel-target=//:app',
            '--bazel-no-restart',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_attach2').openWrite(),
          error: err2,
        );
        expect(code2, 0, reason: '$flavorFlag');
        final String line2 = log().firstWhere(
          (String l) => l.startsWith('flutter '),
        );
        expect(line2, isNot(contains('--flavor')), reason: '$flavorFlag');
        expect(line2, contains(seed), reason: '$flavorFlag');
      }
    });

    test("run gets the app's version and keeps the seed; attach has no option for it", () async {
      const st = 'bazel-out/k8-dbg-ST-1/bin';
      final record = File('$execRoot/$st/app_flutter.flutter_stock_dev.json');
      record.writeAsStringSync(
        jsonEncode(<String, Object?>{
          ...jsonDecode(record.readAsStringSync()) as Map<String, Object?>,
          'versionFile': '$st/app_flutter.version.json',
        }),
      );
      _write(
        '$execRoot/$st/app_flutter.version.json',
        '{"build_name":"7.8.9","build_number":"42"}',
      );
      expect(
        await flutterLine(<String>['run', '--machine']),
        allOf(
          contains(seed),
          endsWith(
            '$_appDefines --extra-front-end-options=-DFLUTTER_BUILD_NAME=7.8.9 '
            '--extra-front-end-options=-DFLUTTER_BUILD_NUMBER=42 --machine',
          ),
        ),
      );
      final err = StringBuffer();
      expect(
        await flutterLine(<String>['attach', '--machine'], err: err),
        endsWith('$_appDefines --machine'),
      );
      expect(
        "and not the target's, 7.8.9+42: stock `flutter attach`".allMatches(
          err.toString(),
        ),
        hasLength(1),
      );
    });

    test("none with a defines file of the user's, and no seed", () async {
      expect(
        await flutterLine(<String>[
          'run',
          '--machine',
          '--dart-define-from-file=env.json',
        ]),
        allOf(isNot(contains('--dart-define=')), isNot(contains(seed))),
      );
    });

    test(
      'a command line that names its own seed, or another mode, gets no seed',
      () async {
        expect(
          await flutterLine(<String>[
            'run',
            '--machine',
            '--initialize-from-dill=mine.dill',
          ]),
          allOf(
            isNot(contains('flutter_dev/seed.dill')),
            endsWith('$_appDefines --machine --initialize-from-dill=mine.dill'),
          ),
        );
        expect(
          await flutterLine(<String>['run', '--machine', '--profile']),
          allOf(
            isNot(contains(seed)),
            endsWith('--flavor dev $_appDefines --machine --profile'),
          ),
        );
      },
    );
  });

  group("the app's main is the stock tool's --target", () {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';
    const dev = '--target lib/main_dev.dart';

    void record(String? main) {
      final f = File('$execRoot/$st/app_flutter.flutter_stock_dev.json');
      final json = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      if (main == null) {
        json.remove('main');
      } else {
        json['main'] = main;
      }
      f.writeAsStringSync(jsonEncode(json));
    }

    void builds(List<String> files) {
      appGroups[('//:app', 'default')] = files;
      _write('${tmp.path}/bep_app.json', _events(appGroups));
    }

    /// The exit code, and the stock tool's command line if it ran.
    Future<(int, String?)> stock(
      List<String> args, {
      Map<String, String>? environment,
    }) async {
      if (File(_log).existsSync()) File(_log).deleteSync();
      final int code = await flutterDev(
        <String>[...args, '--bazel-target=//:app', '--bazel-no-restart'],
        self: '${tmp.path}/flutter_dev',
        environment: environment ?? env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
      );
      final Iterable<String> lines = log().where(
        (String l) => l.startsWith('flutter '),
      );
      return (code, lines.isEmpty ? null : lines.first);
    }

    // The issue's app: its main is lib/main_dev.dart, and there is no lib/main.dart.
    setUp(() {
      record('lib/main_dev.dart');
      _write('$ws/lib/main_dev.dart', 'void main() {}\n');
      File('$ws/lib/main.dart').deleteSync();
    });

    /// Each way the tool hands the app over: what the build gives, and the stock command line.
    final cases = <String, (void Function(), List<String>)>{
      'Android (.apk)': (
        () {},
        <String>['run', '--machine', '-d', 'emulator-5554'],
      ),
      'iOS (.ipa)': (
        () {
          _writeZip('$execRoot/$top/app.ipa', <String, List<int>>{
            'Payload/app.app/Info.plist': utf8.encode('<plist/>'),
          });
          builds(<String>['$top/app.ipa']);
        },
        <String>['run', '--machine', '-d', 'iPhone'],
      ),
      'macOS (.zip)': (
        () {
          _write('$execRoot/$top/app.zip', 'zip');
          builds(<String>['$top/app.zip']);
        },
        <String>['run', '--machine', '-d', 'macos'],
      ),
      'Linux (an executable)': (
        () {
          _write('$execRoot/$top/app', '', executable: true);
          builds(<String>['$top/app']);
        },
        <String>['run', '--machine', '-d', 'linux'],
      ),
      'Windows (.exe)': (
        () {
          _write('$execRoot/$top/app.exe', '');
          builds(<String>['$top/app.exe']);
        },
        <String>['run', '--machine', '-d', 'windows'],
      ),
      'the web': (() {}, <String>['run', '--machine', '-d', 'chrome']),
      'attach': (() {}, <String>['attach', '--machine']),
    };
    cases.forEach((
      String platform,
      (void Function(), List<String>) c,
    ) {
      test(platform, () async {
        c.$1();
        final (int code, String? line) = await stock(c.$2);
        expect(code, 0);
        expect(line, contains('$dev '));
        expect('--target'.allMatches(line!), hasLength(1));
      });
    });

    // `plutil` reads the plist, so only a Mac knows; only a Mac runs iOS apps.
    test(
      'an app for the simulator is not handed over for a real iPhone',
      () async {
        _writeZip('$execRoot/$top/app.ipa', <String, List<int>>{
          'Payload/app.app/Info.plist': utf8.encode(
            '''
<?xml version="1.0"?>
<plist version="1.0"><dict><key>DTPlatformName</key><string>iphonesimulator</string></dict></plist>''',
          ),
        });
        builds(<String>['$top/app.ipa']);
        final (int phone, String? line) = await stock(<String>[
          'run',
          '-d',
          '00008110-0123456789ABCDEF',
        ]);
        expect(phone, 64);
        expect(line, isNull);
        final (int named, String? handed) = await stock(<String>[
          'run',
          '-d',
          'iPhone',
        ]);
        expect(named, 0);
        expect(handed, isNotNull);
      },
      testOn: 'mac-os',
    );

    test(
      'the run in a terminal, which restarts the app, gets it too',
      () async {
        final int code = await flutterDev(
          <String>['run', '--bazel-target=//:app'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
        );
        expect(code, 0);
        expect(
          log().firstWhere((String l) => l.startsWith('flutter ')),
          contains('$dev '),
        );
      },
    );

    test("the user's --target naming that file, in any spelling, goes as given, once", () async {
      for (final given in <List<String>>[
        <String>['-t', 'lib/main_dev.dart'],
        <String>['-tlib/main_dev.dart'],
        <String>['--target', './lib/../lib/main_dev.dart'],
        <String>['--target=$ws/lib/main_dev.dart'],
      ]) {
        final (int code, String? line) = await stock(<String>[
          'run',
          '--machine',
          ...given,
        ]);
        expect(code, 0, reason: '$given');
        expect(line, endsWith('--machine ${given.join(' ')}'));
        expect('main_dev.dart'.allMatches(line!), hasLength(1));
      }
    });

    test(
      'a --target naming another file stops before the stock tool, naming both',
      () async {
        _write('$ws/lib/main.dart', 'void main() {}\n');
        final (int code, String? line) = await stock(<String>[
          'run',
          '--machine',
          '-t',
          'lib/main.dart',
        ]);
        expect(code, 64);
        expect(line, isNull);
      },
    );

    test(
      'a project in a subdirectory gets the path from its own directory',
      () async {
        _write('$ws/app/pubspec.yaml', 'name: counter\n');
        _write('$ws/app/lib/main_dev.dart', 'void main() {}\n');
        record('app/lib/main_dev.dart');
        final (int code, String? line) = await stock(
          <String>['run', '--machine'],
          environment: env()..['BUILD_WORKING_DIRECTORY'] = '$ws/app',
        );
        expect(code, 0);
        expect(line, contains('$dev '));
      },
    );

    test('a main outside the project stops before the stock tool', () async {
      _write('$ws/app/pubspec.yaml', 'name: counter\n');
      final (int code, String? line) = await stock(
        <String>['run', '--machine'],
        environment: env()..['BUILD_WORKING_DIRECTORY'] = '$ws/app',
      );
      expect(code, 64);
      expect(line, isNull);
    });

    test(
      'a generated main is linked at its source path, and is the --target',
      () async {
        record('lib/main_gen.dart');
        _write(
          '$execRoot/$st/app_flutter.flutter_stock_dev_generated.json',
          jsonEncode(<String, Object?>{
            'sources': <String, Object?>{
              'lib/l10n/x.dart': '@@//:l10n',
              'lib/main_gen.dart': '@@//:main_gen',
            },
          }),
        );
        _write('$execRoot/$st/lib/main_gen.dart', 'void main() {}\n');
        _write('$execRoot/$top/lib/main_gen.dart', 'void main() {}\n');
        appGroups[('//:app', 'flutter_stock_dev_generated')]!.add(
          '$st/lib/main_gen.dart',
        );
        builds(appGroups[('//:app', 'default')]!);
        _write(
          '${tmp.path}/bep_gen.json',
          _events(<(String, String), List<String>>{
            ('//:l10n', 'default'): <String>['$top/lib/l10n/x.dart'],
            ('//:main_gen', 'default'): <String>['$top/lib/main_gen.dart'],
          }),
        );
        final (int code, String? line) = await stock(<String>[
          'run',
          '--machine',
        ]);
        expect(code, 0);
        expect(line, contains('--target lib/main_gen.dart '));
        expect(
          Link('$ws/lib/main_gen.dart').targetSync(),
          '$execRoot/$top/lib/main_gen.dart',
        );
      },
    );

    test('a record that names no main gives no --target', () async {
      record(null);
      final (int code, String? line) = await stock(<String>[
        'run',
        '--machine',
      ]);
      expect(code, 0);
      expect(line, isNot(contains('--target')));
    });

    test('ide: the launch configurations start from it', () async {
      final self = '${tmp.path}/flutter_dev';
      _write(self, '#!/bin/sh\n', executable: true);
      expect(
        await flutterDev(
          <String>['ide', '--bazel-target=//:app'],
          self: self,
          environment: env(),
        ),
        0,
      );
      final launch = jsonDecode(
        File('$ws/.vscode/launch.json').readAsStringSync(),
      ) as Map<String, Object?>;
      expect(
        (launch['configurations']! as List<Object?>).map(
          (Object? c) => (c! as Map<String, Object?>)['program'],
        ),
        <String>['lib/main_dev.dart', 'lib/main_dev.dart', 'lib/main_dev.dart'],
      );
      expect(
        File('$ws/.run/flutter_dev_app.run.xml').readAsStringSync(),
        contains(r'value="$PROJECT_DIR$/lib/main_dev.dart"'),
      );
    });
  });

  group('the mode of a debug session', () {
    Future<_Session> session([List<String> args = const <String>[]]) async {
      final asked = File('${tmp.path}/asked');
      for (final f in <File>[File(_log), asked]) {
        if (f.existsSync()) f.deleteSync();
      }
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-no-restart',
          '--bazel-target=//:app',
          ...args,
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
        error: err,
      );
      expect(code, 0);
      String own(String line) => line
          .split(' -- ')
          .first
          .split(' ')
          .skip(line.startsWith('bazel ') ? 2 : 1)
          .where(
            (String a) => !a.startsWith(
              RegExp('--(aspects|output_groups|build_event_json_file)='),
            ),
          )
          .join(' ');
      return (
        builds: <String>[
          for (final l in log())
            if (l.startsWith('bazel build ')) own(l),
        ],
        asked: <String>[
          if (asked.existsSync()) ...asked.readAsLinesSync().map(own),
        ],
        err: '$err',
      );
    }

    void mode(String words) => _write('$execRoot/mode', words);

    test('names no mode where a plain build is a debug build', () async {
      final _Session s = await session(<String>['--bazel-arg=--config=x']);
      // The app, then the generator that was not known yet.
      expect(s.builds, <String>['--config=x', '--config=x']);
      expect(s.asked, <String>['--config=x']);
      expect(s.err, isNot(contains('warning')));
    });

    test(
      'says -c dbg, after the arguments of the user, where a plain build is a '
      'release',
      () async {
        mode('release\n\n');
        final _Session s = await session(<String>['--bazel-arg=--config=x']);
        expect(s.asked, <String>['--config=x']);
        expect(s.builds, everyElement('--config=x -c dbg'));
      },
    );

    test(
      'remembers a release until the arguments or .bazelrc change',
      () async {
        mode('release\n\n');
        expect((await session()).asked, hasLength(1));
        mode('debug\n\n');
        final _Session same = await session();
        expect(same.asked, isEmpty);
        expect(same.builds, <String>['-c dbg']);
        _write('$ws/.bazelrc', '');
        expect((await session()).builds, <String>['']);
        expect((await session()).asked, hasLength(1));
      },
    );

    test('says -c dbg for a real iPhone, but not on another device', () async {
      mode('debug\niphone\n');
      expect(
        (await session(<String>['-d', 'linux'])).builds,
        everyElement(''),
      );
      expect((await session()).builds, <String>['-c dbg']);
    });

    test('remembers the iPhone, for its arguments and not for another '
        'device', () async {
      mode('debug\niphone\n');
      expect((await session()).asked, hasLength(1));
      final _Session same = await session();
      expect(same.asked, isEmpty);
      expect(same.builds, <String>['-c dbg']);
      mode('debug\n\n');
      const simulator = '--ios_multi_cpus=sim_arm64';
      final _Session sim = await session(<String>['--bazel-arg=$simulator']);
      expect(sim.asked, <String>[simulator]);
      expect(sim.builds, everyElement(simulator));
      final _Session desktop = await session(<String>['-d', 'linux']);
      expect(desktop.asked, hasLength(1));
      expect(desktop.builds, everyElement(''));
    });

    test(
      'says -c dbg when Bazel leaves the question out, and asks again',
      () async {
        mode('');
        for (var i = 0; i < 2; i++) {
          final _Session s = await session();
          expect(s.asked, hasLength(1));
          expect(s.builds, everyElement('-c dbg'));
        }
      },
    );

    test('takes the mode of --bazel-arg, and asks nothing for it or for a '
        'release', () async {
      const own = '--compilation_mode=dbg';
      final _Session dbg = await session(<String>['--bazel-arg=$own']);
      expect(dbg.builds, everyElement(own));
      expect(dbg.asked, isEmpty);
      final _Session release = await session(<String>['--release']);
      expect(release.builds, everyElement('-c opt'));
      expect(release.asked, isEmpty);
    });

    test('warns when the app is not a debug build after all', () async {
      final info = File(
        '$execRoot/bazel-out/k8-dbg-ST-1/bin/app_flutter.flutter_stock_dev.json',
      );
      final json = jsonDecode(info.readAsStringSync()) as Map<String, Object?>;
      info.writeAsStringSync(
        jsonEncode(<String, Object?>{...json, 'debug': false}),
      );
      expect(
        (await session()).err,
        contains('warning: //:app_flutter is not a debug build'),
      );
      expect(
        (await session(<String>['--release'])).err,
        isNot(contains('is not a debug build')),
      );
    });
  });

  test(
    "a failed build stops with Bazel's exit code, before the stock tool",
    () async {
      _write('${tmp.path}/bazel_fails', '');
      final int code = await flutterDev(
        <String>['run', '--bazel-target=//:app'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
      );
      expect(code, 3);
      expect(log().where((String l) => l.startsWith('flutter ')), isEmpty);
    },
  );

  test('another stock version is refused unless allowed', () async {
    _write(
      '$sdk/bin/cache/flutter.version.json',
      jsonEncode(<String, Object?>{'flutterVersion': '3.44.0'}),
    );
    expect(
      await flutterDev(
        <String>['run', '--bazel-target=//:app'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
      ),
      64,
    );
    expect(log().where((String l) => l.startsWith('flutter ')), isEmpty);
  });

  test('no target, or no pubspec, is a usage error', () async {
    expect(
      await flutterDev(
        <String>['run'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
      ),
      64,
    );
    expect(
      await flutterDev(
        <String>['run', '--bazel-target=//:app'],
        self: '${tmp.path}/flutter_dev',
        environment: env()..['BUILD_WORKING_DIRECTORY'] = tmp.path,
      ),
      64,
    );
  });

  test('ide: the tool copied to a stable path, launch configurations, and an SDK shim that passes through', () async {
    final self = '${tmp.path}/flutter_dev';
    _write(self, '#!/bin/sh\necho "self \$0 \$*" >> $_log\n', executable: true);
    final int code = await flutterDev(
      <String>['ide', '--bazel-target=//:app', '--bazel=${tmp.path}/bazel'],
      self: self,
      environment: env(),
    );
    expect(code, 0);
    final installed = '$ws/.dart_tool/flutter_dev/flutter_dev';
    expect(File(installed).readAsStringSync(), File(self).readAsStringSync());
    final launch = jsonDecode(
      File('$ws/.vscode/launch.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final List<Map<String, Object?>> configs =
        (launch['configurations']! as List<Object?>)
            .cast<Map<String, Object?>>();
    expect(configs.map((Map<String, Object?> c) => c['request']), <String>[
      'launch',
      'launch',
      'attach',
    ]);
    expect(configs[0]['name'], 'flutter_dev run //:app');
    expect(configs[1]['name'], 'flutter_dev run //:app (profile)');
    expect(configs[1]['flutterMode'], 'profile');
    expect(configs[2]['name'], 'flutter_dev attach //:app');
    expect(configs[0]['args'], <String>['--flavor', 'dev']);
    expect(configs[1]['args'], <String>['--flavor', 'dev']);
    expect(configs[2].containsKey('args'), isFalse);
    expect(
      configs.first['customTool'],
      r'${workspaceFolder}/.dart_tool/flutter_dev/flutter_dev',
    );
    expect(configs.first['toolArgs'], <String>[
      '--bazel=${tmp.path}/bazel',
      '--bazel-target=//:app',
    ]);
    final String runXml = File('$ws/.run/flutter_dev_app.run.xml')
        .readAsStringSync();
    expect(runXml, contains('FlutterRunConfigurationType'));
    expect(runXml, contains('--bazel-target=//:app --flavor dev'));
    final settings = jsonDecode(
      File('$ws/.vscode/settings.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(settings['dart.runPubGetOnPubspecChanges'], 'never');
    expect(settings['dart.flutterSdkPath'], sdk);
    expect(settings['files.watcherExclude'], <String, Object?>{
      '**/bazel-*/**': true,
    });
    expect(settings['search.exclude'], <String, Object?>{
      '**/bazel-*/**': true,
    });

    final shim = '$ws/.dart_tool/flutter_dev/sdk';
    expect(Link('$shim/bin/cache').targetSync(), '$sdk/bin/cache');
    final shimCfg = jsonDecode(
      File('$shim/bin/flutter_dev_shim.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect(shimCfg['flags'], <String>['--bazel=${tmp.path}/bazel']);
    // The shim's flutter is this tool; run as the shim, a stock command goes to the real SDK.
    final int passed = await flutterDev(
      <String>['--version', '--machine'],
      self: '$shim/bin/flutter',
      environment: const <String, String>{},
    );
    expect(passed, 0);
    expect(log().last, 'flutter --version --machine');
  });

  test('ide: multi-target flavors, --all discovery, JSONC merge, target removal, and malformed JSON fail-loud', () async {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    _write('$ws/lib/main_a.dart', 'void main() {}\n');
    _write('$ws/lib/main_b.dart', 'void main() {}\n');
    _write(
      '$execRoot/$st/app_a.flutter_stock_dev.json',
      jsonEncode(<String, Object?>{
        'flutterVersion': '3.47.7',
        'label': '@@//apps/a:app',
        'main': 'lib/main_a.dart',
        'package': 'counter',
        'packageConfig': '$st/app_flutter.package_config.json',
        'defines': <String>['FLUTTER_APP_FLAVOR=dev'],
      }),
    );
    _write(
      '$execRoot/$st/app_b.flutter_stock_dev.json',
      jsonEncode(<String, Object?>{
        'flutterVersion': '3.47.7',
        'label': '@@//apps/b:app',
        'main': 'lib/main_b.dart',
        'package': 'counter',
        'packageConfig': '$st/app_flutter.package_config.json',
        'defines': <String>['FLUTTER_APP_FLAVOR=prod'],
      }),
    );
    final String multiBep = _events(<(String, String), List<String>>{
      ('//apps/a:app', 'flutter_stock_dev'): <String>[
        '$st/app_a.flutter_stock_dev.json',
        '$st/app_flutter.package_config.json',
      ],
      ('//apps/b:app', 'flutter_stock_dev'): <String>[
        '$st/app_b.flutter_stock_dev.json',
        '$st/app_flutter.package_config.json',
      ],
    });
    _write('${tmp.path}/bep_multi.json', multiBep);
    _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
if [ "\$1" = "query" ]; then
  echo "${Platform.isMacOS ? 'macos_application' : 'flutter_linux_bundle_rule'} rule //apps/a:app"
  echo "rdf_apk rule //apps/b:app"
  echo "rdf_apk rule //apps/b:app_seed"
  exit 0
fi
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
cp ${tmp.path}/bep_multi.json "\$out"
''', executable: true);

    const existingLaunch = '''
{
  // Keep user launch comment intact
  "version": "0.2.0",
  "configurations": [
    {
      "name": "Custom",
      "type": "dart",
      "request": "launch"
    }
  ]
}
''';
    _write('$ws/.vscode/launch.json', existingLaunch);
    const existingSettings = '''
{
  // Keep user SDK override
  "dart.flutterSdkPath": "/custom/sdk"
}
''';
    _write('$ws/.vscode/settings.json', existingSettings);

    final self = '${tmp.path}/flutter_dev';
    _write(self, '#!/bin/sh\n', executable: true);
    final errs = StringBuffer();
    final int code = await flutterDev(
      <String>['ide', '--all'],
      self: self,
      environment: env(),
      error: errs,
    );
    expect(code, 0, reason: errs.toString());
    expect(File('$ws/WORKSPACE').existsSync(), isFalse);
    expect(File('$ws/WORKSPACE.bazel').existsSync(), isFalse);

    final String launchText = File('$ws/.vscode/launch.json')
        .readAsStringSync();
    expect(launchText, contains('// Keep user launch comment intact'));
    expect(launchText, contains('"name": "Custom"'));
    expect(launchText, contains('"flutter_dev run //apps/a:app"'));
    expect(launchText, contains('"flutter_dev run //apps/a:app (profile)"'));
    expect(launchText, contains('"flutter_dev run //apps/b:app"'));
    expect(launchText, contains('"flutter_dev run //apps/b:app (profile)"'));
    expect(launchText, contains('"program": "lib/main_a.dart"'));
    expect(launchText, contains('"program": "lib/main_b.dart"'));
    expect(launchText, contains('"--flavor",\n        "dev"'));
    expect(launchText, contains('"--flavor",\n        "prod"'));
    expect(
      File('$ws/.run/flutter_dev_apps_a_app.run.xml').readAsStringSync(),
      contains('--bazel-target=//apps/a:app --flavor dev'),
    );
    expect(
      File('$ws/.run/flutter_dev_apps_b_app.run.xml').readAsStringSync(),
      contains('--bazel-target=//apps/b:app --flavor prod'),
    );

    final String settingsText = File('$ws/.vscode/settings.json')
        .readAsStringSync();
    expect(settingsText, contains('// Keep user SDK override'));
    expect(settingsText, contains('"dart.flutterSdkPath": "/custom/sdk"'));
    expect(settingsText, contains('"dart.runPubGetOnPubspecChanges": "never"'));
    expect(settingsText, isNot(contains(sdk)));

    // Second identical run changes nothing.
    expect(
      await flutterDev(
        <String>['ide', '--all'],
        self: self,
        environment: env(),
      ),
      0,
    );
    expect(File('$ws/.vscode/launch.json').readAsStringSync(), launchText);
    expect(File('$ws/.vscode/settings.json').readAsStringSync(), settingsText);

    // Removing //apps/b:app removes its launch.json entries and .run/*.run.xml, preserving user config.
    expect(
      await flutterDev(
        <String>['ide', '--bazel-target=//apps/a:app'],
        self: self,
        environment: env(),
      ),
      0,
    );
    final String narrowedLaunch = File('$ws/.vscode/launch.json')
        .readAsStringSync();
    expect(narrowedLaunch, contains('"name": "Custom"'));
    expect(narrowedLaunch, contains('"flutter_dev run //apps/a:app"'));
    expect(narrowedLaunch, isNot(contains('//apps/b:app')));
    expect(
      File('$ws/.run/flutter_dev_apps_b_app.run.xml').existsSync(),
      isFalse,
    );
    expect(
      File('$ws/.run/flutter_dev_apps_a_app.run.xml').existsSync(),
      isTrue,
    );

    // Malformed launch.json fails loudly without modifying the file.
    const brokenLaunch = '{ "configurations": [ ';
    _write('$ws/.vscode/launch.json', brokenLaunch);
    final badLaunchErr = StringBuffer();
    expect(
      await flutterDev(
        <String>['ide', '--bazel-target=//apps/a:app'],
        self: self,
        environment: env(),
        error: badLaunchErr,
      ),
      64,
    );
    expect(badLaunchErr.toString(), contains('launch.json'));
    expect(File('$ws/.vscode/launch.json').readAsStringSync(), brokenLaunch);

    // Malformed settings.json fails loudly without modifying the file.
    _write('$ws/.vscode/launch.json', narrowedLaunch);
    const brokenSettings = '{ "dart.flutterSdkPath": ';
    _write('$ws/.vscode/settings.json', brokenSettings);
    final badSettingsErr = StringBuffer();
    expect(
      await flutterDev(
        <String>['ide', '--bazel-target=//apps/a:app'],
        self: self,
        environment: env(),
        error: badSettingsErr,
      ),
      64,
    );
    expect(badSettingsErr.toString(), contains('settings.json'));
    expect(
      File('$ws/.vscode/settings.json').readAsStringSync(),
      brokenSettings,
    );
  });

  group('ide with an app that Bazel cannot analyse', () {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    late String self;

    /// The configurations of the IDE, after a build whose events are [events].
    Future<_Ide> ide(
      List<String> arguments,
      List<String> events,
    ) async {
      _write('${tmp.path}/bep_all.json', events.join('\n'));
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>['ide', ...arguments],
        self: self,
        environment: env(),
        error: err,
      );
      final launch = File('$ws/.vscode/launch.json');
      return (
        code: code,
        err: err.toString(),
        apps: <String>[
          if (launch.existsSync())
            for (final RegExpMatch m in RegExp(
              r'"flutter_dev run (\S+)"',
            ).allMatches(launch.readAsStringSync()))
              m[1]!,
        ],
      );
    }

    /// The events of a build that makes [app].
    List<String> built(String app) => <String>[
      _events(<(String, String), List<String>>{
        (app, 'flutter_stock_dev'): <String>[
          '$st/app.flutter_stock_dev.json',
          '$st/app_flutter.package_config.json',
        ],
      }),
    ];

    List<String> noProfile() => _leftOut(
      '//:phone',
      '//device:profile',
      "no such package 'device': BUILD file not found in any of the following directories. "
          'Add a BUILD file to a directory to mark it as a package.\n - device',
    );

    setUp(() {
      self = '${tmp.path}/flutter_dev';
      _write(self, '#!/bin/sh\n', executable: true);
      _write(
        '$execRoot/$st/app.flutter_stock_dev.json',
        jsonEncode(<String, Object?>{
          'flutterVersion': '3.47.7',
          'label': '@@//:app',
          'main': 'lib/main.dart',
          'package': 'counter',
          'packageConfig': '$st/app_flutter.package_config.json',
        }),
      );
      _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
if [ "\$1" = "query" ]; then
  echo "flutter_web_bundle rule //:app"
  echo "flutter_web_bundle rule //:phone"
  exit 0
fi
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#*=}";; esac; done
cp ${tmp.path}/bep_all.json "\$out"
grep -q '"aborted"' "\$out" && exit 1
exit 0
''', executable: true);
    });

    List<String> builds() => <String>[
      for (final String line in log())
        if (line.startsWith('bazel build')) line,
    ];

    test('--all writes the others, from one build', () async {
      final _Ide result = await ide(
        <String>['--all'],
        <String>[
          ...built('//:app'),
          ...noProfile(),
        ],
      );
      expect(result.code, 0, reason: result.err);
      expect(result.apps, <String>['//:app']);
      expect(
        const LineSplitter().convert(result.err),
        contains(
          "flutter_dev: left out //:phone: no such package 'device': BUILD file not found in any "
          'of the following directories. Add a BUILD file to a directory to mark it as a package. - device. '
          'To see it alone: flutter_dev ide --bazel-target=//:phone',
        ),
      );
      expect(builds(), hasLength(1));
    });

    test('--all names what a rule says', () async {
      final _Ide result = await ide(
        <String>['--all'],
        <String>[
          ...built('//:app'),
          ..._leftOut(
            '//:phone',
            '//:phone_app',
            'in ios_application rule //:phone_app: \nTraceback (most recent call last):\n'
                '\tFile "/x/ios_rules.bzl", line 2, column 26, in _impl\n\t\tfail("...")\n'
                'Error in fail: ERROR: In @@//:phone_app:\nBuilding for device, but no provisioning_profile attribute was set.',
          ),
        ],
      );
      expect(result.code, 0, reason: result.err);
      expect(
        result.err,
        contains(
          'left out //:phone: ERROR: In @@//:phone_app: Building for device, but no provisioning_profile attribute was set. To see',
        ),
      );
    });

    test('--all fails when no app is left', () async {
      final _Ide result = await ide(
        <String>['--all'],
        <String>[
          jsonEncode(<String, Object?>{
            'id': {'workspace': <String, Object?>{}},
            'workspaceInfo': {'localExecRoot': execRoot},
          }),
          ...noProfile(),
          ..._leftOut('//:app', '//:app', 'no'),
        ],
      );
      expect(result.code, 1, reason: result.err);
      expect(result.err, contains('left out //:app: no. '));
      expect(result.apps, isEmpty);
    });

    test('--all fails when an app does not build', () async {
      final _Ide result = await ide(
        <String>['--all'],
        <String>[
          ...built('//:app'),
          ...noProfile(),
          jsonEncode(<String, Object?>{
            'id': {
              'targetCompleted': {'label': '//:web'},
            },
            'completed': {
              'failureDetail': {'message': 'bash failed'},
            },
          }),
        ],
      );
      expect(result.code, 1, reason: result.err);
      expect(result.apps, isEmpty);
    });

    test('--bazel-target fails', () async {
      final _Ide result = await ide(
        <String>[
          '--bazel-target=//:app',
          '--bazel-target=//:phone',
        ],
        <String>[...built('//:app'), ...noProfile()],
      );
      expect(result.code, 1, reason: result.err);
      expect(result.apps, isEmpty);
      expect(builds().single, isNot(contains('--keep_going')));
    });
  });

  test(
    'web-server: includes pub_packages entries without clobbering deps or duplicating dev_dependencies',
    () async {
      const st = 'bazel-out/k8-dbg-ST-1/bin';
      _write(
        '$ws/pubspec.yaml',
        'name: counter\n'
            'dependencies:\n'
            '  flutter:\n'
            '    sdk: flutter\n'
            '  cupertino_icons: ^1.0.8\n'
            'dev_dependencies:\n'
            '  flutter_test:\n'
            '    sdk: flutter\n',
      );
      _write(
        '$execRoot/$st/app_flutter.flutter_stock_dev_pub_packages.jsonl',
        <String>[
          // Must not overwrite `counter` from app.package_config.json.
          jsonEncode(<String, Object?>{
            'name': 'counter',
            'root': 'external/stale__counter',
            'languageVersion': '3.0',
          }),
          // Package only named in pubspec (absent from BUILD deps).
          jsonEncode(<String, Object?>{
            'name': 'cupertino_icons',
            'root': 'external/hub__cupertino_icons',
            'languageVersion': '3.1',
          }),
          // Shared with dev_dependencies closure: pub_packages must win.
          jsonEncode(<String, Object?>{
            'name': 'meta',
            'root': 'external/hub__meta_main',
            'languageVersion': '3.5',
          }),
          // Duplicate line inside pub_packages: first entry wins.
          jsonEncode(<String, Object?>{
            'name': 'cupertino_icons',
            'root': 'external/hub__cupertino_icons_dup',
            'languageVersion': '3.2',
          }),
        ].join('\n'),
      );
      final recordFile = File(
        '$execRoot/$st/app_flutter.flutter_stock_dev.json',
      );
      final record =
          jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
      record['pubPackagesFile'] =
          '$st/app_flutter.flutter_stock_dev_pub_packages.jsonl';
      recordFile.writeAsStringSync(jsonEncode(record));

      appGroups[('//:app', 'flutter_stock_dev')]!.add(
        '$st/app_flutter.flutter_stock_dev_pub_packages.jsonl',
      );
      _write('${tmp.path}/bep_app.json', _events(appGroups));

      _write(
        '$execRoot/$st/flutter_test.flutter_stock_dev_packages.json',
        jsonEncode(<String, Object?>{
          'packages': <Object?>[
            <String, Object?>{
              'name': 'flutter_test',
              'root': 'external/hub__flutter_test',
              'languageVersion': '3.8',
            },
            <String, Object?>{
              'name': 'meta',
              'root': 'external/hub__meta_dev',
              'languageVersion': '3.4',
            },
          ],
        }),
      );
      Directory('${tmp.path}/ob/external/hub__flutter_test')
          .createSync(recursive: true);
      Directory('${tmp.path}/ob/external/hub__meta_dev')
          .createSync(recursive: true);
      _write(
        '${tmp.path}/bep_dev.json',
        _events(<(String, String), List<String>>{
          ('@@hub//:flutter_test', 'flutter_stock_dev_packages'): <String>[
            '$st/flutter_test.flutter_stock_dev_packages.json',
          ],
        }),
      );
      _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
case "\$*" in
  *flutter_stock_dev_packages*) cp ${tmp.path}/bep_dev.json "\$out";;
  *--aspects*) cp ${tmp.path}/bep_app.json "\$out";;
  *) cp ${tmp.path}/bep_gen.json "\$out";;
esac
''', executable: true);

      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'web-server',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
      );
      expect(code, 0);

      final config = jsonDecode(
        File('$ws/.dart_tool/package_config.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final List<Map<String, Object?>> packages =
          (config['packages']! as List<Object?>).cast<Map<String, Object?>>();
      final List<String> names = packages
          .map((Map<String, Object?> p) => p['name']! as String)
          .toList();
      expect(
        names.toSet().length,
        names.length,
        reason: 'no duplicate packages',
      );

      final byName = <String, Map<String, Object?>>{
        for (final p in packages) p['name']! as String: p,
      };
      expect(
        byName['cupertino_icons']?['rootUri'],
        Uri.directory('${tmp.path}/ob/external/hub__cupertino_icons')
            .toString(),
      );
      expect(byName['cupertino_icons']?['languageVersion'], '3.1');
      expect(
        byName['counter']?['rootUri'],
        Uri.directory(ws).toString(),
        reason: 'deps closure package_config must not be clobbered',
      );
      expect(
        byName['meta']?['rootUri'],
        Uri.directory('${tmp.path}/ob/external/hub__meta_main').toString(),
        reason: 'pub_packages must win over dev_dependencies',
      );
      expect(
        byName['flutter_test']?['rootUri'],
        Uri.directory('${tmp.path}/ob/external/hub__flutter_test').toString(),
      );

      final graph = jsonDecode(
        File('$ws/.dart_tool/package_graph.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final rootGraph =
          (graph['packages']! as List<Object?>).first! as Map<String, Object?>;
      expect(rootGraph['dependencies'], contains('cupertino_icons'));
      expect(rootGraph['devDependencies'], <String>['flutter_test']);
    },
  );

  test('desktop: includes pub_packages entries and keeps seed.dill', () async {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';
    _write('$execRoot/$top/app', '', executable: true);
    appGroups[('//:app', 'default')] = <String>['$top/app'];
    _write(
      '$execRoot/$st/app_flutter.flutter_stock_dev_pub_packages.jsonl',
      jsonEncode(<String, Object?>{
        'name': 'cupertino_icons',
        'root': 'external/hub__cupertino_icons',
        'languageVersion': '3.1',
      }),
    );
    final recordFile = File('$execRoot/$st/app_flutter.flutter_stock_dev.json');
    final record =
        jsonDecode(recordFile.readAsStringSync()) as Map<String, Object?>;
    record['pubPackagesFile'] =
        '$st/app_flutter.flutter_stock_dev_pub_packages.jsonl';
    recordFile.writeAsStringSync(jsonEncode(record));
    appGroups[('//:app', 'flutter_stock_dev')]!.add(
      '$st/app_flutter.flutter_stock_dev_pub_packages.jsonl',
    );
    _write('${tmp.path}/bep_app.json', _events(appGroups));

    final int code = await flutterDev(
      <String>[
        'run',
        '--machine',
        '--bazel-target=//:app',
        '-d',
        'linux',
      ],
      self: '${tmp.path}/flutter_dev',
      environment: env(),
      input: const Stream<List<int>>.empty(),
      output: File('${tmp.path}/stdout').openWrite(),
    );
    expect(code, 0);
    expect(
      log().firstWhere((String l) => l.startsWith('flutter ')),
      allOf(
        contains('--use-application-binary $execRoot/$top/app'),
        contains('--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill'),
      ),
    );
    final config = jsonDecode(
      File('$ws/.dart_tool/package_config.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final List<String> names = (config['packages']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((Map<String, Object?> p) => p['name']! as String)
        .toList();
    expect(names, contains('cupertino_icons'));
    expect(names.toSet().length, names.length);
  });

  group('desktop seed launch', () {
    const top = 'bazel-out/k8-dbg/bin';

    String makeLinuxBundle({String exeName = 'app'}) {
      final bundleDir = '$execRoot/$top/$exeName/$exeName';
      _write('$bundleDir/$exeName', 'elf-binary', executable: true);
      _write('$bundleDir/lib/libflutter_linux_gtk.so', 'engine');
      _write('$bundleDir/data/icudtl.dat', 'icu');
      _write('$bundleDir/data/flutter_assets/AssetManifest.bin', 'manifest');
      _write(
        '$bundleDir/data/flutter_assets/kernel_blob.bin',
        'bazel-kernel',
      );
      appGroups[('//:app', 'default')] = <String>[
        '$top/$exeName/$exeName/$exeName',
        '$top/$exeName/$exeName/lib/libflutter_linux_gtk.so',
        '$top/$exeName/$exeName/data/icudtl.dat',
        '$top/$exeName/$exeName/data/flutter_assets/AssetManifest.bin',
        '$top/$exeName/$exeName/data/flutter_assets/kernel_blob.bin',
      ];
      _write('${tmp.path}/bep_app.json', _events(appGroups));
      return bundleDir;
    }

    test(
      'run --machine on Linux desktop stages launch dir from seed.dill and skips hot restart',
      () async {
        final String bundleDir = makeLinuxBundle();
        final outFile = File('${tmp.path}/stdout_linux');
        final IOSink output = outFile.openWrite();
        final int code = await flutterDev(
          <String>['run', '--machine', '--bazel-target=//:app', '-d', 'linux'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: output,
        );
        await output.close();
        expect(code, 0);

        final launchRoot = '$ws/.dart_tool/flutter_dev/launch/$pid';
        final stagedExe = '$launchRoot/app';
        expect(
          FileSystemEntity.typeSync(stagedExe, followLinks: false),
          FileSystemEntityType.file,
        );
        expect(File(stagedExe).readAsStringSync(), 'elf-binary');
        expect(
          Link('$launchRoot/lib').targetSync(),
          '$bundleDir/lib',
        );
        expect(
          Link('$launchRoot/data/icudtl.dat').targetSync(),
          '$bundleDir/data/icudtl.dat',
        );
        expect(
          Link('$launchRoot/data/flutter_assets/AssetManifest.bin')
              .targetSync(),
          '$bundleDir/data/flutter_assets/AssetManifest.bin',
        );
        expect(
          Link('$launchRoot/data/flutter_assets/kernel_blob.bin').targetSync(),
          '$ws/.dart_tool/flutter_dev/seed.dill',
        );

        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          allOf(
            contains('--use-application-binary $stagedExe'),
            contains(
              '--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill',
            ),
          ),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          isEmpty,
          reason: 'seed launch skips post-launch hot restart',
        );
        expect(outFile.readAsLinesSync(), <String>[
          'Launching',
          '[{"event":"app.start","params":{"appId":"a1"}}]',
          '[{"event":"app.started","params":{"appId":"a1"}}]',
          '[{"id":"flutter_dev.restart","result":{"code":0,"message":""}}]',
          '[{"event":"app.stop","params":{"appId":"a1"}}]',
        ]);
        expect(
          lines.where((String l) => l.startsWith('request ')),
          <String>['request {}'],
        );
      },
    );

    test(
      'run in a terminal on Linux desktop skips --pid-file and SIGUSR2',
      () async {
        makeLinuxBundle();
        final int code = await flutterDev(
          <String>['run', '--bazel-target=//:app', '-d', 'linux'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
        );
        expect(code, 0);
        final String flutterLine = log().firstWhere(
          (String l) => l.startsWith('flutter '),
        );
        expect(
          flutterLine,
          contains(
            '--use-application-binary $ws/.dart_tool/flutter_dev/launch/$pid/app',
          ),
        );
        expect(flutterLine, isNot(contains('--pid-file')));
        expect(log(), isNot(contains('signal USR2')));
      },
    );

    test(
      'falls back to original binary and hot restart when seed.dill is unavailable',
      () async {
        final String bundleDir = makeLinuxBundle();
        final input = StreamController<List<int>>();
        final IOSink output = File('${tmp.path}/stdout_fallback').openWrite();
        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'linux',
            '--dart-define=APP_ENV=prod',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: input.stream,
          output: output,
        );
        await output.close();
        await input.close();
        expect(code, 0);
        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          allOf(
            contains('--use-application-binary $bundleDir/app'),
            isNot(contains('--initialize-from-dill')),
          ),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          hasLength(1),
        );
        expect(
          Directory('$ws/.dart_tool/flutter_dev/launch').existsSync(),
          isFalse,
        );
      },
    );

    test(
      '--bazel-no-restart on Linux desktop still launches from seed without restarting',
      () async {
        makeLinuxBundle();
        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'linux',
            '--bazel-no-restart',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_norestart').openWrite(),
        );
        expect(code, 0);
        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          contains(
            '--use-application-binary $ws/.dart_tool/flutter_dev/launch/$pid/app',
          ),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          isEmpty,
        );
      },
    );

    test(
      'Windows .exe bundle stages launch dir from seed.dill and skips hot restart',
      () async {
        final bundleDir = '$execRoot/$top/app/app';
        _write('$bundleDir/app.exe', 'pe-binary');
        _write('$bundleDir/flutter_windows.dll', 'dll');
        _write('$bundleDir/data/icudtl.dat', 'icu');
        _write(
          '$bundleDir/data/flutter_assets/kernel_blob.bin',
          'bazel-kernel',
        );
        appGroups[('//:app', 'default')] = <String>[
          '$top/app/app/app.exe',
          '$top/app/app/flutter_windows.dll',
          '$top/app/app/data/icudtl.dat',
          '$top/app/app/data/flutter_assets/kernel_blob.bin',
        ];
        _write('${tmp.path}/bep_app.json', _events(appGroups));

        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'windows',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_win').openWrite(),
        );
        expect(code, 0);

        final launchRoot = '$ws/.dart_tool/flutter_dev/launch/$pid';
        expect(
          FileSystemEntity.typeSync(
            '$launchRoot/app.exe',
            followLinks: false,
          ),
          FileSystemEntityType.file,
        );
        expect(
          Link('$launchRoot/flutter_windows.dll').targetSync(),
          '$bundleDir/flutter_windows.dll',
        );
        expect(
          Link('$launchRoot/data/flutter_assets/kernel_blob.bin').targetSync(),
          '$ws/.dart_tool/flutter_dev/seed.dill',
        );
        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          contains('--use-application-binary $launchRoot/app.exe'),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          isEmpty,
        );
      },
    );

    test(
      'macOS .zip keeps original binary and post-launch hot restart',
      () async {
        _write('$execRoot/$top/app.zip', 'zip');
        appGroups[('//:app', 'default')] = <String>['$top/app.zip'];
        _write('${tmp.path}/bep_app.json', _events(appGroups));

        final input = StreamController<List<int>>();
        final IOSink output = File('${tmp.path}/stdout_macos').openWrite();
        final int code = await flutterDev(
          <String>['run', '--machine', '--bazel-target=//:app', '-d', 'macos'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: input.stream,
          output: output,
        );
        await output.close();
        await input.close();
        expect(code, 0);
        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          contains('--use-application-binary $execRoot/$top/app.zip'),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          hasLength(1),
        );
      },
    );
  });

  group('desktop app binary lookup', () {
    const top = 'bazel-out/k8-dbg/bin';

    Future<(int, String, String?)> run(List<String> files) async {
      appGroups[('//:app', 'default')] = files;
      _write('${tmp.path}/bep_app.json', _events(appGroups));
      if (File(_log).existsSync()) File(_log).deleteSync();
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'linux',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout_desktop_lookup').openWrite(),
        error: err,
      );
      final List<String> lines = log()
          .where((String l) => l.startsWith('flutter '))
          .toList();
      return (code, err.toString(), lines.isEmpty ? null : lines.first);
    }

    test('app_name equal to the target name', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/app/app',
        '$top/app/app/lib/libflutter_linux_gtk.so',
      ]);
      expect(code, 0, reason: err);
      expect(
        line,
        contains('--use-application-binary $execRoot/$top/app/app/app'),
      );
    });

    test('app_name different from the target name', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/counter/counter',
        '$top/app/counter/lib/libflutter_linux_gtk.so',
        '$top/app/counter/data/icudtl.dat',
      ]);
      expect(code, 0, reason: err);
      expect(
        line,
        contains('--use-application-binary $execRoot/$top/app/counter/counter'),
      );
    });

    test('Windows .exe with another app_name', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/counter/counter.exe',
        '$top/app/counter/flutter_windows.dll',
      ]);
      expect(code, 0, reason: err);
      expect(
        line,
        contains(
          '--use-application-binary $execRoot/$top/app/counter/counter.exe',
        ),
      );
    });

    test('backslash paths', () async {
      final (int code, String err, String? line) = await run(<String>[
        r'bazel-out\k8-dbg\bin\app\counter\counter',
      ]);
      expect(code, 0, reason: err);
      expect(
        line,
        contains('--use-application-binary $execRoot/$top/app/counter/counter'),
      );
    });

    test('an asset that looks like the program is not taken', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/counter/data/flutter_assets/counter/counter',
        '$top/app/counter/data/flutter_assets/app/app',
        '$top/app/counter/counter',
      ]);
      expect(code, 0, reason: err);
      expect(
        line,
        contains('--use-application-binary $execRoot/$top/app/counter/counter'),
      );
      expect(line, isNot(contains('flutter_assets')));
    });

    test('only an asset that looks like the program fails', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/counter/data/flutter_assets/counter/counter',
        '$top/app/counter/data/flutter_assets/app/app',
      ]);
      expect(code, 64);
      expect(line, isNull);
      expect(err, contains('app_name'));
      expect(err, contains('data/flutter_assets/counter/counter'));
    });

    test('no program names the files and the expected layout', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/counter/lib/libapp.so',
        '$top/app/counter/data/icudtl.dat',
      ]);
      expect(code, 64);
      expect(line, isNull);
      expect(err, contains('built no app'));
      expect(err, contains('app_name'));
      expect(err, contains('lib/libapp.so'));
      expect(err, contains('data/icudtl.dat'));
    });

    test('several programs fail and name them', () async {
      final (int code, String err, String? line) = await run(<String>[
        '$top/app/first/first',
        '$top/app/second/second',
      ]);
      expect(code, 64);
      expect(line, isNull);
      expect(err, contains('more than one'));
      expect(err, contains('$top/app/first/first'));
      expect(err, contains('$top/app/second/second'));
    });
  });

  group('the reload compiler of the rules', () {
    const out = 'bazel-out/k8-dbg-ST-1/bin';
    const json = '$out/external/rules+/flutter/private/reload_compiler.json';
    const compiler = '$out/external/sdk/reload_compiler.aot';
    late String dart;
    late String toolDir;
    late String starter;

    /// A Dart version the rules have a compiler for.
    final String dartVersion = reloadCompilerVersions.first;

    /// What the build says about the compiler.
    void built({String? path = compiler, String? version}) {
      _write(
        '$execRoot/$json',
        jsonEncode(<String, Object?>{
          'compiler': path,
          'dartVersion': version ?? dartVersion,
        }),
      );
    }

    setUp(() {
      dart = '$sdk/bin/cache/dart-sdk';
      toolDir = '$ws/.dart_tool/flutter_dev';
      starter = '$toolDir/reload_compiler/$pid/starter.dart';
      built();
      _write('$execRoot/$compiler', 'snapshot');
      _write('$dart/version', '$dartVersion\n');
      _write('$dart/bin/dartaotruntime', '''
#!/bin/sh
echo "runtime \$*" >> $_log
if [ -f ${tmp.path}/runtime_fails ]; then echo 'Wrong full snapshot version' >&2; exit 255; fi
cat > /dev/null
''', executable: true);
      // What the real one does with the starter (reload_starter_test.dart runs that).
      _write('$dart/bin/dart', '''
#!/bin/sh
if [ -f ${tmp.path}/dart_fails ]; then exit \$(cat ${tmp.path}/dart_fails); fi
echo 1 > ${p.dirname(starter)}/started
shift
exec $dart/bin/dartaotruntime $execRoot/$compiler "\$@"
''', executable: true);
      _write(
        '${tmp.path}/bep_reload.json',
        _events(<(String, String), List<String>>{
          ('@@rules+//flutter/private:reload_compiler', 'default'): <String>[
            json,
            compiler,
          ],
        }),
      );
      // Before the script of the other tests: the compiler's build, which can fail alone.
      final String bazel = File('${tmp.path}/bazel').readAsStringSync();
      _write('${tmp.path}/bazel_others', bazel, executable: true);
      _write('${tmp.path}/bazel', '''
#!/bin/sh
case "\$*" in
  *--aspects*) edit=edits_app;;
  *:reload_compiler) edit=edits_compiler;;
esac
if [ -n "\$edit" ] && [ -f "${tmp.path}/\$edit" ]; then echo '// edited' >> $ws/lib/main.dart; fi
case "\$*" in *:reload_compiler)
  echo "bazel \$*" >> $_log
  for a in "\$@"; do case "\$a" in --build_event_json_file=*) cp ${tmp.path}/bep_reload.json "\${a#*=}";; esac; done
  if [ -f ${tmp.path}/reload_fails ]; then exit \$(cat ${tmp.path}/reload_fails); fi
  exit;;
esac
exec ${tmp.path}/bazel_others "\$@"
''', executable: true);
      _write('$sdk/bin/flutter', '''
#!/bin/sh
echo "flutter \$*" >> $_log
if [ -d ${p.dirname(starter)} ]; then rm -rf ${tmp.path}/had; cp -R ${p.dirname(starter)} ${tmp.path}/had; fi
if [ -f ${tmp.path}/crash ]; then echo 1 > ${p.dirname(starter)}/started; exit 1; fi
if [ -f ${tmp.path}/fail ]; then exit 1; fi
''', executable: true);
    });

    Future<_Reload> session(
      List<String> args, {
      Map<String, String> more = const <String, String>{},
    }) async {
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[args.first, '--bazel-target=//:app', ...args.skip(1)],
        self: '${tmp.path}/flutter_dev',
        environment: <String, String>{...env(), ...more},
        error: err,
      );
      final List<String> lines = log();
      if (File(_log).existsSync()) File(_log).deleteSync();
      return (
        code: code,
        stock: lines.singleWhere((String l) => l.startsWith('flutter ')),
        said: <String>[
          for (final String l in const LineSplitter().convert('$err'))
            if (l.contains('reload compiler') || l.contains('compile server'))
              l,
        ],
        asked: lines.any((String l) => l.contains('reload_compiler')),
        err: '$err',
      );
    }

    const run = <String>['run', '-d', 'linux', '--bazel-no-restart'];
    const rules = '--bazel-reload-compiler=rules';
    const stock = '--bazel-reload-compiler=stock';
    final first =
        'flutter_dev: the first session with Dart $dartVersion builds the reload compiler of the '
        'rules: Bazel fetches its sources and compiles them, which may take some minutes. '
        '$stock starts without it.';
    String stockBecause(String why) =>
        'flutter_dev: the stock compile server is used: $why.';

    test('with the stock one, nothing of it is built, said or passed', () async {
      final _Reload s = await session(<String>[...run, stock]);
      expect(s.code, 0);
      expect(
        s.stock,
        'flutter run --no-pub --use-application-binary $execRoot/bazel-out/k8-dbg/bin/app.apk '
        '--target lib/main.dart --flavor dev '
        '--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill $_appDefines -d linux',
      );
      expect(s.said, isEmpty);
      expect(s.asked, isFalse);
      expect(Directory(p.dirname(starter)).existsSync(), isFalse);
    });

    test('by default the stock tool gets the starter of the compiler Bazel built, and the rest as before', () async {
      final _Reload s = await session(run);
      expect(s.code, 0);
      expect(
        s.stock,
        'flutter run --no-pub --use-application-binary $execRoot/bazel-out/k8-dbg/bin/app.apk '
        '--target lib/main.dart --flavor dev '
        '--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill '
        '--frontend-server-starter-path file://$starter $_appDefines -d linux',
      );
      expect(s.said, <Object>[first, contains('($execRoot/$compiler)')]);
      final had = Directory('${tmp.path}/had');
      expect(
        had.listSync().map((FileSystemEntity f) => p.basename(f.path)),
        unorderedEquals(<String>['starter.dart', 'starter.json']),
      );
      expect(
        File('${had.path}/starter.dart').readAsStringSync(),
        starterSource,
      );
      expect(
        jsonDecode(File('${had.path}/starter.json').readAsStringSync()),
        <String, Object?>{
          'quiet': true,
          'runtime': '$dart/bin/dartaotruntime',
          'compiler': '$execRoot/$compiler',
          'stock': '$dart/bin/snapshots/frontend_server_aot.dart.snapshot',
        },
      );

      expect(Directory(p.dirname(starter)).existsSync(), isFalse);

      // The next session has nothing to wait for, until `bazel clean` or another Dart version.
      expect((await session(run)).said, hasLength(1));
      File('$execRoot/$compiler').deleteSync();
      expect((await session(run)).said, contains(first));
    });

    final cases =
        <
          String,
          ({List<String> args, void Function() given, String reason, bool asks})
        >{
          'attach': (
            args: <String>['attach', '--bazel-no-restart'],
            given: () {},
            reason: 'stock `flutter attach` has no option for another one',
            asks: false,
          ),
          'a web device': (
            args: <String>['run', '-d', 'chrome'],
            given: () {},
            reason: 'the rules have none for a web device',
            asks: false,
          ),
          'profile mode': (
            args: <String>[...run, '--profile'],
            given: () {},
            reason: 'a profile session has no hot reload',
            asks: false,
          ),
          'release mode': (
            args: <String>[...run, '--release'],
            given: () {},
            reason: 'a release session has no hot reload',
            asks: false,
          ),
          '--no-resident': (
            args: <String>[...run, '--no-resident'],
            given: () {},
            reason: 'a session with --no-resident has no hot reload',
            asks: false,
          ),
          '--local-engine': (
            args: <String>[...run, '--local-engine=host_debug'],
            given: () {},
            reason: 'the engine of --local-engine has its own',
            asks: false,
          ),
          'an app that is no debug build': (
            args: run,
            given: () {
              final info = File(
                '$execRoot/bazel-out/k8-dbg-ST-1/bin/app_flutter.flutter_stock_dev.json',
              );
              final json =
                  jsonDecode(info.readAsStringSync()) as Map<String, Object?>;
              info.writeAsStringSync(
                jsonEncode(<String, Object?>{...json, 'debug': false}),
              );
            },
            reason: 'the app is no debug build and has no hot reload',
            asks: false,
          ),
          '--no-hot': (
            args: <String>[...run, '--no-hot'],
            given: () {},
            reason: 'a session with --no-hot has no hot reload',
            asks: false,
          ),
          'a Dart version without a patch': (
            args: run,
            given: () => _write('$dart/version', '3.12.9\n'),
            reason: 'the rules have none for Dart 3.12.9',
            asks: false,
          ),
          'a stock tool that names no Dart version': (
            args: run,
            given: () => File('$dart/version').deleteSync(),
            reason: 'the rules have none for Dart (unknown)',
            asks: false,
          ),
          'a toolchain of another Dart version, without a compiler': (
            args: run,
            given: () => built(path: null, version: '3.12.9'),
            reason: 'the rules have none for Dart 3.12.9',
            asks: true,
          ),
          'a toolchain of another Dart version': (
            args: run,
            given: () => built(version: '9.8.7'),
            reason:
                'the one of the rules is for Dart 9.8.7, and the stock tool has Dart $dartVersion',
            asks: true,
          ),
          'a build that leaves it out (--build_tag_filters=-manual)': (
            args: run,
            given: () => _write(
              '${tmp.path}/bep_reload.json',
              _events(<(String, String), List<String>>{}),
            ),
            reason:
                'Bazel left out $reloadCompilerTarget, which builds the one of the rules',
            asks: true,
          ),
        };
    for (final MapEntry(key: name, value: c) in cases.entries) {
      test(
        '$name: the stock one; only a command line that asked for the other hears why',
        () async {
          final _Reload wanted = await session(<String>[...c.args, stock]);
          c.given();
          final _Reload s = await session(c.args);
          expect(s.code, 0);
          expect(s.stock, wanted.stock);
          expect(s.said, <String>[if (c.asks) first]);
          expect(s.asked, c.asks);
          final _Reload asked = await session(<String>[...c.args, rules]);
          expect(asked.code, 0);
          expect(asked.stock, wanted.stock);
          expect(asked.said.last, stockBecause(c.reason));
        },
      );
    }

    final failures =
        <
          String,
          ({void Function() given, String Function() reason, bool remembered})
        >{
          'a fetch that fails': (
            given: () {
              _write('${tmp.path}/reload_fails', '1');
              _write(
                '${tmp.path}/bep_reload.json',
                <String>[
                  _events(<(String, String), List<String>>{}),
                  ..._leftOut(
                    '@@rules+//flutter/private:reload_compiler',
                    '@@sources+//:sources',
                    'no such package: Error downloading [https://example.com]',
                  ),
                ].join('\n'),
              );
            },
            reason: () =>
                'Bazel could not fetch or analyze the one of the rules: '
                'no such package: Error downloading [https://example.com]',
            remembered: true,
          ),
          'a compile error': (
            given: () => _write('${tmp.path}/reload_fails', '1'),
            reason: () => 'the one of the rules did not build, see above',
            remembered: true,
          ),
          'a build that Bazel gave up': (
            given: () => _write('${tmp.path}/reload_fails', '37'),
            reason: () => 'the one of the rules did not build, see above',
            remembered: false,
          ),
          'a compiler that does not run here': (
            given: () => _write('${tmp.path}/runtime_fails', ''),
            reason: () => 'the one of the rules does not run here (exit code 255: Wrong full snapshot version)',
            remembered: true,
          ),
          'a starter that `dart` does not open': (
            given: () => _write('${tmp.path}/dart_fails', '252'),
            reason: () =>
                'the one of the rules does not run here (exit code 252)',
            remembered: true,
          ),
          'a starter that ends without the compiler': (
            given: () => _write('${tmp.path}/dart_fails', '0'),
            reason: () =>
                'the one of the rules does not run here (exit code 0)',
            remembered: true,
          ),
          'a `dart` that does not start': (
            given: () => File('$dart/bin/dart').deleteSync(),
            reason: () => 'the one of the rules does not start: No such file or directory',
            remembered: true,
          ),
          'a build event file that is not whole': (
            given: () => _write('${tmp.path}/bep_reload.json', '{"id":'),
            reason: () =>
                'the one of the rules is not usable: FormatException: '
                'Unexpected end of input (at character 7)',
            remembered: false,
          ),
          'a build event file that is gone': (
            given: () => File('${tmp.path}/bep_reload.json').deleteSync(),
            reason: () =>
                'the one of the rules is not usable: PathNotFoundException: Cannot open file, '
                "path = '$toolDir/build_events/$pid.json' "
                '(OS Error: No such file or directory, errno = 2)',
            remembered: false,
          ),
          'a description that is gone': (
            given: () => File('$execRoot/$json').deleteSync(),
            reason: () =>
                'the one of the rules is not usable: PathNotFoundException: Cannot open file, '
                "path = '$execRoot/$json' (OS Error: No such file or directory, errno = 2)",
            remembered: false,
          ),
          'a folder that cannot be written': (
            given: () => _write('$toolDir/reload_compiler', ''),
            reason: () =>
                'the one of the rules is not usable: FileSystemException: Creation failed, '
                "path = '$toolDir/reload_compiler' (OS Error: Not a directory, errno = 20)",
            remembered: false,
          ),
        };
    for (final MapEntry(key: name, value: f) in failures.entries) {
      test(
        '$name: the session has the stock one, and a line says why',
        () async {
          final _Reload wanted = await session(<String>[...run, stock]);
          f.given();
          final _Reload s = await session(run);
          expect(s.code, 0);
          expect(s.stock, wanted.stock);
          expect(s.said, <String>[
            first,
            '${stockBecause(f.reason())} $stock does not try the other one.',
          ]);

          // A long attempt is not made again at every start, unless the command line asks.
          final _Reload next = await session(run);
          expect(next.stock, wanted.stock);
          expect(next.asked, !f.remembered);
          expect(next.said, hasLength(f.remembered ? 1 : 2));
          if (f.remembered) expect(next.said.single, contains(rules));
          final _Reload asked = await session(<String>[...run, rules]);
          expect(asked.asked, isTrue);
          expect(asked.stock, wanted.stock);
          expect(asked.said.last, stockBecause(f.reason()));
        },
      );
    }

    test(
      'a compiler that builds again after a failure is used again',
      () async {
        _write('${tmp.path}/reload_fails', '1');
        await session(run);
        File('${tmp.path}/reload_fails').deleteSync();
        expect((await session(run)).stock, isNot(contains(starterOption)));
        expect(
          (await session(<String>[...run, rules])).stock,
          contains(starterOption),
        );
        expect((await session(run)).stock, contains(starterOption));
      },
    );

    test('what changes the build tries one that failed again', () async {
      _write('${tmp.path}/reload_fails', '1');
      const proxy = <String, String>{
        'HTTPS_PROXY': 'http://me:secret@proxy:3128',
      };
      final self = File('${tmp.path}/flutter_dev');
      for (final (List<String> args, Map<String, String> more, File? changed)
          in <(List<String>, Map<String, String>, File?)>[
            (run, const <String, String>{}, null),
            (
              <String>[...run, '--bazel-arg=--jobs=1'],
              const <String, String>{},
              null,
            ),
            (run, proxy, null),
            (run, proxy, File('$ws/.bazelrc')),
            (run, proxy, self),
          ]) {
        if (changed != null) _write(changed.path, '');
        expect((await session(args, more: more)).asked, isTrue);
        expect((await session(args, more: more)).asked, isFalse);
      }
      self.setLastModifiedSync(DateTime.utc(2026));
      expect((await session(run, more: proxy)).asked, isTrue);
      expect(
        File('$toolDir/reload_compiler_failed').readAsStringSync(),
        isNot(contains('secret')),
      );
    });

    test(
      'two sessions of a project share no file that one of them writes',
      () async {
        // What ended sessions left goes; what a running one has stays.
        final Process other = await Process.start('cat', const <String>[]);
        final Process ended = await Process.start('true', const <String>[]);
        await ended.exitCode;
        for (final (String kind, String end) in <(String, String)>[
          ('reload_compiler', '/started'),
          ('build_events', '.json'),
        ]) {
          for (final session in <Process>[other, ended]) {
            _write('$toolDir/$kind/${session.pid}$end', '');
          }
        }
        final err = StringBuffer();
        await flutterDev(
          <String>['run', '--bazel-target=//:app', ...run.skip(1)],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          error: err,
        );
        for (final String line in log()) {
          if (!line.startsWith('bazel ')) continue;
          expect(
            line,
            contains(
              '--build_event_json_file=$toolDir/build_events/$pid.json ',
            ),
          );
        }
        expect(log(), contains(contains('/reload_compiler/$pid/starter.dart')));
        Iterable<String> left(String kind) =>
            Directory('$toolDir/$kind')
                .listSync()
                .map((FileSystemEntity f) => p.basename(f.path));
        expect(left('build_events'), <String>['${other.pid}.json']);
        expect(
          left('reload_compiler'),
          unorderedEquals(<String>['${other.pid}', 'built.json']),
        );
        other.kill();
        await other.exitCode;
      },
    );

    test(
      'with a compiler for another Dart version the first session says so',
      () {
        _write(
          '$toolDir/reload_compiler/built.json',
          jsonEncode(<String, Object?>{
            'dartVersion': dartVersion,
            'compiler': '$execRoot/$compiler',
          }),
        );
        expect(ReloadStarter.isBuilt(toolDir, dartVersion), isTrue);
        expect(ReloadStarter.isBuilt(toolDir, '9.8.7'), isFalse);
      },
    );

    test('a failure with one Dart version says nothing of another', () {
      String key(String version) =>
          attemptKey(version, const <Object>[], const <String, String>{});
      expect(key('3.13.1'), key('3.13.1'));
      expect(key('3.13.1'), isNot(key('3.13.2')));
    });

    test(
      'an edit while Bazel builds the app or the compiler reaches the app',
      () async {
        // A desktop bundle, which starts from the seed: no hot restart follows its launch.
        const bundle = 'bazel-out/k8-dbg/bin/app/app';
        _write('$execRoot/$bundle/app', 'elf', executable: true);
        const kernel = 'data/flutter_assets/kernel_blob.bin';
        _write('$execRoot/$bundle/$kernel', 'kernel');
        appGroups[('//:app', 'default')] = <String>[
          '$bundle/app',
          '$bundle/$kernel',
        ];
        _write('${tmp.path}/bep_app.json', _events(appGroups));
        const args = <String>['run', '-d', 'linux'];
        const said =
            'flutter_dev: lib/main.dart changed after the build began: ';
        final main = File('$ws/lib/main.dart');

        final _Reload before = await session(args);
        expect(before.stock, contains('/launch/$pid/app '));
        expect(before.stock, contains(starterOption));
        expect(before.stock, isNot(contains('--pid-file')));
        expect(before.err, isNot(contains(said)));

        for (final edit in <String>['edits_compiler', 'edits_app']) {
          _write('${tmp.path}/$edit', '');
          final _Reload s = await session(args);
          expect(s.stock, contains('/launch/$pid/app '));
          expect(s.stock, contains('--pid-file'), reason: edit);
          expect(s.err, contains('${said}one hot restart follows the launch.'));
          final _Reload own = await session(run);
          expect(own.stock, isNot(contains('--pid-file')));
          expect(own.err, contains('${said}hot restart to see it.'));
          File('${tmp.path}/$edit').deleteSync();
          main.setLastModifiedSync(DateTime.utc(2026));
        }
      },
    );

    test("the user's own starter wins", () async {
      const own = '--frontend-server-starter-path=/mine.dart';
      final _Reload s = await session(<String>[...run, own]);
      expect(starterOption.allMatches(s.stock), hasLength(1));
      expect(s.stock, endsWith(' $own'));
      expect(s.said, isEmpty);
      expect(s.asked, isFalse);
      final _Reload asked = await session(<String>[...run, rules, own]);
      expect(asked.said.single, endsWith('names its own ($starterOption).'));
    });

    test('a session that ends with an error after the compiler ran names the way back', () async {
      _write('${tmp.path}/crash', '');
      final _Reload s = await session(run);
      expect(s.code, 1);
      expect(s.said.last, contains(stock));
      // One that never started the compiler says nothing of it, also after one that did.
      File('${tmp.path}/crash').deleteSync();
      _write('${tmp.path}/fail', '');
      final _Reload other = await session(run);
      expect(other.code, 1);
      expect(other.said, hasLength(1));
    });
  });

  group('android seed apk launch', () {
    const st = 'bazel-out/android_x86_64-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';

    void enableSeedApk({bool withDefaultApk = true}) {
      _write('$execRoot/$top/app_seed.apk', 'seed-apk');
      (File(
        '$execRoot/$st/app_flutter_seed.dill',
      )..createSync(recursive: true)).writeAsBytesSync(
        writeComponent(
          Component(
            sources: <Source>[Source('file://$ws/lib/main.dart')],
          ),
        ),
      );
      if (!withDefaultApk) {
        appGroups[('//:app', 'default')] = <String>[];
      }
      appGroups[('//:app', 'flutter_stock_dev_seed_apk')] = <String>[
        '$top/app_seed.apk',
        '$st/app_flutter_seed.dill',
      ];
      _write('${tmp.path}/bep_app.json', _events(appGroups));
    }

    test(
      'run --machine hands seed APK and Bazel seed dill, skips hot restart, and caches target for subsequent runs',
      () async {
        enableSeedApk();
        final outFile = File('${tmp.path}/stdout_android_seed');
        final IOSink output = outFile.openWrite();
        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: output,
        );
        await output.close();
        expect(code, 0);

        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('bazel ')),
          contains(
            '--output_groups=+flutter_stock_dev,+flutter_stock_dev_generated,'
            '+flutter_stock_dev_seed,+flutter_stock_dev_seed_apk',
          ),
        );
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          allOf(
            contains(
              '--use-application-binary $execRoot/$top/app_seed.apk',
            ),
            contains(
              '--initialize-from-dill=$execRoot/$st/app_flutter_seed.dill',
            ),
            contains('--flavor dev'),
          ),
        );
        expect(
          lines.where((String l) => l.contains('"app.restart"')),
          isEmpty,
          reason: 'Android seed APK launch skips post-launch hot restart',
        );
        expect(
          File('$ws/.dart_tool/flutter_dev/seed.dill').existsSync(),
          isFalse,
          reason: 'reuses Bazel seed dill without duplicate seed write',
        );

        // Second run skips building default plain APK (`withDefault: false`).
        File(_log).deleteSync();
        enableSeedApk(withDefaultApk: false);
        final int code2 = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_android_seed2').openWrite(),
        );
        expect(code2, 0);
        final List<String> lines2 = log();
        expect(
          lines2.firstWhere((String l) => l.startsWith('bazel ')),
          allOf(
            contains(
              '--output_groups=flutter_stock_dev,flutter_stock_dev_generated,'
              'flutter_stock_dev_seed,flutter_stock_dev_seed_apk',
            ),
            endsWith('-- //:app //:l10n'),
          ),
        );
        expect(
          lines2.firstWhere((String l) => l.startsWith('flutter ')),
          contains('--use-application-binary $execRoot/$top/app_seed.apk'),
        );
      },
    );

    test(
      'run in a terminal on Android with seed APK skips --pid-file and SIGUSR2',
      () async {
        enableSeedApk();
        final int code = await flutterDev(
          <String>['run', '--bazel-target=//:app', '-d', 'emulator-5554'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
        );
        expect(code, 0);
        final String flutterLine = log().firstWhere(
          (String l) => l.startsWith('flutter '),
        );
        expect(
          flutterLine,
          contains('--use-application-binary $execRoot/$top/app_seed.apk'),
        );
        expect(flutterLine, isNot(contains('--pid-file')));
        expect(log(), isNot(contains('signal USR2')));
      },
    );

    test(
      'falls back to plain APK and hot restart on --initialize-from-dill, attach, profile, and seed mismatch',
      () async {
        enableSeedApk();
        final customInput = StreamController<List<int>>();
        final IOSink customOutput = File(
          '${tmp.path}/stdout_custom_dill',
        ).openWrite();
        final int codeCustomDill = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
            '--initialize-from-dill=custom.dill',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: customInput.stream,
          output: customOutput,
        );
        await customOutput.close();
        await customInput.close();
        expect(codeCustomDill, 0);
        expect(
          log().firstWhere((String l) => l.startsWith('bazel ')),
          isNot(contains('flutter_stock_dev_seed_apk')),
        );
        expect(
          log().firstWhere((String l) => l.startsWith('flutter ')),
          contains('--use-application-binary $execRoot/$top/app.apk'),
        );
        expect(
          log().where((String l) => l.contains('"app.restart"')),
          hasLength(1),
        );

        File(_log).deleteSync();
        final mismatchInput = StreamController<List<int>>();
        final IOSink mismatchOutput = File(
          '${tmp.path}/stdout_mismatch',
        ).openWrite();
        final int codeMismatch = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
            '--dart-define=APP_ENV=prod',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: mismatchInput.stream,
          output: mismatchOutput,
        );
        await mismatchOutput.close();
        await mismatchInput.close();
        expect(codeMismatch, 0);
        expect(
          log().firstWhere((String l) => l.startsWith('flutter ')),
          allOf(
            contains('--use-application-binary $execRoot/$top/app.apk'),
            isNot(contains('app_flutter_seed.dill')),
          ),
        );
        expect(
          log().where((String l) => l.contains('"app.restart"')),
          hasLength(1),
        );

        File(_log).deleteSync();
        final int codeProfile = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
            '--profile',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_profile').openWrite(),
        );
        expect(codeProfile, 0);
        expect(
          log().firstWhere((String l) => l.startsWith('bazel ')),
          isNot(contains('flutter_stock_dev_seed_apk')),
        );

        File(_log).deleteSync();
        final int codeAttach = await flutterDev(
          <String>[
            'attach',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5554',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_attach').openWrite(),
        );
        expect(codeAttach, 0);
        expect(
          log().firstWhere((String l) => l.startsWith('bazel ')),
          isNot(contains('flutter_stock_dev_seed_apk')),
        );
      },
    );
  });

  group('flutter_web_bundle targets', () {
    const top = 'bazel-out/k8-dbg/bin';

    void writeWebTarget({
      String? baseHref = '/myapp/',
      Map<String, String> webDefines = const <String, String>{
        'API_URL': 'https://web.api',
        'TITLE': 'Web App',
      },
    }) {
      _write('$ws/lib/web_main.dart', 'void main() {}\n');
      _write(
        '$execRoot/$top/web.version.json',
        '{"build_name":"7.8.9","build_number":"42"}',
      );
      _write(
        '$execRoot/$top/web.flutter_stock_dev.json',
        jsonEncode(<String, Object?>{
          'debug': true,
          'flutterVersion': '3.47.7',
          'label': '@@//:web',
          'main': 'lib/web_main.dart',
          'package': 'counter',
          'packageConfig': '$top/web.package_config.json',
          'pubPackagesFile': '$top/web.flutter_stock_dev_pub_packages.jsonl',
          'kernel': null,
          'trackWidgetCreation': null,
          'defines': <String>['WEB_ENV=dev'],
          'definesFile': null,
          'versionFile': '$top/web.version.json',
          'web': true,
          'webDefines': webDefines,
          'baseHref': baseHref,
        }),
      );
      _write(
        '$execRoot/$top/web.package_config.json',
        jsonEncode(<String, Object?>{
          'configVersion': 2,
          'packages': <Object?>[
            <String, Object?>{
              'name': 'flutter',
              'rootUri': 'org-dartlang-app:///external/hub__flutter',
              'packageUri': 'lib/',
            },
            <String, Object?>{
              'name': 'counter',
              'rootUri': 'org-dartlang-app:///',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
      _write(
        '$execRoot/$top/web.flutter_stock_dev_pub_packages.jsonl',
        jsonEncode(<String, Object?>{
          'name': 'cupertino_icons',
          'root': 'external/hub__cupertino_icons',
          'languageVersion': '3.1',
        }),
      );
      _write(
        '${tmp.path}/bep_web.json',
        _events(<(String, String), List<String>>{
          ('//:web', 'flutter_stock_dev'): <String>[
            '$top/web.flutter_stock_dev.json',
            '$top/web.package_config.json',
            '$top/web.flutter_stock_dev_pub_packages.jsonl',
          ],
          ('//:web', 'flutter_stock_dev_generated'): <String>[],
        }),
      );
      _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
case "\$*" in
  *--aspects*) cp ${tmp.path}/bep_web.json "\$out";;
  *) cp ${tmp.path}/bep_gen.json "\$out";;
esac
''', executable: true);
    }

    test('runs on chrome and web-server with target, dart-define, web-define, and base-href', () async {
      writeWebTarget();
      for (final device in <String>['chrome', 'web-server']) {
        if (File(_log).existsSync()) File(_log).deleteSync();
        final err = StringBuffer();
        final int code = await flutterDev(
          <String>['run', '--machine', '--bazel-target=//:web', '-d', device],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_$device').openWrite(),
          error: err,
        );
        expect(code, 0, reason: device);
        expect(err.toString(), isNot(contains('warning:')), reason: device);
        final List<String> lines = log();
        expect(
          lines.where((String l) => l.startsWith('bazel query')),
          isEmpty,
          reason: 'no sibling query for a web target',
        );
        expect(
          lines.firstWhere((String l) => l.startsWith('flutter ')),
          'flutter run --no-pub --target lib/web_main.dart '
          '--base-href=/myapp/ '
          '--dart-define=WEB_ENV=dev '
          '--extra-front-end-options=-DFLUTTER_BUILD_NAME=7.8.9 '
          '--extra-front-end-options=-DFLUTTER_BUILD_NUMBER=42 '
          '--web-define=API_URL=https://web.api '
          '--web-define=TITLE=Web App '
          '--machine -d $device',
          reason: device,
        );
        final config = jsonDecode(
          File('$ws/.dart_tool/package_config.json').readAsStringSync(),
        ) as Map<String, Object?>;
        final List<String> names = (config['packages']! as List<Object?>)
            .cast<Map<String, Object?>>()
            .map((Map<String, Object?> p) => p['name']! as String)
            .toList();
        expect(names, contains('cupertino_icons'));
      }
    });

    for (final flag in <String>['--release', '--profile', '--wasm']) {
      test(
        "with $flag a line says that the pubspec's version stays",
        () async {
          writeWebTarget();
          final err = StringBuffer();
          await flutterDev(
            <String>[
              'run',
              '--machine',
              flag,
              '--bazel-target=//:web',
              '-d',
              'chrome',
            ],
            self: '${tmp.path}/flutter_dev',
            environment: env(),
            input: Stream<List<int>>.value(utf8.encode('{}\n')),
            output: File('${tmp.path}/stdout').openWrite(),
            error: err,
          );
          expect(
            err.toString(),
            contains("and not the target's, 7.8.9+42: the stock tool has no"),
          );
          expect(
            log().firstWhere((String l) => l.startsWith('flutter ')),
            isNot(contains('--extra-front-end-options')),
          );
        },
      );
    }

    test('omits --base-href when unset and lets user --web-define and --base-href win', () async {
      writeWebTarget(baseHref: null);
      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:web',
          '-d',
          'chrome',
          '--web-define=TITLE=Custom',
          '--base-href=/override/',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
      );
      expect(code, 0);
      expect(
        log().firstWhere((String l) => l.startsWith('flutter ')),
        'flutter run --no-pub --target lib/web_main.dart '
        '--dart-define=WEB_ENV=dev '
        '--extra-front-end-options=-DFLUTTER_BUILD_NAME=7.8.9 '
        '--extra-front-end-options=-DFLUTTER_BUILD_NUMBER=42 '
        '--web-define=API_URL=https://web.api '
        '--machine -d chrome --web-define=TITLE=Custom --base-href=/override/',
      );
    });

    test('rejects a web bundle target on a non-web device', () async {
      writeWebTarget();
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>['run', '--machine', '--bazel-target=//:web', '-d', 'linux'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: const Stream<List<int>>.empty(),
        output: File('${tmp.path}/stdout').openWrite(),
        error: err,
      );
      expect(code, 64);
      expect(err.toString(), contains('web app'));
      expect(log().where((String l) => l.startsWith('flutter ')), isEmpty);
    });

    test('warns when running a non-web application on a web device and workspace has a web bundle', () async {
      _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
if [ "\$1" = query ]; then
  echo '@@//:web'
  exit 0
fi
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
case "\$*" in
  *--aspects*) cp ${tmp.path}/bep_app.json "\$out";;
  *) cp ${tmp.path}/bep_gen.json "\$out";;
esac
''', executable: true);
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>['run', '--machine', '--bazel-target=//:app', '-d', 'chrome'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
        error: err,
      );
      expect(code, 0);
      expect(
        log().any(
          (String l) =>
              l.startsWith('bazel query ') && l.contains('flutter_web_bundle'),
        ),
        isTrue,
      );
      expect(
        err.toString(),
        allOf(
          contains('warning:'),
          contains('//:web'),
          contains('not used'),
        ),
      );
    });
  });

  group('external packages with generated Dart sources', () {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';

    test('synthesizes external package dir, remaps seed.dill, and cleans up when reverted', () async {
      final ob = '${tmp.path}/ob';
      _write(
        '$ob/external/ext_mod+/sub/pkg/lib/ext_pkg.dart',
        "part 'gen.dart';\n",
      );
      File(
        '$ob/external/ext_mod+/sub/pkg/lib/ext_pkg.dart',
      ).setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      _write('$ob/external/plain_mod+/lib/plain.dart', 'const p = 1;\n');
      _write(
        '$execRoot/$st/external/ext_mod+/sub/pkg/lib/gen.dart',
        "part of 'ext_pkg.dart'; // st\n",
      );
      _write(
        '$execRoot/$top/external/ext_mod+/sub/pkg/lib/gen.dart',
        "part of 'ext_pkg.dart'; // top\n",
      );

      _write(
        '$execRoot/$st/app_flutter.package_config.json',
        jsonEncode(<String, Object?>{
          'configVersion': 2,
          'packages': <Object?>[
            <String, Object?>{
              'name': 'flutter',
              'rootUri': 'org-dartlang-app:///external/hub__flutter',
              'packageUri': 'lib/',
            },
            <String, Object?>{
              'name': 'counter',
              'rootUri': 'org-dartlang-app:///',
              'packageUri': 'lib/',
            },
            <String, Object?>{
              'name': 'ext_pkg',
              'rootUri': 'org-dartlang-app:///external/ext_mod+/sub/pkg',
              'packageUri': 'lib/',
            },
            <String, Object?>{
              'name': 'plain_pkg',
              'rootUri': 'org-dartlang-app:///external/plain_mod+',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
      File('$execRoot/$st/app_flutter.dill').writeAsBytesSync(
        writeComponent(
          Component(
            sources: <Source>[
              Source('org-dartlang-app:///lib/main.dart'),
              Source(
                'org-dartlang-app:///external/ext_mod+/sub/pkg/lib/ext_pkg.dart',
              ),
              Source(
                'org-dartlang-app:///external/ext_mod+/sub/pkg/lib/gen.dart',
              ),
            ],
          ),
        ),
      );
      _write(
        '$execRoot/$st/ext_pkg.flutter_stock_dev_generated.json',
        jsonEncode(<String, Object?>{
          'sources': <String, Object?>{
            'external/ext_mod+/sub/pkg/lib/gen.dart': '@@ext_mod+//sub/pkg:gen',
          },
          'packages': <String, Object?>{
            'external/ext_mod+/sub/pkg/lib/gen.dart': <String, Object?>{
              'name': 'ext_pkg',
              'root': 'external/ext_mod+/sub/pkg',
            },
          },
        }),
      );

      appGroups[('//:app', 'flutter_stock_dev_generated')] = <String>[
        '$st/ext_pkg.flutter_stock_dev_generated.json',
        '$st/external/ext_mod+/sub/pkg/lib/gen.dart',
      ];
      _write('${tmp.path}/bep_app.json', _events(appGroups));
      _write(
        '${tmp.path}/bep_gen.json',
        _events(<(String, String), List<String>>{
          ('@@ext_mod+//sub/pkg:gen', 'default'): <String>[
            '$top/external/ext_mod+/sub/pkg/lib/gen.dart',
          ],
        }),
      );

      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5584',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout').openWrite(),
      );
      expect(code, 0);

      final List<String> lines = log();
      expect(
        lines[1],
        allOf(
          startsWith('bazel build --build_event_json_file='),
          isNot(contains('--aspects')),
          endsWith('-- @@ext_mod+//sub/pkg:gen'),
        ),
      );

      final pkgDir = '$ws/.dart_tool/flutter_dev/packages/ext_pkg';
      expect(
        Link('$pkgDir/lib/ext_pkg.dart').targetSync(),
        '$ob/external/ext_mod+/sub/pkg/lib/ext_pkg.dart',
      );
      expect(
        Link('$pkgDir/lib/gen.dart').targetSync(),
        '$execRoot/$top/external/ext_mod+/sub/pkg/lib/gen.dart',
      );
      expect(
        FileSystemEntity.typeSync(
          '$ob/external/ext_mod+/sub/pkg/lib/gen.dart',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
        reason: 'must never write inside outputBase/external/',
      );
      expect(
        Directory('$ws/.dart_tool/flutter_dev/packages/plain_pkg').existsSync(),
        isFalse,
        reason:
            'external packages without generated sources are not synthesized',
      );

      final config = jsonDecode(
        File('$ws/.dart_tool/package_config.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final roots = <String, Object?>{
        for (final p
            in (config['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p['rootUri'],
      };
      expect(roots['ext_pkg'], Uri.directory(pkgDir).toString());
      expect(
        roots['plain_pkg'],
        Uri.directory('$ob/external/plain_mod+').toString(),
      );

      final Component seed = readComponent(
        File('$ws/.dart_tool/flutter_dev/seed.dill').readAsBytesSync(),
      );
      expect(
        seed.sources.map((Source s) => s.uri),
        containsAll(<String>[
          Uri.file('$pkgDir/lib/ext_pkg.dart').toString(),
          Uri.file('$pkgDir/lib/gen.dart').toString(),
        ]),
      );

      // Next run remembers the external generator and builds it alongside //:app.
      File(_log).deleteSync();
      await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout2').openWrite(),
      );
      expect(log().where((String l) => l.startsWith('bazel ')), <Matcher>[
        endsWith('-- //:app @@ext_mod+//sub/pkg:gen'),
      ]);

      // When ext_pkg reverts to non-generated, its synthesized dir is deleted and rootUri reverts.
      appGroups[('//:app', 'flutter_stock_dev_generated')] = <String>[];
      _write('${tmp.path}/bep_app.json', _events(appGroups));
      await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '--bazel-no-restart',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout3').openWrite(),
      );
      expect(
        FileSystemEntity.typeSync(pkgDir, followLinks: false),
        FileSystemEntityType.notFound,
      );
      final revertedConfig = jsonDecode(
        File('$ws/.dart_tool/package_config.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final revertedRoots = <String, Object?>{
        for (final p
            in (revertedConfig['packages']! as List<Object?>)
                .cast<Map<String, Object?>>())
          p['name']! as String: p['rootUri'],
      };
      expect(
        revertedRoots['ext_pkg'],
        Uri.directory('$ob/external/ext_mod+/sub/pkg').toString(),
      );
    });

    test(
      'web dev loop synthesizes external package dir in package_config.json',
      () async {
        final ob = '${tmp.path}/ob';
        _write('$ws/lib/web_main.dart', 'void main() {}\n');
        _write('$ob/external/ext_mod+/lib/ext_root.dart', "part 'gen.dart';\n");
        _write(
          '$execRoot/$top/external/ext_mod+/lib/gen.dart',
          "part of 'ext_root.dart';\n",
        );
        _write(
          '$execRoot/$top/web.flutter_stock_dev.json',
          jsonEncode(<String, Object?>{
            'debug': true,
            'flutterVersion': '3.47.7',
            'label': '@@//:web',
            'main': 'lib/web_main.dart',
            'package': 'counter',
            'packageConfig': '$top/web.package_config.json',
            'pubPackagesFile': null,
            'kernel': null,
            'trackWidgetCreation': null,
            'defines': <String>[],
            'definesFile': null,
            'web': true,
            'webDefines': <String, String>{},
            'baseHref': null,
          }),
        );
        _write(
          '$execRoot/$top/web.package_config.json',
          jsonEncode(<String, Object?>{
            'configVersion': 2,
            'packages': <Object?>[
              <String, Object?>{
                'name': 'flutter',
                'rootUri': 'org-dartlang-app:///external/hub__flutter',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'counter',
                'rootUri': 'org-dartlang-app:///',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'ext_root',
                'rootUri': 'org-dartlang-app:///external/ext_mod+',
                'packageUri': 'lib/',
              },
            ],
          }),
        );
        _write(
          '$execRoot/$top/ext_root.flutter_stock_dev_generated.json',
          jsonEncode(<String, Object?>{
            'sources': <String, Object?>{
              'external/ext_mod+/lib/gen.dart': '@@ext_mod+//:gen',
            },
            'packages': <String, Object?>{
              'external/ext_mod+/lib/gen.dart': <String, Object?>{
                'name': 'ext_root',
                'root': 'external/ext_mod+',
              },
            },
          }),
        );
        _write(
          '${tmp.path}/bep_web.json',
          _events(<(String, String), List<String>>{
            ('//:web', 'flutter_stock_dev'): <String>[
              '$top/web.flutter_stock_dev.json',
              '$top/web.package_config.json',
            ],
            ('//:web', 'flutter_stock_dev_generated'): <String>[
              '$top/ext_root.flutter_stock_dev_generated.json',
              '$top/external/ext_mod+/lib/gen.dart',
            ],
          }),
        );
        _write(
          '${tmp.path}/bep_gen.json',
          _events(<(String, String), List<String>>{
            ('@@ext_mod+//:gen', 'default'): <String>[
              '$top/external/ext_mod+/lib/gen.dart',
            ],
          }),
        );
        _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
case "\$*" in
  *--aspects*) cp ${tmp.path}/bep_web.json "\$out";;
  *) cp ${tmp.path}/bep_gen.json "\$out";;
esac
''', executable: true);

        final int code = await flutterDev(
          <String>['run', '--machine', '--bazel-target=//:web', '-d', 'chrome'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_web').openWrite(),
        );
        expect(code, 0);

        final pkgDir = '$ws/.dart_tool/flutter_dev/packages/ext_root';
        expect(
          Link('$pkgDir/lib/ext_root.dart').targetSync(),
          '$ob/external/ext_mod+/lib/ext_root.dart',
        );
        expect(
          Link('$pkgDir/lib/gen.dart').targetSync(),
          '$execRoot/$top/external/ext_mod+/lib/gen.dart',
        );
        final config = jsonDecode(
          File('$ws/.dart_tool/package_config.json').readAsStringSync(),
        ) as Map<String, Object?>;
        final roots = <String, Object?>{
          for (final p
              in (config['packages']! as List<Object?>)
                  .cast<Map<String, Object?>>())
            p['name']! as String: p['rootUri'],
        };
        expect(roots['ext_root'], Uri.directory(pkgDir).toString());
      },
    );
  });

  group('hub path: packages', () {
    const st = 'bazel-out/k8-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';

    test(
      'run and ide map unpatched in-workspace path packages to source tree and remap seed.dill',
      () async {
        final ob = '${tmp.path}/ob';
        final pathSrc = '$ws/packages/local_pkg';
        final patchedSrc = '$ws/packages/patched_pkg';
        final genPathSrc = '$ws/packages/gen_path_pkg';
        final spokeLocal = '$ob/external/deps__local_pkg';
        final spokePatched = '$ob/external/deps__patched_pkg';
        final spokeGenPath = '$ob/external/deps__gen_path_pkg';

        _write('$pathSrc/pubspec.yaml', 'name: local_pkg\n');
        _write('$pathSrc/lib/local_pkg.dart', 'int value() => 1;\n');
        File(
          '$pathSrc/lib/local_pkg.dart',
        ).setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 1)),
        );
        _write('$spokeLocal/BUILD.bazel', '# bazel\n');
        Link('$spokeLocal/pubspec.yaml').createSync(
          '$pathSrc/pubspec.yaml',
          recursive: true,
        );
        Link('$spokeLocal/lib/local_pkg.dart').createSync(
          '$pathSrc/lib/local_pkg.dart',
          recursive: true,
        );

        _write('$patchedSrc/pubspec.yaml', 'name: patched_pkg\n');
        _write('$patchedSrc/lib/patched_pkg.dart', 'int p() => 2;\n');
        _write('$spokePatched/BUILD.bazel', '# bazel\n');
        Link('$spokePatched/pubspec.yaml').createSync(
          '$patchedSrc/pubspec.yaml',
          recursive: true,
        );
        // Spoke holds a non-Bazel regular file not mirrored from source tree.
        _write('$spokePatched/lib/patched_pkg.dart', 'int p() => 99;\n');

        _write('$genPathSrc/pubspec.yaml', 'name: gen_path_pkg\n');
        _write('$genPathSrc/lib/gen_path_pkg.dart', "part 'gen.dart';\n");
        _write('$spokeGenPath/BUILD.bazel', '# bazel\n');
        Link('$spokeGenPath/pubspec.yaml').createSync(
          '$genPathSrc/pubspec.yaml',
          recursive: true,
        );
        Link('$spokeGenPath/lib/gen_path_pkg.dart').createSync(
          '$genPathSrc/lib/gen_path_pkg.dart',
          recursive: true,
        );
        _write(
          '$execRoot/$st/external/deps__gen_path_pkg/lib/gen.dart',
          "part of 'gen_path_pkg.dart'; // st\n",
        );
        _write(
          '$execRoot/$top/external/deps__gen_path_pkg/lib/gen.dart',
          "part of 'gen_path_pkg.dart'; // top\n",
        );

        _write(
          '$execRoot/$st/app_flutter.flutter_stock_dev.json',
          jsonEncode(<String, Object?>{
            'flutterVersion': '3.47.7',
            'label': '@@//:app_flutter',
            'main': 'lib/main.dart',
            'package': 'counter',
            'packageConfig': '$st/app_flutter.package_config.json',
            'kernel': '$st/app_flutter.dill',
            'trackWidgetCreation': true,
            'defines': <String>['APP_ENV=dev', 'FLUTTER_APP_FLAVOR=dev'],
            'definesFile': '$st/app_flutter.dart_defines',
            'pathPackages': <String, String>{
              'local_pkg': 'packages/local_pkg',
              'patched_pkg': 'packages/patched_pkg',
              'gen_path_pkg': 'packages/gen_path_pkg',
            },
          }),
        );
        _write(
          '$execRoot/$st/app_flutter.package_config.json',
          jsonEncode(<String, Object?>{
            'configVersion': 2,
            'packages': <Object?>[
              <String, Object?>{
                'name': 'flutter',
                'rootUri': 'org-dartlang-app:///external/hub__flutter',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'counter',
                'rootUri': 'org-dartlang-app:///',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'local_pkg',
                'rootUri': 'org-dartlang-app:///external/deps__local_pkg',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'patched_pkg',
                'rootUri': 'org-dartlang-app:///external/deps__patched_pkg',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'gen_path_pkg',
                'rootUri': 'org-dartlang-app:///external/deps__gen_path_pkg',
                'packageUri': 'lib/',
              },
            ],
          }),
        );
        File('$execRoot/$st/app_flutter.dill').writeAsBytesSync(
          writeComponent(
            Component(
              sources: <Source>[
                Source('org-dartlang-app:///lib/main.dart'),
                Source(
                  'org-dartlang-app:///external/deps__local_pkg/lib/local_pkg.dart',
                ),
              ],
            ),
          ),
        );
        _write(
          '$execRoot/$st/gen_path_pkg.flutter_stock_dev_generated.json',
          jsonEncode(<String, Object?>{
            'sources': <String, Object?>{
              'external/deps__gen_path_pkg/lib/gen.dart':
                  '@@deps__gen_path_pkg//:gen',
            },
            'packages': <String, Object?>{
              'external/deps__gen_path_pkg/lib/gen.dart': <String, Object?>{
                'name': 'gen_path_pkg',
                'root': 'external/deps__gen_path_pkg',
              },
            },
          }),
        );
        appGroups[('//:app', 'flutter_stock_dev_generated')] = <String>[
          '$st/gen_path_pkg.flutter_stock_dev_generated.json',
          '$st/external/deps__gen_path_pkg/lib/gen.dart',
        ];
        _write('${tmp.path}/bep_app.json', _events(appGroups));
        _write(
          '${tmp.path}/bep_gen.json',
          _events(<(String, String), List<String>>{
            ('@@deps__gen_path_pkg//:gen', 'default'): <String>[
              '$top/external/deps__gen_path_pkg/lib/gen.dart',
            ],
          }),
        );

        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '-d',
            'emulator-5584',
            '--bazel-no-restart',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_path').openWrite(),
        );
        expect(code, 0);

        final config = jsonDecode(
          File('$ws/.dart_tool/package_config.json').readAsStringSync(),
        ) as Map<String, Object?>;
        final roots = <String, Object?>{
          for (final p
              in (config['packages']! as List<Object?>)
                  .cast<Map<String, Object?>>())
            p['name']! as String: p['rootUri'],
        };
        expect(roots['local_pkg'], Uri.directory(pathSrc).toString());
        expect(roots['patched_pkg'], Uri.directory(spokePatched).toString());
        expect(
          roots['gen_path_pkg'],
          Uri.directory('$ws/.dart_tool/flutter_dev/packages/gen_path_pkg')
              .toString(),
        );

        // A file added to local_pkg during the session resolves under local_pkg's rootUri.
        _write('$pathSrc/lib/added.dart', 'int added() => 42;\n');
        final Uri addedUri = Uri.parse(
          roots['local_pkg']! as String,
        ).resolve('lib/added.dart');
        expect(File.fromUri(addedUri).readAsStringSync(), contains('42'));

        // Seed dill carries workspace file URIs for local_pkg.
        final Component seed = readComponent(
          File('$ws/.dart_tool/flutter_dev/seed.dill').readAsBytesSync(),
        );
        expect(
          seed.sources.map((Source s) => s.uri),
          contains(Uri.file('$pathSrc/lib/local_pkg.dart').toString()),
        );

        // `flutter_dev ide` also writes the source root into package_config.json.
        final self = '${tmp.path}/flutter_dev';
        _write(self, '#!/bin/sh\n', executable: true);
        final int ideCode = await flutterDev(
          <String>['ide', '--bazel-target=//:app'],
          self: self,
          environment: env(),
        );
        expect(ideCode, 0);
        final ideConfig = jsonDecode(
          File('$ws/.dart_tool/package_config.json').readAsStringSync(),
        ) as Map<String, Object?>;
        final ideRoots = <String, Object?>{
          for (final p
              in (ideConfig['packages']! as List<Object?>)
                  .cast<Map<String, Object?>>())
            p['name']! as String: p['rootUri'],
        };
        expect(ideRoots['local_pkg'], Uri.directory(pathSrc).toString());
      },
    );

    test(
      'web dev loop maps hub path package to workspace source root',
      () async {
        final ob = '${tmp.path}/ob';
        final pathSrc = '$ws/packages/web_local_pkg';
        final spoke = '$ob/external/deps__web_local_pkg';
        _write('$ws/lib/web_main.dart', 'void main() {}\n');
        _write('$pathSrc/pubspec.yaml', 'name: web_local_pkg\n');
        _write('$pathSrc/lib/web_local_pkg.dart', 'const int w = 1;\n');
        _write('$spoke/BUILD.bazel', '# bazel\n');
        Link('$spoke/pubspec.yaml').createSync(
          '$pathSrc/pubspec.yaml',
          recursive: true,
        );
        Link('$spoke/lib/web_local_pkg.dart').createSync(
          '$pathSrc/lib/web_local_pkg.dart',
          recursive: true,
        );

        _write(
          '$execRoot/$top/web.flutter_stock_dev.json',
          jsonEncode(<String, Object?>{
            'debug': true,
            'flutterVersion': '3.47.7',
            'label': '@@//:web',
            'main': 'lib/web_main.dart',
            'package': 'counter',
            'packageConfig': '$top/web.package_config.json',
            'pubPackagesFile': null,
            'kernel': null,
            'trackWidgetCreation': null,
            'defines': <String>[],
            'definesFile': null,
            'web': true,
            'webDefines': <String, String>{},
            'baseHref': null,
            'pathPackages': <String, String>{
              'web_local_pkg': 'packages/web_local_pkg',
            },
          }),
        );
        _write(
          '$execRoot/$top/web.package_config.json',
          jsonEncode(<String, Object?>{
            'configVersion': 2,
            'packages': <Object?>[
              <String, Object?>{
                'name': 'flutter',
                'rootUri': 'org-dartlang-app:///external/hub__flutter',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'counter',
                'rootUri': 'org-dartlang-app:///',
                'packageUri': 'lib/',
              },
              <String, Object?>{
                'name': 'web_local_pkg',
                'rootUri': 'org-dartlang-app:///external/deps__web_local_pkg',
                'packageUri': 'lib/',
              },
            ],
          }),
        );
        _write(
          '${tmp.path}/bep_web.json',
          _events(<(String, String), List<String>>{
            ('//:web', 'flutter_stock_dev'): <String>[
              '$top/web.flutter_stock_dev.json',
              '$top/web.package_config.json',
            ],
          }),
        );
        _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
cp ${tmp.path}/bep_web.json "\$out"
''', executable: true);

        final int code = await flutterDev(
          <String>['run', '--machine', '--bazel-target=//:web', '-d', 'chrome'],
          self: '${tmp.path}/flutter_dev',
          environment: env(),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_web_path').openWrite(),
        );
        expect(code, 0);

        final config = jsonDecode(
          File('$ws/.dart_tool/package_config.json').readAsStringSync(),
        ) as Map<String, Object?>;
        final roots = <String, Object?>{
          for (final p
              in (config['packages']! as List<Object?>)
                  .cast<Map<String, Object?>>())
            p['name']! as String: p['rootUri'],
        };
        expect(roots['web_local_pkg'], Uri.directory(pathSrc).toString());
      },
    );
  });

  group('flavor validation and forwarding', () {
    const st = 'bazel-out/k8-dbg-ST-1/bin';

    void setDefines(List<String> defines) {
      final f = File('$execRoot/$st/app_flutter.flutter_stock_dev.json');
      final json = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      json['defines'] = defines;
      f.writeAsStringSync(jsonEncode(json));
    }

    Future<(int, String)> runWithErr(List<String> args) async {
      if (File(_log).existsSync()) File(_log).deleteSync();
      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[...args, '--bazel-target=//:app', '--bazel-no-restart'],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout_flavor').openWrite(),
        error: err,
      );
      return (code, err.toString());
    }

    test('conflicting --flavor fails before generator build and stock tool on run, web, and attach', () async {
      for (final args in <List<String>>[
        <String>['run', '--machine', '--flavor', 'prod'],
        <String>['run', '--machine', '--flavor=prod'],
        <String>['run', '--machine', '-d', 'web-server', '--flavor', 'prod'],
        <String>['attach', '--machine', '--flavor', 'prod'],
        <String>['attach', '--machine', '--flavor=prod'],
      ]) {
        final (int code, String err) = await runWithErr(args);
        expect(code, 64, reason: '$args');
        expect(
          err,
          allOf(
            contains('--flavor prod'),
            contains('//:app_flutter'),
            contains('"dev"'),
          ),
          reason: '$args',
        );
        expect(
          log().where((String l) => l.startsWith('flutter ')),
          isEmpty,
          reason: '$args',
        );
        expect(
          log().where(
            (String l) => l.startsWith('bazel ') && !l.contains('--aspects'),
          ),
          isEmpty,
          reason: 'must fail before generator build: $args',
        );
      }
    });

    test('unflavored app omits --flavor and rejects user --flavor on run and attach', () async {
      setDefines(<String>['APP_ENV=dev']);
      for (final cmd in <List<String>>[
        <String>['run', '--machine', '-d', 'linux'],
        <String>['run', '--machine', '-d', 'web-server'],
        <String>['attach', '--machine'],
      ]) {
        final (int code, String err) = await runWithErr(cmd);
        expect(code, 0, reason: '$cmd');
        final String line = log().firstWhere(
          (String l) => l.startsWith('flutter '),
        );
        expect(line, isNot(contains('--flavor')), reason: '$cmd');
        expect(err, isNot(contains('default-flavor')), reason: '$cmd');
      }

      for (final args in <List<String>>[
        <String>['run', '--machine', '--flavor', 'dev'],
        <String>['run', '--machine', '--flavor=dev'],
        <String>['attach', '--machine', '--flavor', 'dev'],
      ]) {
        final (int code, String err) = await runWithErr(args);
        expect(code, 64, reason: '$args');
        expect(
          err,
          allOf(
            contains('--flavor dev'),
            contains('//:app_flutter'),
            contains('no flavor'),
          ),
          reason: '$args',
        );
        expect(
          log().where((String l) => l.startsWith('flutter ')),
          isEmpty,
          reason: '$args',
        );
      }
    });

    test(
      'web devices pass --flavor without FLUTTER_APP_FLAVOR dart-define',
      () async {
        for (final device in <String>['chrome', 'web-server']) {
          final (int code, _) = await runWithErr(<String>[
            'run',
            '--machine',
            '-d',
            device,
          ]);
          expect(code, 0, reason: device);
          final String line = log().firstWhere(
            (String l) => l.startsWith('flutter '),
          );
          expect(line, contains('--flavor dev'), reason: device);
          expect(line, isNot(contains('FLUTTER_APP_FLAVOR')), reason: device);
        }
      },
    );

    test('seed is used identically with implicit flavor and explicit matching --flavor', () async {
      final (int code1, _) = await runWithErr(<String>['run', '--machine']);
      expect(code1, 0);
      final String line1 = log().firstWhere(
        (String l) => l.startsWith('flutter '),
      );
      expect(line1, contains('--flavor dev'));
      expect(
        line1,
        contains('--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill'),
      );

      final (int code2, _) = await runWithErr(<String>[
        'run',
        '--machine',
        '--flavor=dev',
      ]);
      expect(code2, 0);
      final String line2 = log().firstWhere(
        (String l) => l.startsWith('flutter '),
      );
      expect(line2, contains('--flavor=dev'));
      expect(
        line2,
        contains('--initialize-from-dill=$ws/.dart_tool/flutter_dev/seed.dill'),
      );
    });

    test('unflavored flutter_web_bundle rejects --flavor', () async {
      const top = 'bazel-out/k8-dbg/bin';
      _write('$ws/lib/web_main.dart', 'void main() {}\n');
      _write(
        '$execRoot/$top/web.flutter_stock_dev.json',
        jsonEncode(<String, Object?>{
          'debug': true,
          'flutterVersion': '3.47.7',
          'label': '@@//:web',
          'main': 'lib/web_main.dart',
          'package': 'counter',
          'packageConfig': '$top/web.package_config.json',
          'pubPackagesFile': null,
          'kernel': null,
          'trackWidgetCreation': null,
          'defines': <String>['WEB_ENV=dev'],
          'definesFile': null,
          'web': true,
          'webDefines': <String, String>{},
          'baseHref': null,
        }),
      );
      _write(
        '$execRoot/$top/web.package_config.json',
        File('$execRoot/$st/app_flutter.package_config.json')
            .readAsStringSync(),
      );
      _write(
        '${tmp.path}/bep_web.json',
        _events(<(String, String), List<String>>{
          ('//:web', 'flutter_stock_dev'): <String>[
            '$top/web.flutter_stock_dev.json',
            '$top/web.package_config.json',
          ],
          ('//:web', 'flutter_stock_dev_generated'): <String>[],
        }),
      );
      _write('${tmp.path}/bazel', '''
#!/bin/sh
$_answersMode
echo "bazel \$*" >> $_log
for a in "\$@"; do case "\$a" in --build_event_json_file=*) out="\${a#--build_event_json_file=}";; esac; done
cp ${tmp.path}/bep_web.json "\$out"
''', executable: true);

      final err = StringBuffer();
      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:web',
          '-d',
          'chrome',
          '--flavor',
          'dev',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: env(),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout_web_flavor').openWrite(),
        error: err,
      );
      expect(code, 64);
      expect(
        err.toString(),
        allOf(
          contains('--flavor dev'),
          contains('//:web'),
          contains('no flavor'),
        ),
      );
      expect(log().where((String l) => l.startsWith('flutter ')), isEmpty);
    });
  });

  group('android device abi detection', () {
    const st = 'bazel-out/android_x86_64-dbg-ST-1/bin';
    const top = 'bazel-out/k8-dbg/bin';

    Map<String, String> envWithAdb(String abi) {
      final androidHome = '${tmp.path}/android_sdk';
      _write('$androidHome/platform-tools/adb', '''
#!/bin/sh
echo "adb \$*" >> $_log
echo "$abi"
''', executable: true);
      return <String, String>{...env(), 'ANDROID_HOME': androidHome};
    }

    test('run debug passes --@rules_flutter//flutter:android_abis=<abi> and builds seed APK', () async {
      _write('$execRoot/$top/app_seed.apk', 'seed-apk');
      (File(
        '$execRoot/$st/app_flutter_seed.dill',
      )..createSync(recursive: true)).writeAsBytesSync(
        writeComponent(
          Component(
            sources: <Source>[Source('file://$ws/lib/main.dart')],
          ),
        ),
      );
      appGroups[('//:app', 'flutter_stock_dev_seed_apk')] = <String>[
        '$top/app_seed.apk',
        '$st/app_flutter_seed.dill',
      ];
      _write('${tmp.path}/bep_app.json', _events(appGroups));

      final int code = await flutterDev(
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5554',
        ],
        self: '${tmp.path}/flutter_dev',
        environment: envWithAdb('x86_64'),
        input: Stream<List<int>>.value(utf8.encode('{}\n')),
        output: File('${tmp.path}/stdout_abi').openWrite(),
      );
      expect(code, 0);
      final List<String> lines = log();
      expect(
        lines.firstWhere((String l) => l.startsWith('adb ')),
        'adb -s emulator-5554 shell getprop ro.product.cpu.abi',
      );
      expect(
        lines.firstWhere((String l) => l.startsWith('bazel ')),
        allOf(
          contains('--@rules_flutter//flutter:android_abis=x86_64'),
          contains('+flutter_stock_dev_seed_apk'),
        ),
      );
      expect(
        lines.firstWhere((String l) => l.startsWith('flutter ')),
        contains('--use-application-binary $execRoot/$top/app_seed.apk'),
      );
    });

    test(
      'run debug without -d queries default adb device and passes ABI',
      () async {
        final int code = await flutterDev(
          <String>[
            'run',
            '--machine',
            '--bazel-target=//:app',
            '--bazel-no-restart',
          ],
          self: '${tmp.path}/flutter_dev',
          environment: envWithAdb('arm64-v8a'),
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_abi_no_d').openWrite(),
        );
        expect(code, 0);
        final List<String> lines = log();
        expect(
          lines.firstWhere((String l) => l.startsWith('adb ')),
          'adb shell getprop ro.product.cpu.abi',
        );
        expect(
          lines.firstWhere((String l) => l.startsWith('bazel ')),
          contains('--@rules_flutter//flutter:android_abis=arm64-v8a'),
        );
      },
    );

    test('skips adb and flag for attach, profile, release, non-android devices, and explicit --bazel-arg', () async {
      final Map<String, String> e = envWithAdb('x86_64');
      for (final args in <List<String>>[
        <String>[
          'attach',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5554',
        ],
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5554',
          '--profile',
        ],
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5554',
          '--release',
        ],
        <String>['run', '--machine', '--bazel-target=//:app', '-d', 'linux'],
        <String>[
          'run',
          '--machine',
          '--bazel-target=//:app',
          '-d',
          'emulator-5554',
          '--bazel-arg=--@rules_flutter//flutter:android_abis=armeabi-v7a',
        ],
      ]) {
        if (File(_log).existsSync()) File(_log).deleteSync();
        final int code = await flutterDev(
          args,
          self: '${tmp.path}/flutter_dev',
          environment: e,
          input: Stream<List<int>>.value(utf8.encode('{}\n')),
          output: File('${tmp.path}/stdout_skip').openWrite(),
        );
        expect(code, 0, reason: '$args');
        final List<String> lines = log();
        expect(
          lines.where((String l) => l.startsWith('adb ')),
          isEmpty,
          reason: 'must not invoke adb for $args',
        );
        final String bazelLine = lines.firstWhere(
          (String l) => l.startsWith('bazel '),
        );
        expect(
          bazelLine,
          isNot(contains('--@rules_flutter//flutter:android_abis=x86_64')),
          reason: '$args',
        );
        if (args.any((String a) => a.contains('armeabi-v7a'))) {
          expect(
            bazelLine,
            contains('--@rules_flutter//flutter:android_abis=armeabi-v7a'),
          );
        }
      }
    });
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
