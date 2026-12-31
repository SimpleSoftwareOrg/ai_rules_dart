"""Launch of a rules_dart build tool that ships as an AOT snapshot.

`kernel_link` and `analyzer_summary` are `aot-snapshot` binaries: `dart` refuses
to run an `.aot` file, so `dartaotruntime` from the executing SDK runs them.
A user-supplied tool (the public `//dart:analyzer_summary_tool` flag) in any
other compile mode still runs under `dart`, as before.
"""

load("//dart:providers.bzl", "DartCompileInfo")
load("//dart/private:common.bzl", "kernel_sdk_mismatch_error")

# VM flags of the long-lived workers that `dartaotruntime` runs. The analyzer
# and kernel-link (`DartKernelLink`) workers pass the full list;
# `kernel_worker_vm_flags()` in `dart_kernel.bzl` strips
# `--new_gen_semi_max_size=8` so `DartKernel` and `DartKernelBig` use the VM's
# 32 MB default (at most 48 MB more per worker at peak). The workers have no
# old-generation heap cap: the VM grows the old generation as the work needs,
# as plain `dart` does. Measured at 12,810 files with both kernel and analyzer
# workers capped:
# - `--new_gen_semi_max_size=8`: a young generation of at most 8 MB per
#   semispace, instead of the VM's 32 MB; with every worker busy at once, an
#   edit's peak is where they add up. Body-edit peak -9 %, the workers' peak
#   -9 to -12 %, idle and timed steps unchanged (#1350). Now analyzer and
#   linker workers.
# - `--dontneed_on_sweep`: the sweeper hands the free space inside partly used
#   old-generation pages back to the OS (`madvise`: MADV_DONTNEED on Linux,
#   MADV_FREE on macOS, which the kernel reclaims lazily; a no-op on Windows).
#   Workers' idle RSS -8 % on Linux, peaks and timed steps unchanged (#1351).
# Every supported SDK (Dart 3.12.2 to 3.14.5) accepts both on every host OS.
# A VM that does not know a flag refuses to start every worker, and CI runs
# only some SDK lines: an SDK bump checks the new line accepts each flag
# (docs/CHORES.md, Dart SDK Version Bump).
AOT_WORKER_VM_FLAGS = ["--new_gen_semi_max_size=8", "--dontneed_on_sweep"]

def _find_runtime(files):
    for f in files.to_list():
        if f.basename in ("dartaotruntime", "dartaotruntime.exe"):
            return f
    return None

def aot_tool_launch(ctx, attr_name, dart_sdk_info, sdk_files):
    """Chooses the executable that runs a tool, and what the action needs for it.

    Args:
      ctx: The rule or aspect context; its `attr_name` attribute is the tool.
      attr_name: The tool attribute name, such as `_tool`.
      dart_sdk_info: The `DartSdkInfo` of the SDK that executes the tool; a kernel
        tool built by another SDK version fails here.
      sdk_files: The depset of SDK files that holds `dartaotruntime`, and that
        a non-AOT fallback tool reads alongside `dart_sdk_info.runtime_files`.

    Returns:
      `struct(tool, executable, prefix, inputs, sdk_inputs, runtime_files)`: the
      tool's File, the action's executable, the leading arguments (the tool path when `dart`
      runs it), the Files the action takes as direct inputs and tools besides
      the tool itself, and the transitive SDK `depset`s (`sdk_inputs` for
      `inputs`, `runtime_files` for `tools`) — both empty when running an AOT
      snapshot under `dartaotruntime`.
    """
    target = getattr(ctx.attr, attr_name, None)
    mismatch = kernel_sdk_mismatch_error(ctx.label, attr_name, target, dart_sdk_info.version)
    if mismatch != None:
        fail(mismatch)
    tool = getattr(ctx.executable, attr_name)
    if target == None or DartCompileInfo not in target or target[DartCompileInfo].compile_mode != "aot-snapshot":
        return struct(
            tool = tool,
            executable = dart_sdk_info.dart,
            prefix = [_tool_args(ctx, tool)],
            inputs = [tool, dart_sdk_info.dart],
            sdk_inputs = depset(transitive = [sdk_files, dart_sdk_info.runtime_files]),
            runtime_files = dart_sdk_info.runtime_files,
        )
    built_by = getattr(target[DartCompileInfo], "sdk_version", "")
    if built_by and built_by != dart_sdk_info.version:
        # A snapshot runs only on the runtime of the SDK that built it. A
        # release's prebuilt snapshot is picked for its version alone (see
        # `prebuilt_tools.bzl`), so this is a tool named by hand.
        fail(("%s: `%s` (%s) is an AOT snapshot built by Dart SDK %s, but Dart SDK %s would run it. " +
              "Build the tool with the SDK that runs it, or as `compile_mode = \"exe\"`.") % (
            ctx.label,
            attr_name,
            target.label,
            built_by,
            dart_sdk_info.version,
        ))
    runtime = _find_runtime(sdk_files)
    if runtime == None:
        fail(("%s: `%s` is an AOT snapshot and needs `dartaotruntime`, which the Dart SDK %s at %s " +
              "does not provide (target platform %s); the kernel form is not used as a fallback.") % (
            ctx.label,
            target.label,
            dart_sdk_info.version,
            dart_sdk_info.dart.path,
            ctx.var.get("TARGET_CPU", "unknown"),
        ))

    # The snapshot itself, not a link to it. Bazel replaces a link among an
    # action's inputs for each action again when a cache has lost its target,
    # and a tool that starts at that moment does not find its file.
    tool = target[DartCompileInfo].executable
    return struct(
        tool = tool,
        executable = runtime,
        prefix = [_tool_args(ctx, tool)],
        inputs = [tool, runtime],
        sdk_inputs = depset(),
        runtime_files = depset(),
    )

def _tool_args(ctx, tool):
    """The tool's path as an `Args` of its File, which path mapping can map (a `.path` string it cannot)."""
    args = ctx.actions.args()
    args.add(tool)
    return args
