"""Direct `rules_testing` tests for argv and guards of `dart_compile_action`.

Each test pins one line of `dart/private/dart_compile.bzl` that no other test
sees, so a mutation of that line cannot survive the Starlark suite:

* a `jit-snapshot` `dart_binary`'s `DartJitSnapshot` action takes its kernel
  through a `--copy=input.dill=<main>` element and trains the separate
  `input.dill` operand that follows `--`;
* an AOT compile (`aot-snapshot`) passes `--aot`, `--tfa` and
  `--no-embed-sources` to its `DartKernel` action. The AOT fixture, not a
  `kernel`-mode one, is the subject: `kernel` mode omits sources through a
  different branch (`embed_sources`), so only an AOT fixture reaches the AOT
  branch's own `--no-embed-sources`;
* `dart_compile_action` refuses `recorded_uses` for a mode that records no
  uses. No `dart_binary` attribute pairing reaches that guard (`record_use`
  with `kernel` writes an empty file and never passes `recorded_uses` on), so
  the failure test drives the public function from a probe rule.
"""

load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:truth.bzl", "matching")
load("//dart:defs.bzl", "dart_binary")
load("//dart/private:dart_compile.bzl", "dart_compile_action")
load(":truth_helpers.bzl", "WINDOWS_ATTR", "action_of", "exe_extension")

visibility(["//dart/..."])

_TOOLCHAIN = "//dart:toolchain_type"
_MAIN = "//dart/private/tools:noop.dart"

def _jit_linked_input_dill_test(env, target):
    """Asserts a linking `jit-snapshot` `DartJitSnapshot` trains `<name>.linked.dill` on POSIX and falls back on Windows."""
    if exe_extension(env):
        # On Windows jit-snapshot stays on sources and trains through `dart compile`.
        mnemonics = [a.mnemonic for a in target.actions]
        env.expect.that_bool("DartKernelLink" in mnemonics).equals(False)
        env.expect.that_bool("DartJitSnapshot" in mnemonics).equals(False)
        action_of(env, target, "DartKernel")
        action_of(env, target, "DartCompile")
        return
    action_of(env, target, "DartKernelLink")
    action = action_of(env, target, "DartJitSnapshot").actual
    argv = action.argv
    copies = [a for a in argv if a.startswith("--copy=input.dill=")]
    env.expect.that_int(len(copies)).equals(1)

    kernel = [f.path for f in action.inputs.to_list() if f.basename == target.label.name + ".linked.dill"]
    env.expect.that_collection(kernel).has_size(1)
    env.expect.that_str(copies[0] if copies else "").equals("--copy=input.dill=" + (kernel[0] if kernel else ""))
    env.expect.that_bool("--" in argv).equals(True)
    operands = argv[argv.index("--") + 1:] if "--" in argv else []
    env.expect.that_collection(operands).contains_exactly(["input.dill"]).in_order()

def _jit_snapshot_input_dill_test(env, target):
    """Asserts the `DartJitSnapshot` argv copies the main file in as `input.dill` and trains it."""
    if exe_extension(env):
        # On Windows jit-snapshot trains through `dart compile`, which has no `DartJitSnapshot` action.
        return
    action = action_of(env, target, "DartJitSnapshot").actual
    argv = action.argv
    copies = [a for a in argv if a.startswith("--copy=input.dill=")]
    env.expect.that_int(len(copies)).equals(1)

    # The snapshot's main is the front-end kernel of the fixture's `main`, an input of the action.
    kernel = [f.path for f in action.inputs.to_list() if f.basename == target.label.name + ".jit.dill"]
    env.expect.that_collection(kernel).has_size(1)
    env.expect.that_str(copies[0] if copies else "").equals("--copy=input.dill=" + (kernel[0] if kernel else ""))
    env.expect.that_bool("--" in argv).equals(True)
    operands = argv[argv.index("--") + 1:] if "--" in argv else []
    env.expect.that_collection(operands).contains_exactly(["input.dill"]).in_order()

def _aot_kernel_flags_test(env, target):
    """Asserts the AOT fixture's `DartKernel` action passes the AOT flags and omits sources.

    The fixture compiles in `aot-snapshot` mode, so it is the one under test: the
    `--no-embed-sources` below can only come from the AOT branch of the front end.
    """
    action = action_of(env, target, "DartKernel")
    action.argv().contains_at_least(["--aot", "--tfa", "--no-embed-sources"])

