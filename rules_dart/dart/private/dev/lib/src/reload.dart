/// Pure decisions behind reloading and restarting.
library;

/// What started a rebuild.
enum DevTrigger {
  /// The `r` key.
  reload,

  /// The `R` key.
  restart,

  /// A changed Dart source file with `--watch`.
  sourceChange,
}

/// What the session should do after a build or reload attempt.
enum DevAction {
  /// Leave the running program alone.
  keepRunning,

  /// Hot reload the new kernel into the running program.
  reload,

  /// Stop the program and start it again.
  restart,
}

/// Chooses the action after a build for [trigger].
DevAction decideAfterBuild({
  required DevTrigger trigger,
  required bool buildSucceeded,
}) {
  if (!buildSucceeded) return DevAction.keepRunning;
  if (trigger == DevTrigger.restart) return DevAction.restart;
  return DevAction.reload;
}

/// The result of asking the VM service to reload.
class ReloadOutcome {
  /// A successful reload.
  const ReloadOutcome.success() : success = true, reason = null;

  /// A rejected reload with [reason].
  const ReloadOutcome.rejected(String this.reason) : success = false;

  /// Whether the VM accepted the new kernel.
  final bool success;

  /// Why the VM rejected it, or null on success.
  final String? reason;
}

/// Chooses the action after a reload attempt.
DevAction decideAfterReload(ReloadOutcome outcome) =>
    outcome.success ? DevAction.keepRunning : DevAction.restart;

/// Combines two queued triggers, keeping a restart if either asked for one.
DevTrigger mergeTriggers(DevTrigger first, DevTrigger second) =>
    first == DevTrigger.restart || second == DevTrigger.restart
    ? DevTrigger.restart
    : DevTrigger.reload;
