"""Summary-mode and full-source fallback analysis via `analyzer_summary`.

On every supported Dart SDK (3.13 to 3.14, bounded by
`ANALYZER_MIN_LANGUAGE_VERSION` and `ANALYZER_MAX_LANGUAGE_VERSION` in
`dart/private/dart_analyzer_summary.bzl`) whose closure holds no unbacked
embedder, `analyzer_summary` is the sole analysis engine. When dependency
summaries are unavailable — under `--//dart:analyzer_summaries=false`, when
a package is split across targets (unless `//dart:analyzer_split_summaries`
covers it), or when an opaque dependency lacks a summary — the target is
checked by `analyzer_summary` over staged transitive sources with zero
`--summary` flags, reporting source mode
(`DartAnalysisModeInfo.summaries == False`). Stock SDK `dart analyze` via
`analyze_runner` is used only as fallback for SDKs outside that range
(< 3.13 or > 3.14) or closures with an unbacked `_embedder.yaml`.
"""

load("//dart/private:aot_tool.bzl", "aot_tool_launch")
load(
    "//dart/private:dart_analyzer_summary.bzl",
    "analysis_mnemonic",
    "analysis_worker_arguments",
    "analysis_worker_env",
    "analyzer_summaries_supported",
    "sdk_root_path",
    "unbacked_embedder_in_closure",
)
load("//dart/private:prebuilt_tools.bzl", "PREBUILT_TOOL_ABI", "PrebuiltToolAbiInfo")
load("//dart/private:project_layout.bzl", "add_layout_args", "layout_directory")

visibility(["//dart/..."])

# The execution-platform SDK toolchain type analysis actions resolve the
# analyzer through. Matches `_TOOLCHAIN` in `dart_analyze_aspect.bzl`, which
# loads this file: one string, two spellings, no import cycle.
_TOOLCHAIN = "//dart:exec_tools_toolchain_type"

def _root_path(f):
    return f.root.path

