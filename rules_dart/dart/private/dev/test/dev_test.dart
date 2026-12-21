import 'dart:convert';

import 'package:rules_dart_dev/src/bazel.dart';
import 'package:rules_dart_dev/src/build_events.dart';
import 'package:rules_dart_dev/src/keys.dart';
import 'package:rules_dart_dev/src/options.dart';
import 'package:rules_dart_dev/src/reload.dart';
import 'package:rules_dart_dev/src/source_watch.dart';
import 'package:rules_dart_dev/src/target.dart';
import 'package:rules_dart_dev/src/vm_service.dart';
import 'package:test/test.dart';

void main() {
  group('DevOptions', () {
    test('parses run, target, watch and program args', () {
      final options = DevOptions.parse(<String>[
        'run',
        '--bazel-target=//server:app',
        '--watch',
        '--',
        '--port',
        '8080',
      ]);
      expect(options.command, 'run');
      expect(options.target, '//server:app');
      expect(options.watch, isTrue);
      expect(options.programArgs, <String>['--port', '8080']);
      expect(options.help, isFalse);
    });

    test('parses separate flag values and bazel flags', () {
      final options = DevOptions.parse(<String>[
        'run',
        '--bazel-target',
        '//app',
        '--bazel=/bin/bazel',
        '--bazel-startup-arg=--output_base=/ob',
        '--bazel-arg=-c',
        '--bazel-arg=opt',
      ]);
      expect(options.target, '//app');
      expect(options.bazel, '/bin/bazel');
      expect(options.bazelStartupArgs, <String>['--output_base=/ob']);
      expect(options.bazelArgs, <String>['-c', 'opt']);
    });

    test('help needs no command or target', () {
      final options = DevOptions.parse(<String>['--help']);
      expect(options.help, isTrue);
    });

    test('rejects missing command, target and unknown flags', () {
      expect(
        () => DevOptions.parse(<String>[]),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['run']),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['other', '--bazel-target=//a']),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['run', '--bogus']),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>[
          'run',
          '--bazel-target=//a',
          '--bazel-target=//b',
        ]),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['run', '--bazel-target=//a', 'extra']),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['run', '--bazel-target=']),
        throwsA(isA<DevUsageException>()),
      );
      expect(
        () => DevOptions.parse(<String>['run', '--bazel']),
        throwsA(isA<DevUsageException>()),
      );
    });
  });

  group('decodeKeys', () {
    test('maps r, R and q and ignores everything else', () {
      expect(decodeKeys('r'), <DevKey>[DevKey.reload]);
      expect(decodeKeys('R'), <DevKey>[DevKey.restart]);
      expect(decodeKeys('q'), <DevKey>[DevKey.quit]);
      expect(decodeKeys('r\n'), <DevKey>[DevKey.reload]);
      expect(decodeKeys('xrRqy'), <DevKey>[
        DevKey.reload,
        DevKey.restart,
        DevKey.quit,
      ]);
      expect(decodeKeys('\u001b[A'), isEmpty);
    });
  });

  group('devBuildArgs', () {
    test('forces kernel mode and asks for the snapshot group', () {
      final List<String> args = devBuildArgs(
        autoBinaryModeFlag: '@@rules_dart+//dart:auto_binary_mode',
        eventsPath: '/tmp/events.json',
        target: '//server:app',
        startupArgs: <String>['--output_base=/ob'],
        extraArgs: <String>['--keep_going'],
      );
      expect(args, <String>[
        '--output_base=/ob',
        'build',
        '--output_groups=+snapshot',
        '--build_event_json_file=/tmp/events.json',
        '--keep_going',
        '-c',
        'fastbuild',
        '--@@rules_dart+//dart:auto_binary_mode=kernel',
        '--',
        '//server:app',
      ]);
    });

    test('keeps the kernel flags after extra args that ask for opt or exe', () {
      final List<String> args = devBuildArgs(
        autoBinaryModeFlag: '@@rules_dart+//dart:auto_binary_mode',
        eventsPath: '/tmp/events.json',
        target: '//server:app',
        extraArgs: <String>[
          '-c',
          'opt',
          '--@@rules_dart+//dart:auto_binary_mode=exe',
        ],
      );
      expect(args.lastIndexOf('-c'), lessThan(args.indexOf('fastbuild')));
      expect(args[args.lastIndexOf('-c') + 1], 'fastbuild');
      expect(
        args.lastIndexOf('--@@rules_dart+//dart:auto_binary_mode=kernel'),
        greaterThan(args.indexOf('--@@rules_dart+//dart:auto_binary_mode=exe')),
      );
    });
  });

  group('compile_mode query', () {
    test('reads compile_mode from bazel query --output=build', () {
      expect(
        parseCompileModeFromBuildQuery('''
dart_binary(
  name = "app",
  compile_mode = "auto",
)
'''),
        'auto',
      );
      expect(
        parseCompileModeFromBuildQuery('''
dart_binary(
  name = "app",
  compile_mode = "exe",
)
'''),
        'exe',
      );
      expect(
        parseCompileModeFromBuildQuery('''
dart_binary(
  name = "app",
)
'''),
        'exe',
      );
    });

    test('queries the target build description', () {
      expect(
        devCompileModeQueryArgs(
          target: '//server:app',
          startupArgs: <String>['--output_base=/ob'],
        ),
        <String>[
          '--output_base=/ob',
          'query',
          '--output=build',
          '--',
          '//server:app',
        ],
      );
    });
  });

  group('resolveDevTarget', () {
    test('returns the launcher and kernel of a kernel build', () async {
      final outputs = BuildOutputs.parse(
        _bepLines(
          defaultFiles: <String>['bazel-out/k8-fastbuild/bin/server/app'],
          snapshotFiles: <String>['bazel-out/k8-fastbuild/bin/server/app.dill'],
        ),
      );
      final DevTargetOutputs target = await resolveDevTarget(
        outputs,
        '//server:app',
        compileModeOf: (_) async => 'auto',
      );
      expect(
        target.launcher,
        '/ws/execroot/_main/bazel-out/k8-fastbuild/bin/server/app',
      );
      expect(
        target.kernel,
        '/ws/execroot/_main/bazel-out/k8-fastbuild/bin/server/app.dill',
      );
    });

    test('names a fixed compile_mode = "exe" target', () async {
      final outputs = BuildOutputs.parse(
        _bepLines(
          defaultFiles: <String>['bazel-out/k8-fastbuild/bin/server/app'],
          snapshotFiles: <String>['bazel-out/k8-fastbuild/bin/server/app'],
        ),
      );
      await expectLater(
        resolveDevTarget(
          outputs,
          '//server:app',
          compileModeOf: (_) async => 'exe',
        ),
        throwsA(
          isA<DevUsageException>().having(
            (DevUsageException e) => e.message,
            'message',
            allOf(
              contains('compile_mode = "exe" fixed'),
              contains('//server:app'),
            ),
          ),
        ),
      );
    });

    test('does not report an auto target as fixed exe', () async {
      final outputs = BuildOutputs.parse(
        _bepLines(
          defaultFiles: <String>['bazel-out/k8-fastbuild/bin/server/app'],
          snapshotFiles: <String>['bazel-out/k8-fastbuild/bin/server/app'],
        ),
      );
      await expectLater(
        resolveDevTarget(
          outputs,
          '//server:app',
          compileModeOf: (_) async => 'auto',
        ),
        throwsA(
          isA<DevUsageException>().having(
            (DevUsageException e) => e.message,
            'message',
            allOf(contains('compile_mode = "auto"'), isNot(contains('fixed'))),
          ),
        ),
      );
    });

    test('names aot-snapshot and jit-snapshot targets', () async {
      for (final (String file, String mode) in <(String, String)>[
        ('bazel-out/k8-fastbuild/bin/server/app.aot', 'aot-snapshot'),
        ('bazel-out/k8-fastbuild/bin/server/app.jit', 'jit-snapshot'),
      ]) {
        final outputs = BuildOutputs.parse(
          _bepLines(
            defaultFiles: <String>[file],
            snapshotFiles: <String>[file],
          ),
        );
        await expectLater(
          resolveDevTarget(
            outputs,
            '//server:app',
            compileModeOf: (_) async => mode,
          ),
          throwsA(
            isA<DevUsageException>().having(
              (DevUsageException e) => e.message,
              'message',
              contains('compile_mode = "$mode" fixed'),
            ),
          ),
        );
      }
    });

    test('rejects a kernel without a launcher', () async {
      final outputs = BuildOutputs.parse(
        _bepLines(
          defaultFiles: <String>['bazel-out/k8-fastbuild/bin/server/app.dill'],
          snapshotFiles: <String>['bazel-out/k8-fastbuild/bin/server/app.dill'],
        ),
      );
      await expectLater(
        resolveDevTarget(
          outputs,
          '//server:app',
          compileModeOf: (_) async => 'kernel',
        ),
        throwsA(
          isA<DevUsageException>().having(
            (DevUsageException e) => e.message,
            'message',
            contains('launcher = True'),
          ),
        ),
      );
    });
  });

  group('reload decisions', () {
    test('build failure keeps the old program', () {
      expect(
        decideAfterBuild(trigger: DevTrigger.reload, buildSucceeded: false),
        DevAction.keepRunning,
      );
      expect(
        decideAfterReload(const ReloadOutcome.success()),
        DevAction.keepRunning,
      );
      expect(
        decideAfterReload(const ReloadOutcome.rejected('shape changed')),
        DevAction.restart,
      );
    });

    test('a successful build reloads, except R which restarts', () {
      expect(
        decideAfterBuild(trigger: DevTrigger.reload, buildSucceeded: true),
        DevAction.reload,
      );
      expect(
        decideAfterBuild(
          trigger: DevTrigger.sourceChange,
          buildSucceeded: true,
        ),
        DevAction.reload,
      );
      expect(
        decideAfterBuild(trigger: DevTrigger.restart, buildSucceeded: true),
        DevAction.restart,
      );
    });

    test('a queued restart wins over a queued reload', () {
      expect(
        mergeTriggers(DevTrigger.reload, DevTrigger.restart),
        DevTrigger.restart,
      );
      expect(
        mergeTriggers(DevTrigger.sourceChange, DevTrigger.reload),
        DevTrigger.reload,
      );
    });
  });

  group('VM service parsing', () {
    test('parses a VM service address from a VM line', () {
      expect(
        vmServiceUriFromLine(
          'The Dart VM service is listening on http://127.0.0.1:4000/abc=/',
        ),
        Uri.parse('http://127.0.0.1:4000/abc=/'),
      );
      expect(
        vmServiceUriFromLine('The Dart VM service is listening on'),
        isNull,
      );
      expect(vmServiceUriFromLine('unrelated output'), isNull);
    });

    test('parses the DevTools URL from a VM line', () {
      expect(
        devToolsUrlFromLine(
          'The Dart DevTools debugger and profiler is available at: '
          'http://127.0.0.1:4000/abc=/devtools/?uri=ws://x/ws',
        ),
        'http://127.0.0.1:4000/abc=/devtools/?uri=ws://x/ws',
      );
      expect(devToolsUrlFromLine('unrelated'), isNull);
    });

    test('builds the WebSocket URI from the service address', () {
      expect(
        vmServiceWebSocketUri(Uri.parse('http://127.0.0.1:4000/abc=/'))
            .toString(),
        'ws://127.0.0.1:4000/abc=/ws',
      );
    });

    test('picks one non-system isolate per isolate group', () {
      final vm = <String, Object?>{
        'isolates': <Object?>[
          <String, Object?>{
            'id': 'isolates/1',
            'isolateGroupId': 'isolateGroups/1',
            'isSystemIsolate': false,
          },
          <String, Object?>{
            'id': 'isolates/2',
            'isolateGroupId': 'isolateGroups/1',
            'isSystemIsolate': false,
          },
          <String, Object?>{
            'id': 'isolates/3',
            'isolateGroupId': 'isolateGroups/2',
            'isSystemIsolate': false,
          },
          <String, Object?>{
            'id': 'isolates/vm',
            'isolateGroupId': 'isolateGroups/9',
            'isSystemIsolate': true,
          },
        ],
      };
      expect(isolateGroupRepresentatives(vm), <String>[
        'isolates/1',
        'isolates/3',
      ]);
    });

    test('extracts a reload failure reason from details', () {
      expect(
        reloadFailureReason(<String, Object?>{
          'success': false,
          'details': <String, Object?>{'error': 'shape changed'},
        }),
        'error: shape changed',
      );
      expect(
        reloadFailureReason(<String, Object?>{'success': false}),
        '{"success":false}',
      );
    });
  });

  group('source watching', () {
    test('only Dart sources outside build and tool directories count', () {
      expect(isDartSourcePath('/ws/lib/server.dart'), isTrue);
      expect(isDartSourcePath(r'C:\ws\bin\server.dart'), isTrue);
      expect(isDartSourcePath('/ws/BUILD.bazel'), isFalse);
      expect(isDartSourcePath('/ws/.dart_tool/package_config.dart'), isFalse);
      expect(isDartSourcePath('/ws/bazel-bin/server/app.dart'), isFalse);
      expect(isDartSourcePath('/ws/bazel-out/k8/bin/app.dart'), isFalse);
    });
  });
}

