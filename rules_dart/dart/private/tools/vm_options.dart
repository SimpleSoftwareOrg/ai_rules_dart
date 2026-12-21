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
  final String? fromEnv = env['RULES_DART_VM_OPTIONS'];
  if (fromEnv != null) {
    for (final String option in fromEnv.split(RegExp(r'\s+'))) {
      if (option.isNotEmpty) options.add(option);
    }
  }
  return options;
}