def _recorded_uses_probe_impl(ctx):
    """Calls `dart_compile_action` with a declared `recorded_uses` File and the attribute's mode."""
    dart_sdk_info = ctx.toolchains[_TOOLCHAIN].dart_sdk_info
    package_config = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(output = package_config, content = '{"configVersion": 2, "packages": []}\n')
    dart_compile_action(
        ctx = ctx,
        dart_sdk_info = dart_sdk_info,
        cfg = struct(
            main = ctx.file.main,
            srcs = [ctx.file.main],
            package_config = package_config,
            output = ctx.actions.declare_file(ctx.label.name + ".out"),
            compile_mode = ctx.attr.compile_mode,
            target_os = "",
            target_arch = "",
            extra_flags = [],
            defines = [],
            main_path = None,
            recorded_uses = ctx.actions.declare_file(ctx.label.name + ".uses.json"),
            jit_tool = [],
            comma_patch = None,
            native_assets_yaml = None,
            embed_sources = True,
            jit_snapshot_fallback = False,
        ),
    )
    return [DefaultInfo()]

_recorded_uses_probe = rule(
    implementation = _recorded_uses_probe_impl,
    attrs = {
        "main": attr.label(
            doc = "The entrypoint `.dart` File.",
            allow_single_file = [".dart"],
            mandatory = True,
        ),
        "compile_mode": attr.string(
            doc = "The `compile_mode` passed to `dart_compile_action`.",
            mandatory = True,
        ),
    },
    toolchains = [_TOOLCHAIN],
)

def _recorded_uses_guard_test(env, target):
    """Asserts a non-recording mode with `recorded_uses` fails analysis with `records no uses`."""
    env.expect.that_target(target).failures().contains_predicate(
        matching.str_matches("*`dart compile kernel` records no uses*"),
    )

def _jit_launch_probe_impl(ctx):
    """Calls `dart_compile_action` in `jit-snapshot` mode with a custom `jit_tool` and optional `compile_wrapper`."""
    dart_sdk_info = ctx.toolchains[_TOOLCHAIN].dart_sdk_info
    package_config = ctx.actions.declare_file(ctx.label.name + ".package_config.json")
    ctx.actions.write(output = package_config, content = '{"configVersion": 2, "packages": []}\n')
    custom_tool = ctx.actions.declare_file(ctx.label.name + "/app_jit_snapshot.dart")
    ctx.actions.write(output = custom_tool, content = "void main() {}\n")
    custom_comma_patch = ctx.actions.declare_file(ctx.label.name + "/comma_patch.dart")
    ctx.actions.write(output = custom_comma_patch, content = "void patch() {}\n")
    wrapper = None
    if ctx.attr.with_wrapper:
        wrapper = ctx.actions.declare_file(ctx.label.name + "/custom_wrapper.aot")
        ctx.actions.write(output = wrapper, content = "fake aot wrapper\n")
    cfg_fields = {
        "main": ctx.file.main,
        "srcs": [ctx.file.main],
        "package_config": package_config,
        "output": ctx.actions.declare_file(ctx.label.name + ".jit"),
        "compile_mode": "jit-snapshot",
        "target_os": "",
        "target_arch": "",
        "extra_flags": [],
        "defines": [],
        "main_path": None,
        "recorded_uses": None,
        "jit_tool": [custom_tool],
        "comma_patch": custom_comma_patch,
        "native_assets_yaml": None,
        "embed_sources": True,
        "jit_snapshot_fallback": False,
    }
    if wrapper != None:
        cfg_fields["compile_wrapper"] = wrapper
    dart_compile_action(
        ctx = ctx,
        dart_sdk_info = dart_sdk_info,
        cfg = struct(**cfg_fields),
    )
    return [DefaultInfo()]

_jit_launch_probe = rule(
    implementation = _jit_launch_probe_impl,
    attrs = {
        "main": attr.label(
            doc = "The entrypoint `.dart` File.",
            allow_single_file = [".dart"],
            mandatory = True,
        ),
        "with_wrapper": attr.bool(
            doc = "Whether `cfg` supplies a prebuilt `compile_wrapper`.",
            mandatory = True,
        ),
    },
    toolchains = [_TOOLCHAIN],
)

