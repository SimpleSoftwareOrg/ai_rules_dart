import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:runfiles/runfiles.dart';
import 'package:vm_service/vm_service.dart';

const _assertMarker = 'vm_options_assert_fired';
const _option = '--enable-asserts';
const _vmOptionsPrefix = 'vm_options=';
const _serviceMarker = 'The Dart VM service is listening on ';

Future<void> main(List<String> args) async {
  if (args.length != 8) {
    stderr.writeln(
      'usage: vm_options_run_test.dart <kernel-no-asserts> <kernel-asserts> '
      '<kernel-flag> <kernel-observe> <jit-no-asserts> <jit-asserts> '
      '<jit-flag> <jit-observe>',
    );
    exit(64);
  }
  final runfiles = Runfiles.create();
  final List<String> launchers = [
    for (final String arg in args) runfiles.rlocation(arg),
  ];

  for (final (String kind, int offset) in [
    ('kernel', 0),
    ('jit-snapshot', 4),
  ]) {
    final String plain = launchers[offset];
    final String asserts = launchers[offset + 1];
    final String flag = launchers[offset + 2];

    _expectNoAssert(plain, kind, 'without vm_options');
    _expectVmOption(plain, kind, 'without vm_options', present: false);
    _expectVmOption(
      plain,
      kind,
      'from RULES_DART_VM_OPTIONS',
      environment: {'RULES_DART_VM_OPTIONS': _option},
    );
    _expectVmOption(asserts, kind, 'from vm_options');
    _expectVmOption(flag, kind, 'from --@rules_dart//dart:vm_options');
    _expectNoLegacyServiceFlags(plain, kind, 'without vm_options');
    _expectNoLegacyServiceFlags(asserts, kind, 'from vm_options');
    _expectResolvedExecutable(plain, kind);

    if (kind == 'kernel') {
      _expectAssert(
        plain,
        kind,
        'from RULES_DART_VM_OPTIONS',
        environment: {'RULES_DART_VM_OPTIONS': _option},
      );
      _expectAssert(asserts, kind, 'from vm_options');
      _expectAssert(flag, kind, 'from --@rules_dart//dart:vm_options');
    }

    _expectArguments(asserts, kind, ['first', 'second arg']);
  }

  await _expectService(
    launchers[3],
    reason: 'kernel vm_options --enable-vm-service=0',
  );
  await _expectService(
    launchers[7],
    reason: 'jit-snapshot vm_options --enable-vm-service=0',
  );
  await _expectService(
    launchers[4],
    reason: 'jit-snapshot RULES_DART_VM_OPTIONS --enable-vm-service=0',
    environment: {
      'RULES_DART_VM_OPTIONS':
          '--enable-vm-service=0 --pause-isolates-on-start',
    },
  );

  stdout.writeln(
    'PASS: VM options, the VM service and arguments reach both launchers',
  );
}

ProcessResult _run(
  String launcher,
  List<String> arguments, {
  Map<String, String>? environment,
}) {
  return Process.runSync(
    launcher,
    arguments,
    environment: environment,
    // Windows cannot start a `.bat` snapshot launcher directly; cmd.exe runs
    // it. The kernel launcher is a native `.exe` on every host.
    runInShell: Platform.isWindows && launcher.toLowerCase().endsWith('.bat'),
  );
}

void _expectNoAssert(String launcher, String kind, String reason) {
  final ProcessResult result = _run(launcher, ['--assert-fail', 'kept']);
  _require(
    ok:
        result.exitCode == 0 &&
        '${result.stdout}'.contains('args=[--assert-fail],[kept]'),
    message:
        '$kind $reason: expected exit 0 and forwarded arguments, got '
        '${result.exitCode}:\n${result.stdout}${result.stderr}',
  );
}

void _expectAssert(
  String launcher,
  String kind,
  String reason, {
  Map<String, String>? environment,
}) {
  final ProcessResult result = _run(launcher, [
    '--assert-fail',
  ], environment: environment);
  _require(
    ok: result.exitCode != 0 && '${result.stderr}'.contains(_assertMarker),
    message:
        '$kind $reason: expected assertion "$_assertMarker", got '
        '${result.exitCode}:\n${result.stdout}${result.stderr}',
  );
}

void _expectVmOption(
  String launcher,
  String kind,
  String reason, {
  bool present = true,
  Map<String, String>? environment,
}) {
  final ProcessResult result = _run(
    launcher,
    const <String>[],
    environment: environment,
  );
  _require(
    ok: result.exitCode == 0,
    message:
        '$kind $reason: expected exit 0, got ${result.exitCode}:\n'
        '${result.stdout}${result.stderr}',
  );
  final List<String>? executableArguments = _parseVmOptions('${result.stdout}');
  _require(
    ok: executableArguments != null,
    message:
        '$kind $reason: program did not print $_vmOptionsPrefix to stdout:\n'
        '${result.stdout}${result.stderr}',
  );
  final bool hasOption = executableArguments!.contains(_option);
  _require(
    ok: hasOption == present,
    message:
        '$kind $reason: expected $_option ${present ? 'in' : 'not in'} '
        'Platform.executableArguments, got $executableArguments',
  );
}

