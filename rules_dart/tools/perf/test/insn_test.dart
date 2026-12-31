import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:perf/src/flow.dart';
import 'package:perf/src/flows/common.dart';
import 'package:perf/src/host.dart';
import 'package:perf/src/insn.dart';
import 'package:perf/src/proc.dart';
import 'package:test/test.dart';

Uint8List _sampleBytes(int value, int enabled, int running) {
  final b = Uint8List(24);
  ByteData.sublistView(b)
    ..setUint64(0, value, Endian.little)
    ..setUint64(8, enabled, Endian.little)
    ..setUint64(16, running, Endian.little);
  return b;
}

PerfHandle _constHandle(PerfSample s, {void Function()? onClose}) =>
    (read: () => s, close: onClose ?? () {});

final class _FakeProcess implements Process {
  @override
  int get pid => 1234;
  @override
  Future<int> get exitCode async => 0;
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  IOSink get stdin => throw UnimplementedError();
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;
}

List<String> _fakeBazel(
  Directory tmp,
  String infoOut, {
  bool infoOnly = false,
}) {
  if (Platform.isWindows) {
    final bat = File('${tmp.path}/fake_bazel.bat')
      ..writeAsStringSync(
        infoOnly
            ? '@echo off\r\necho $infoOut\r\n'
            : '@echo off\r\n'
                  'if "%1"=="info" (\r\n'
                  '  echo $infoOut\r\n'
                  '  exit /b 0\r\n'
                  ')\r\n'
                  'echo INFO: Elapsed time: 0.1s 1>&2\r\n',
      );
    // cmd takes a slash in the command for an option.
    return ['cmd', '/c', bat.path.replaceAll('/', r'\')];
  }
  final sh = File('${tmp.path}/fake_bazel.sh')
    ..writeAsStringSync(
      infoOnly
          ? '#!/bin/sh\necho "$infoOut"\n'
          : '#!/bin/sh\n'
                'if [ "\$1" = "info" ]; then echo "$infoOut"; exit 0; fi\n'
                'echo "INFO: Elapsed time: 0.1s" >&2\n',
    );
  Process.runSync('chmod', ['+x', sh.path]);
  return [sh.path];
}

void main() {
  group('perf_event_attr & parser', () {
    test('syscall numbers match Linux x86_64 and aarch64 only', () {
      expect(perfEventSyscallNr(Abi.linuxX64), 298);
      expect(perfEventSyscallNr(Abi.linuxArm64), 241);
      expect(perfEventSyscallNr(Abi.macosArm64), isNull);
      expect(perfEventSyscallNr(Abi.windowsX64), isNull);
    });

    test('packs 128-byte perf_event_attr matching bin/insn.py', () {
      final plain = packPerfEventAttr();
      expect(plain.length, 128);
      final d = ByteData.sublistView(plain);
      expect(d.getUint32(0, Endian.little), 0);
      expect(d.getUint32(4, Endian.little), 128);
      expect(d.getUint64(8, Endian.little), 1);
      expect(d.getUint64(32, Endian.little), 3);
      expect(d.getUint64(40, Endian.little), 98);
      expect(plain.sublist(48), everyElement(0));

      final de = ByteData.sublistView(packPerfEventAttr(onExec: true));
      expect(de.getUint64(40, Endian.little), 98 | 4097);
    });

    test('parses 24-byte read format and rejects short buffers', () {
      final s = parsePerfReadFormat(_sampleBytes(123456, 5000, 5000));
      expect(s, (value: 123456, enabled: 5000, running: 5000));
      expect(() => parsePerfReadFormat(Uint8List(16)), throwsFormatException);
    });

    test('parses paranoid and formats clear not-counted reasons', () {
      expect(parsePerfEventParanoid('2\n'), 2);
      expect(parsePerfEventParanoid('nope'), isNull);
      expect(formatNotCountedReason(os: 'macos'), contains('macos'));
      expect(formatNotCountedReason(os: 'windows'), contains('windows'));
      expect(
        formatNotCountedReason(os: 'linux', errno: 1, paranoid: 3),
        contains('perf_event_paranoid=3'),
      );
      expect(
        formatNotCountedReason(os: 'linux', errno: 38),
        contains('ENOSYS'),
      );
      expect(formatNotCountedReason(os: 'linux', errno: 3), contains('ESRCH'));
      expect(formatInsn(null), 'not counted');
      expect(formatInsn(1234567), '1,234,567');
    });
  });

  group('InsnSummary', () {
    test('uses median across runs and rejects partial counts', () {
      final med = InsnSummary.fromExtra({
        'instructions': [1000, 1002, 5000],
        'instructions_status': ['counted', 'counted', 'counted'],
      });
      expect(med.counted, isTrue);
      expect(med.total, 1002);

      final partial = InsnSummary.fromExtra({
        'instructions': [1000, null],
        'instructions_status': ['counted', null],
      });
      expect(partial.counted, isFalse);
      expect(partial.total, isNull);
    });

    test('reports roleCoveragePct, negative diffFrom and unread conflict', () {
      const s = InsnSummary.counted(
        total: 1000,
        byRole: {'DartKernel': 700, 'bazel_server': 270},
      );
      expect(s.roleCoveragePct, closeTo(97.0, 1e-6));

      final conflict = InsnSummary.fromExtra({
        'instructions': [1000, 1000],
        'instructions_status': ['counted', 'counted'],
        'instructions_by_role': [
          {'DartKernel': 800},
          {'DartKernel': 700},
        ],
        'instructions_unread_roles': [
          {},
          {'DartKernel': 'errno 24'},
        ],
      });
      expect(conflict.byRole, isEmpty);
      expect(conflict.unreadRoles, {'DartKernel': 'errno 24'});

      const before = InsnSummary.counted(
        total: 1000,
        byRole: {'DartKernel': 700, 'bazel_server': 300},
      );
      const after = InsnSummary.counted(
        total: 1100,
        byRole: {'DartKernel': 850, 'bazel_server': 250},
      );
      expect(after.diffFrom(before).byRole, {
        'DartKernel': 150,
        'bazel_server': -50,
      });
    });
  });

  group('RootInsnCounter & runCmd', () {
    test('tries open(0) directly without gating on paranoid', () {
      final opened = <int>[];
      var reads = 0;
      final c = RootInsnCounter.open(
        os: 'linux',
        opener: (pid, {onExec = false}) {
          opened.add(pid);
          return (
            read: () => (value: ++reads * 500, enabled: 100, running: 100),
            close: () {},
          );
        },
      );
      expect(c.active, isTrue);
      expect(opened, [0]);
      expect(c.read().total, 500);
      expect(c.read().total, 1000);
      c.close();
    });

    test(
      'reports not counted on macOS/Windows, failure, or shared counter',
      () {
        expect(RootInsnCounter.open(os: 'macos').read().counted, isFalse);
        expect(RootInsnCounter.open(os: 'windows').read().counted, isFalse);
        final denied = RootInsnCounter.open(
          os: 'linux',
          opener: (pid, {onExec = false}) =>
              throw const InsnUnavailable('perf_event_open denied (errno 1)'),
        );
        expect(denied.read().total, isNull);
        expect(denied.read().display, contains('not counted'));

        final shared = RootInsnCounter.open(
          os: 'linux',
          opener: (pid, {onExec = false}) =>
              _constHandle((value: 500, enabled: 1000, running: 600)),
        );
        expect(shared.read().counted, isFalse);
        expect(shared.read().reason, contains('counter shared'));
      },
    );

    test('runCmd reads before starting (rootInsn)', () async {
      final events = <String>[];
      final values = [1000, 1450];
      var i = 0;
      final root = RootInsnCounter.open(
        os: 'linux',
        opener: (pid, {onExec = false}) {
          events.add('open:$pid');
          return (
            read: () {
              final r = i++;
              events.add('read:$r');
              return (value: values[r], enabled: 10, running: 10);
            },
            close: () => events.add('close:$pid'),
          );
        },
      );
      final done = await runCmd(
        const Cmd(['fake'], cwd: '.'),
        countInstructions: true,
        rootInsn: root,
        startProcess: (exe, args, {workingDirectory, environment}) async {
          events.add('spawn');
          return _FakeProcess();
        },
        started: (_) => events.add('started'),
      );
      expect(events, ['open:0', 'read:0', 'spawn', 'started', 'read:1']);
      expect(done.instructions?.total, 450);
    });

    test('runCmd reads before starting (owned)', () async {
      final events = <String>[];
      final values = [1000, 1450];
      var i = 0;
      final ownedDone = await runCmd(
        const Cmd(['fake'], cwd: '.'),
        countInstructions: true,
        perfOpener: (pid, {onExec = false}) {
          events.add('open:$pid');
          return (
            read: () {
              final r = i++;
              events.add('read:$r');
              return (value: values[r], enabled: 10, running: 10);
            },
            close: () => events.add('close:$pid'),
          );
        },
        startProcess: (exe, args, {workingDirectory, environment}) async {
          events.add('spawn');
          return _FakeProcess();
        },
        started: (_) => events.add('started'),
      );
      expect(events, [
        'open:0',
        'read:0',
        'spawn',
        'started',
        'read:1',
        'close:0',
      ]);
      expect(ownedDone.instructions?.total, 450);
    }, skip: !Platform.isLinux ? 'linux' : null);
  });

  group('RoleInsnSampler', () {
    for (final err in ['errno 24', 'errno 23']) {
      test('marks earlier and later roles unread and closes all on $err', () {
        final proc = Directory.systemTemp.createTempSync('role_proc');
        addTearDown(() => proc.deleteSync(recursive: true));
        void addProc(int pid, int ppid, List<String> argv, List<int> tids) {
          final d = Directory('${proc.path}/$pid/task')
            ..createSync(recursive: true);
          File('${proc.path}/$pid/cmdline')
              .writeAsStringSync('${argv.join('\u0000')}\u0000');
          File('${proc.path}/$pid/stat')
              .writeAsStringSync('$pid (p) S $ppid 1 1 0');
          for (final t in tids) {
            Directory('${d.path}/$t').createSync();
          }
        }

        // Chain 10 -> 20 -> 30 so Host.tree(10) always visits in fixed order
        // independent of filesystem readdir order.
        addProc(10, 1, ['bazel(ws)', '-jar', '/ob/A-server.jar'], [10]);
        addProc(20, 10, ['dartaotruntime', 'module_compiler.aot'], [20, 21]);
        addProc(30, 20, ['dartaotruntime', 'kernel_link.aot'], [30]);
        final closed = <int>[];
        var calls = 0;
        final s = RoleInsnSampler(
          opener: (pid, {onExec = false}) {
            calls++;
            // Error on pid 20 must close earlier pid 10 and mark both earlier
            // (10) and later (30) roles unread.
            if (pid == 20) throw InsnUnavailable(err);
            return _constHandle((
              value: 100,
              enabled: 50,
              running: 50,
            ), onClose: () => closed.add(pid));
          },
        )..attachTree(10, Host(procRoot: proc.path));
        expect(calls, 2);
        expect(closed, [10]);
        final res = s.stop();
        expect(res.byRole, isEmpty);
        expect(res.unreadRoles, {
          'bazel_server': err,
          'DartKernel': err,
          'DartKernelLink': err,
        });
      });
    }

    test('marks role unread on unreadable /proc/<pid>/task and drops partial sibling', () {
      final proc = Directory.systemTemp.createTempSync('role_unreadable');
      final t10 = Directory('${proc.path}/10/task')
        ..createSync(recursive: true);
      final t20 = Directory('${proc.path}/20/task')
        ..createSync(recursive: true);
      final t21 = Directory('${proc.path}/21/task/21')
        ..createSync(recursive: true);
      expect(t21.existsSync(), isTrue);
      addTearDown(() {
        Process.runSync('chmod', ['700', t10.path, t20.path]);
        proc.deleteSync(recursive: true);
      });
      void meta(int pid, int ppid, String argv) {
        File('${proc.path}/$pid/cmdline').writeAsStringSync(argv);
        File('${proc.path}/$pid/stat')
            .writeAsStringSync('$pid (p) S $ppid 1 1 0');
      }

      meta(10, 1, 'bazel\u0000/ob/A-server.jar\u0000');
      meta(20, 10, 'dartaotruntime\u0000module_compiler.aot\u0000');
      meta(21, 10, 'dartaotruntime\u0000module_compiler.aot\u0000');
      Process.runSync('chmod', ['000', t10.path, t20.path]);
      final s = RoleInsnSampler(
        opener: (pid, {onExec = false}) =>
            _constHandle((value: 500, enabled: 1, running: 1)),
      )..attachTree(10, Host(procRoot: proc.path));
      final res = s.stop();
      expect(res.byRole, isEmpty);
      expect(res.unreadRoles.keys, containsAll(['bazel_server', 'DartKernel']));
    }, skip: Platform.isWindows ? 'chmod' : null);
  });

  group('BazelFlow instructions with profile=false', () {
    test(
      'refuses a pre-existing server PID even via symlinked output_base',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pre_srv');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final realOb = Directory('${tmp.path}/real_ob/server')
          ..createSync(recursive: true);
        File('${realOb.path}/server.pid.txt').writeAsStringSync('42\n');
        var obOut = '${tmp.path}/real_ob';
        if (!Platform.isWindows) {
          final linkOb = Link('${tmp.path}/link_ob')
            ..createSync('${tmp.path}/real_ob');
          obOut = linkOb.path;
        } else {
          try {
            final linkOb = Link('${tmp.path}/link_ob')
              ..createSync('${tmp.path}/real_ob');
            obOut = linkOb.path;
          } on FileSystemException {
            // Symlinks need privilege on some Windows hosts; still test PID check.
          }
        }
        Directory('${tmp.path}/proc/42').createSync(recursive: true);
        final fakeBazel = _fakeBazel(tmp, obOut, infoOnly: true);
        final root = RootInsnCounter.open(
          os: 'linux',
          opener: (_, {onExec = false}) =>
              _constHandle((value: 0, enabled: 1, running: 1)),
        );
        final ctx = Ctx(
          repo: tmp.path,
          scratch: '${tmp.path}/scratch',
          bazel: fakeBazel,
          stockEnv: const {},
          runs: 1,
          noisyLoad: 10,
          profile: false,
          countInstructions: true,
          host: Host(procRoot: '${tmp.path}/proc'),
          rootInsn: root,
          preExistingServerPids: const {42},
        );
        final flow = BazelFlow(
          id: 't.pre.rules',
          tool: 'rules_dart',
          corpus: 'c',
          flow: 'f',
          state: 's',
          tags: const {},
          workspace: (_) async => tmp.path,
          command: const ['build'],
          targets: const ['//:x'],
          warmUp: false,
        );
        await expectLater(
          () => flow.setUp(ctx),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'msg',
              contains('already running'),
            ),
          ),
        );
      },
    );

    test('warm BazelFlow with rootInsn=null returns notCounted', () async {
      final tmp = Directory.systemTemp.createTempSync('owned_warm');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final ob = Directory('${tmp.path}/ob/server')
        ..createSync(recursive: true);
      File('${ob.path}/server.pid.txt').writeAsStringSync('10\n');
      Directory('${tmp.path}/proc/10').createSync(recursive: true);
      final fakeBazel = _fakeBazel(tmp, '${tmp.path}/ob');
      final ctx = Ctx(
        repo: tmp.path,
        scratch: '${tmp.path}/scratch',
        bazel: fakeBazel,
        stockEnv: const {},
        runs: 1,
        noisyLoad: 10,
        profile: false,
        countInstructions: true,
        host: Host(procRoot: '${tmp.path}/proc'),
        perfOpener: (_, {onExec = false}) =>
            throw StateError('should not attach late'),
      );
      final flow = BazelFlow(
        id: 't.owned.rules',
        tool: 'rules_dart',
        corpus: 'c',
        flow: 'f',
        state: 's',
        tags: const {},
        workspace: (_) async => tmp.path,
        command: const ['build'],
        targets: const ['//:x'],
        warmUp: true,
      );
      await flow.setUp(ctx);
      final m = await flow.measure(ctx, 0);
      expect(m.extra['instructions'], isNull);
      expect(m.extra['instructions_status'], 'not counted');
      expect(m.extra['instructions_reason'], contains('no root counter'));
    });

    test(
      'setUpSteps with warmUp=false and rootInsn=null returns notCounted',
      () async {
        final tmp = Directory.systemTemp.createTempSync('setupsteps_warm');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final ob = Directory('${tmp.path}/ob/server')
          ..createSync(recursive: true);
        File('${ob.path}/server.pid.txt').writeAsStringSync('10\n');
        Directory('${tmp.path}/proc/10').createSync(recursive: true);
        final fakeBazel = _fakeBazel(tmp, '${tmp.path}/ob');
        final ctx = Ctx(
          repo: tmp.path,
          scratch: '${tmp.path}/scratch',
          bazel: fakeBazel,
          stockEnv: const {},
          runs: 1,
          noisyLoad: 10,
          profile: false,
          countInstructions: true,
          host: Host(procRoot: '${tmp.path}/proc'),
          perfOpener: (_, {onExec = false}) =>
              throw StateError('should not attach late'),
        );
        final flow = BazelFlow(
          id: 't.steps.rules',
          tool: 'rules_dart',
          corpus: 'c',
          flow: 'f',
          state: 's',
          tags: const {},
          workspace: (_) async => tmp.path,
          command: const ['build'],
          targets: const ['//:x'],
          warmUp: false,
          setUpSteps: const [
            ['info'],
          ],
        );
        await flow.setUp(ctx);
        final m = await flow.measure(ctx, 0);
        expect(m.extra['instructions'], isNull);
        expect(m.extra['instructions_status'], 'not counted');
        expect(m.extra['instructions_reason'], contains('no root counter'));
      },
    );

    test('inactive root keeps its own reason over preExistingServer', () async {
      final tmp = Directory.systemTemp.createTempSync('inactive_root');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final ob = Directory('${tmp.path}/ob/server')
        ..createSync(recursive: true);
      File('${ob.path}/server.pid.txt').writeAsStringSync('42\n');
      Directory('${tmp.path}/proc/42').createSync(recursive: true);
      final fakeBazel = _fakeBazel(tmp, '${tmp.path}/ob');
      final ctx = Ctx(
        repo: tmp.path,
        scratch: '${tmp.path}/scratch',
        bazel: fakeBazel,
        stockEnv: const {},
        runs: 1,
        noisyLoad: 10,
        profile: false,
        countInstructions: true,
        host: Host(procRoot: '${tmp.path}/proc'),
        rootInsn: RootInsnCounter.open(os: 'macos'),
        preExistingServerPids: const {42},
      );
      final flow = BazelFlow(
        id: 't.inactive.rules',
        tool: 'rules_dart',
        corpus: 'c',
        flow: 'f',
        state: 's',
        tags: const {},
        workspace: (_) async => tmp.path,
        command: const ['build'],
        targets: const ['//:x'],
        warmUp: false,
      );
      await flow.setUp(ctx);
      final m = await flow.measure(ctx, 0);
      expect(m.extra['instructions_reason'], contains('macos'));
    });

    test(
      'counts server and workers via rootInsn and roles when profile=false',
      () async {
        final tmp = Directory.systemTemp.createTempSync('pair_prof_off');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final ob = Directory('${tmp.path}/ob/server')
          ..createSync(recursive: true);
        File('${ob.path}/server.pid.txt').writeAsStringSync('10\n');
        final proc = Directory('${tmp.path}/proc')..createSync();
        void addProc(int pid, int ppid, List<String> argv) {
          final d = Directory('${proc.path}/$pid/task')
            ..createSync(recursive: true);
          File('${proc.path}/$pid/cmdline')
              .writeAsStringSync('${argv.join('\u0000')}\u0000');
          File('${proc.path}/$pid/stat')
              .writeAsStringSync('$pid (p) S $ppid 1 1 0');
          Directory('${d.path}/$pid').createSync();
        }

        addProc(10, 1, ['bazel(ws)', '-jar', '/ob/A-server.jar']);
        addProc(20, 10, ['dartaotruntime', 'module_compiler.aot']);
        final fakeBazel = _fakeBazel(tmp, '${tmp.path}/ob');
        var rootRead = 0;
        final rootVals = [1000, 96000];
        final root = RootInsnCounter.open(
          os: 'linux',
          opener: (_, {onExec = false}) => (
            read: () => (value: rootVals[rootRead++], enabled: 10, running: 10),
            close: () {},
          ),
        );
        final opened = <int>[];
        final ctx = Ctx(
          repo: tmp.path,
          scratch: '${tmp.path}/scratch',
          bazel: fakeBazel,
          stockEnv: const {},
          runs: 1,
          noisyLoad: 10,
          profile: false,
          countInstructions: true,
          host: Host(procRoot: proc.path),
          rootInsn: root,
          perfOpener: (pid, {onExec = false}) {
            opened.add(pid);
            return _constHandle((
              value: pid == 20 ? 80000 : 12000,
              enabled: 10,
              running: 10,
            ));
          },
        );
        final flow = BazelFlow(
          id: 't.pair.rules',
          tool: 'rules_dart',
          corpus: 'c',
          flow: 'f',
          state: 's',
          tags: const {},
          workspace: (_) async => tmp.path,
          command: const ['build'],
          targets: const ['//:x'],
          warmUp: false,
        );
        await flow.setUp(ctx);
        final m = await flow.measure(ctx, 0);
        expect(opened, containsAll([10, 20]));
        expect(m.extra['instructions'], 95000);
        expect(m.extra['instructions_by_role'], {
          'DartKernel': 80000,
          'bazel_server': 12000,
        });
      },
    );
  });
}