def _custom_jit_tool_source_fallback_test(env, target):
    """Asserts a custom `jit_tool` without `compile_wrapper` falls back to source."""
    kernel = action_of(env, target, "DartKernel").actual
    kernel_argv = kernel.argv
    kernel_inputs = [f.basename for f in kernel.inputs.to_list()]
    env.expect.that_bool(kernel_argv[0].endswith("/dartaotruntime") or kernel_argv[0].endswith("/dartaotruntime.exe")).equals(False)
    env.expect.that_bool(any([a.endswith("/app_jit_snapshot.dart") for a in kernel_argv])).equals(True)
    env.expect.that_bool("app_jit_snapshot.dart" in kernel_inputs).equals(True)

    if exe_extension(env):
        # On Windows jit-snapshot compiles through `_compile_aot_wrapper` (`DartCompile`),
        # which runs `wrapper_launch` -> `dart.exe --packages=... app_jit_snapshot.dart --aot --mode=jit-snapshot`.
        compile_action = action_of(env, target, "DartCompile").actual
        compile_argv = compile_action.argv
        compile_inputs = [f.basename for f in compile_action.inputs.to_list()]
        env.expect.that_bool(compile_argv[0].endswith("/dart.exe")).equals(True)
        env.expect.that_bool(compile_argv[1].startswith("--packages=")).equals(True)
        env.expect.that_bool(compile_argv[2].endswith("/app_jit_snapshot.dart")).equals(True)
        env.expect.that_bool("--aot" in compile_argv).equals(True)
        env.expect.that_bool("--mode=jit-snapshot" in compile_argv).equals(True)
        env.expect.that_bool("app_jit_snapshot.dart" in compile_inputs).equals(True)
        env.expect.that_bool("comma_patch.dart" in compile_inputs).equals(True)
        env.expect.that_bool("custom_wrapper.aot" in compile_inputs).equals(False)
        return

    jit = action_of(env, target, "DartJitSnapshot").actual
    jit_argv = jit.argv
    jit_inputs = [f.basename for f in jit.inputs.to_list()]
    env.expect.that_bool(jit_argv[0].endswith("/dart")).equals(True)
    env.expect.that_bool(jit_argv[1].startswith("--packages=")).equals(True)
    env.expect.that_bool(jit_argv[1].endswith(".jit_package_config.json")).equals(True)
    env.expect.that_bool(jit_argv[2].endswith("/app_jit_snapshot.dart")).equals(True)
    env.expect.that_bool("app_jit_snapshot.dart" in jit_inputs).equals(True)
    env.expect.that_bool("comma_patch.dart" in jit_inputs).equals(True)

def _jit_snapshot_aot_wrapper_direct_test(env, target):
    """Asserts `jit-snapshot` with `compile_wrapper` launches it via `dartaotruntime`."""
    kernel = action_of(env, target, "DartKernel").actual
    kernel_argv = kernel.argv
    kernel_inputs = [f.basename for f in kernel.inputs.to_list()]
    env.expect.that_bool(kernel_argv[0].endswith("/dartaotruntime") or kernel_argv[0].endswith("/dartaotruntime.exe")).equals(True)
    env.expect.that_bool(kernel_argv[1].endswith("/custom_wrapper.aot")).equals(True)
    env.expect.that_bool("app_jit_snapshot.dart" in kernel_inputs).equals(False)

    if exe_extension(env):
        # On Windows jit-snapshot compiles through `_compile_aot_wrapper` (`DartCompile`),
        # which runs `wrapper_launch` -> `dartaotruntime.exe custom_wrapper.aot --aot --mode=jit-snapshot`.
        compile_action = action_of(env, target, "DartCompile").actual
        compile_argv = compile_action.argv
        compile_inputs = [f.basename for f in compile_action.inputs.to_list()]
        env.expect.that_bool(compile_argv[0].endswith("/dartaotruntime.exe")).equals(True)
        env.expect.that_bool(compile_argv[1].endswith("/custom_wrapper.aot")).equals(True)
        env.expect.that_bool("--aot" in compile_argv).equals(True)
        env.expect.that_bool("--mode=jit-snapshot" in compile_argv).equals(True)
        env.expect.that_bool("custom_wrapper.aot" in compile_inputs).equals(True)
        env.expect.that_bool("dart.exe" in compile_inputs).equals(True)
        env.expect.that_bool("app_jit_snapshot.dart" in compile_inputs).equals(False)
        env.expect.that_bool("comma_patch.dart" in compile_inputs).equals(False)
        return

    jit = action_of(env, target, "DartJitSnapshot").actual
    jit_argv = jit.argv
    jit_inputs = [f.basename for f in jit.inputs.to_list()]
    env.expect.that_bool(jit_argv[0].endswith("/dartaotruntime")).equals(True)
    env.expect.that_bool(jit_argv[1].endswith("/custom_wrapper.aot")).equals(True)
    env.expect.that_bool("custom_wrapper.aot" in jit_inputs).equals(True)
    env.expect.that_bool("app_jit_snapshot.dart" in jit_inputs).equals(False)
    env.expect.that_bool("comma_patch.dart" in jit_inputs).equals(False)
    env.expect.that_bool("dart" in jit_inputs).equals(True)

