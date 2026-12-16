"""Tests that compile actions run the AOT compile wrapper and fall back cleanly.

The `DartKernel` (`gen_kernel`), `DartCompile`, and `DartJitSnapshot` actions
of a `dart_binary` start the prebuilt AOT snapshot of the wrapper under
`dartaotruntime` by default, instead of the VM parsing and JIT-compiling
`app_jit_snapshot.dart` on every action. When `use_compile_wrapper = False`
(as on the bootstrap `//dart/private/tools:compile_wrapper` target itself),
the actions fall back to running `app_jit_snapshot.dart` from source under
the VM with a `--packages=` config.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:defs.bzl", "dart_binary")

visibility(["//dart/..."])

_ENTRY = "app_jit_snapshot.dart"

# On Windows jit-snapshot trains through `dart compile`, so these argv tests run on POSIX hosts only.
_POSIX_ONLY = select({
    "@platforms//os:windows": ["@platforms//:incompatible"],
    "//conditions:default": [],
})

def _action_for(env, mnemonic):
    """The target's action with `mnemonic`, or None if absent."""
    for action in analysistest.target_actions(env):
        if action.mnemonic == mnemonic:
            return action
    return None

def _from_source(argv):
    """Whether `argv` runs the wrapper from source: the entry is an argument."""
    return len([a for a in argv if a.endswith("/" + _ENTRY)]) > 0

def _wrapper_test_impl(ctx):
    env = analysistest.begin(ctx)
    for mnemonic in ctx.attr.mnemonics:
        action = _action_for(env, mnemonic)
        if action == None:
            asserts.true(env, False, "expected a %s action" % mnemonic)
            continue
        argv = action.argv
        input_basenames = [f.basename for f in action.inputs.to_list()]
        if ctx.attr.aot:
            asserts.true(env, argv[0].endswith("/dartaotruntime"), "%s must run under dartaotruntime: %s" % (mnemonic, argv))
            asserts.true(env, argv[1].endswith("/compile_wrapper.aot"), "%s must start the AOT wrapper: %s" % (mnemonic, argv))
            asserts.false(env, _from_source(argv), "%s must not run %s from source: %s" % (mnemonic, _ENTRY, argv))
            asserts.true(env, "compile_wrapper.aot" in input_basenames, "%s must take compile_wrapper.aot in inputs: %s" % (mnemonic, input_basenames))
            asserts.false(env, _ENTRY in input_basenames, "%s must keep %s out of inputs: %s" % (mnemonic, _ENTRY, input_basenames))
            asserts.false(env, "comma_patch.dart" in input_basenames, "%s must keep comma_patch.dart out of inputs: %s" % (mnemonic, input_basenames))
            if mnemonic == "DartJitSnapshot":
                asserts.true(env, "dart" in input_basenames, "DartJitSnapshot must keep dart in inputs for training: %s" % input_basenames)
        else:
            asserts.false(env, argv[0].endswith("/dartaotruntime"), "%s must keep running the VM: %s" % (mnemonic, argv))
            asserts.true(env, _from_source(argv), "%s must keep running %s from source: %s" % (mnemonic, _ENTRY, argv))
            asserts.true(env, argv[1].startswith("--packages="), "%s keeps its `--packages` argument: %s" % (mnemonic, argv))
            asserts.true(env, _ENTRY in input_basenames, "%s must take %s in inputs: %s" % (mnemonic, _ENTRY, input_basenames))
            asserts.false(env, "compile_wrapper.aot" in input_basenames, "%s must not take compile_wrapper.aot in inputs: %s" % (mnemonic, input_basenames))
    return analysistest.end(env)

_wrapper_test = analysistest.make(
    _wrapper_test_impl,
    attrs = {
        "aot": attr.bool(doc = "Whether the actions must run the AOT wrapper.", mandatory = True),
        "mnemonics": attr.string_list(doc = "The actions whose argv is checked.", mandatory = True),
    },
)

def compile_wrapper_test_suite(name):
    """Registers the AOT compile wrapper argv tests.

    Args:
      name: Aggregating `test_suite` target name.
    """
    tests = []
    for label, mode, modular, use_wrapper, aot, mnemonics in [
        ("exe", "exe", False, True, True, ["DartKernel", "DartCompile"]),
        ("aot_snapshot", "aot-snapshot", False, True, True, ["DartKernel", "DartCompile"]),
        ("jit_snapshot", "jit-snapshot", False, True, True, ["DartKernel", "DartJitSnapshot"]),
        ("jit_snapshot_linked", "jit-snapshot", True, True, True, ["DartJitSnapshot"]),
        ("jit_snapshot_source", "jit-snapshot", False, False, False, ["DartKernel", "DartJitSnapshot"]),
        ("jit_snapshot_linked_source", "jit-snapshot", True, False, False, ["DartJitSnapshot"]),
        ("aot_snapshot_source", "aot-snapshot", False, False, False, ["DartKernel", "DartCompile"]),
    ]:
        fixture = "compile_wrapper_%s_fixture" % label
        dart_binary(
            name = fixture,
            compile_mode = mode,
            main = "//dart/private/tools:noop.dart",
            modular_kernel = modular,
            use_compile_wrapper = use_wrapper,
            tags = ["manual"],
        )
        test = "compile_wrapper_%s_test" % label
        _wrapper_test(
            name = test,
            size = "small",
            aot = aot,
            mnemonics = mnemonics,
            target_compatible_with = _POSIX_ONLY,
            target_under_test = ":" + fixture,
        )
        tests.append(":" + test)
    _wrapper_test(
        name = "compile_wrapper_bootstrap_test",
        size = "small",
        aot = False,
        mnemonics = ["DartKernel", "DartCompile"],
        target_compatible_with = _POSIX_ONLY,
        target_under_test = "//dart/private/tools:compile_wrapper",
    )
    tests.append(":compile_wrapper_bootstrap_test")
    native.test_suite(name = name, tests = tests)