def analyze_summaries(ctx, name, layout, summaries, digests, sdk_summary, own_paths, baseline, ignore_plugins = False, fatal_plugins = False, fatal_infos = True, fatal_warnings = True):
    """Declares the summary-mode `dart analyze`; returns the stamp it writes on success.

    `layout` holds the target's own files and the options alone, and
    `summaries` the summaries of everything they import, which take the place
    of the closure's source the `dart analyze` action reads.

    Args:
      ctx: The aspect context.
      name: Action output name prefix for this target.
      layout: The `project_layout` holding the target's own files and options.
      summaries: The dependency summaries the target is checked against.
      digests: The per-library digests of `summaries`. Only an action large
        enough for an open session reads them: they say which libraries of a
        changed summary changed.
      sdk_summary: The SDK summary every summary-mode action reads.
      own_paths: The target's own `src/`-relative file paths being checked.
      baseline: The sliced per-target baseline, or None.
      ignore_plugins: Whether to suppress warnings about top-level `plugins:`.
      fatal_plugins: Whether to fail analysis on top-level `plugins:`.
      fatal_infos: Whether to fail analysis on info-level diagnostics.
      fatal_warnings: Whether to fail analysis on warning-level diagnostics.

    Returns:
      The stamp the analyze action writes on success.
    """
    dart_sdk_info = ctx.toolchains[_TOOLCHAIN].dart_sdk_info
    launch = aot_tool_launch(ctx, "_summary_tool", dart_sdk_info, dart_sdk_info.analyze_files)
    stamp = ctx.actions.declare_file(name + ".analyzed")

    # Older prebuilt archives (for example released rules_flutter versions)
    # carry `analyzer_summary` with `abi < PREBUILT_TOOL_ABI["analyzer_summary"]`,
    # which lacks `--unused-inputs-out` on `analyze`. Source-built tools have no
    # `PrebuiltToolAbiInfo`.
    supports_unused = (
        PrebuiltToolAbiInfo not in ctx.attr._summary_tool or
        ctx.attr._summary_tool[PrebuiltToolAbiInfo].abi >= 1
    )

    # `--layout-gen` and relative layout manifests need ABI 2; closure files
    # and `--layout-closure` need the current ABI (`PREBUILT_TOOL_ABI`).
    supports_layout_gen = (
        PrebuiltToolAbiInfo not in ctx.attr._summary_tool or
        ctx.attr._summary_tool[PrebuiltToolAbiInfo].abi >= 2
    )
    supports_closure = (
        PrebuiltToolAbiInfo not in ctx.attr._summary_tool or
        ctx.attr._summary_tool[PrebuiltToolAbiInfo].abi >= PREBUILT_TOOL_ABI["analyzer_summary"]
    )

    # The summaries none of whose libraries the analyzer read: Bazel does not
    # check the target again when only such a one changes.
    unused_inputs = (
        ctx.actions.declare_file(name + ".analyzed.unused_inputs") if supports_unused else None
    )
    staged = layout_directory(ctx, layout, "analyze")
    args = ctx.actions.args()
    args.use_param_file("@%s", use_always = True)
    args.set_param_file_format("multiline")
    args.add("analyze")
    args.add("--sdk", sdk_root_path(dart_sdk_info))
    add_layout_args(args, staged)
    args.add("--stamp", stamp)
    if unused_inputs != None:
        args.add("--unused-inputs-out", unused_inputs)
    args.add("--fatal-infos" if fatal_infos else "--no-fatal-infos")
    if not fatal_warnings:
        args.add("--no-fatal-warnings")
    if ignore_plugins:
        args.add("--ignore-plugins")
    if fatal_plugins:
        args.add("--fatal-plugins")
    if baseline != None:
        args.add("--baseline", baseline)
    args.add("--sdk-summary", sdk_summary)
    args.add_all(own_paths, format_each = "src/%s", before_each = "--source")

    # The dependency summaries go in a file the request reads, so that the
    # command line does not change with the closure; the request names the
    # file unused when the summaries it read decided its result.
    closure_file = None
    if supports_closure:
        closure = ctx.actions.args()
        closure.set_param_file_format("multiline")
        closure.add_all(summaries, before_each = "--summary")
        closure_file = ctx.actions.declare_file(name + ".analyze.closure")
        ctx.actions.write(output = closure_file, content = closure)
        args.add("--closure-file", closure_file)
        args.add_all([closure_file], before_each = "--closure-root", map_each = _root_path, expand_directories = False)
    else:
        args.add_all(summaries, before_each = "--summary")
    mnemonic = analysis_mnemonic("DartAnalyze", len(own_paths))
    session_inputs = []
    if mnemonic != "DartAnalyze":
        args.add_all(digests, before_each = "--summary-digest")
        session_inputs.append(digests)
    ctx.actions.run(
        executable = launch.executable,
        arguments = analysis_worker_arguments(launch, dart_sdk_info) + [args],
        inputs = depset(
            direct = launch.inputs + [sdk_summary] +
                     ([closure_file] if closure_file != None else []) +
                     ([baseline] if baseline != None else []),
            # `analyzer_summary` reads `sdk_summary` rather than the SDK's `lib/`
            # sources, so AOT launches omit `analyze_files` and `runtime_files`; a
            # custom non-AOT tool launched via `dart` still receives them through
            # `launch.sdk_inputs` and `launch.runtime_files`.
            transitive = [staged.inputs, summaries, launch.sdk_inputs] + session_inputs,
        ),
        tools = depset(
            direct = launch.inputs,
            transitive = [launch.runtime_files],
        ),
        outputs = [stamp, staged.dir] + ([unused_inputs] if unused_inputs != None else []),
        unused_inputs_list = unused_inputs,
        mnemonic = mnemonic,
        progress_message = "Analyzing Dart sources of %{label} against summaries",
        env = analysis_worker_env(dart_sdk_info, stamp, mnemonic),
        execution_requirements = {
            "supports-workers": "1",
            "requires-worker-protocol": "proto",
        } | ({"supports-path-mapping": "1"} if supports_layout_gen else {}),
        toolchain = _TOOLCHAIN,
    )
    return stamp

def fallback_summary_ready(info, sdk_version, embedder_sdk_summary):
    """Whether a target without summaries is still checked by `analyzer_summary`.

    True when the analyzing SDK is supported and the closure holds no unbacked
    embedder: every target then runs `analyze_summaries` (either with dependency
    summaries when summaries are enabled and ready, or over staged transitive
    sources with empty summaries in full-source mode or on split-package/opaque
    targets) rather than stock `dart analyze`.

    Args:
      info: The target's `DartInfo` closure.
      sdk_version: The analyzing toolchain's SDK version.
      embedder_sdk_summary: The single embedder SDK summary `File` from the
        closure's `DartAnalyzerSummaryInfo.embedder_sdk_summaries`, or None.

    Returns:
      True when the target is checked by `analyzer_summary`.
    """
    return (
        analyzer_summaries_supported(sdk_version) and
        not unbacked_embedder_in_closure(info, embedder_sdk_summary)
    )
