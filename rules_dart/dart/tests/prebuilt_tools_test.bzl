"""Tests for `PREBUILT_TOOLS`, `dart_prebuilt_or_source`, and `analyzer_summary` hub wiring.

Pins that:
- `PREBUILT_TOOLS` includes `"analyzer_summary": "aot-snapshot"`, as an
  optional snapshot tool (`OPTIONAL_SNAPSHOT_TOOLS`), not one of
  `SNAPSHOT_TOOLS`: a released rules_flutter requires every `SNAPSHOT_TOOLS`
  entry in its archives, which have no `analyzer_summary`;
- `prebuilt_tool_labels` takes it only when the caller says the archive has it;
- `@rules_dart_tools//:analyzer_summary` resolves via `dart_prebuilt_or_source` to
  the source target when no prebuilt archive is carried, and to the prebuilt
  tool when `DartSdkInfo.prebuilt_tools` provides one;
- `analyzer_sdk_summary`, `dart_analyzer_summary`, and `dart_analyze` (in both
  summary mode and full-source fallback) consume the hub tool and still respect
  `--//dart:analyzer_summary_tool=...` overrides.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:util.bzl", "util")
load("//dart:providers.bzl", "DartCompileInfo")
load("//dart:toolchain.bzl", "dart_toolchain")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load(
    "//dart/private:prebuilt_tools.bzl",
    "ALL_SNAPSHOT_TOOLS",
    "OPTIONAL_SNAPSHOT_TOOLS",
    "PREBUILT_TOOLS",
    "PREBUILT_TOOL_ABI",
    "PrebuiltToolAbiInfo",
    "SNAPSHOT_TOOLS",
    "prebuilt_dart_tool",
    "prebuilt_tool_labels",
)
load("//dart/private:versions.bzl", "TOOL_VERSIONS")
load(":small_suite.bzl", "small_unittest_suite")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_TESTING_ASPECT = util.make_testing_aspect([dart_analyze, dart_analyzer_summary])
_TOOL_FLAG = str(Label("//dart:analyzer_summary_tool"))
_DEFINES_FLAG = str(Label("//dart:extra_dart_defines"))

def _prebuilt_tools_table_test_impl(ctx):
    """Checks `analyzer_summary` is a prebuilt tool that an archive may lack."""
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "aot-snapshot",
        PREBUILT_TOOLS.get("analyzer_summary"),
        "PREBUILT_TOOLS must include analyzer_summary as aot-snapshot",
    )
    asserts.equals(
        env,
        "aot-snapshot",
        PREBUILT_TOOLS.get("kernel_link"),
        "PREBUILT_TOOLS must include kernel_link as aot-snapshot",
    )
    asserts.equals(
        env,
        ["compile_wrapper", "import_check", "kernel_link"],
        SNAPSHOT_TOOLS,
        "SNAPSHOT_TOOLS is what rules_flutter 0.51.0 requires in its archives: it must not grow",
    )
    asserts.true(
        env,
        "analyzer_summary" in OPTIONAL_SNAPSHOT_TOOLS,
        "OPTIONAL_SNAPSHOT_TOOLS must include analyzer_summary",
    )
    asserts.equals(
        env,
        sorted([name for name, mode in PREBUILT_TOOLS.items() if mode == "aot-snapshot"]),
        ALL_SNAPSHOT_TOOLS,
        "ALL_SNAPSHOT_TOOLS must equal sorted aot-snapshot entries in PREBUILT_TOOLS",
    )
    labels = prebuilt_tool_labels("@fake_archive")
    asserts.equals(
        env,
        sorted(SNAPSHOT_TOOLS),
        sorted(labels.tools.keys()),
        "prebuilt_tool_labels must take only SNAPSHOT_TOOLS from an archive not known to carry more",
    )
    labels = prebuilt_tool_labels("@fake_archive", ALL_SNAPSHOT_TOOLS)
    asserts.equals(
        env,
        "@fake_archive//:analyzer_summary",
        labels.tools.get("analyzer_summary"),
        "prebuilt_tool_labels must expose analyzer_summary for an archive that carries it",
    )
    asserts.equals(
        env,
        ALL_SNAPSHOT_TOOLS,
        sorted(labels.tools.keys()),
        "prebuilt_tool_labels must take every snapshot tool of an archive that carries them all",
    )
    asserts.equals(
        env,
        3,
        PREBUILT_TOOL_ABI.get("analyzer_summary"),
        "PREBUILT_TOOL_ABI must track analyzer_summary ABI version 3",
    )
    asserts.equals(
        env,
        1,
        PREBUILT_TOOL_ABI.get("kernel_link"),
        "PREBUILT_TOOL_ABI must track kernel_link ABI version 1",
    )
    return unittest.end(env)

_prebuilt_tools_table_test = unittest.make(_prebuilt_tools_table_test_impl)

def _hub_resolves_to_source_test_impl(env, target):
    """Checks `@rules_dart_tools//:analyzer_summary` falls back to source without an archive."""
    env.expect.that_str(target[DartCompileInfo].compile_mode).equals("aot-snapshot")
    env.expect.that_bool(PrebuiltToolAbiInfo in target).equals(False)
    exe = target[DefaultInfo].files_to_run.executable
    env.expect.that_str(exe.basename).equals("analyzer_summary.aot")
    producing = [a for a in target.actions if exe in a.outputs.to_list()]
    env.expect.that_int(len(producing)).equals(1)
    inputs = [f.short_path for f in producing[0].inputs.to_list()]
    env.expect.that_bool(any([p.endswith("dart/private/tools/analyzer_summary.aot") for p in inputs])).equals(True)

    # Actions run the snapshot itself: Bazel can replace the link while a worker starts from it.
    env.expect.that_str(target[DartCompileInfo].executable.short_path).contains("dart/private/tools/analyzer_summary.aot")

def _hub_resolves_to_prebuilt_test_impl(env, target):
    """Checks `@rules_dart_tools//:analyzer_summary` picks the toolchain's prebuilt snapshot."""
    env.expect.that_str(target[DartCompileInfo].compile_mode).equals("aot-snapshot")
    env.expect.that_bool(PrebuiltToolAbiInfo in target).equals(True)
    env.expect.that_int(target[PrebuiltToolAbiInfo].abi).equals(0)
    exe = target[DefaultInfo].files_to_run.executable
    env.expect.that_str(exe.basename).contains("fake_prebuilt_analyzer_summary.aot")
    producing = [a for a in target.actions if exe in a.outputs.to_list()]
    env.expect.that_int(len(producing)).equals(1)
    inputs = [f.short_path for f in producing[0].inputs.to_list()]
    env.expect.that_bool(any([p.endswith("fake_prebuilt_analyzer_summary.aot") for p in inputs])).equals(True)
    env.expect.that_bool(any([p.endswith("dart/private/tools/analyzer_summary.aot") for p in inputs])).equals(False)

