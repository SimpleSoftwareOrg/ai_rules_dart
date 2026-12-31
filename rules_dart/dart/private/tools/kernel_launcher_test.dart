import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:test/test.dart';

import 'kernel_launcher.dart'
    show
        SignalRelay,
        adjacentConfigFile,
        adoptJob,
        candidateConfigRlocations,
        deleteScratchQuietly,
        disarmJob,
        exitStatus,
        forwardedSignals,
        launchVmOptions,
        launcherVmOptions,
        missingFileMessage,
        stdinIsTerminal;
import 'vm_options.dart' show resolvedExecutableFlags;
import 'windows_job.dart' show WindowsJob, WindowsJobException;

/// The program the launcher starts in the signal tests: it binds a port,
/// prints `<pid> <port>`, and waits until it is killed. On SIGINT it shuts
/// down slowly, as a program with cleanup does: it prints `clean` half a
/// second later and exits 7.
const _serverSource = r'''
import 'dart:io';

Future<void> main() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  ProcessSignal.sigint.watch().listen((_) async {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    stdout.writeln('clean');
    await stdout.flush();
    exit(7);
  });
  stdout.writeln('${pid} ${server.port}');
  await stdout.flush();
  await Future<void>.delayed(const Duration(minutes: 5));
}
''';

/// A child that records the signals it is sent.
class _FakeProcess implements Process {
  final List<ProcessSignal> killed = <ProcessSignal>[];
  final Completer<int> _exit = Completer<int>();

  void finish(int code) => _exit.complete(code);

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed.add(signal);
    return true;
  }

  @override
  Future<int> get exitCode => _exit.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// These tests build a relay that watches POSIX signals, which Windows lacks.
final String? _posixSignals = Platform.isWindows ? 'POSIX signals' : null;

