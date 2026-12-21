"""Target-file discovery and baseline actions for the `dart_analyze` aspect.

The aspect and `dart_analysis_config` live in `dart_analyze_aspect.bzl`; this
module holds the helpers they call.
"""

load("//dart/private:aot_tool.bzl", "aot_tool_launch")
load("//dart/private:common.bzl", "writable_home_env")
load("//dart/private:dart_analyzer_summary.bzl", "DartAnalyzerSummaryInfo", "closure_attrs")
load("//dart/private:project_layout.bzl", "ancestor_dirs")

visibility(["//dart/..."])

_TOOLCHAIN = "//dart:exec_tools_toolchain_type"

def closure_summary_outputs(target, ctx):
    """Collects transitive analyzer and embedder SDK summaries across the closure.

    Args:
      target: The target under the `dart_analyze` aspect.
      ctx: The `dart_analyze` aspect context.

    Returns:
      A `depset` of transitive summary files across `target` and `closure_attrs(ctx)`.
    """
    sets = []
    if DartAnalyzerSummaryInfo in target:
        sets.append(target[DartAnalyzerSummaryInfo].transitive_summaries)
        sets.append(target[DartAnalyzerSummaryInfo].embedder_sdk_summaries)
    for d in closure_attrs(ctx):
        if DartAnalyzerSummaryInfo in d:
            sets.append(d[DartAnalyzerSummaryInfo].transitive_summaries)
            sets.append(d[DartAnalyzerSummaryInfo].embedder_sdk_summaries)
    return depset(transitive = sets)

def governing_options_paths(config, own_paths):
    """Returns `short_path`s of `config.options_files` governing any `own_paths`.

    Args:
      config: The `DartAnalysisConfigInfo` provider, whose `options_files` are
        checked for a directory above one of `own_paths`.
      own_paths: The target's checked file `short_path`s.

    Returns:
      The `short_path`s of every listed `analysis_options.yaml` whose directory
      contains at least one of `own_paths`, in the config's own order.
    """
    if not own_paths:
        return []
    ancestors = ancestor_dirs(own_paths)
    return [
        f.short_path
        for f in config.options_files
        if f.short_path.rpartition("/")[0] in ancestors
    ]

def _run_baseline_tool(ctx, dart_sdk_info, config_label, baseline, out, args, action):
    """Declares a `baseline_slice` action writing `out`.

    Args:
      ctx: The rule or aspect context carrying `_baseline_tool`.
      dart_sdk_info: The exec toolchain's Dart SDK info.
      config_label: The `dart_analysis_config` label named in the arguments.
      baseline: The whole baseline file to read.
      out: The output file the action writes.
      args: The `Args` carrying the action's remaining flags.
      action: `struct(mnemonic, progress_message)` naming the action.

    Returns:
      None.
    """
    launch = aot_tool_launch(ctx, "_baseline_tool", dart_sdk_info, dart_sdk_info.analyze_files)

    # One `--file` per checked file: a target of thousands overflows a
    # command line, so the arguments always go through a params file.
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("--config", str(config_label))
    args.add("--baseline", baseline)
    args.add("--baseline-display", baseline.short_path)
    args.add("--out", out)
    ctx.actions.run(
        executable = launch.executable,
        arguments = launch.prefix + [args],
        inputs = depset(direct = launch.inputs + [baseline]),
        tools = depset(
            direct = launch.inputs,
            transitive = [launch.runtime_files],
        ),
        outputs = [out],
        mnemonic = action.mnemonic,
        progress_message = action.progress_message,
        env = writable_home_env(dart_sdk_info.dart, out),
        toolchain = _TOOLCHAIN,
    )

def validate_config_baseline(ctx):
    """Declares the action validating `dart_analysis_config.baseline`, or returns None.

    Args:
      ctx: The `dart_analysis_config` rule context.

    Returns:
      The validated normalized baseline `File`, or `None` when no baseline is
      configured (or no exec toolchain is registered).
    """
    baseline = ctx.file.baseline
    if baseline == None:
        return None
    toolchain = ctx.toolchains[_TOOLCHAIN]
    if toolchain == None:
        return None
    validated = ctx.actions.declare_file(ctx.label.name + ".baseline.json")
    args = ctx.actions.args()
    args.add("--validate-only")
    msg = "Validating Dart analysis baseline `%s` for %s" % (
        baseline.short_path,
        ctx.label,
    )
    _run_baseline_tool(
        ctx,
        toolchain.dart_sdk_info,
        ctx.label,
        baseline,
        validated,
        args,
        struct(mnemonic = "DartBaselineValidate", progress_message = msg),
    )
    return validated

def slice_target_baseline(ctx, name, config, own_paths):
    """Declares the action slicing `config`'s baseline to `own_paths`; returns it, or None.

    The slice is the only baseline input the analyze action reads. Its bytes
    hold only entries for the target's checked files, sorted by path and code,
    so an edit to another target's entry leaves this target's `DartAnalyze`
    action key unchanged.

    Args:
      ctx: The `dart_analyze` aspect context.
      name: Action output name prefix for this target.
      config: The `DartAnalysisConfigInfo` provider.
      own_paths: Sorted `short_path`s of the target's own checked files.

    Returns:
      The per-target slice `File`, or `None` when `config.baseline` is `None`.
    """
    baseline = config.baseline
    if baseline == None:
        return None
    slice = ctx.actions.declare_file(name + ".baseline.json")
    checked = own_paths + governing_options_paths(config, own_paths)
    args = ctx.actions.args()
    args.add_all(checked, before_each = "--file")
    msg = "Slicing Dart analysis baseline `%s` (%s) for %%{label}" % (
        baseline.short_path,
        ctx.attr._config.label,
    )
    _run_baseline_tool(
        ctx,
        ctx.toolchains[_TOOLCHAIN].dart_sdk_info,
        ctx.attr._config.label,
        baseline,
        slice,
        args,
        struct(mnemonic = "DartBaselineSlice", progress_message = msg),
    )
    return slice
