"""Tests that `kernel_link`, `analyzer_summary`, `format_runner`, `copy_tree`, `baseline_slice`, and `web_compile_runner` are AOT executables.

These tools are `aot-snapshot` binaries run by `dartaotruntime`. No action of
the `DartKernelLink`, `DartAnalyzerSummary`, `DartAnalyzerSummaryBig`,
`DartAnalyzerSdkSummary`, `DartAnalyze`, `DartAnalyzeBig`, `DartFormat`,
`DartCopyTree`, `DartCoverageMap`, `DartBaselineValidate`, `DartBaselineSlice`,
`DartCompileWeb`, or `DartCopyWebOutputs` mnemonics may run a `.dill` under
`dart`.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart:providers.bzl", "DartCompileInfo")
load("//dart/private:aot_tool.bzl", "AOT_WORKER_VM_FLAGS")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load("//dart/private:worker_requirements.bzl", "worker_requirements")
load(":pruned_inputs.bzl", "pruned_inputs_settings")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])

_MNEMONICS = [
    "DartKernelLink",
    "DartAnalyzerSummary",
    "DartAnalyzerSummaryBig",
    "DartAnalyzerSdkSummary",
    "DartAnalyze",
    "DartAnalyzeBig",
]

def _tool_is_aot_test_impl(env, target):
    """Asserts that the tool target is compiled as an AOT snapshot."""
    env.expect.that_str(target[DartCompileInfo].compile_mode).equals("aot-snapshot")
    env.expect.that_str(target[DartCompileInfo].executable.basename).contains(".aot")

def _check_action(env, action):
    """Asserts that one action runs an `.aot` under `dartaotruntime`, never a `.dill` under `dart`."""
    links = [f.path for f in action.inputs.to_list() if "rules_dart_tools/" in f.path and f.extension == "aot"]
    env.expect.that_collection(links).contains_exactly([])
    exe = action.argv[0]
    env.expect.that_str(exe.split("/")[-1]).contains("dartaotruntime")
    env.expect.that_bool(any([a.endswith(".dill") and "kernel_link" in a for a in action.argv])).equals(False)
    env.expect.that_bool(any([a.endswith("analyzer_summary.dill") for a in action.argv])).equals(False)

    # The first argument after the VM flags (AOT_WORKER_VM_FLAGS) is the snapshot.
    env.expect.that_bool([a for a in action.argv[1:] if not a.startswith("--")][0].endswith(".aot")).equals(True)

def _actions_run_aot_test_impl(env, target):
    """Asserts that every action of the tool mnemonics runs the AOT executable."""
    found = [a for a in target.actions if a.mnemonic in _MNEMONICS]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        _check_action(env, action)

def _link_stages_no_vm_test_impl(env, target):
    """Asserts that an AOT link passes `AOT_WORKER_VM_FLAGS` and takes `dartaotruntime` without the VM or its snapshots."""
    found = [a for a in target.actions if a.mnemonic == "DartKernelLink"]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        _assert_aot_worker_vm_flags(env, action, "kernel_link.aot")
        names = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
        for unwanted in ["dartvm", "kernel-service.dart.snapshot", "dartdevc.dart.snapshot", "dartdev_aot.dart.snapshot"]:
            env.expect.that_bool(unwanted in names).equals(False)

_UNWANTED_SDK_TOOL_OR_SOURCE_NAMES = [
    "dart",
    "dartvm",
    "libraries.json",
    "allowed_experiments.json",
    "vm_platform_strong.dill",
    "kernel-service.dart.snapshot",
    "analysis_server.dart.snapshot",
    "analysis_server_aot.dart.snapshot",
    "dartdev.dart.snapshot",
    "dartdev_aot.dart.snapshot",
]

_TOOL_FLAG = str(Label("//dart:analyzer_summary_tool"))
_KERNEL_SUMMARY_TOOL = Label("//dart/private/tools:analyzer_summary_reference")
_ANALYSIS_CONFIG_FLAG = str(Label("//dart:analysis_config"))
_BASELINE_CONFIG = str(Label("//dart/tests/fatal_severity_fixture:no_fatal_warnings_baseline_config"))

def _has_sdk_core_dart(inputs):
    return any([
        f.basename == "core.dart" and not f.short_path.startswith("dart/tests/")
        for f in inputs
    ])

def _assert_aot_omits_sdk_sources_and_vm(env, action):
    """Asserts an AOT analyzer action stages `dartaotruntime` without SDK `lib/` or VM files."""
    _check_action(env, action)
    inputs = action.inputs.to_list()
    names = [f.basename.removesuffix(".exe") for f in inputs]
    env.expect.that_bool("dartaotruntime" in names).equals(True)
    env.expect.that_bool(_has_sdk_core_dart(inputs)).equals(False)
    for unwanted in _UNWANTED_SDK_TOOL_OR_SOURCE_NAMES:
        env.expect.that_bool(unwanted in names).equals(False)

def _assert_non_aot_keeps_sdk_inputs(env, action):
    """Asserts a `dart`-launched analyzer action still stages `analyze_files` and `runtime_files`."""
    exe = action.argv[0].split("/")[-1].removesuffix(".exe")
    env.expect.that_str(exe).equals("dart")
    for flag in AOT_WORKER_VM_FLAGS:
        name = flag.split("=")[0]
        env.expect.that_bool(any([a.split("=")[0] == name for a in action.argv])).equals(False)
    env.expect.that_bool(any([a.endswith("analyzer_summary_reference.dill") for a in action.argv[:2]])).equals(True)
    inputs = action.inputs.to_list()
    names = [f.basename.removesuffix(".exe") for f in inputs]
    env.expect.that_bool("dart" in names).equals(True)
    env.expect.that_bool("libraries.json" in names).equals(True)
    env.expect.that_bool("vm_platform_strong.dill" in names).equals(True)
    env.expect.that_bool(_has_sdk_core_dart(inputs)).equals(True)

def _assert_aot_worker_vm_flags(env, action, snapshot):
    """Asserts `AOT_WORKER_VM_FLAGS` lead the action, with no old-generation heap cap, then `snapshot`."""
    env.expect.that_bool(any([a.startswith("--old_gen_heap_size") for a in action.argv])).equals(False)
    for i in range(len(AOT_WORKER_VM_FLAGS)):
        env.expect.that_str(action.argv[1 + i]).equals(AOT_WORKER_VM_FLAGS[i])
    env.expect.that_str(action.argv[1 + len(AOT_WORKER_VM_FLAGS)]).contains(snapshot)

def _assert_analysis_worker_vm_flags(env, action):
    _assert_aot_worker_vm_flags(env, action, "analyzer_summary.aot")

def _summary_and_analyze_omit_sdk_inputs_test_impl(env, target):
    """Asserts default AOT `DartAnalyzerSummary` and `DartAnalyze` omit SDK `lib/` and runtime files."""
    summary_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyzerSummary", "DartAnalyzerSummaryBig")]
    analyze_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyze", "DartAnalyzeBig")]
    env.expect.that_int(len(summary_actions)).is_greater_than(0)
    env.expect.that_int(len(analyze_actions)).is_greater_than(0)
    for action in summary_actions + analyze_actions:
        _assert_aot_omits_sdk_sources_and_vm(env, action)
        is_big = action.mnemonic.endswith("Big")
        expected_rss = "2560" if is_big else "1536"
        _assert_analysis_worker_vm_flags(env, action)
        env.expect.that_bool(any([a.startswith("--analysis-max-rss-mb=") for a in action.argv])).equals(False)
        env.expect.that_str(action.env.get("RULES_DART_ANALYSIS_MAX_RSS_MB", "")).equals(expected_rss)

def _analyze_fallback_omits_sdk_inputs_test_impl(env, target):
    """Asserts full-source `DartAnalyze` (summaries off) also omits SDK `lib/` and runtime files."""
    analyze_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyze", "DartAnalyzeBig")]
    env.expect.that_int(len(analyze_actions)).is_greater_than(0)
    for action in analyze_actions:
        _assert_aot_omits_sdk_sources_and_vm(env, action)
        is_big = action.mnemonic.endswith("Big")
        _assert_analysis_worker_vm_flags(env, action)
        env.expect.that_bool(any([a.startswith("--analysis-max-rss-mb=") for a in action.argv])).equals(False)
        env.expect.that_str(action.env.get("RULES_DART_ANALYSIS_MAX_RSS_MB", "")).equals("2560" if is_big else "1536")

def _non_aot_summary_tool_keeps_sdk_inputs_test_impl(env, target):
    """Asserts overriding `//dart:analyzer_summary_tool` with a kernel tool keeps SDK inputs."""
    summary_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyzerSummary", "DartAnalyzerSummaryBig")]
    analyze_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyze", "DartAnalyzeBig")]
    env.expect.that_int(len(summary_actions)).is_greater_than(0)
    env.expect.that_int(len(analyze_actions)).is_greater_than(0)
    for action in summary_actions + analyze_actions:
        _assert_non_aot_keeps_sdk_inputs(env, action)

def _non_aot_fallback_analyze_keeps_sdk_inputs_test_impl(env, target):
    """Asserts full-source `DartAnalyze` with a kernel tool keeps SDK inputs."""
    analyze_actions = [a for a in target.actions if a.mnemonic in ("DartAnalyze", "DartAnalyzeBig")]
    env.expect.that_int(len(analyze_actions)).is_greater_than(0)
    for action in analyze_actions:
        _assert_non_aot_keeps_sdk_inputs(env, action)

def _sdk_summary_keeps_sdk_inputs_test_impl(env, target):
    """Asserts `DartAnalyzerSdkSummary` (SDK and embedder) still declares SDK `lib/` sources."""
    found = [a for a in target.actions if a.mnemonic == "DartAnalyzerSdkSummary"]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        _check_action(env, action)
        inputs = action.inputs.to_list()
        names = [f.basename.removesuffix(".exe") for f in inputs]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
        env.expect.that_bool("libraries.json" in names).equals(True)
        env.expect.that_bool(_has_sdk_core_dart(inputs)).equals(True)

def _format_runs_aot_test_impl(env, target):
    """Asserts in-process `DartFormat` runs `format_runner.aot` under `dartaotruntime --old_gen_heap_size=512`."""
    found = [a for a in target.actions if a.mnemonic == "DartFormat"]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        argv = action.argv
        env.expect.that_str(argv[0].split("/")[-1]).contains("dartaotruntime")
        env.expect.that_str(argv[1]).equals("--old_gen_heap_size=512")
        env.expect.that_str(argv[2]).contains("format_runner.aot")
        names = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
        for unwanted in _UNWANTED_SDK_TOOL_OR_SOURCE_NAMES:
            env.expect.that_bool(unwanted in names).equals(False)

def _format_is_singleplex_worker_test_impl(env, target):
    """Asserts `DartFormat` runs in a singleplex worker, so `--worker_max_instances=DartFormat=N` runs N checks at once.

    Starlark `Action` objects do not expose their execution requirements, so
    this pins the dict the `DartFormat` action is registered with.
    """
    found = [a for a in target.actions if a.mnemonic == "DartFormat"]
    env.expect.that_int(len(found)).is_greater_than(0)
    env.expect.that_dict(worker_requirements("DartFormat")).contains_exactly({
        "supports-workers": "1",
        "requires-worker-protocol": "proto",
        "supports-path-mapping": "1",
    })

def _copy_tree_runs_aot_test_impl(env, target):
    """Asserts `DartCopyTree`, `DartCoverageMap`, and `DartBinaryBundle` run `copy_tree.aot` under `dartaotruntime` without VM files."""
    found = [a for a in target.actions if a.mnemonic in ("DartCopyTree", "DartCoverageMap", "DartBinaryBundle")]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        argv = action.argv
        env.expect.that_str(argv[0].split("/")[-1]).contains("dartaotruntime")
        env.expect.that_str(argv[1]).contains("copy_tree.aot")
        env.expect.that_bool(any([a.endswith("copy_tree.dill") for a in argv])).equals(False)
        names = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
        for unwanted in _UNWANTED_SDK_TOOL_OR_SOURCE_NAMES:
            env.expect.that_bool(unwanted in names).equals(False)

def _baseline_runs_aot_test_impl(env, target):
    """Asserts `DartBaselineValidate` and `DartBaselineSlice` run `baseline_slice.aot` under `dartaotruntime` without SDK VM/sources."""
    found = [a for a in target.actions if a.mnemonic in ("DartBaselineValidate", "DartBaselineSlice")]
    env.expect.that_int(len(found)).is_greater_than(0)
    for action in found:
        _check_action(env, action)
        env.expect.that_bool(any([a.endswith("baseline_slice.dill") for a in action.argv])).equals(False)
        env.expect.that_bool(any(["baseline_slice.aot" in a for a in action.argv[:3]])).equals(True)
        inputs = action.inputs.to_list()
        names = [f.basename.removesuffix(".exe") for f in inputs]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
        env.expect.that_bool(_has_sdk_core_dart(inputs)).equals(False)
        for unwanted in _UNWANTED_SDK_TOOL_OR_SOURCE_NAMES:
            env.expect.that_bool(unwanted in names).equals(False)

def _web_compile_runs_aot_test_impl(env, target):
    """Asserts `DartCompileWeb` and `DartCopyWebOutputs` run `web_compile_runner.aot` under `dartaotruntime`."""
    compile_actions = [a for a in target.actions if a.mnemonic == "DartCompileWeb"]
    copy_actions = [a for a in target.actions if a.mnemonic == "DartCopyWebOutputs"]
    env.expect.that_int(len(compile_actions)).equals(1)
    env.expect.that_int(len(copy_actions)).equals(1)
    for action in compile_actions + copy_actions:
        argv = action.argv
        env.expect.that_str(argv[0].split("/")[-1]).contains("dartaotruntime")
        env.expect.that_str(argv[1]).contains("web_compile_runner.aot")
        env.expect.that_bool(any([a.endswith("web_compile_runner.dill") for a in argv])).equals(False)
        names = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        env.expect.that_bool("dartaotruntime" in names).equals(True)
    for action in copy_actions:
        names = [f.basename.removesuffix(".exe") for f in action.inputs.to_list()]
        for unwanted in _UNWANTED_SDK_TOOL_OR_SOURCE_NAMES:
            env.expect.that_bool(unwanted in names).equals(False)

def aot_tools_test_suite(name):
    """Declares the AOT tool tests.

    Args:
      name: Prefix for declared test targets.
    """
    for tool in ["kernel_link", "analyzer_summary", "format_runner", "copy_tree", "baseline_slice", "web_compile_runner"]:
        analysis_test(
            name = "%s_%s_is_aot" % (name, tool),
            attr_values = {"size": "small"},
            impl = _tool_is_aot_test_impl,
            target = "//dart/private/tools:" + tool,
        )
    analysis_test(
        name = name + "_link_runs_aot",
        attr_values = {"size": "small"},
        impl = _actions_run_aot_test_impl,
        target = "//dart/tests:kernel_test_modular_binary_fixture",
    )
    analysis_test(
        name = name + "_link_stages_no_vm",
        attr_values = {"size": "small"},
        impl = _link_stages_no_vm_test_impl,
        target = "//dart/tests:kernel_test_modular_binary_fixture",
    )
    analysis_test(
        name = name + "_sdk_summary_runs_aot",
        attr_values = {"size": "small"},
        impl = _actions_run_aot_test_impl,
        target = "//dart/private:analyzer_sdk_summary",
    )
    analysis_test(
        name = name + "_summary_and_analyze_run_aot",
        attr_values = {"size": "small"},
        impl = _actions_run_aot_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_summary_stages_no_sdk_sources",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({SUMMARIES_FLAG: True}),
        impl = _summary_and_analyze_omit_sdk_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_fallback_stages_no_sdk_sources",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({SUMMARIES_FLAG: False}),
        impl = _analyze_fallback_omits_sdk_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_non_aot_summary_tool_keeps_sdk_inputs",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({
            SUMMARIES_FLAG: True,
            _TOOL_FLAG: _KERNEL_SUMMARY_TOOL,
        }),
        impl = _non_aot_summary_tool_keeps_sdk_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_non_aot_fallback_analyze_keeps_sdk_inputs",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({
            SUMMARIES_FLAG: False,
            _TOOL_FLAG: _KERNEL_SUMMARY_TOOL,
        }),
        impl = _non_aot_fallback_analyze_keeps_sdk_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_sdk_summary_keeps_sdk_inputs",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _sdk_summary_keeps_sdk_inputs_test_impl,
        target = "//dart/private:analyzer_sdk_summary",
    )
    analysis_test(
        name = name + "_format_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _format_runs_aot_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_format_is_singleplex_worker",
        attr_values = {"size": "small"},
        impl = _format_is_singleplex_worker_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_embedder_sdk_summary_keeps_sdk_inputs",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({SUMMARIES_FLAG: True}),
        impl = _sdk_summary_keeps_sdk_inputs_test_impl,
        target = "//dart/tests/analyzer_summary_fixture/flutter:sky_engine",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_copy_tree_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _copy_tree_runs_aot_test_impl,
        target = "//dart/tests:dart_source_set_direct_subject",
    )
    analysis_test(
        name = name + "_coverage_map_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({
            "//command_line_option:collect_code_coverage": True,
        }),
        impl = _copy_tree_runs_aot_test_impl,
        target = "//dart/tests/coverage_map_fixture/golden:subject",
    )
    analysis_test(
        name = name + "_binary_bundle_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _copy_tree_runs_aot_test_impl,
        target = "//dart/tests:bundle_plain_exe_bundle",
    )
    analysis_test(
        name = name + "_baseline_validate_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _baseline_runs_aot_test_impl,
        target = "//dart/tests/fatal_severity_fixture:no_fatal_warnings_baseline_config",
    )
    analysis_test(
        name = name + "_baseline_slice_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings({
            _ANALYSIS_CONFIG_FLAG: _BASELINE_CONFIG,
        }),
        impl = _baseline_runs_aot_test_impl,
        target = "//dart/tests/fatal_severity_fixture:baselined_lib",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_js_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _web_compile_runs_aot_test_impl,
        target = "//dart/tests/pc_fixture:pc_web",
    )
    analysis_test(
        name = name + "_wasm_runs_aot",
        attr_values = {"size": "small"},
        config_settings = pruned_inputs_settings(),
        impl = _web_compile_runs_aot_test_impl,
        target = "//dart/tests:dart_wasm_binary_direct_subject",
    )
