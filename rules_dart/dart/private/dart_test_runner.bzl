"""The `package:test` runner that `dart_test` runs a test through.

`dart_test` compiles a test at build time and runs it under `package:test`'s own
runner, because that runner is what implements the protocols Bazel asks a test
framework to honour: `--test_filter`, sharding, and a per-case result report.
Run directly, a test file gets none of them, and `package:test` applies a
hard-coded 30-second timeout per case besides — a second authority over time
that Bazel's `size`/`timeout` already owns.

The runner and the test must come from the same `package:test`: they talk over
a protocol private to that package's version, so a runner pinned by rules_dart
would drift from the version a user's lockfile resolves. The runner is therefore
built from the user's own `package:test`, once per version, inside the spoke
repository that provides it: the spoke's public `test` target is a
`dart_test_package` that forwards the library unchanged and carries the runner
beside it, and `dart_test` finds the runner on whichever direct dependency is
`package:test`.

The runner is large, and the VM compiles its kernel again on every test run:
about 0.37 s of each test's startup. So the spoke also keeps an app-JIT
snapshot of the runner. It is taken by running one real test under the runner
(`runner_training_test.dart`, compiled by `dart_test_kernel`), so it holds the
code a test takes, and it starts in about 0.12 s. The snapshot is built only
when the exec and target SDKs are the same `dart`: an app-JIT snapshot is
accepted only by the VM that wrote it, and the snapshot is written by the exec
SDK but run by the target SDK in the test. Where they differ, there is no
snapshot and the kernel is run as before. It is also not built on Windows,
where the training scratch directory has no room under the path limit (see
`app_jit_snapshot.dart`), so the snapshot would depend on the build's path.

The training run is `--deterministic` and targets an unknown CPU, and runs with
the same inputs at the keyed absolute training path for its output in the same
environment each time, from a copy of the SDK's `dart` (see
`app_jit_snapshot.dart`). Those make the snapshot the same across builds and across SDK install locations. The
baseline-CPU target is meant to let a remote cache share it across CPUs. The
snapshot's action key does not record the CPU features its code uses, so that
intent is the only guard against a cache serving code a CPU cannot run.

Like a `dart_binary` `jit-snapshot` training, the runner training is
byte-identical across builds: `package:test` derives heap strings from the
training run's own paths, but at the keyed training path those read the
same on every build. The JSON report every real test writes holds the `pid`
and times, so the training writes none; the runner's entrypoint trains that code
on constant events instead. On macOS the training also exits before the events of the
runner's signal watchers arrive, whose number varies (see `_RUNNER_MAIN`). The
action key holds no absolute path, so remote caching
stays on for it with the fallback off: the first machine's snapshot is reused
and every dependant keeps one action key.

`//dart:test_runner_snapshot` turns the snapshot off for the whole build: the
kernel runs instead, as before. Use it for a snapshot that misbehaves.

When the keyed training path is blocked by an entry another user owns, or its
lock stays held past `--@rules_dart//dart:jit_snapshot_lock_timeout` seconds,
the snapshot action fails and names the entry rather than training elsewhere
under the same action key. `//dart:jit_snapshot_fallback` allows the
non-reproducible private-scratch fallback instead, and is part of the action's
command line, so builds that allow it and builds that do not have different
action keys. A fallback-trained snapshot stays cached under the same action
key (in the local action cache and the output tree) until `bazel clean`, so a
build after the host is fixed keeps the fallback bytes. With the flag on, both
snapshot actions carry `no-cache`, so they are never uploaded to or served
from a disk or remote cache.

The runner spawns each test in an isolate group of its own, where nothing of its
snapshot can be used, so the VM would otherwise compile `package:test`'s code
again in every test. With `//dart:test_suite_host` on (the default), the spoke
keeps one more snapshot, the suite host (`dart_test_suite_host`): the suite side
of `package:test`, trained under the same rules, which loads the test's own
kernel. The runner spawns it in place of that kernel. The VM keeps the host's
copy of a library even where the test brings another version, so a test runs in
the host only when it is linked against the base kernel the host holds. The one
check of that is `_usable_suite_host` in `dart_test.bzl`.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("//dart:providers.bzl", "DartCompileInfo", "DartImportCheckInfo", "DartInfo")
load("//dart/private:common.bzl", "JIT_SNAPSHOT_LOCK_TIMEOUT_DEFAULT", "jit_train_key", "kernel_sdk_mismatch_error", "sdk_dartvm", "writable_home_env")
load("//dart/private:dart_compile.bzl", "jit_tool_entry")
load("//dart/private:dart_import_check.bzl", "dart_import_check_aspect")
load("//dart/private:dart_kernel.bzl", "DartKernelInfo", "dart_kernel_module_aspect")
load("//dart/private:test_runner_info.bzl", "DartTestSuiteHostInfo", _DartTestRunnerInfo = "DartTestRunnerInfo", _DartTestRunnerSnapshotInfo = "DartTestRunnerSnapshotInfo")

# rules_flutter v0.28.1 to v0.28.5 load this file from a generated
# `flutter_test_package.bzl`. The restriction returns once a rules_flutter
# release carrying `1830f36e` is the documented minimum.
visibility("public")

DartTestRunnerInfo = _DartTestRunnerInfo
DartTestRunnerSnapshotInfo = _DartTestRunnerSnapshotInfo

DartTestKernelInfo = provider(
    doc = "A test compiled to the kernel that runs under a `package:test` runner.",
    fields = {
        "dill": "File: the kernel, declared where the runner's `--precompiled` layout expects it.",
        "precompiled_dir": "str or None: the `--precompiled` directory holding `dill`, as an exec-root path. None for the suite host's kernel, which is no test.",
        "test_path": "str: the test's path as the runner names it, under `precompiled_dir`.",
        "source": "File: the test's source, which the runner reads for its annotations.",
        "base_dill": "File or None: the shared base kernel `dill` is a delta against.",
    },
)

DartTestRunnerMainInfo = provider(
    doc = "Marks the generated `package:test` runner entrypoint (`dart_test_runner_main`). The runner `dart_binary(compile_mode = \"kernel\")` compiles modularly by default (stripping source text from `.kmod` modules), and omits embedded sources if it falls back to a whole-program kernel.",
    fields = {},
)

# The variable that tells the runner's entrypoint that this run trains the
# snapshot; its value names the scratch file for the constant JSON events. Only the
# snapshot action sets it. The test launcher strips every
# `RULES_DART_*` variable from the runner's environment, so no `--test_env`,
# `env` attribute or shell can set it for a real test.
_TRAINING_ENV = "RULES_DART_RUNNER_TRAINING"

# The runner's entrypoint. `package:test`'s own `bin/test.dart` does nothing but
# re-export this library, and `bin/` is not part of a pub spoke, which stages
# `lib/` only, so the call is written here instead.
#
# The runner cancels its two signal watchers last, which closes a pipe each. macOS
# reports the end of such a pipe once or, now and then, twice, and the snapshot
# holds how often each function ran, so a few trainings in a thousand wrote other
# bytes. A training on macOS therefore exits before it handles those events.
#
# A real test writes a JSON report, but the training run cannot: the report holds
# the `pid` and times, and its writes finish in no fixed order, so the snapshot
# would differ between builds. The training encodes, writes and parses constant
# values of the same shape instead, one completed step at a time.
_RUNNER_MAIN = """\
// Generated by rules_dart: the `package:test` runner, as `dart test` runs it.
import 'dart:convert';
import 'dart:io';