void main() {
  _windowsLauncherTests();

  group('exit status', () {
    test('a normal exit code passes through', () {
      expect(exitStatus(0), 0);
      expect(exitStatus(3), 3);
    });

    test('a signal death is 128 plus the signal, as a shell reports it', () {
      expect(exitStatus(-15), 143);
      expect(exitStatus(-2), 130);
      expect(exitStatus(-1), 129);
    });
  });

  group('the signal relay', () {
    test(
      'a signal that arrives before the child starts is delivered to it',
      () async {
        final relay = SignalRelay(windows: false, stdinIsTerminal: false)
          ..handle(ProcessSignal.sigterm);
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        expect(child.killed, [ProcessSignal.sigterm]);
        child.finish(0);
        expect(await status, 0);
      },
      skip: _posixSignals,
    );

    test(
      'SIGINT is held back when stdin is a terminal, SIGTERM is not',
      () async {
        final relay = SignalRelay(windows: false, stdinIsTerminal: true);
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        relay
          ..handle(ProcessSignal.sigint)
          ..handle(ProcessSignal.sigterm);
        expect(child.killed, [ProcessSignal.sigterm]);
        child.finish(-2);
        expect(
          await status,
          130,
          reason: 'it waits for the child and reports it',
        );
      },
      skip: _posixSignals,
    );

    test(
      'Ctrl-C on a terminal before the VM exists ends the launcher at 130',
      () {
        final exits = <int>[];
        var cleaned = false;
        final relay = SignalRelay(
          windows: false,
          stdinIsTerminal: true,
          exitProcess: exits.add,
        );
        relay.onEarlyInterrupt = () {
          cleaned = true;
        };
        relay.handle(ProcessSignal.sigint);
        expect(exits, [130], reason: 'it stops at once');
        expect(cleaned, isTrue, reason: 'it undoes its staging first');
      },
      skip: _posixSignals,
    );

    test(
      'SIGINT before the VM exists without a terminal is held, not fatal',
      () async {
        final exits = <int>[];
        final relay = SignalRelay(
          windows: false,
          stdinIsTerminal: false,
          exitProcess: exits.add,
        )..handle(ProcessSignal.sigint);
        expect(exits, isEmpty);
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        expect(child.killed, [ProcessSignal.sigint]);
        child.finish(7);
        expect(await status, 7);
      },
      skip: _posixSignals,
    );

    test(
      'on Windows a console interrupt is not forwarded: the VM saw it, and is '
      'ended only when it outlives the grace',
      () async {
        final relay = SignalRelay(
          windows: true,
          stdinIsTerminal: false,
          interruptGrace: const Duration(milliseconds: 50),
        );
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        relay.handle(ProcessSignal.sigint);
        expect(child.killed, isEmpty, reason: 'no TerminateProcess at once');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(child.killed, [
          ProcessSignal.sigterm,
        ], reason: 'ended after grace');
        child.finish(-1);
        await status;
      },
    );

    test('on Windows a second interrupt ends the VM at once', () async {
      final relay = SignalRelay(
        windows: true,
        stdinIsTerminal: false,
        interruptGrace: const Duration(minutes: 5),
      );
      final child = _FakeProcess();
      final Future<int> status = relay.wait(child);
      relay.handle(ProcessSignal.sigint);
      expect(child.killed, isEmpty);
      expect(relay.killedVm, isFalse);
      relay.handle(ProcessSignal.sigint);
      expect(child.killed, [ProcessSignal.sigterm]);
      expect(relay.killedVm, isTrue, reason: 'so the job stays armed');
      child.finish(-1);
      await status;
    });

    test(
      'on Windows a VM that ended by itself is not marked as killed',
      () async {
        final relay = SignalRelay(windows: true, stdinIsTerminal: false);
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        relay.handle(ProcessSignal.sigint);
        child.finish(7);
        await status;
        expect(relay.killedVm, isFalse);
      },
    );

    test('on Windows a VM ended after the grace is marked as killed', () async {
      final relay = SignalRelay(
        windows: true,
        stdinIsTerminal: false,
        interruptGrace: const Duration(milliseconds: 20),
      );
      final child = _FakeProcess();
      final Future<int> status = relay.wait(child);
      relay.handle(ProcessSignal.sigint);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(relay.killedVm, isTrue);
      child.finish(-1);
      await status;
    });

    test(
      'on Windows a VM that ends within the grace is not ended again',
      () async {
        final relay = SignalRelay(
          windows: true,
          stdinIsTerminal: false,
          interruptGrace: const Duration(milliseconds: 200),
        );
        final child = _FakeProcess();
        final Future<int> status = relay.wait(child);
        relay.handle(ProcessSignal.sigint);
        child.finish(7);
        expect(await status, 7);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(child.killed, isEmpty);
      },
    );

    test(
      'on Windows SIGINT before the VM exists on a terminal ends at 130',
      () {
        final exits = <int>[];
        SignalRelay(
          windows: true,
          stdinIsTerminal: true,
          exitProcess: exits.add,
        ).handle(ProcessSignal.sigint);
        expect(exits, [130]);
      },
    );

    test('a closed stdin is not a terminal and does not throw', () {
      expect(stdinIsTerminal, returnsNormally);
    });
  });

  group('the Windows job', () {
    test('a job that cannot be created is logged and the launcher runs on', () {
      final log = <String>[];
      final WindowsJob? job = adoptJob(
        create: () => throw WindowsJobException('CreateJobObjectW'),
        log: log.add,
      );
      expect(job, isNull);
      expect(log.single, contains('CreateJobObjectW'));
      expect(log.single, contains('keep running'));
    });

    test('a failing disarm is logged and does not throw', () {
      final log = <String>[];
      disarmJob(
        () => throw WindowsJobException('SetInformationJobObject (disarm)'),
        log: log.add,
      );
      expect(log.single, contains('SetInformationJobObject (disarm)'));
      disarmJob(
        () => throw WindowsJobException('GetCurrentProcess (not exported)'),
        log: log.add,
      );
      expect(log, hasLength(2));
    });
  });

  group('missing files', () {
    test('the message names the file and the way out', () {
      final String message = missingFileMessage('kernel', '/x/app.dill');
      expect(message, contains('`/x/app.dill`'));
      expect(message, contains('launcher alone cannot run'));
      expect(message, contains('compile_mode = "exe"'));
    });
  });

  group('forwarded signals', () {
    test('SIGTERM, SIGHUP and SIGINT without a terminal', () {
      expect(forwardedSignals(stdinIsTerminal: false), [
        ProcessSignal.sigterm,
        ProcessSignal.sighup,
        ProcessSignal.sigint,
      ]);
    });

    test('SIGINT stays with the terminal, which signals the whole group', () {
      expect(forwardedSignals(stdinIsTerminal: true), [
        ProcessSignal.sigterm,
        ProcessSignal.sighup,
      ]);
    });
  });

  group('VM options', () {
    test('config options come first, then RULES_DART_VM_OPTIONS', () {
      expect(
        launchVmOptions(
          {
            'vm_options': ['--enable-asserts', '--dart-flags=--foo bar'],
          },
          {'RULES_DART_VM_OPTIONS': ' --observe=0  --serve-devtools '},
        ),
        [
          '--enable-asserts',
          '--dart-flags=--foo bar',
          '--observe=0',
          '--serve-devtools',
        ],
      );
    });

    test('an old config and no environment variable yield no options', () {
      expect(launchVmOptions(const {}, const {}), isEmpty);
    });

    test(
      'a quiet VM gets no legacy service flags without a service option',
      () {
        expect(
          launcherVmOptions({
            'legacy_vm_service': true,
            'vm_options': ['--enable-asserts'],
          }, const {}),
          ['--enable-asserts'],
        );
      },
    );

    test(
      'a quiet VM adds legacy service flags for --observe in vm_options',
      () {
        expect(
          launcherVmOptions({
            'legacy_vm_service': true,
            'vm_options': ['--observe=0'],
          }, const {}),
          ['--disable-experimental-vm-service', '--no-dds', '--observe=0'],
        );
      },
    );

    test('a quiet VM adds legacy service flags for RULES_DART_VM_OPTIONS', () {
      expect(
        launcherVmOptions(
          {'legacy_vm_service': true},
          {'RULES_DART_VM_OPTIONS': '--enable-asserts --enable-vm-service=0'},
        ),
        [
          '--disable-experimental-vm-service',
          '--no-dds',
          '--enable-asserts',
          '--enable-vm-service=0',
        ],
      );
    });

    test('a quiet VM adds legacy service flags for DART_VM_OPTIONS', () {
      // DART_VM_OPTIONS stays in the environment for the VM itself to read;
      // the launcher only adds the flags the quiet VM needs to serve a service
      // without its service isolate or DDS snapshots.
      expect(
        launcherVmOptions(
          {'legacy_vm_service': true},
          {'DART_VM_OPTIONS': '--serve-devtools'},
        ),
        ['--disable-experimental-vm-service', '--no-dds'],
      );
    });

    test('a non-service option or false service option adds no flags', () {
      expect(
        launcherVmOptions({
          'legacy_vm_service': true,
          'vm_options': ['--dart-flags=--observe', '--serve-devtools=false'],
        }, const {}),
        ['--dart-flags=--observe', '--serve-devtools=false'],
      );
    });

    test('a non-quiet launcher adds no legacy service flags', () {
      expect(
        launcherVmOptions(
          {
            'vm_options': ['--observe=0'],
          },
          {'RULES_DART_VM_OPTIONS': '--enable-vm-service=0'},
        ),
        ['--observe=0', '--enable-vm-service=0'],
      );
    });
  });

  group('resolved executable', () {
    test('names the CLI for Platform.resolvedExecutable and executable', () {
      expect(resolvedExecutableFlags(null), isEmpty);
      expect(resolvedExecutableFlags(''), isEmpty);
      expect(resolvedExecutableFlags('/sdk/bin/dart'), [
        '--resolved_executable_name=/sdk/bin/dart',
        '--executable_name=/sdk/bin/dart',
      ]);
    });

    test(
      "reports the SDK's dart the CLI links to, keeping the link as executable",
      () {
        final Directory tmp = Directory.systemTemp.createTempSync('cli.');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final String root = tmp.resolveSymbolicLinksSync();
        File('$root/sdk/version').createSync(recursive: true);
        File('$root/sdk/bin/dart').createSync(recursive: true);
        Link('$root/quiet/bin/dart')
            .createSync('$root/sdk/bin/dart', recursive: true);
        expect(
          resolvedExecutableFlags('$root/quiet/bin/dart', sdkCli: '/o/dart'),
          [
            '--resolved_executable_name=$root/sdk/bin/dart',
            '--executable_name=$root/quiet/bin/dart',
          ],
        );
      },
      testOn: '!windows',
    );

    test("uses the runfiles SDK's dart where the CLI is a plain file", () {
      final Directory tmp = Directory.systemTemp.createTempSync('cli.');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/quiet/bin/dart').createSync(recursive: true);
      expect(
        resolvedExecutableFlags(
          '${tmp.path}/quiet/bin/dart',
          sdkCli: '/sdk/bin/dart',
        ),
        [
          '--resolved_executable_name=/sdk/bin/dart',
          '--executable_name=/sdk/bin/dart',
        ],
      );
    }, testOn: '!windows');
  });

  group('kernel_launcher config lookup (Windows path form)', () {
    test('yields .exe-stripped config name', () {
      final List<String> candidates = candidateConfigRlocations(
        r'C:\Users\runner\bin\create_probe_kernel.exe',
      ).toList();
      expect(
        candidates,
        contains('_main/create_probe_kernel.kernel_launcher.json'),
      );
    });

    test('yields .exe-retaining config name', () {
      final List<String> candidates = candidateConfigRlocations(
        r'C:\Users\runner\bin\create_probe_kernel.exe',
      ).toList();
      expect(
        candidates,
        contains('_main/create_probe_kernel.exe.kernel_launcher.json'),
      );
    });

    test('adjacent config finds existing .exe-stripped sidecar', () {
      final Directory tmp = Directory.systemTemp.createTempSync('kl_adjacent');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final exe = '${tmp.path}\\create_probe_kernel.exe';
      File('${tmp.path}\\create_probe_kernel.kernel_launcher.json')
          .writeAsStringSync('{}');
      final File? file = adjacentConfigFile(exe);
      expect(file, isNotNull);
      expect(file!.path, endsWith('create_probe_kernel.kernel_launcher.json'));
    });
  });

  group('deleteScratchQuietly', () {
    test('removes an existing scratch directory', () {
      final Directory tmp = Directory.systemTemp.createTempSync('kl_scratch');
      File('${tmp.path}/entry').writeAsStringSync('x');
      deleteScratchQuietly(tmp);
      expect(tmp.existsSync(), isFalse);
    });

    test('ignores a scratch directory that is already gone', () {
      final Directory parent = Directory.systemTemp.createTempSync(
        'kl_scratch_parent',
      );
      addTearDown(() => parent.deleteSync(recursive: true));
      final tmp = Directory('${parent.path}/scratch')..createSync();
      final sibling = File('${parent.path}/sibling')..writeAsStringSync('keep');
      tmp.deleteSync(recursive: true);
      expect(() => deleteScratchQuietly(tmp), returnsNormally);
      expect(tmp.existsSync(), isFalse, reason: 'the directory stays absent');
      expect(sibling.existsSync(), isTrue, reason: 'a sibling is untouched');
      expect(sibling.readAsStringSync(), 'keep');
    });
  });

  group(
    'the launcher binary',
    skip: Platform.isWindows ? 'POSIX signals' : null,
    () {
      late Directory tmp;
      late String launcher;

      setUp(() {
        tmp = Directory.systemTemp.createTempSync('kl_signal');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final runfiles = Runfiles.create();
        final String built = runfiles.rlocation(
          Platform.environment['KERNEL_LAUNCHER_RLOCATION']!,
        );
        launcher = '${tmp.path}/launcher';
        File(built).copySync(launcher);
        Process.runSync('chmod', ['+x', launcher]);
        File('${tmp.path}/server.dart').writeAsStringSync(_serverSource);
        File('$launcher.kernel_launcher.json').writeAsStringSync(
          jsonEncode({
            'dart_exec': Platform.resolvedExecutable,
            'dill_exec': '${tmp.path}/server.dart',
          }),
        );
      });

      /// A launcher run: its output so far, and the first line it printed.
      Future<_Run> start([List<String>? command]) async {
        final List<String> argv = command ?? <String>[launcher];
        final Process launched = await Process.start(
          argv.first,
          argv.sublist(1),
        );
        addTearDown(launched.kill);
        final run = _Run(launched);
        await run.firstLine.timeout(const Duration(seconds: 60));
        return run;
      }

      Future<bool> portOpen(int port) async {
        try {
          final Socket socket = await Socket.connect(
            InternetAddress.loopbackIPv4,
            port,
            timeout: const Duration(seconds: 2),
          );
          socket.destroy();
          return true;
        } on SocketException {
          return false;
        }
      }

      Future<void> expectGone(_Run run) async {
        expect(await portOpen(run.port), isFalse, reason: 'no orphan holds it');
        expect(
          Process.runSync('kill', ['-0', '${run.childPid}']).exitCode,
          isNot(0),
          reason: 'the VM process is gone',
        );
      }

      for (final MapEntry<ProcessSignal, int> entry in <ProcessSignal, int>{
        ProcessSignal.sigterm: 143,
        ProcessSignal.sighup: 129,
      }.entries) {
        test(
          '${entry.key} reaches the VM, frees its port and sets the status',
          () async {
            final _Run run = await start();
            expect(await portOpen(run.port), isTrue, reason: 'it serves');

            run.process.kill(entry.key);

            expect(
              await run.process.exitCode.timeout(const Duration(seconds: 30)),
              entry.value,
            );
            await expectGone(run);
          },
        );
      }

      test(
        'SIGINT without a terminal is forwarded and the VM finishes',
        () async {
          final _Run run = await start();

          run.process.kill(ProcessSignal.sigint);

          expect(
            await run.process.exitCode.timeout(const Duration(seconds: 30)),
            7,
            reason: "the VM's own exit status",
          );
          expect(await run.output, contains('clean'));
          await expectGone(run);
        },
      );

      test('a launcher copied without its kernel names the missing file', () {
        File('$launcher.kernel_launcher.json').writeAsStringSync(
          jsonEncode({
            'dart_exec': Platform.resolvedExecutable,
            'dill_exec': '${tmp.path}/gone.dill',
          }),
        );
        final ProcessResult result = Process.runSync(launcher, const []);
        expect(result.exitCode, 1);
        expect(result.stderr, contains('${tmp.path}/gone.dill'));
        expect(result.stderr, contains('launcher alone cannot run'));
      });

      test('a launcher copied without its config says so', () {
        File('$launcher.kernel_launcher.json').deleteSync();
        final ProcessResult result = Process.runSync(launcher, const []);
        expect(result.exitCode, 1);
        expect(result.stderr, contains('could not locate'));
        expect(result.stderr, contains('launcher alone cannot run'));
      });

      test('config vm_options reach the VM and arguments still pass', () {
        File('${tmp.path}/program.dart').writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          "  if (args.contains('--fail')) assert(false, 'vmopt_boom');\n"
          "  stdout.writeln(args.join('|'));\n"
          '}\n',
        );
        File('$launcher.kernel_launcher.json').writeAsStringSync(
          jsonEncode({
            'dart_exec': Platform.resolvedExecutable,
            'dill_exec': '${tmp.path}/program.dart',
            'vm_options': ['--enable-asserts'],
          }),
        );
        final ProcessResult fail = Process.runSync(launcher, ['--fail']);
        expect(fail.exitCode, isNot(0));
        expect(fail.stderr, contains('vmopt_boom'));
        final ProcessResult args = Process.runSync(launcher, ['a', 'b c']);
        expect(args.exitCode, 0, reason: '${args.stderr}');
        expect(args.stdout, contains('a|b c'));
      });

      test("dart_cli in the config is the VM's resolved executable", () {
        File('${tmp.path}/program.dart').writeAsStringSync(
          "import 'dart:io';\n"
          'void main() => stdout.writeln(Platform.resolvedExecutable);\n',
        );
        final cli = '${tmp.path}/sdk/bin/dart';
        File('$launcher.kernel_launcher.json').writeAsStringSync(
          jsonEncode({
            'dart_exec': Platform.resolvedExecutable,
            'dill_exec': '${tmp.path}/program.dart',
            'dart_cli_exec': cli,
          }),
        );
        final ProcessResult result = Process.runSync(launcher, const []);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect((result.stdout as String).trim(), cli);
      });

      test('RULES_DART_VM_OPTIONS reaches the VM', () {
        File('${tmp.path}/program.dart').writeAsStringSync(
          "import 'dart:io';\n"
          'void main(List<String> args) {\n'
          "  if (args.contains('--fail')) assert(false, 'vmopt_boom');\n"
          '}\n',
        );
        File('$launcher.kernel_launcher.json').writeAsStringSync(
          jsonEncode({
            'dart_exec': Platform.resolvedExecutable,
            'dill_exec': '${tmp.path}/program.dart',
          }),
        );
        final ProcessResult result = Process.runSync(
          launcher,
          ['--fail'],
          environment: {'RULES_DART_VM_OPTIONS': '--enable-asserts'},
        );
        expect(result.exitCode, isNot(0));
        expect(result.stderr, contains('vmopt_boom'));
      });

      test('a launcher with a closed stdin starts and forwards', () async {
        final _Run run = await start([
          '/bin/sh',
          '-c',
          r'exec "$0" <&-',
          launcher,
        ]);

        run.process.kill();

        expect(
          await run.process.exitCode.timeout(const Duration(seconds: 30)),
          143,
        );
        await expectGone(run);
      });

      // `script` runs the launcher under a pty, as a shell does: stdin is a
      // terminal and the character ^C (0x03) becomes a SIGINT to the whole
      // foreground group, the launcher and the VM. The launcher must wait for
      // the VM's slow shutdown, not die at once.
      test(
        'Ctrl-C under a terminal: the launcher waits for the VM',
        skip: !Platform.isLinux || _scriptMissing()
            ? 'needs util-linux `script`'
            : null,
        () async {
          if (!await _hasWorkingPty()) {
            markTestSkipped('needs a working PTY (`/dev/ptmx`)');
            return;
          }
          final _Run run = await start([
            'script',
            '-qfec',
            'trap : INT; $launcher; echo launcher_status=\$?',
            '/dev/null',
          ]);

          run.process.stdin.write('\x03');
          await run.process.stdin.flush();

          await run.process.exitCode.timeout(const Duration(seconds: 30));
          final String output = await run.output;
          expect(output, contains('clean'));
          expect(
            output,
            contains('launcher_status=7'),
            reason: "the launcher returns the VM's status after its shutdown",
          );
          expect(await run.output, contains('clean'));
          await expectGone(run);
        },
      );
    },
  );
}

