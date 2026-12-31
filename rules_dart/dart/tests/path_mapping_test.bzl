"""Tests that path-mapped actions pass `File`s cleanly and declare `supports-path-mapping`.

Verifies on real Bazel actions (without `--experimental_output_paths=strip`) that:
- `DartKernel`, `DartKernelBig`, `DartKernelLink`, and `DartImportCheck` declare
  `"supports-path-mapping": "1"` in `execution_info`;
- converting `--output`, `--output-outline`, `--multi-root`, library-digest roots,
  `--seed-module`, entry, `--source-dir`, and tool paths to `Args` holding `File`
  objects leaves the expanded `action.argv` identical to before;
- `aot_tool_launch` emits the exact `[executable.path, tool.path, ...]` argv prefix
  for both AOT-snapshot and kernel-mode tools.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart:providers.bzl", "DartInfo", "DartKernelInfo")
load("//dart:utils.bzl", "dart_info")
load("//dart/private:aot_tool.bzl", "AOT_WORKER_VM_FLAGS", "aot_tool_launch")
load("//dart/private:dart_analyze_aspect.bzl", "dart_analyze")
load("//dart/private:dart_analyzer_summary.bzl", "dart_analyzer_summary")
load("//dart/private:dart_import_check.bzl", "dart_import_check_aspect", "library_import_check")
load(
    "//dart/private:dart_kernel.bzl",
    "BIG_MODULE_MIN_SOURCES",
    "EXEC_TOOLS_TOOLCHAIN",
    "KEEP_MODULE_MIN_SOURCES",
    "MODULAR_KERNEL_TOOLCHAINS",
    "declare_library_digests",
    "kernel_link_action",
    "kernel_module_action",
    "kernel_tools_for",
)
load(
    "//dart/private:kernel_params.bzl",
    "kernel_compile_settings",
    "kernel_module_inputs",
    "kernel_module_options",
    "kernel_module_outputs",
)
load(":pruned_inputs.bzl", "pruned_inputs_settings")
load(":summaries_flag_test_lib.bzl", "SUMMARIES_FLAG")

visibility(["//dart/..."])

_ActionsInfo = provider(
    doc = "Actions registered on a target, including aspect actions.",
    fields = {"actions": "list[Action]: `target.actions`."},
)

def _actions_aspect_impl(target, _ctx):
    return [_ActionsInfo(actions = target.actions)]

_actions_aspect = aspect(
    implementation = _actions_aspect_impl,
    requires = [dart_import_check_aspect],
    doc = "Captures aspect-registered actions on a target under test.",
)

_analyze_actions_aspect = aspect(
    implementation = _actions_aspect_impl,
    requires = [dart_analyze, dart_analyzer_summary],
    doc = "Captures `dart_analyze` and `dart_analyzer_summary` actions on a target under test.",
)

def _flag_values(argv, flag):
    return [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == flag]

def _input_by_suffix(action, suffix):
    found = [f for f in action.inputs.to_list() if f.path.endswith(suffix)]
    return found[0] if found else None

def _exe_input_by_suffix(action, suffix):
    return _input_by_suffix(action, suffix) or _input_by_suffix(action, suffix + ".exe")

def _output_by_suffix(action, suffix):
    found = [f for f in action.outputs.to_list() if f.path.endswith(suffix)]
    return found[0] if found else None

def _import_check_execution_requirements_test_impl(ctx):
    env = unittest.begin(ctx)
    runs = []

    def _declare_file(name):
        return struct(
            basename = name.split("/")[-1],
            extension = name.split(".")[-1] if "." in name else "",
            is_directory = False,
            path = "out/" + name,
            short_path = name,
        )

    def _args():
        return struct(
            use_param_file = lambda *_a, **_kw: None,
            set_param_file_format = lambda *_a, **_kw: None,
            add = lambda *_a, **_kw: None,
            add_all = lambda *_a, **_kw: None,
        )

    fake_actions = struct(
        declare_file = _declare_file,
        args = _args,
        run = lambda **kw: runs.append(kw),
    )
    src = _declare_file("pkg/a/lib/a.dart")
    dartaotruntime = _declare_file("sdk/bin/dartaotruntime")
    fake_sdk = struct(
        dart = _declare_file("sdk/bin/dart"),
        runtime_files = depset(),
        module_compiler = _declare_file("module_compiler.aot"),
        kernel_module_files = struct(
            dartvm = _declare_file("sdk/bin/dartvm"),
            dartaotruntime = dartaotruntime,
            platform_dill = _declare_file("sdk/lib/_internal/vm_platform_strong.dill"),
        ),
        version = "3.14.4",
    )
    fake_ctx = struct(
        label = struct(workspace_name = "", package = "pkg/a", name = "a"),
        disabled_features = [],
        executable = struct(_import_check = _declare_file("import_check.aot")),
        toolchains = {EXEC_TOOLS_TOOLCHAIN: struct(dart_sdk_info = fake_sdk)},
        rule = struct(
            attr = struct(srcs = [src], deps = []),
            files = struct(srcs = [src]),
        ),
        actions = fake_actions,
    )
    target = {
        DartInfo: dart_info(
            label = Label("//pkg/a:a"),
            package = struct(
                package_name = "a",
                lib_root = "pkg/a",
                version = "",
                language_version = "3.9",
            ),
            srcs = [src],
        ),
    }
    library_import_check(target, fake_ctx, refused = [])
    asserts.equals(env, 1, len(runs), "registers one DartImportCheck action")
    asserts.equals(env, "DartImportCheck", runs[0]["mnemonic"], "action mnemonic is DartImportCheck")
    asserts.equals(
        env,
        {"supports-path-mapping": "1"},
        runs[0].get("execution_requirements"),
        "DartImportCheck declares supports-path-mapping: 1",
    )
    return unittest.end(env)

_import_check_execution_requirements_test = unittest.make(_import_check_execution_requirements_test_impl)

def _big_kernel_fixture_impl(ctx):
    tools = kernel_tools_for(ctx)
    kmod = ctx.actions.declare_directory(ctx.label.name + ".kmod")
    koutline = ctx.actions.declare_directory(ctx.label.name + ".koutline.raw")
    srcs = []
    for i in range(BIG_MODULE_MIN_SOURCES):
        f = ctx.actions.declare_file("%s_src/f_%d.dart" % (ctx.label.name, i))
        ctx.actions.write(output = f, content = "int v%d = %d;\n" % (i, i))
        srcs.append(f)
    digests = declare_library_digests(ctx, ctx.label.name, koutline, srcs)
    pkg = struct(package_name = "big_pkg", lib_root = ctx.label.package, language_version = "3.9")
    sources = [struct(uri = "package:big_pkg/f_%d.dart" % i, file = f) for i, f in enumerate(srcs)]
    kernel_module_action(
        ctx = ctx,
        tools = tools,
        inputs = kernel_module_inputs(
            sources = sources,
            packages = [pkg],
            dep_kmods = depset(),
        ),
        outputs = kernel_module_outputs(
            output = kmod,
            koutline = koutline,
            unused_inputs = True,
            library_digests = digests,
        ),
        options = kernel_module_options(
            defines = [],
            droppable = False,
        ),
        compile = kernel_compile_settings(),
    )
    return [DefaultInfo(files = depset([kmod]))]

_big_kernel_fixture = rule(
    implementation = _big_kernel_fixture_impl,
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Fixture registering a `DartKernelBig` action.",
)

def _seed_link_fixture_impl(ctx):
    seed = ctx.actions.declare_directory(ctx.label.name + "_seed.kmod")
    dep = ctx.actions.declare_directory(ctx.label.name + "_dep.kmod")
    entry = ctx.actions.declare_directory(ctx.label.name + "_entry.kmod")
    for d in [seed, dep, entry]:
        ctx.actions.run_shell(outputs = [d], command = "mkdir -p " + d.path, toolchain = None)
    out = ctx.actions.declare_file(ctx.label.name + ".dill")
    kernel_link_action(
        ctx = ctx,
        dep_kmods = depset([dep]),
        entry = entry,
        output = out,
        seed_modules = [seed],
    )
    return [DefaultInfo(files = depset([out]))]

_seed_link_fixture = rule(
    implementation = _seed_link_fixture_impl,
    attrs = {
        "_kernel_link": attr.label(
            default = Label("@rules_dart_tools//:kernel_link"),
            executable = True,
            cfg = "exec",
        ),
    },
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Fixture registering a `DartKernelLink` action with `seed_modules`, `entry`, and `dep_kmods`.",
)

def _aot_tool_launch_fixture_impl(ctx):
    exec_tc = ctx.toolchains[EXEC_TOOLS_TOOLCHAIN]
    exec_sdk = exec_tc.dart_sdk_info
    launch = aot_tool_launch(ctx, "tool", exec_sdk, exec_sdk.compile_files)
    out = ctx.actions.declare_file(ctx.label.name + ".out")
    args = ctx.actions.args()
    args.add("--check-flag")
    args.add("--output", out)
    ctx.actions.run(
        executable = launch.executable,
        arguments = launch.prefix + [args],
        inputs = depset(
            direct = launch.inputs + [ctx.executable.tool],
            transitive = [launch.sdk_inputs],
        ),
        tools = depset(
            direct = launch.inputs,
            transitive = [launch.runtime_files],
        ),
        outputs = [out],
        mnemonic = "AotToolLaunchProbe",
        toolchain = EXEC_TOOLS_TOOLCHAIN,
    )
    return [DefaultInfo(files = depset([out]))]

_aot_tool_launch_fixture = rule(
    implementation = _aot_tool_launch_fixture_impl,
    attrs = {
        "tool": attr.label(
            executable = True,
            cfg = "exec",
            mandatory = True,
        ),
    },
    toolchains = MODULAR_KERNEL_TOOLCHAINS,
    doc = "Fixture exercising `aot_tool_launch` in a real action.",
)

def _dart_kernel_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(actions), "registers one DartKernel action")
    action = actions[0]

    argv = action.argv
    runtime = _exe_input_by_suffix(action, "/dartaotruntime")
    compiler = _input_by_suffix(action, "module_compiler.aot")
    asserts.true(env, runtime != None, "dartaotruntime is an input")
    asserts.true(env, compiler != None, "module_compiler.aot is an input")
    if runtime != None:
        asserts.equals(env, runtime.path, argv[0], "argv[0] is dartaotruntime path")
    asserts.false(env, any([a.startswith("--old_gen_heap_size") for a in argv]), "DartKernel has no old-generation heap cap")
    asserts.false(env, any([a.startswith("--new_gen_semi_max_size") for a in argv]), "DartKernel uses the VM default young generation")
    asserts.equals(env, ["--dontneed_on_sweep"], argv[1:2], "argv[1] returns swept heap holes to the OS")
    if compiler != None:
        asserts.equals(env, compiler.path, argv[2], "argv[2] is module_compiler.aot path")
    asserts.equals(env, "--evict-others-above-mb=1024", argv[3], "argv[3] is small pool soft eviction flag")
    asserts.equals(env, "--max-rss-mb=1536", argv[4], "argv[4] is small pool hard rss cap")
    asserts.equals(env, "--keep-module-min-sources=0", argv[5], "argv[5] disables module keeping in small pool")

    kmod = _output_by_suffix(action, ".kmod")
    koutline_raw = _output_by_suffix(action, ".koutline.raw")
    klib_marker = _output_by_suffix(action, ".klib/.libraries")
    asserts.equals(env, [".", kmod.root.path], _flag_values(argv, "--multi-root"), "--multi-root expands to . and bin_dir")
    asserts.equals(env, [kmod.path], _flag_values(argv, "--output"), "--output expands to kmod.path")
    asserts.equals(env, [koutline_raw.path], _flag_values(argv, "--output-outline"), "--output-outline expands to koutline_raw.path")
    asserts.equals(env, [klib_marker.dirname], _flag_values(argv, "--output-library-digests"), "--output-library-digests expands to klib root")

    digests = target[DartKernelInfo].library_digests
    asserts.equals(env, [digests.root], _flag_values(argv, "--output-library-digests"), "--output-library-digests matches digests.root")
    closure_file = _input_by_suffix(action, ".kmod.closure")
    if closure_file != None:
        asserts.equals(env, [closure_file.path], _flag_values(argv, "--closure-file"), "--closure-file expands to closure_file.path")
        asserts.equals(env, [closure_file.root.path], _flag_values(argv, "--closure-root"), "--closure-root expands to closure_file.root.path")
    at = argv.index("--input-library-digests")
    dep_koutline = _input_by_suffix(action, "parent_lib.koutline")
    dep_klib = _input_by_suffix(action, "parent_lib.klib/.libraries")
    asserts.equals(env, dep_koutline.path, argv[at + 1], "--input-library-digests outline expands to path")
    asserts.equals(env, dep_klib.dirname, argv[at + 2], "--input-library-digests root expands to klib dirname")
    return analysistest.end(env)

_dart_kernel_path_mapping_test = analysistest.make(
    _dart_kernel_path_mapping_test_impl,
    config_settings = pruned_inputs_settings(),
)

def _dart_kernel_srcs_dir_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(actions), "registers one DartKernel action")
    action = actions[0]

    srcs_dir = _input_by_suffix(action, "source_dir_set")
    asserts.true(env, srcs_dir != None, "source_dir_set is an input")
    at = action.argv.index("--source-dir")
    asserts.equals(env, "package:source_dir_fixture/", action.argv[at + 1], "--source-dir keeps package URI")
    asserts.equals(env, srcs_dir.path + "/lib", action.argv[at + 2], "--source-dir expands to srcs_dir.path + '/lib'")
    return analysistest.end(env)

_dart_kernel_srcs_dir_path_mapping_test = analysistest.make(_dart_kernel_srcs_dir_path_mapping_test_impl)

def _dart_kernel_big_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernelBig"]
    asserts.equals(env, 1, len(actions), "registers one DartKernelBig action")
    action = actions[0]

    argv = action.argv
    runtime = _exe_input_by_suffix(action, "/dartaotruntime")
    compiler = _input_by_suffix(action, "module_compiler.aot")
    asserts.true(env, runtime != None, "dartaotruntime is an input")
    asserts.true(env, compiler != None, "module_compiler.aot is an input")
    if runtime != None:
        asserts.equals(env, runtime.path, argv[0], "argv[0] is dartaotruntime path")
    asserts.false(env, any([a.startswith("--old_gen_heap_size") for a in argv]), "DartKernelBig has no old-generation heap cap")
    asserts.false(env, any([a.startswith("--new_gen_semi_max_size") for a in argv]), "DartKernelBig uses the VM default young generation")
    asserts.equals(env, ["--dontneed_on_sweep"], argv[1:2], "argv[1] returns swept heap holes to the OS")
    if compiler != None:
        asserts.equals(env, compiler.path, argv[2], "argv[2] is module_compiler.aot path")
    asserts.equals(env, "--evict-others-above-mb=2048", argv[3], "argv[3] is big pool soft eviction flag")
    asserts.equals(env, "--max-rss-mb=3072", argv[4], "argv[4] is big pool hard rss cap")
    asserts.equals(
        env,
        "--keep-module-min-sources=%d" % KEEP_MODULE_MIN_SOURCES,
        argv[5],
        "argv[5] is DartKernelBig keep threshold flag",
    )

    kmod = _output_by_suffix(action, ".kmod")
    koutline = _output_by_suffix(action, ".koutline.raw")
    klib_marker = _output_by_suffix(action, ".klib/.libraries")
    asserts.equals(env, [".", kmod.root.path], _flag_values(argv, "--multi-root"))
    asserts.equals(env, [kmod.path], _flag_values(argv, "--output"))
    asserts.equals(env, [koutline.path], _flag_values(argv, "--output-outline"))
    asserts.equals(env, [klib_marker.dirname], _flag_values(argv, "--output-library-digests"))
    return analysistest.end(env)

_dart_kernel_big_path_mapping_test = analysistest.make(_dart_kernel_big_path_mapping_test_impl)

def _dart_kernel_link_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 1, len(actions), "registers one DartKernelLink action")
    action = actions[0]

    argv = action.argv
    runtime = _exe_input_by_suffix(action, "/dartaotruntime")
    linker = _input_by_suffix(action, "kernel_link.aot")
    asserts.true(env, runtime != None, "dartaotruntime is an input")
    asserts.true(env, linker != None, "kernel_link.aot is an input")
    if runtime != None:
        asserts.equals(env, runtime.path, argv[0], "argv[0] is dartaotruntime path")
    asserts.false(env, any([a.startswith("--old_gen_heap_size") for a in argv]), "DartKernelLink has no old-generation heap cap")
    asserts.equals(env, AOT_WORKER_VM_FLAGS, argv[1:3], "argv[1:3] are the worker VM flags")
    if linker != None:
        asserts.equals(env, linker.path, argv[3], "argv[3] is kernel_link.aot path")

    out = _output_by_suffix(action, ".dill")
    seed = _input_by_suffix(action, "_seed.kmod")
    entry = _input_by_suffix(action, "_entry.kmod")
    dep = _input_by_suffix(action, "_dep.kmod")
    asserts.equals(env, [seed.path], _flag_values(argv, "--seed-module"), "--seed-module expands to seed.path")
    out_idx = argv.index(out.path)
    asserts.equals(env, entry.path, argv[out_idx + 1], "entry expands to entry.path right after output")
    asserts.equals(env, dep.path, argv[out_idx + 2], "dep_kmods expand to dep.path after entry")
    return analysistest.end(env)

_dart_kernel_link_path_mapping_test = analysistest.make(_dart_kernel_link_path_mapping_test_impl)

def _dart_import_check_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    all_actions = target[_ActionsInfo].actions if _ActionsInfo in target else analysistest.target_actions(env)
    actions = [a for a in all_actions if a.mnemonic == "DartImportCheck"]
    asserts.equals(env, 1, len(actions), "registers one DartImportCheck action")
    action = actions[0]

    argv = action.argv
    tool = _input_by_suffix(action, "import_check.aot")
    stamp = _output_by_suffix(action, ".import_check")
    asserts.true(
        env,
        argv[0].endswith("/dartaotruntime") or argv[0].endswith("/dartaotruntime.exe"),
        "argv[0] is dartaotruntime: %s" % argv[0],
    )
    asserts.true(env, tool != None, "import_check.aot is an input")
    if tool != None:
        asserts.equals(env, tool.path, argv[1], "argv[1] is import_check.aot path")
    if stamp != None:
        asserts.equals(env, [stamp.path], _flag_values(argv, "--output"), "--output expands to stamp.path")
    return analysistest.end(env)

_dart_import_check_aspect_path_mapping_test = analysistest.make(
    _dart_import_check_path_mapping_test_impl,
    extra_target_under_test_aspects = [dart_import_check_aspect, _actions_aspect],
)

_dart_import_check_exec_path_mapping_test = analysistest.make(_dart_import_check_path_mapping_test_impl)

def _aot_tool_launch_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "AotToolLaunchProbe"]
    asserts.equals(env, 1, len(actions), "registers one AotToolLaunchProbe action")
    action = actions[0]
    argv = action.argv
    runtime = _exe_input_by_suffix(action, ctx.attr.expect_runtime)
    tool = _input_by_suffix(action, ctx.attr.expect_tool)
    asserts.true(env, runtime != None, "expected runtime %s(.exe) in inputs" % ctx.attr.expect_runtime)
    asserts.true(env, tool != None, "expected tool %s in inputs" % ctx.attr.expect_tool)
    if runtime != None:
        asserts.equals(env, runtime.path, argv[0], "argv[0] matches launch.executable.path")
    if tool != None:
        asserts.equals(env, tool.path, argv[1], "argv[1] matches tool.path from launch.prefix")
    asserts.equals(env, "--check-flag", argv[2], "argv[2] is first arg after launch.prefix")
    return analysistest.end(env)

_aot_tool_launch_test = analysistest.make(
    _aot_tool_launch_test_impl,
    attrs = {
        "expect_runtime": attr.string(mandatory = True),
        "expect_tool": attr.string(mandatory = True),
    },
)

def _dart_analyzer_sdk_summary_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "DartAnalyzerSdkSummary"]
    asserts.equals(env, 1, len(actions), "registers one DartAnalyzerSdkSummary action")
    action = actions[0]
    out = _output_by_suffix(action, ".sum")
    asserts.true(env, out != None, "summary .sum output exists")
    if out != None:
        asserts.equals(env, [out.path], _flag_values(action.argv, "--out"), "--out expands to summary.path")
    return analysistest.end(env)

_dart_analyzer_sdk_summary_path_mapping_test = analysistest.make(_dart_analyzer_sdk_summary_path_mapping_test_impl)

def _dart_analysis_aspect_path_mapping_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    all_actions = target[_ActionsInfo].actions

    summary_actions = [a for a in all_actions if a.mnemonic == "DartAnalyzerSummary"]
    asserts.equals(env, 1, len(summary_actions), "registers one DartAnalyzerSummary action")
    s_action = summary_actions[0]
    s_stage = _output_by_suffix(s_action, ".sstg")
    asserts.true(env, s_stage != None, "summary stage dir exists")
    if s_stage != None:
        asserts.equals(env, [s_stage.path], _flag_values(s_action.argv, "--stage-dir"), "--stage-dir expands to stage.path")
        asserts.equals(env, [s_stage.path + "/r.summary_root"], _flag_values(s_action.argv, "--summary-root"), "--summary-root expands under stage")
        pkgs = _flag_values(s_action.argv, "--packages")
        asserts.equals(env, 1, len(pkgs), "passes one --packages flag")
        if pkgs:
            asserts.true(env, pkgs[0].startswith(s_stage.path + "/"), "--packages expands under stage")

    analyze_actions = [a for a in all_actions if a.mnemonic == "DartAnalyze"]
    asserts.equals(env, 1, len(analyze_actions), "registers one DartAnalyze action")
    a_action = analyze_actions[0]
    a_stage = _output_by_suffix(a_action, ".analyze.stage")
    asserts.true(env, a_stage != None, "analyze stage dir exists")
    if a_stage != None:
        proj = _flag_values(a_action.argv, "--project")
        asserts.equals(env, 1, len(proj), "passes one --project flag")
        if proj:
            asserts.true(env, proj[0].startswith(a_stage.path + "/"), "--project expands under analyze stage")

    format_actions = [a for a in all_actions if a.mnemonic == "DartFormat"]
    asserts.equals(env, 1, len(format_actions), "registers one DartFormat action")
    f_action = format_actions[0]
    f_stage = [f for f in f_action.outputs.to_list() if f.basename.endswith(".stage")][0]
    f_proj = _flag_values(f_action.argv, "--project")
    asserts.equals(env, 1, len(f_proj), "format passes one --project flag")
    if f_proj:
        asserts.true(env, f_proj[0].startswith(f_stage.path + "/"), "format --project expands under format stage")

    return analysistest.end(env)

_dart_analysis_aspect_path_mapping_test = analysistest.make(
    _dart_analysis_aspect_path_mapping_test_impl,
    config_settings = {SUMMARIES_FLAG: True},
    extra_target_under_test_aspects = [_analyze_actions_aspect],
)

def path_mapping_test_suite(name):
    """Declares analysis tests pinning path-mapping File args and execution_info.

    Args:
      name: Prefix and `test_suite` target name.
    """
    _big_kernel_fixture(
        name = name + "_big_kernel_fixture",
        tags = ["manual"],
    )
    _seed_link_fixture(
        name = name + "_seed_link_fixture",
        tags = ["manual"],
    )
    _aot_tool_launch_fixture(
        name = name + "_aot_launch_fixture",
        tags = ["manual"],
        tool = Label("@rules_dart_tools//:kernel_link"),
    )
    _aot_tool_launch_fixture(
        name = name + "_kernel_launch_fixture",
        tags = ["manual"],
        tool = Label("//dart/private/tools:kernel_link_reference"),
    )

    _dart_kernel_path_mapping_test(
        name = name + "_dart_kernel_test",
        size = "small",
        target_under_test = "//dart/tests/part_sources_fixture/same_pkg:part_lib",
    )
    _dart_kernel_srcs_dir_path_mapping_test(
        name = name + "_dart_kernel_srcs_dir_test",
        size = "small",
        target_under_test = "//dart/tests:source_dir_library",
    )
    _dart_kernel_big_path_mapping_test(
        name = name + "_dart_kernel_big_test",
        size = "small",
        target_under_test = ":" + name + "_big_kernel_fixture",
    )
    _dart_kernel_link_path_mapping_test(
        name = name + "_dart_kernel_link_test",
        size = "small",
        target_under_test = ":" + name + "_seed_link_fixture",
    )
    _dart_import_check_aspect_path_mapping_test(
        name = name + "_dart_import_check_aspect_test",
        size = "small",
        target_under_test = "//dart/tests/layering_check_fixture/leaf",
    )
    _dart_import_check_exec_path_mapping_test(
        name = name + "_dart_import_check_exec_test",
        size = "small",
        target_under_test = "//dart/tests:refused_subject",
    )
    _aot_tool_launch_test(
        name = name + "_aot_tool_launch_aot_test",
        size = "small",
        expect_runtime = "/dartaotruntime",
        expect_tool = "kernel_link.aot",
        target_under_test = ":" + name + "_aot_launch_fixture",
    )
    _aot_tool_launch_test(
        name = name + "_aot_tool_launch_kernel_test",
        size = "small",
        expect_runtime = "/dart",
        expect_tool = "kernel_link_reference.dill",
        target_under_test = ":" + name + "_kernel_launch_fixture",
    )

    _import_check_execution_requirements_test(
        name = name + "_import_check_execution_requirements_test",
        size = "small",
    )
    _dart_analyzer_sdk_summary_path_mapping_test(
        name = name + "_dart_analyzer_sdk_summary_test",
        size = "small",
        target_under_test = "//dart/private:analyzer_sdk_summary",
    )
    _dart_analysis_aspect_path_mapping_test(
        name = name + "_dart_analysis_aspect_test",
        size = "small",
        target_under_test = "//dart/tests/analyze_mode_parity_fixture/consumer:consumer",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_import_check_execution_requirements_test",
            ":" + name + "_dart_kernel_test",
            ":" + name + "_dart_kernel_srcs_dir_test",
            ":" + name + "_dart_kernel_big_test",
            ":" + name + "_dart_kernel_link_test",
            ":" + name + "_dart_import_check_aspect_test",
            ":" + name + "_dart_import_check_exec_test",
            ":" + name + "_aot_tool_launch_aot_test",
            ":" + name + "_aot_tool_launch_kernel_test",
            ":" + name + "_dart_analyzer_sdk_summary_test",
            ":" + name + "_dart_analysis_aspect_test",
        ],
    )