import 'package:stack_trace/stack_trace.dart';
import 'package:test/src/executable.dart' as runner;

void main(List<String> args) {
  // Windows trains no snapshot.
  final String? events = Platform.isWindows
      ? null
      : Platform.environment['%s'];
  if (events == null) {
    runner.main(args);
    return;
  }
  _train(events).then((_) => runner.main(args)).then((_) {
    if (Platform.isMacOS) exit(exitCode);
  });
}

/// Runs the code of the runner's JSON report on constant values.
Future<void> _train(String path) async {
  final metadata = {'skip': false, 'skipReason': null};
  final IOSink sink = File(path).openWrite();
  for (final Map<String, Object?> event in [
    {'protocolVersion': '0.1.1', 'runnerVersion': '1', 'pid': 1, 'type': 'start', 'time': 0},
    {'suite': {'id': 0, 'platform': 'vm', 'path': 'a_test.dart'}, 'type': 'suite', 'time': 0},
    {'test': {'id': 1, 'name': 'loading a_test.dart', 'suiteID': 0, 'groupIDs': <int>[], 'metadata': metadata, 'line': null, 'column': null, 'url': null}, 'type': 'testStart', 'time': 1},
    {'group': {'id': 2, 'suiteID': 0, 'parentID': null, 'name': '', 'metadata': metadata, 'testCount': 2, 'line': 13, 'column': 3, 'url': 'file:///a_test.dart'}, 'type': 'group', 'time': 1},
    {'testID': 1, 'result': 'success', 'skipped': false, 'hidden': true, 'type': 'testDone', 'time': 1},
    {'success': true, 'type': 'done', 'time': 1},
  ]) {
    sink.writeln(jsonEncode(event));
    await sink.flush();
  }
  await sink.close();
  Trace.parse(
    'package:test_core/scaffolding.dart 142:22  test\\n'
    'a_test.dart 13:5                           main.<fn>\\n'
    'package:test/test.dart 1:1                 group\\n'
    'a_test.dart 9:3                            main\\n',
  ).foldFrames((frame) => frame.package == 'test').toString();
}
""" % _TRAINING_ENV

def _dart_test_runner_main_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".dart")
    ctx.actions.write(output = out, content = _RUNNER_MAIN)
    return [
        DefaultInfo(files = depset([out])),
        DartTestRunnerMainInfo(),
    ]

dart_test_runner_main = rule(
    implementation = _dart_test_runner_main_impl,
    doc = "Writes the entrypoint the `package:test` runner is compiled from.",
)

def _runner_kernel(ctx, runner):
    """The `.dill` a kernel-mode `dart_binary` produced.

    Args:
      ctx: The rule context, for the error message.
      runner: The `dart_binary` target.

    Returns:
      The kernel File.
    """
    if DartCompileInfo in runner and runner[DartCompileInfo].compile_mode == "kernel":
        return runner[DartCompileInfo].executable
    dills = [f for f in runner[DefaultInfo].files.to_list() if f.extension == "dill"]
    if len(dills) != 1:
        fail("%s: `runner` must produce exactly one `.dill`, got %s" % (ctx.label, dills))
    return dills[0]

def _dart_test_package_impl(ctx):
    library = ctx.attr.library
    runner = _runner_kernel(ctx, ctx.attr.runner)
    sdk_version = (
        getattr(ctx.attr.runner[DartCompileInfo], "sdk_version", "") if DartCompileInfo in ctx.attr.runner else ""
    )
    if ctx.attr.snapshot != None:
        snapshot = ctx.attr.snapshot[DartTestRunnerSnapshotInfo].snapshot
        if snapshot != None:
            runner = snapshot
            sdk_version = ""

    # Forwarded beside `DartInfo`, because this target stands in for the library
    # in every `deps`. Without it, each test that depends on `package:test` would
    # find no module kernel for it and compile whole-program.
    forwarded = [library[DartKernelInfo]] if DartKernelInfo in library else []
    suite_host = ctx.attr.suite_host[DartTestSuiteHostInfo] if ctx.attr.suite_host != None else None
    checked = library[DartImportCheckInfo] if DartImportCheckInfo in library else None
    return [
        library[DefaultInfo],
        library[DartInfo],
        DartTestRunnerInfo(runner = runner, sdk_version = sdk_version, suite_host = suite_host),
        OutputGroupInfo(_validation = checked.stamps if checked else depset()),
    ] + forwarded

dart_test_package = rule(
    implementation = _dart_test_package_impl,
    attrs = {
        "library": attr.label(
            doc = "The `package:test` `dart_library`.",
            mandatory = True,
            providers = [DartInfo],
            aspects = [dart_kernel_module_aspect, dart_import_check_aspect],
        ),
        "runner": attr.label(
            doc = "A kernel-mode `dart_binary` built from `library`.",
            mandatory = True,
        ),
        "snapshot": attr.label(
            doc = "A `dart_test_runner_snapshot` of `runner`. Its snapshot runs in place of the kernel when one was built.",
            providers = [DartTestRunnerSnapshotInfo],
        ),
        "suite_host": attr.label(
            doc = "Experimental. The `dart_test_suite_host` tests start from, or None when `//dart:test_suite_host=false`.",
            default = None,
            providers = [DartTestSuiteHostInfo],
        ),
    },
    doc = "`package:test` as a dependency, carrying the runner built from it.",
)

def _training_lock_timeout(ctx, rule_name):
    lock_timeout = ctx.attr._lock_timeout[BuildSettingInfo].value
    if lock_timeout <= 0:
        fail("%s: `//dart:jit_snapshot_lock_timeout` must be above 0, got %r" % (rule_name, lock_timeout))
    return lock_timeout

def _training_args(ctx, exec_sdk, snapshot, lock_timeout):
    """The arguments every training starts with, up to its `--env` and `--copy` entries.

    Args:
      ctx: The rule context, carrying `_JIT_TRAINING_ATTRS`.
      exec_sdk: The `DartSdkInfo` that trains.
      snapshot: The snapshot File to write.
      lock_timeout: Seconds to wait for the training lock.

    Returns:
      `struct(args, package_config, dartvm, fallback_allowed)`.
    """
    dartvm = sdk_dartvm(exec_sdk)
    pkg_cfg = ctx.actions.declare_file(ctx.label.name + ".jit_package_config.json")
    ctx.actions.write(
        output = pkg_cfg,
        content = '{"configVersion": 2, "packages": []}\n',
    )
    args = ctx.actions.args()
    args.add(pkg_cfg, format = "--packages=%s")
    args.add(jit_tool_entry(ctx.files._tool))
    args.add(exec_sdk.dart, format = "--dart=%s")
    if dartvm != None:
        args.add(dartvm, format = "--dartvm=%s")
    args.add(snapshot, format = "--snapshot=%s")
    args.add("--train-key=" + jit_train_key(snapshot.short_path))
    if lock_timeout != JIT_SNAPSHOT_LOCK_TIMEOUT_DEFAULT:
        args.add("--lock-timeout=%d" % lock_timeout)
    args.add("--enable-asserts")

    # With the fallback allowed the trained bytes may be this host's
    # private-scratch ones, so the action carries `no-cache` and never
    # reaches a shared cache. Without it no dict is built and the action is as
    # before.
    fallback_allowed = ctx.attr._fallback[BuildSettingInfo].value
    if fallback_allowed:
        args.add("--fallback-allowed")
    return struct(args = args, package_config = pkg_cfg, dartvm = dartvm, fallback_allowed = fallback_allowed)

def _run_training(ctx, exec_sdk, training, snapshot, inputs, transitive_inputs, mnemonic, progress_message):
    ctx.actions.run(
        executable = exec_sdk.dart,
        arguments = [training.args],
        inputs = depset(
            direct = ctx.files._tool + [
                ctx.file._comma_patch,
                training.package_config,
                exec_sdk.dart,
            ] + inputs + ([training.dartvm] if training.dartvm != None else []),
            transitive = [exec_sdk.compile_files, exec_sdk.runtime_files] + transitive_inputs,
        ),
        outputs = [snapshot],
        mnemonic = mnemonic,
        progress_message = progress_message,
        env = writable_home_env(exec_sdk.dart, snapshot),
        execution_requirements = {"no-cache": "1"} if training.fallback_allowed else None,
        toolchain = "//dart:exec_tools_toolchain_type",
    )

def dart_test_runner_snapshot_impl(ctx):
    """Builds the `package:test` runner snapshot, or none where it cannot be built.

    Public so the execution-requirement unit tests can drive it with a
    capturing context; the `dart_test_runner_snapshot` rule runs it. See the
    module docstring for the training and caching behaviour.

    Args:
      ctx: The rule context.

    Returns:
      The `DefaultInfo` and `DartTestRunnerSnapshotInfo` the rule provides.
    """
    target_sdk = ctx.toolchains["//dart:toolchain_type"].dart_sdk_info
    exec_sdk = ctx.toolchains["//dart:exec_tools_toolchain_type"].dart_sdk_info

    # `//dart:test_runner_snapshot=false` opts the whole build out; see the
    # module docstring for why a build would.
    enabled = ctx.attr._enabled[BuildSettingInfo].value

    # An app-JIT snapshot runs only on the VM that wrote it. This action runs the
    # exec SDK's `dart`, but the test that runs the snapshot uses the target SDK's,
    # so the two must be the same binary. A cross-compile has no such binary, and
    # its tests fall back to the kernel.
    # The training run's scratch directory has no room under the Windows path
    # limit. A Windows exec host gets no snapshot, and its tests run the kernel.
    is_windows = exec_sdk.dart.basename.endswith(".exe")
    if not enabled or is_windows or exec_sdk.dart.path != target_sdk.dart.path:
        return [
            DefaultInfo(),
            DartTestRunnerSnapshotInfo(snapshot = None),
        ]

    mismatch = kernel_sdk_mismatch_error(ctx.label, "runner", ctx.attr.runner, exec_sdk.version)
    if mismatch != None:
        fail(mismatch)

    lock_timeout = _training_lock_timeout(ctx, "dart_test_runner_snapshot")

    runner = _runner_kernel(ctx, ctx.attr.runner)
    runner_runfiles = ctx.attr.runner[DefaultInfo].default_runfiles.files
    training = ctx.attr.training[DartTestKernelInfo]
    snapshot = ctx.actions.declare_file(ctx.label.name + ".jit")

    # `app_jit_snapshot.dart` trains at the keyed absolute path for this
    # output, where the runner, the precompiled training test and its source
    # are staged; the tool names the script and the `--precompiled` directory absolutely, keeps the
    # test path relative (the runner joins it onto `--precompiled` itself), and
    # trains with the constant directory as its working directory, so the test
    # path resolves into the staged tree. The environment is set here, and
    # nothing else from the action's environment reaches the training run, so
    # a developer's `DartTest.yaml` cannot change what the snapshot is trained
    # on. The training sees no path naming the build (see the module
    # docstring), so the snapshot is byte-identical across builds and remote
    # caching stays on for this action with the fallback off; with the fallback
    # allowed the action carries `no-cache` instead (see below), so a
    # fallback-trained snapshot is never uploaded to or served from a disk or
    # remote cache.
    job = _training_args(ctx, exec_sdk, snapshot, lock_timeout)
    args = job.args
    args.add("--env=DART_TEST_CONFIG=none/DartTest.yaml")
    args.add("--env=%s=events.json" % _TRAINING_ENV)
    args.add("--env=TMPDIR=.")
    args.add("--env=HOME=.")
    args.add(runner, format = "--copy=runner.dill=%s")
    args.add(training.precompiled_dir, format = "--copy-tree=precompiled=%s")
    args.add(training.source, format = "--copy=" + training.test_path + "=%s")
    args.add("--")
    args.add("runner.dill")
    args.add("--precompiled=precompiled")

    # Deterministic flags every test run passes (`suiteCommand` in
    # `test_runner.dart`), so the snapshot holds the expanded reporter and
    # timeout parsing. `--file-reporter=json:...` is omitted because
    # `package:test_core`'s `JsonReporter` writes runtime `pid` and elapsed
    # milliseconds, breaking snapshot byte-determinism across runs; the
    # entrypoint runs the code it needs on constant events (`_RUNNER_MAIN`).
    args.add("--reporter=expanded")
    args.add("--timeout=300s")
    args.add(training.test_path)
    _run_training(
        ctx,
        exec_sdk,
        job,
        snapshot,
        inputs = [runner, training.dill, training.source],
        transitive_inputs = [runner_runfiles],
        mnemonic = "DartTestRunnerSnapshot",
        progress_message = "Snapshotting the test runner %{label}",
    )
    return [
        DefaultInfo(files = depset([snapshot])),
        DartTestRunnerSnapshotInfo(snapshot = snapshot),
    ]

_JIT_TRAINING_ATTRS = {
    "_tool": attr.label(
        doc = "Every source the JIT tool imports, staged beside its entry in the action that trains the snapshot.",
        default = "//dart/private/tools:jit_tool_srcs",
        allow_files = True,
    ),
    "_comma_patch": attr.label(
        doc = "The `comma_patch.dart` source staged beside the JIT tool's entry when training a snapshot from source. Defaults to `//dart/private/tools:comma_patch.dart`.",
        default = "//dart/private/tools:comma_patch.dart",
        allow_single_file = True,
    ),
    "_fallback": attr.label(
        doc = "Whether `--fallback-allowed` is passed when the keyed training path is unavailable.",
        default = "//dart:jit_snapshot_fallback",
        providers = [BuildSettingInfo],
    ),
    "_lock_timeout": attr.label(
        doc = "Seconds the training waits for the keyed training lock. Passed as `--lock-timeout=` only when it differs from the default.",
        default = "//dart:jit_snapshot_lock_timeout",
        providers = [BuildSettingInfo],
    ),
}

dart_test_runner_snapshot = rule(
    implementation = dart_test_runner_snapshot_impl,
    attrs = {
        "runner": attr.label(
            doc = "A kernel-mode `dart_binary` built from `library`, as `dart_test_package`'s `runner`.",
            mandatory = True,
        ),
        "training": attr.label(
            doc = "A `dart_test_kernel` of the test the runner is trained on.",
            mandatory = True,
            providers = [DartTestKernelInfo],
        ),
        "_enabled": attr.label(
            doc = "Build setting gating snapshot training: when off, tests run the runner's kernel instead of a trained app-JIT snapshot. Defaults to `//dart:test_runner_snapshot`.",
            default = "//dart:test_runner_snapshot",
            providers = [BuildSettingInfo],
        ),
    } | _JIT_TRAINING_ATTRS,
    toolchains = [
        "//dart:toolchain_type",
        "//dart:exec_tools_toolchain_type",
    ],
    doc = "Runs one training test under the `package:test` runner and keeps the app-JIT snapshot that run writes. Empty where exec and target SDKs differ, where the exec host is Windows, or where `--@rules_dart//dart:test_runner_snapshot=false` turns snapshots off. Fails where the keyed training path is blocked by another user's entry, or its lock stays held past `--@rules_dart//dart:jit_snapshot_lock_timeout` seconds, unless `--@rules_dart//dart:jit_snapshot_fallback=true` allows the fallback.",
)

def _sdk_line(version):
    """The `major.minor` of a Dart SDK version."""
    return ".".join(version.split(".")[:2])

# The host calls the VM's embedding API, which an SDK of another line may not
# have: its tests run without the host, not into a build that fails. These are
# the lines of `versions.bzl`, as `suite_host_test.bzl` checks. A load of that
# file from here would fetch every package again for each new SDK.
SUITE_HOST_SDK_LINES = ["3.12", "3.13", "3.14"]

def dart_test_suite_host_impl(ctx):
    """Builds the suite host's snapshot, or none where it cannot be built.

    Args:
      ctx: The `dart_test_suite_host` rule context, or a fake one that a test
        drives the action through.

    Returns:
      `[DefaultInfo, DartTestSuiteHostInfo]`.
    """
    target_sdk = ctx.toolchains["//dart:toolchain_type"].dart_sdk_info
    exec_sdk = ctx.toolchains["//dart:exec_tools_toolchain_type"].dart_sdk_info
    training = ctx.attr.training[DartTestKernelInfo]

    # As for the runner's snapshot: only the VM that wrote it takes it, and a
    # Windows path has no room for the training directory.
    is_windows = exec_sdk.dart.basename.endswith(".exe")
    if (is_windows or exec_sdk.dart.path != target_sdk.dart.path or training.base_dill == None or
        _sdk_line(exec_sdk.version) not in SUITE_HOST_SDK_LINES):
        return [
            DefaultInfo(),
            DartTestSuiteHostInfo(snapshot = None, base_dill = None),
        ]

    if ctx.attr.host[DartTestKernelInfo].base_dill != training.base_dill:
        fail("%s: `host` and `training` are linked against different base kernels: give both the same `deps`" % ctx.label)
    host = ctx.attr.host[DartTestKernelInfo].dill
    snapshot = ctx.actions.declare_file(ctx.label.name + ".jit")
    job = _training_args(ctx, exec_sdk, snapshot, _training_lock_timeout(ctx, "dart_test_suite_host"))
    job.args.add("--off-switch=test_suite_host")
    job.args.add("--env=TMPDIR=.")
    job.args.add("--env=HOME=.")
    job.args.add(host, format = "--copy=host.dill=%s")
    job.args.add(training.dill, format = "--copy=host.dill.suite=%s")
    job.args.add("--")
    job.args.add("host.dill")
    _run_training(
        ctx,
        exec_sdk,
        job,
        snapshot,
        inputs = [host, training.dill],
        transitive_inputs = [],
        mnemonic = "DartTestSuiteHostSnapshot",
        progress_message = "Snapshotting the test suite host %{label}",
    )
    return [
        DefaultInfo(files = depset([snapshot])),
        DartTestSuiteHostInfo(
            snapshot = snapshot,
            base_dill = training.base_dill,
        ),
    ]

dart_test_suite_host = rule(
    implementation = dart_test_suite_host_impl,
    attrs = {
        "host": attr.label(
            doc = "A `dart_test_kernel(kind = \"suite_host\")` of `suite_host.dart`.",
            mandatory = True,
            providers = [DartTestKernelInfo],
        ),
        "training": attr.label(
            doc = "A `dart_test_kernel(kind = \"suite\")` of the test the host is trained on. The host is for tests linked against the same base kernel.",
            mandatory = True,
            providers = [DartTestKernelInfo],
        ),
    } | _JIT_TRAINING_ATTRS,
    toolchains = [
        "//dart:toolchain_type",
        "//dart:exec_tools_toolchain_type",
    ],
    doc = "Loads one training test into the suite host and keeps the app-JIT snapshot that run writes. Empty where exec and target SDKs differ, where the exec host is Windows, for an SDK of a line that `rules_dart` does not list, or when `--@rules_dart//dart:test_suite_host=false` turns it off.",
)