/// Windows: the launcher is killed (`TerminateProcess`, as `bazel run` being
/// stopped does) and the VM it started must go with it, through the job object.
void _windowsLauncherTests() {
  final String? windowsOnly = Platform.isWindows ? null : 'Windows only';
  group('the launcher binary on Windows', skip: windowsOnly, () {
    late Directory tmp;
    late String launcher;

    void configure(String program) {
      File('${tmp.path}/program.dart').writeAsStringSync(program);
      File('$launcher.kernel_launcher.json').writeAsStringSync(
        jsonEncode({
          'dart_exec': Platform.resolvedExecutable,
          'dill_exec': '${tmp.path}/program.dart',
        }),
      );
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('kl_win');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } on FileSystemException {
          // A just-killed VM may still hold a handle for a moment.
        }
      });
      final String built = Runfiles.create().rlocation(
        Platform.environment['KERNEL_LAUNCHER_RLOCATION']!,
      );
      launcher = '${tmp.path}\\launcher.exe';
      File(built).copySync(launcher);
    });

    bool alive(int pid) {
      // The default table lists the image name, then the pid as its own token.
      final ProcessResult result = Process.runSync('tasklist', [
        '/FI',
        'PID eq $pid',
        '/NH',
      ]);
      return (result.stdout as String).split(RegExp(r'\s+')).contains('$pid');
    }

    test("the exit code of the program is the launcher's", () async {
      configure("import 'dart:io'; void main() => exit(3);");
      final ProcessResult result = await Process.run(launcher, const []);
      expect(result.exitCode, 3, reason: '${result.stderr}');
    });

    test('a deliberate background child survives a normal exit', () async {
      File('${tmp.path}\\sleeper.dart').writeAsStringSync(
        "import 'dart:io'; Future<void> main() async { await Future<void>.delayed(const Duration(minutes: 5)); exit(0); }",
      );
      final sleeper = '${tmp.path}/sleeper.dart';
      configure(
        "import 'dart:io';\n"
        'Future<void> main() async {\n'
        '  final p = await Process.start(Platform.resolvedExecutable, [r"$sleeper"], mode: ProcessStartMode.detached);\n'
        '  stdout.writeln(p.pid);\n'
        '  await stdout.flush();\n'
        '}\n',
      );
      final ProcessResult result = await Process.run(launcher, const []);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final int sleeperPid = int.parse((result.stdout as String).trim());
      addTearDown(
        () => Process.runSync('taskkill', ['/F', '/PID', '$sleeperPid']),
      );
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(
        alive(sleeperPid),
        isTrue,
        reason: 'the job let go on a normal exit',
      );
    });

    test('killing the launcher ends the VM it started', () async {
      configure(_serverSource);
      final Process launched = await Process.start(launcher, const []);
      addTearDown(launched.kill);
      final run = _Run(launched);
      await run.firstLine.timeout(const Duration(seconds: 60));
      final int vmPid = run.childPid;
      expect(alive(vmPid), isTrue, reason: 'the VM runs');

      launched.kill();
      await launched.exitCode.timeout(const Duration(seconds: 30));

      final DateTime deadline = DateTime.now().add(const Duration(seconds: 15));
      while (alive(vmPid) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(alive(vmPid), isFalse, reason: 'no orphan outlives the launcher');
    });
  });
}