def compile_action_direct_test_suite(name):
    """Declares the `dart_compile_action` argv and guard tests and their `test_suite`.

    Args:
      name: Name of the generated `test_suite`; fixture and test names derive from it.
    """
    dart_binary(
        name = name + "_jit_fixture",
        compile_mode = "jit-snapshot",
        # The source path's `.jit.dill` input is under test; linking produces `.linked.dill`.
        link_modules = False,
        main = _MAIN,
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_jit_linked_fixture",
        compile_mode = "jit-snapshot",
        main = _MAIN,
        tags = ["manual"],
    )
    dart_binary(
        name = name + "_aot_fixture",
        compile_mode = "aot-snapshot",
        main = _MAIN,
        # The source path's front end is under test; a modular build links kernels instead.
        modular_kernel = False,
        tags = ["manual"],
    )
    _recorded_uses_probe(
        name = name + "_kernel_uses_fixture",
        compile_mode = "kernel",
        main = _MAIN,
        tags = ["manual"],
    )
    _jit_launch_probe(
        name = name + "_custom_jit_tool_fixture",
        main = _MAIN,
        with_wrapper = False,
        tags = ["manual"],
    )
    _jit_launch_probe(
        name = name + "_jit_wrapper_fixture",
        main = _MAIN,
        with_wrapper = True,
        tags = ["manual"],
    )
    analysis_test(
        name = name + "_jit_input_dill_test",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _jit_snapshot_input_dill_test,
        target = ":" + name + "_jit_fixture",
    )
    analysis_test(
        name = name + "_jit_linked_input_dill_test",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _jit_linked_input_dill_test,
        target = ":" + name + "_jit_linked_fixture",
    )
    analysis_test(
        name = name + "_aot_kernel_flags_test",
        attr_values = {"size": "small"},
        impl = _aot_kernel_flags_test,
        target = ":" + name + "_aot_fixture",
    )
    analysis_test(
        name = name + "_recorded_uses_guard_test",
        attr_values = {"size": "small"},
        expect_failure = True,
        impl = _recorded_uses_guard_test,
        target = ":" + name + "_kernel_uses_fixture",
    )
    analysis_test(
        name = name + "_custom_jit_tool_source_fallback_test",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _custom_jit_tool_source_fallback_test,
        target = ":" + name + "_custom_jit_tool_fixture",
    )
    analysis_test(
        name = name + "_jit_snapshot_aot_wrapper_direct_test",
        attr_values = {"size": "small"},
        attrs = WINDOWS_ATTR,
        impl = _jit_snapshot_aot_wrapper_direct_test,
        target = ":" + name + "_jit_wrapper_fixture",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_jit_input_dill_test",
            ":" + name + "_jit_linked_input_dill_test",
            ":" + name + "_aot_kernel_flags_test",
            ":" + name + "_recorded_uses_guard_test",
            ":" + name + "_custom_jit_tool_source_fallback_test",
            ":" + name + "_jit_snapshot_aot_wrapper_direct_test",
        ],
    )