def _hub_resolves_to_prebuilt_abi1_test_impl(env, target):
    """Checks `PrebuiltToolAbiInfo.abi == 1` is forwarded when set on `prebuilt_dart_tool`."""
    env.expect.that_bool(PrebuiltToolAbiInfo in target).equals(True)
    env.expect.that_int(target[PrebuiltToolAbiInfo].abi).equals(1)

def _sdk_summary_uses_prebuilt_test_impl(env, target):
    """Checks `analyzer_sdk_summary` runs the prebuilt tool when the toolchain carries one."""
    action = env.expect.that_target(target).action_named("DartAnalyzerSdkSummary")
    inputs = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_bool(any(["fake_prebuilt_analyzer_summary.aot" in b for b in inputs])).equals(True)

def _analyze_uses_prebuilt_test_impl(env, target):
    """Checks `DartAnalyze` runs the prebuilt tool and omits unused_inputs when abi == 0."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    inputs = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_bool(any(["fake_prebuilt_analyzer_summary.aot" in b for b in inputs])).equals(True)
    unused = [f for f in action.actual.outputs.to_list() if f.basename.endswith(".analyzed.unused_inputs")]
    env.expect.that_int(len(unused)).equals(0)
    env.expect.that_collection(action.actual.argv).not_contains("--unused-inputs-out")

def _analyze_abi1_emits_unused_inputs_test_impl(env, target):
    """Checks `DartAnalyze` emits unused_inputs_list when prebuilt analyzer_summary has abi == 1."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    inputs = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_bool(any(["fake_prebuilt_analyzer_summary.aot" in b for b in inputs])).equals(True)
    unused = [f for f in action.actual.outputs.to_list() if f.basename.endswith(".analyzed.unused_inputs")]
    env.expect.that_int(len(unused)).equals(1)
    env.expect.that_collection(action.actual.argv).contains("--unused-inputs-out")

