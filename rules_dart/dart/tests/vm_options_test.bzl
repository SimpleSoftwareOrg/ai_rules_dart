"""Analysis and unit tests for `dart_binary` VM options.

The launch options live in the launcher's data (the kernel launcher's JSON
config or the snapshot launcher's options file), never in a compile action's
argv or inputs, so changing one does not recompile the program. Service
options are refused for the modes without a VM service (`exe` and
`aot-snapshot`).
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//dart/private:build_settings.bzl", "vm_option_requests_service")
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

_NO_VM_SERVICE_MESSAGE = 'compile_mode "%s" has no VM service; use -c dbg or compile_mode = "kernel"'

def _vm_options_transition_impl(settings, attr):
    _ = settings
    return {"//dart:vm_options": attr.vm_options}

_vm_options_transition = transition(
    implementation = _vm_options_transition_impl,
    inputs = [],
    outputs = ["//dart:vm_options"],
)

def _with_vm_options_flag_impl(ctx):
    target = ctx.attr.target[0]
    info = target[DefaultInfo]
    target_launcher = info.files_to_run.executable
    extension = ("." + target_launcher.extension) if target_launcher.extension else ""
    launcher = ctx.actions.declare_file(ctx.label.name + extension)
    ctx.actions.symlink(
        output = launcher,
        target_file = target_launcher,
        is_executable = True,
    )
    extra_files = [target_launcher]

    # A kernel launcher finds its `.kernel_launcher.json` beside itself by its
    # own name. Since this wrapper renames the launcher, expose the config
    # under the wrapper's name too, in its output directory and runfiles.
    for f in info.default_runfiles.files.to_list():
        if f.basename.endswith(".kernel_launcher.json"):
            config = ctx.actions.declare_file(ctx.label.name + ".kernel_launcher.json")
            ctx.actions.symlink(output = config, target_file = f)
            extra_files.append(config)
            break
    runfiles = info.default_runfiles.merge(ctx.runfiles(files = extra_files))
    providers = [DefaultInfo(
        files = depset([launcher]),
        executable = launcher,
        runfiles = runfiles,
    )]
    if RunEnvironmentInfo in target:
        providers.append(target[RunEnvironmentInfo])
    return providers

with_vm_options_flag = rule(
    implementation = _with_vm_options_flag_impl,
    executable = True,
    attrs = {
        "target": attr.label(
            mandatory = True,
            cfg = _vm_options_transition,
        ),
        "vm_options": attr.string_list(mandatory = True),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
    doc = "Test helper: configures `target` with `//dart:vm_options` set to `vm_options`.",
)

def _launcher_bundle_impl(ctx):
    target = ctx.attr.target[DefaultInfo]
    launcher = target.files_to_run.executable
    runfiles = target.default_runfiles.merge(ctx.runfiles(files = [launcher]))
    return [DefaultInfo(
        files = depset([launcher]),
        runfiles = runfiles,
    )]

launcher_bundle = rule(
    implementation = _launcher_bundle_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
            executable = True,
            cfg = "target",
        ),
    },
    doc = "Test helper: exposes a dart_binary's launcher and runfiles to a test.",
)

def _find_write(actions, suffix):
    return [
        a
        for a in actions
        if a.mnemonic == "FileWrite" and any([f.basename.endswith(suffix) for f in a.outputs.to_list()])
    ]

def _assert_not_compiled(env, actions, expected_options):
    compile_actions = [
        a
        for a in actions
        if a.mnemonic in ("DartKernel", "DartCompile", "DartJitSnapshot")
    ]
    for action in compile_actions:
        for option in expected_options:
            asserts.false(
                env,
                option in action.argv,
                "%s compile action must not carry VM option %r: %s" %
                (action.mnemonic, option, action.argv),
            )
        input_names = [f.basename for f in action.inputs.to_list()]
        asserts.false(
            env,
            any([name.endswith(".vm_options") or name.endswith(".kernel_launcher.json") for name in input_names]),
            "%s compile action must take no launcher data: %s" %
            (action.mnemonic, input_names),
        )

def kernel_vm_options_wiring_test_impl(ctx):
    """Asserts the kernel launcher config carries the expected VM options.

    Args:
      ctx: The analysis test context.

    Returns:
      The analysis test result.
    """
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    writes = _find_write(actions, ".kernel_launcher.json")
    asserts.equals(env, 1, len(writes), "expected one kernel launcher config write")
    if writes:
        config = json.decode(writes[0].content)
        asserts.equals(
            env,
            ctx.attr.expected_options,
            config["vm_options"],
            "kernel launcher config must carry the attribute's VM options",
        )
    _assert_not_compiled(env, actions, ctx.attr.expected_options)
    return analysistest.end(env)

kernel_vm_options_wiring_test = analysistest.make(
    kernel_vm_options_wiring_test_impl,
    attrs = {"expected_options": attr.string_list(mandatory = True)},
)

def snapshot_vm_options_wiring_test_impl(ctx):
    """Asserts the snapshot launcher options file lists the expected VM options.

    Args:
      ctx: The analysis test context.

    Returns:
      The analysis test result.
    """
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    writes = _find_write(actions, ".vm_options")
    asserts.equals(env, 1, len(writes), "expected one snapshot launcher options write")
    if writes:
        expected = "".join([option + "\n" for option in ctx.attr.expected_options])
        asserts.equals(
            env,
            expected,
            writes[0].content,
            "snapshot launcher options file must keep one whole option per line",
        )
    _assert_not_compiled(env, actions, ctx.attr.expected_options)
    return analysistest.end(env)

snapshot_vm_options_wiring_test = analysistest.make(
    snapshot_vm_options_wiring_test_impl,
    attrs = {"expected_options": attr.string_list(mandatory = True)},
)

def _refusal_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, ctx.attr.expected_message)
    return analysistest.end(env)

def _refusal_test(compile_mode, compilation_mode = None):
    settings = {}
    if compilation_mode != None:
        settings["//command_line_option:compilation_mode"] = compilation_mode
    return analysistest.make(
        _refusal_test_impl,
        attrs = {
            "expected_message": attr.string(
                default = _NO_VM_SERVICE_MESSAGE % compile_mode,
            ),
        },
        config_settings = settings,
        expect_failure = True,
    )

vm_options_exe_refusal_test = _refusal_test("exe")
vm_options_aot_refusal_test = _refusal_test("aot-snapshot")
vm_options_auto_opt_refusal_test = _refusal_test("exe", compilation_mode = "opt")

def _vm_service_detection_test_impl(ctx):
    env = unittest.begin(ctx)
    for option in [
        "--observe",
        "--observe=8080",
        "--enable-vm-service",
        "--enable-vm-service=0",
        "--enable-vm-service 0",
        "--serve-devtools",
        "--pause-isolates-on-start",
        "--pause-isolates-on-exit",
        "--pause-isolates-on-unhandled-exceptions",
    ]:
        asserts.true(env, vm_option_requests_service(option), "expected service option: %s" % option)
    for option in [
        "--enable-asserts",
        "--dart-flags=--observe",
        "--observe-not",
        "--serve-devtools=false",
        "--no-pause-isolates",
    ]:
        asserts.false(env, vm_option_requests_service(option), "not a service option: %s" % option)
    return unittest.end(env)

_vm_service_detection_test = unittest.make(_vm_service_detection_test_impl)

def vm_options_test_suite(name):
    """Declares the VM-option helper unit tests.

    Args:
      name: Name of the generated `test_suite`.
    """
    small_unittest_suite(name, _vm_service_detection_test)