bool _scriptMissing() => Process.runSync('which', ['script']).exitCode != 0;

Future<bool> _hasWorkingPty() async {
  if (!File('/dev/ptmx').existsSync()) return false;
  final Process probe;
  try {
    probe = await Process.start('script', ['-qec', 'true', '/dev/null']);
  } on ProcessException {
    return false;
  }
  unawaited(probe.stdout.drain<void>());
  unawaited(probe.stderr.drain<void>());
  try {
    return await probe.exitCode.timeout(const Duration(seconds: 5)) == 0;
  } on TimeoutException {
    probe.kill();
    await probe.exitCode.timeout(
      const Duration(seconds: 2),
      onTimeout: () => -1,
    );
    return false;
  }
}

/// One launcher run: collects its output and reads the VM's pid and port.
class _Run {
  _Run(this.process) {
    _stdoutDone = process.stdout.transform(utf8.decoder).listen((String text) {
      _buffer.write(text);
      final String? line = _firstLine(_buffer.toString());
      if (line != null && !_first.isCompleted) _first.complete(line);
    }).asFuture<void>();
  }

  final Process process;
  final StringBuffer _buffer = StringBuffer();
  final Completer<String> _first = Completer<String>();
  late final Future<void> _stdoutDone;

  static String? _firstLine(String text) {
    final int end = text.indexOf('\n');
    return end < 0 ? null : text.substring(0, end).trim();
  }

  Future<String> get firstLine => _first.future;

  int get childPid => int.parse(_buffer.toString().split(RegExp(r'\s+'))[0]);

  int get port => int.parse(_buffer.toString().split(RegExp(r'\s+'))[1]);

  /// All the output, once the launcher has exited.
  Future<String> get output async {
    await process.exitCode;
    await _stdoutDone;
    return _buffer.toString();
  }
}