def _analyze_abi2_inline_closure_test_impl(env, target):
    """Checks `DartAnalyze` and `DartAnalyzerSummary` keep closure inputs inline with prebuilt abi == 2."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    env.expect.that_collection(action.actual.argv).not_contains("--closure-file")
    env.expect.that_collection(action.actual.argv).not_contains("--layout-closure")
    env.expect.that_collection(action.actual.argv).contains("--summary")
    basenames = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_collection(
        [b for b in basenames if b.endswith(".closure.layout")],
    ).contains_exactly([])
    env.expect.that_collection(
        [b for b in basenames if b.endswith(".analyze.closure")],
    ).contains_exactly([])
    summary = env.expect.that_target(target).action_named("DartAnalyzerSummary")
    env.expect.that_collection(summary.actual.argv).not_contains("--closure-file")
    env.expect.that_collection(summary.actual.argv).contains("--summary")
    env.expect.that_collection(
        [
            f.basename
            for f in summary.actual.inputs.to_list()
            if f.basename.endswith(".summary.closure")
        ],
    ).contains_exactly([])

def _summarize_uses_prebuilt_test_impl(env, target):
    """Checks `DartAnalyzerSummary` runs the prebuilt tool."""
    action = env.expect.that_target(target).action_named("DartAnalyzerSummary")
    inputs = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_bool(any(["fake_prebuilt_analyzer_summary.aot" in b for b in inputs])).equals(True)

def _prebuilt_set_includes_analyzer_summary_test_impl(env, target):
    """Checks `//dart/private/tools:prebuilt_set` stages `analyzer_summary.aot`."""
    basenames = [f.basename for f in target[DefaultInfo].files.to_list()]
    env.expect.that_bool("analyzer_summary.aot" in basenames).equals(True)
    env.expect.that_bool("tools.json" in basenames).equals(True)

def _analyze_override_beats_prebuilt_test_impl(env, target):
    """Checks `--//dart:analyzer_summary_tool=...` overrides the prebuilt hub tool."""
    action = env.expect.that_target(target).action_named("DartAnalyze")
    inputs = [f.basename for f in action.actual.inputs.to_list()]
    env.expect.that_bool(any(["noop" in b for b in inputs])).equals(True)
    env.expect.that_bool(any(["fake_prebuilt_analyzer_summary.aot" in b for b in inputs])).equals(False)
    unused = [f for f in action.actual.outputs.to_list() if f.basename.endswith(".analyzed.unused_inputs")]
    env.expect.that_int(len(unused)).equals(1)
    env.expect.that_collection(action.actual.argv).contains("--unused-inputs-out")

def _module_compiler_abi_default_test_impl(env, target):
    """Checks `prebuilt_dart_tool` defaults `PrebuiltToolAbiInfo.abi` to 0."""
    env.expect.that_int(target[PrebuiltToolAbiInfo].abi).equals(0)

def _module_compiler_abi_set_test_impl(env, target):
    """Checks `prebuilt_dart_tool(abi = 1)` records `PrebuiltToolAbiInfo.abi == 1`."""
    env.expect.that_int(target[PrebuiltToolAbiInfo].abi).equals(1)

def _toolchain_closure_file_false_test_impl(env, target):
    """Checks an external `module_compiler` without ABI disables `--closure-file`, relative paths, and closure defines."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_closure_file).equals(False)
    env.expect.that_bool(tc.module_compiler_closure_relative).equals(False)
    env.expect.that_bool(tc.module_compiler_closure_defines).equals(False)
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(False)