List<String> _bepLines({
  required List<String> defaultFiles,
  required List<String> snapshotFiles,
  String execRoot = '/ws/execroot/_main',
  String label = '//server:app',
}) {
  final events = <Map<String, Object?>>[];
  var nextSet = 0;
  final sets = <String, List<String>>{};
  final groups = <Map<String, Object?>>[
    _group('default', defaultFiles, sets, () => nextSet++),
    _group('snapshot', snapshotFiles, sets, () => nextSet++),
  ];
  events.add(<String, Object?>{
    'id': <String, Object?>{'workspace': 'ws'},
    'workspaceInfo': <String, Object?>{'localExecRoot': execRoot},
  });
  for (final MapEntry<String, List<String>> entry in sets.entries) {
    events.add(<String, Object?>{
      'id': <String, Object?>{
        'namedSet': <String, Object?>{'id': entry.key},
      },
      'namedSetOfFiles': <String, Object?>{
        'files': <Object?>[
          for (final String file in entry.value)
            <String, Object?>{'name': file},
        ],
      },
    });
  }
  events.add(<String, Object?>{
    'id': <String, Object?>{
      'targetCompleted': <String, Object?>{'label': label},
    },
    'completed': <String, Object?>{'success': true, 'outputGroup': groups},
  });
  return events.map(jsonEncode).toList();
}

Map<String, Object?> _group(
  String name,
  List<String> files,
  Map<String, List<String>> sets,
  int Function() nextSet,
) {
  final fileSets = <Map<String, Object?>>[];
  for (final file in files) {
    final id = 'set${nextSet()}';
    sets[id] = <String>[file];
    fileSets.add(<String, Object?>{'id': id});
  }
  return <String, Object?>{'name': name, 'fileSets': fileSets};
}
