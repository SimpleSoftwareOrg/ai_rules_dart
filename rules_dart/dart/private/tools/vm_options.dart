// @dart=3.11

/// VM options and debug-service messages shared by the `dart_binary` launcher
/// and `dart_test`'s runner.
library;

/// The VM option that starts the Dart VM service on a free port.
const String enableVmServiceFlag = '--enable-vm-service=0';

/// The VM option that pauses a plain `main()` before it runs, for a debugger.
const String pauseIsolatesOnStartFlag = '--pause-isolates-on-start';

/// The VM flags that serve the VM service directly from the VM without DDS or
/// the external VM service isolate snapshot: `runtime_files` excludes both
/// snapshots. `--ignore-unrecognized-flags` keeps SDKs before 3.14 (which lack
/// `--disable-experimental-vm-service`) working even when `test_runner` is
/// prebuilt on a newer SDK. The same flags are in `CoverageConfig.vmFlags`.
const List<String> _debugVmServiceFlags = [
  '--ignore-unrecognized-flags',
  enableVmServiceFlag,
  '--disable-experimental-vm-service',
  '--no-dds',
];

/// The VM options a plain `main()` debug run passes before its kernel.
const List<String> debugPlainMainVmFlags = [
  ..._debugVmServiceFlags,
  pauseIsolatesOnStartFlag,
];

/// The VM options a debug `package:test` run passes before the runner.
const List<String> debugVmServiceFlags = _debugVmServiceFlags;

/// The line that announces [uri] to a debugger, in the form IDEs read.
String vmServiceListeningLine(Uri uri) =>
    'The Dart VM service is listening on $uri';

/// The VM options a run starts with: the launcher config's `vm_options`
/// (the target's attribute, then the build flag), then the space-separated
/// `RULES_DART_VM_OPTIONS` environment variable.
List<String> launchVmOptions(
  Map<String, dynamic> config,
  Map<String, String> env,
) {
  final options = <String>[];
  final Object? configured = config['vm_options'];
  if (configured is List) {
    for (final Object? option in configured) {
      if (option is String && option.isNotEmpty) options.add(option);
    }
  }
  options.addAll(splitVmOptions(env['RULES_DART_VM_OPTIONS']));
  return options;
}

/// Whether [option] asks the VM to open a service or debugger endpoint.
bool vmOptionRequestsService(String option) {
  final String normalized = option.replaceAll('=', ' ').replaceAll('\t', ' ');
  final List<String> parts = normalized
      .split(' ')
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return false;
  final String name = parts[0];
  if (parts.length > 1 && parts[1].toLowerCase() == 'false') return false;
  if (name == '--observe' ||
      name == '--enable-vm-service' ||
      name == '--serve-devtools') {
    return true;
  }
  return name.startsWith('--pause-isolates-');
}

/// Splits a space-separated VM options environment variable into options.
List<String> splitVmOptions(String? value) {
  if (value == null) return const <String>[];
  return <String>[
    for (final option in value.split(RegExp(r'\s+')))
      if (option.isNotEmpty) option,
  ];
}

/// The VM flags a quiet JIT VM needs when any of [options] asks for a service.
///
/// The quiet VM has no `dart_runtime_service_vm.dart.snapshot` (the new VM
/// service isolate) or `dds_aot.dart.snapshot`, and the legacy service serves
/// the same protocol without either.
List<String> legacyVmServiceFlags({
  required bool needed,
  required Iterable<String> options,
}) {
  if (!needed || !options.any(vmOptionRequestsService)) {
    return const <String>[];
  }
  return const <String>['--disable-experimental-vm-service', '--no-dds'];
}

/// The VM flags that make the VM report [dartCli] as the executable that
/// started it (`Platform.resolvedExecutable` and `Platform.executable`).
///
/// A `dart` CLI launcher starts its VM with these; a launcher that starts the
/// quiet VM directly must pass them too, so a program that runs
/// `Platform.resolvedExecutable <command>` reaches the CLI.
List<String> resolvedExecutableFlags(String? dartCli) {
  if (dartCli == null || dartCli.isEmpty) return const <String>[];
  return <String>[
    '--resolved_executable_name=$dartCli',
    '--executable_name=$dartCli',
  ];
}