def _toolchain_closure_file_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI == 1 enables `--closure-file`, and disables relative paths and closure defines."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_closure_file).equals(True)
    env.expect.that_bool(tc.module_compiler_closure_relative).equals(False)
    env.expect.that_bool(tc.module_compiler_closure_defines).equals(False)
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(False)

def _toolchain_closure_relative_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI == 2 enables relative closure paths (`--closure-root`) while keeping defines inline."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_closure_file).equals(True)
    env.expect.that_bool(tc.module_compiler_closure_relative).equals(True)
    env.expect.that_bool(tc.module_compiler_closure_defines).equals(False)
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(False)

def _toolchain_closure_defines_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI >= 3 enables `--closure-file`, relative paths, and closure defines."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_closure_file).equals(True)
    env.expect.that_bool(tc.module_compiler_closure_relative).equals(True)
    env.expect.that_bool(tc.module_compiler_closure_defines).equals(True)
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(False)

def _toolchain_prebuilt_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI == 4 says that it takes packs, and keeps what ABI 3 has."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_closure_defines).equals(True)
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(True)
    env.expect.that_bool(tc.module_compiler_texts).equals(False)

def _toolchain_texts_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI == 5 says that it writes the source text apart, and keeps what ABI 4 has."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_prebuilt).equals(True)
    env.expect.that_bool(tc.module_compiler_texts).equals(True)
    env.expect.that_bool(tc.module_compiler_fixup_note).equals(False)

def _toolchain_fixup_note_true_test_impl(env, target):
    """Checks a `module_compiler` with ABI == 7 says that a fix-up can write a note, and keeps what ABI 5 has."""
    tc = target[platform_common.ToolchainInfo]
    env.expect.that_bool(tc.module_compiler_texts).equals(True)
    env.expect.that_bool(tc.module_compiler_fixup_note).equals(True)

def _closure_file_content(env, target, action):
    """Returns lines of `action`'s `--closure-file` `FileWrite`."""
    path = action.argv[action.argv.index("--closure-file") + 1]
    for a in target.actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return a.content.split("\n")
    env.fail("no FileWrite action writes %s" % path)
    return []

def _kernel_omits_closure_file_without_abi_test_impl(env, target):
    """Checks `dart_library` falls back to inline `--input-kmod` and `-D` when `module_compiler_closure_file = False`."""
    action = env.expect.that_target(target).action_named("DartKernel").actual
    env.expect.that_bool("--closure-file" in action.argv).equals(False)
    env.expect.that_bool("--closure-root" in action.argv).equals(False)
    env.expect.that_bool("--input-kmod" in action.argv).equals(True)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in action.argv).equals(True)
    env.expect.that_bool("consumer.kmod.closure" in [f.basename for f in action.inputs.to_list()]).equals(False)

def _kernel_uses_closure_file_with_abi_test_impl(env, target):
    """Checks `dart_library` passes `--closure-file` without `--closure-root` and keeps `-D` inline when `abi == 1`."""
    action = env.expect.that_target(target).action_named("DartKernel").actual
    env.expect.that_bool("--closure-file" in action.argv).equals(True)
    env.expect.that_bool("--closure-root" in action.argv).equals(False)
    env.expect.that_bool("--input-kmod" in action.argv).equals(False)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in action.argv).equals(True)
    env.expect.that_bool("consumer.kmod.closure" in [f.basename for f in action.inputs.to_list()]).equals(True)
    closure_lines = _closure_file_content(env, target, action)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in closure_lines).equals(False)