List<String>? _parseVmOptions(String stdout) {
  for (final String line in const LineSplitter().convert(stdout)) {
    if (line.startsWith(_vmOptionsPrefix)) {
      final Object? decoded = jsonDecode(
        line.substring(_vmOptionsPrefix.length),
      );
      return (decoded! as List<Object?>).cast<String>();
    }
  }
  return null;
}

void _expectResolvedExecutable(String launcher, String kind) {
  final ProcessResult result = _run(launcher, const <String>[]);
  _require(
    ok: result.exitCode == 0,
    message:
        '$kind resolved executable: expected exit 0, got ${result.exitCode}:\n'
        '${result.stdout}${result.stderr}',
  );
  String? resolved;
  for (final String line in const LineSplitter().convert('${result.stdout}')) {
    if (line.startsWith('resolved_executable=')) {
      resolved = line.substring('resolved_executable='.length);
    }
  }
  final String name = resolved == null
      ? ''
      : resolved.split(RegExp(r'[\\/]')).last.toLowerCase();
  _require(
    ok:
        resolved != null &&
        (name == 'dart' || name == 'dart.exe') &&
        // The quiet VM's `dart` links to the SDK's, except on Windows, where
        // the quiet VM is a copy of the SDK.
        resolved.contains('.quiet_vm') == Platform.isWindows,
    message:
        "$kind: expected Platform.resolvedExecutable to name the SDK's dart "
        'CLI, got $resolved',
  );
  final ProcessResult command = Process.runSync(resolved!, const <String>[
    'compile',
    'js',
    '--version',
  ]);
  _require(
    ok: command.exitCode == 0,
    message:
        '$kind: running a subcommand through Platform.resolvedExecutable '
        'failed (${command.exitCode}):\n${command.stdout}${command.stderr}',
  );
}

void _expectNoLegacyServiceFlags(String launcher, String kind, String reason) {
  final ProcessResult result = _run(launcher, const <String>[]);
  _require(
    ok: result.exitCode == 0,
    message:
        '$kind $reason: expected exit 0, got ${result.exitCode}:\n'
        '${result.stdout}${result.stderr}',
  );
  final List<String>? executableArguments = _parseVmOptions('${result.stdout}');
  _require(
    ok: executableArguments != null,
    message:
        '$kind $reason: program did not print $_vmOptionsPrefix to stdout:\n'
        '${result.stdout}${result.stderr}',
  );
  for (final flag in const ['--disable-experimental-vm-service', '--no-dds']) {
    _require(
      ok: !executableArguments!.contains(flag),
      message:
          '$kind $reason: expected $flag not in Platform.executableArguments, '
          'got $executableArguments',
    );
  }
}

void _expectArguments(String launcher, String kind, List<String> arguments) {
  final ProcessResult result = _run(launcher, arguments);
  final expected = 'args=${arguments.map((arg) => '[$arg]').join(',')}';
  _require(
    ok: result.exitCode == 0 && '${result.stdout}'.contains(expected),
    message:
        '$kind did not receive "$expected" (exit ${result.exitCode}):\n'
        '${result.stdout}${result.stderr}',
  );
}

Future<void> _expectService(
  String launcher, {
  String? reason,
  Map<String, String>? environment,
}) async {
  final Process process = await Process.start(
    launcher,
    const <String>[],
    environment: environment,
    runInShell: Platform.isWindows && launcher.toLowerCase().endsWith('.bat'),
  );
  final found = Completer<Uri>();
  final stderrText = StringBuffer();
  void checkLine(String line) {
    final int at = line.indexOf(_serviceMarker);
    if (at >= 0 && !found.isCompleted) {
      found.complete(
        Uri.parse(line.substring(at + _serviceMarker.length).trim()),
      );
    }
  }

  final StreamSubscription<String> output = process.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(checkLine);
  final StreamSubscription<String> errors = process.stderr
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((String line) {
        stderrText.writeln(line);
        checkLine(line);
      });
  try {
    final Uri address = await found.future.timeout(
      const Duration(seconds: 30),
      onTimeout: () => throw StateError(
        '${reason ?? 'VM'} did not print a VM service address:\n$stderrText',
      ),
    );
    final segments = <String>[
      for (final String segment in address.pathSegments)
        if (segment.isNotEmpty) segment,
      'ws',
    ];
    final Uri wsUri = address.replace(scheme: 'ws', pathSegments: segments);
    final WebSocket socket = await WebSocket.connect('$wsUri')
        .timeout(const Duration(seconds: 10));
    final service = VmService(socket, socket.add, disposeHandler: socket.close);
    try {
      final VM vm = await service.getVM().timeout(const Duration(seconds: 10));
      _require(
        ok: vm.name != null,
        message: 'the kernel VM service returned no VM name',
      );
    } finally {
      await service.dispose();
      await socket.close();
    }
  } finally {
    await output.cancel();
    await errors.cancel();
    process.kill();
    await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process.kill(ProcessSignal.sigkill);
        return process.exitCode;
      },
    );
  }
}

void _require({required bool ok, required String message}) {
  if (!ok) throw StateError(message);
}