def _kernel_uses_closure_root_with_abi2_test_impl(env, target):
    """Checks `dart_library` passes `--closure-file` and `--closure-root` while keeping `-D` inline when `abi == 2`."""
    action = env.expect.that_target(target).action_named("DartKernel").actual
    env.expect.that_bool("--closure-file" in action.argv).equals(True)
    env.expect.that_bool("--closure-root" in action.argv).equals(True)
    env.expect.that_bool("--input-kmod" in action.argv).equals(False)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in action.argv).equals(True)
    env.expect.that_bool("consumer.kmod.closure" in [f.basename for f in action.inputs.to_list()]).equals(True)
    closure_lines = _closure_file_content(env, target, action)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in closure_lines).equals(False)

def _kernel_uses_closure_defines_with_abi3_test_impl(env, target):
    """Checks `dart_library` moves `-D` into `--closure-file` when `module_compiler_closure_defines = True` (ABI >= 3)."""
    action = env.expect.that_target(target).action_named("DartKernel").actual
    env.expect.that_bool("--closure-file" in action.argv).equals(True)
    env.expect.that_bool("--closure-root" in action.argv).equals(True)
    env.expect.that_bool("--input-kmod" in action.argv).equals(False)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in action.argv).equals(False)
    env.expect.that_bool("consumer.kmod.closure" in [f.basename for f in action.inputs.to_list()]).equals(True)
    closure_lines = _closure_file_content(env, target, action)
    env.expect.that_bool("-DCLOSURE_PROBE=1" in closure_lines).equals(True)

def prebuilt_tools_test_suite(name):
    """Declares unit and analysis tests for `PREBUILT_TOOLS` and `analyzer_summary` hub wiring.

    Args:
      name: Name prefix of the generated test targets and `test_suite`.
    """
    small_unittest_suite(
        name + "_unit",
        _prebuilt_tools_table_test,
    )

    fake_aot = name + "_fake_prebuilt_aot"
    write_file(
        name = fake_aot,
        out = name + "_fake_prebuilt_analyzer_summary.aot",
        content = ["fake prebuilt snapshot"],
        tags = ["manual"],
    )
    fake_prebuilt = name + "_fake_prebuilt_tool"
    prebuilt_dart_tool(
        name = fake_prebuilt,
        src = ":" + fake_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        tags = ["manual"],
    )
    prebuilt_dart_tc = name + "_prebuilt_dart_toolchain"
    dart_toolchain(
        name = prebuilt_dart_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = "@dart_toolchains//sdk/default:dart",
        prebuilt_tools = {"analyzer_summary": ":" + fake_prebuilt},
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    prebuilt_exec_tc = name + "_prebuilt_exec_toolchain"
    native.toolchain(
        name = prebuilt_exec_tc,
        toolchain = ":" + prebuilt_dart_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    prebuilt_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + prebuilt_exec_tc))],
    }

    fake_prebuilt_abi1 = name + "_fake_prebuilt_tool_abi1"
    prebuilt_dart_tool(
        name = fake_prebuilt_abi1,
        src = ":" + fake_aot,
        abi = 1,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        tags = ["manual"],
    )
    prebuilt_abi1_dart_tc = name + "_prebuilt_abi1_dart_toolchain"
    dart_toolchain(
        name = prebuilt_abi1_dart_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = "@dart_toolchains//sdk/default:dart",
        prebuilt_tools = {"analyzer_summary": ":" + fake_prebuilt_abi1},
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    prebuilt_abi1_exec_tc = name + "_prebuilt_abi1_exec_toolchain"
    native.toolchain(
        name = prebuilt_abi1_exec_tc,
        toolchain = ":" + prebuilt_abi1_dart_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    prebuilt_abi1_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + prebuilt_abi1_exec_tc))],
    }

    fake_prebuilt_abi2 = name + "_fake_prebuilt_tool_abi2"
    prebuilt_dart_tool(
        name = fake_prebuilt_abi2,
        src = ":" + fake_aot,
        abi = 2,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        tags = ["manual"],
    )
    prebuilt_abi2_dart_tc = name + "_prebuilt_abi2_dart_toolchain"
    dart_toolchain(
        name = prebuilt_abi2_dart_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = "@dart_toolchains//sdk/default:dart",
        prebuilt_tools = {"analyzer_summary": ":" + fake_prebuilt_abi2},
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    prebuilt_abi2_exec_tc = name + "_prebuilt_abi2_exec_toolchain"
    native.toolchain(
        name = prebuilt_abi2_exec_tc,
        toolchain = ":" + prebuilt_abi2_dart_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    prebuilt_abi2_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + prebuilt_abi2_exec_tc))],
    }

    analysis_test(
        name = name + "_hub_source_fallback",
        attr_values = {"size": "small"},
        impl = _hub_resolves_to_source_test_impl,
        target = "@rules_dart_tools//:analyzer_summary",
    )
    analysis_test(
        name = name + "_hub_prebuilt",
        attr_values = {"size": "small"},
        config_settings = prebuilt_config,
        impl = _hub_resolves_to_prebuilt_test_impl,
        target = "@rules_dart_tools//:analyzer_summary",
    )
    analysis_test(
        name = name + "_hub_prebuilt_abi1",
        attr_values = {"size": "small"},
        config_settings = prebuilt_abi1_config,
        impl = _hub_resolves_to_prebuilt_abi1_test_impl,
        target = "@rules_dart_tools//:analyzer_summary",
    )
    analysis_test(
        name = name + "_sdk_summary_prebuilt",
        attr_values = {"size": "small"},
        config_settings = prebuilt_config,
        impl = _sdk_summary_uses_prebuilt_test_impl,
        target = "//dart/private:analyzer_sdk_summary",
    )
    analysis_test(
        name = name + "_summarize_prebuilt",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_config, **{SUMMARIES_FLAG: True}),
        impl = _summarize_uses_prebuilt_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/dep:dep",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_prebuilt_set_includes_analyzer_summary",
        attr_values = {"size": "small"},
        impl = _prebuilt_set_includes_analyzer_summary_test_impl,
        target = "//dart/private/tools:prebuilt_set",
    )
    analysis_test(
        name = name + "_analyze_summary_mode_prebuilt",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_config, **{SUMMARIES_FLAG: True}),
        impl = _analyze_uses_prebuilt_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_fallback_mode_prebuilt",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_config, **{SUMMARIES_FLAG: False}),
        impl = _analyze_uses_prebuilt_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_summary_mode_prebuilt_abi1",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_abi1_config, **{SUMMARIES_FLAG: True}),
        impl = _analyze_abi1_emits_unused_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_fallback_mode_prebuilt_abi1",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_abi1_config, **{SUMMARIES_FLAG: False}),
        impl = _analyze_abi1_emits_unused_inputs_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_summary_mode_prebuilt_abi2",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_abi2_config, **{SUMMARIES_FLAG: True}),
        impl = _analyze_abi2_inline_closure_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_override_beats_prebuilt",
        attr_values = {"size": "small"},
        config_settings = dict(
            prebuilt_config,
            **{
                SUMMARIES_FLAG: True,
                _TOOL_FLAG: str(Label("//dart/private/tools:noop")),
            }
        ),
        impl = _analyze_override_beats_prebuilt_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )
    analysis_test(
        name = name + "_analyze_fallback_override_beats_prebuilt",
        attr_values = {"size": "small"},
        config_settings = dict(
            prebuilt_config,
            **{
                SUMMARIES_FLAG: False,
                _TOOL_FLAG: str(Label("//dart/private/tools:noop")),
            }
        ),
        impl = _analyze_override_beats_prebuilt_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
        testing_aspect = _TESTING_ASPECT,
    )

    fake_mc_aot = name + "_fake_prebuilt_mc_aot"
    write_file(
        name = fake_mc_aot,
        out = name + "_fake_prebuilt_module_compiler.aot",
        content = ["fake prebuilt module_compiler"],
        tags = ["manual"],
    )
    fake_mc_prebuilt = name + "_fake_prebuilt_module_compiler"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 1,
        tags = ["manual"],
    )
    abi_mc_tc = name + "_abi_mc_dart_toolchain"
    dart_toolchain(
        name = abi_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    abi_mc_exec_tc = name + "_abi_mc_exec_toolchain"
    native.toolchain(
        name = abi_mc_exec_tc,
        toolchain = ":" + abi_mc_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    abi_mc_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + abi_mc_exec_tc))],
    }

    fake_mc_prebuilt_abi2 = name + "_fake_prebuilt_module_compiler_abi2"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt_abi2,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 2,
        tags = ["manual"],
    )
    abi2_mc_tc = name + "_abi2_mc_dart_toolchain"
    dart_toolchain(
        name = abi2_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt_abi2,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    abi2_mc_exec_tc = name + "_abi2_mc_exec_toolchain"
    native.toolchain(
        name = abi2_mc_exec_tc,
        toolchain = ":" + abi2_mc_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    abi2_mc_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + abi2_mc_exec_tc))],
    }

    fake_mc_prebuilt_abi3 = name + "_fake_prebuilt_module_compiler_abi3"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt_abi3,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 3,
        tags = ["manual"],
    )
    abi3_mc_tc = name + "_abi3_mc_dart_toolchain"
    dart_toolchain(
        name = abi3_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt_abi3,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    fake_mc_prebuilt_abi4 = name + "_fake_prebuilt_module_compiler_abi4"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt_abi4,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 4,
        tags = ["manual"],
    )
    abi4_mc_tc = name + "_abi4_mc_dart_toolchain"
    dart_toolchain(
        name = abi4_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt_abi4,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    fake_mc_prebuilt_abi5 = name + "_fake_prebuilt_module_compiler_abi5"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt_abi5,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 5,
        tags = ["manual"],
    )
    abi5_mc_tc = name + "_abi5_mc_dart_toolchain"
    dart_toolchain(
        name = abi5_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt_abi5,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    fake_mc_prebuilt_abi7 = name + "_fake_prebuilt_module_compiler_abi7"
    prebuilt_dart_tool(
        name = fake_mc_prebuilt_abi7,
        src = ":" + fake_mc_aot,
        compile_mode = "aot-snapshot",
        sdk_version = TOOL_VERSIONS.keys()[0],
        abi = 7,
        tags = ["manual"],
    )
    abi7_mc_tc = name + "_abi7_mc_dart_toolchain"
    dart_toolchain(
        name = abi7_mc_tc,
        analyze_files = "@dart_toolchains//sdk/default:analyze_files",
        compile_files = "@dart_toolchains//sdk/default:compile_files",
        dart = "@dart_toolchains//sdk/default:dart",
        module_compiler = ":" + fake_mc_prebuilt_abi7,
        runtime_files = "@dart_toolchains//sdk/default:runtime_files",
        sdk_root = "@dart_toolchains//sdk/default:sdk_root",
        tags = ["manual"],
        version = TOOL_VERSIONS.keys()[0],
    )
    abi3_mc_exec_tc = name + "_abi3_mc_exec_toolchain"
    native.toolchain(
        name = abi3_mc_exec_tc,
        toolchain = ":" + abi3_mc_tc,
        toolchain_type = "//dart:exec_tools_toolchain_type",
    )
    abi3_mc_config = {
        "//command_line_option:extra_toolchains": [str(Label(":" + abi3_mc_exec_tc))],
    }

    analysis_test(
        name = name + "_prebuilt_abi_default",
        attr_values = {"size": "small"},
        impl = _module_compiler_abi_default_test_impl,
        target = ":" + fake_prebuilt,
    )
    analysis_test(
        name = name + "_prebuilt_abi_set",
        attr_values = {"size": "small"},
        impl = _module_compiler_abi_set_test_impl,
        target = ":" + fake_mc_prebuilt,
    )
    analysis_test(
        name = name + "_toolchain_closure_file_false",
        attr_values = {"size": "small"},
        impl = _toolchain_closure_file_false_test_impl,
        target = ":" + prebuilt_dart_tc,
    )
    analysis_test(
        name = name + "_toolchain_closure_file_true",
        attr_values = {"size": "small"},
        impl = _toolchain_closure_file_true_test_impl,
        target = ":" + abi_mc_tc,
    )
    analysis_test(
        name = name + "_toolchain_closure_relative_true",
        attr_values = {"size": "small"},
        impl = _toolchain_closure_relative_true_test_impl,
        target = ":" + abi2_mc_tc,
    )
    analysis_test(
        name = name + "_toolchain_closure_defines_true",
        attr_values = {"size": "small"},
        impl = _toolchain_closure_defines_true_test_impl,
        target = ":" + abi3_mc_tc,
    )
    analysis_test(
        name = name + "_toolchain_prebuilt_true",
        attr_values = {"size": "small"},
        impl = _toolchain_prebuilt_true_test_impl,
        target = ":" + abi4_mc_tc,
    )
    analysis_test(
        name = name + "_toolchain_texts_true",
        attr_values = {"size": "small"},
        impl = _toolchain_texts_true_test_impl,
        target = ":" + abi5_mc_tc,
    )
    analysis_test(
        name = name + "_toolchain_fixup_note_true",
        attr_values = {"size": "small"},
        impl = _toolchain_fixup_note_true_test_impl,
        target = ":" + abi7_mc_tc,
    )
    analysis_test(
        name = name + "_kernel_omits_closure_file_without_abi",
        attr_values = {"size": "small"},
        config_settings = dict(prebuilt_config, **{_DEFINES_FLAG: ["CLOSURE_PROBE=1"]}),
        impl = _kernel_omits_closure_file_without_abi_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
    )
    analysis_test(
        name = name + "_kernel_uses_closure_file_with_abi",
        attr_values = {"size": "small"},
        config_settings = dict(abi_mc_config, **{_DEFINES_FLAG: ["CLOSURE_PROBE=1"]}),
        impl = _kernel_uses_closure_file_with_abi_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
    )
    analysis_test(
        name = name + "_kernel_uses_closure_root_with_abi2",
        attr_values = {"size": "small"},
        config_settings = dict(abi2_mc_config, **{_DEFINES_FLAG: ["CLOSURE_PROBE=1"]}),
        impl = _kernel_uses_closure_root_with_abi2_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
    )
    analysis_test(
        name = name + "_kernel_uses_closure_defines_with_abi3",
        attr_values = {"size": "small"},
        config_settings = dict(abi3_mc_config, **{_DEFINES_FLAG: ["CLOSURE_PROBE=1"]}),
        impl = _kernel_uses_closure_defines_with_abi3_test_impl,
        target = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_hub_source_fallback",
            ":" + name + "_hub_prebuilt",
            ":" + name + "_hub_prebuilt_abi1",
            ":" + name + "_sdk_summary_prebuilt",
            ":" + name + "_summarize_prebuilt",
            ":" + name + "_prebuilt_set_includes_analyzer_summary",
            ":" + name + "_analyze_summary_mode_prebuilt",
            ":" + name + "_analyze_fallback_mode_prebuilt",
            ":" + name + "_analyze_summary_mode_prebuilt_abi1",
            ":" + name + "_analyze_fallback_mode_prebuilt_abi1",
            ":" + name + "_analyze_summary_mode_prebuilt_abi2",
            ":" + name + "_analyze_override_beats_prebuilt",
            ":" + name + "_analyze_fallback_override_beats_prebuilt",
            ":" + name + "_prebuilt_abi_default",
            ":" + name + "_prebuilt_abi_set",
            ":" + name + "_toolchain_closure_file_false",
            ":" + name + "_toolchain_closure_file_true",
            ":" + name + "_toolchain_closure_relative_true",
            ":" + name + "_toolchain_closure_defines_true",
            ":" + name + "_toolchain_prebuilt_true",
            ":" + name + "_toolchain_texts_true",
            ":" + name + "_kernel_omits_closure_file_without_abi",
            ":" + name + "_kernel_uses_closure_file_with_abi",
            ":" + name + "_kernel_uses_closure_root_with_abi2",
            ":" + name + "_kernel_uses_closure_defines_with_abi3",
        ],
    )
