"""A three-library chain stays modular and links every module.

Each level of a `dart_library` chain compiles its own sources into a module
against a package config naming its own and direct packages when
`dart_layering_check` runs, and the whole closure otherwise (and for
external-repository libraries or modules compiled with dependency sources).
The test pins that shape: every level provides a modular kernel and the
entry's link consumes all three module directories, in dependency order.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//dart:providers.bzl", "DartKernelInfo")

visibility(["//dart/..."])

def _chain_modular_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, DartKernelInfo in target, "chain library provides DartKernelInfo")
    asserts.true(env, target[DartKernelInfo].modular, "chain library stays modular")
    return analysistest.end(env)

_chain_modular_test = analysistest.make(_chain_modular_test_impl)

def _request_argv(actions, action):
    """The request of a module compile: its `argv`, followed by the lines of its `--closure-file`, which the worker reads in place."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _chain_no_config_action_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    config_actions = [a for a in actions if a.mnemonic == "DartPackageConfig"]
    asserts.equals(env, 0, len(config_actions), "no process per library writes the package config")
    kernel_actions = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.equals(env, 1, len(kernel_actions), "the library registers one module action")
    argv = _request_argv(actions, kernel_actions[0])
    records = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--record"]
    names = [r.split("|")[0] for r in records]
    for want in ctx.attr.want_packages:
        asserts.true(env, want in names, "the module worker request names package %s (got %s)" % (want, names))
    for forbid in ctx.attr.forbid_packages:
        asserts.false(env, forbid in names, "the module worker request omits transitive package %s (got %s)" % (forbid, names))
    if "--closure-file" in kernel_actions[0].argv:
        argv_names = [kernel_actions[0].argv[i + 1].split("|")[0] for i in range(len(kernel_actions[0].argv) - 1) if kernel_actions[0].argv[i] == "--record"]
        asserts.equals(env, [ctx.attr.want_packages[0]], argv_names, "only own package record stays in action argv")
    asserts.true(env, "--packages-file" in argv, "the module worker request names the config it writes")
    outputs = [f.basename for f in kernel_actions[0].outputs.to_list()]
    asserts.true(
        env,
        [o for o in outputs if o.endswith(".package_config.json")] != [],
        "the module action declares the package config as its output",
    )
    return analysistest.end(env)

_RECORD_ATTRS = {
    "want_packages": attr.string_list(),
    "forbid_packages": attr.string_list(),
}

_chain_no_config_action_test = analysistest.make(
    _chain_no_config_action_test_impl,
    attrs = _RECORD_ATTRS,
)

_chain_no_layering_records_test = analysistest.make(
    _chain_no_config_action_test_impl,
    attrs = _RECORD_ATTRS,
    config_settings = {"//command_line_option:features": ["-dart_layering_check"]},
)

def _chain_link_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    link_actions = [a for a in actions if a.mnemonic == "DartKernelLink"]
    asserts.equals(env, 1, len(link_actions), "chain app registers one DartKernelLink action")
    link_inputs = [f.basename for f in link_actions[0].inputs.to_list()]
    for want in ["chain_leaf.kmod", "chain_mid.kmod", "chain_top.kmod"]:
        asserts.true(env, want in link_inputs, "link consumes %s" % want)
    return analysistest.end(env)

_chain_link_test = analysistest.make(_chain_link_test_impl)

def modular_chain_test_suite(name):
    """Declares the three-library modular chain tests as one suite.

    Args:
      name: Name of the generated `test_suite`.
    """
    _chain_modular_test(
        name = name + "_leaf_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_leaf:chain_leaf",
        size = "small",
    )
    _chain_modular_test(
        name = name + "_mid_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_mid:chain_mid",
        size = "small",
    )
    _chain_modular_test(
        name = name + "_top_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_top:chain_top",
        size = "small",
    )
    _chain_link_test(
        name = name + "_link_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_app:chain_app",
        size = "small",
    )
    for level, spec in {
        "leaf": (["chain_leaf"], ["chain_mid", "chain_top"]),
        "mid": (["chain_mid", "chain_leaf"], ["chain_top"]),
        "top": (["chain_top", "chain_mid"], ["chain_leaf"]),
    }.items():
        want, forbid = spec
        _chain_no_config_action_test(
            name = name + "_" + level + "_no_config_action_test",
            target_under_test = "//dart/tests/modular_chain_fixture/chain_%s:chain_%s" % (level, level),
            want_packages = want,
            forbid_packages = forbid,
            size = "small",
        )
    _chain_no_layering_records_test(
        name = name + "_top_no_layering_full_closure_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_top:chain_top",
        want_packages = ["chain_top", "chain_mid", "chain_leaf"],
        size = "small",
    )
    _chain_no_config_action_test(
        name = name + "_facade_direct_records_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_top:chain_top_via_facade",
        want_packages = ["chain_top", "chain_mid", "chain_leaf"],
        size = "small",
    )
    _chain_no_config_action_test(
        name = name + "_cycle_dep_srcs_full_closure_test",
        target_under_test = "//dart/tests/modular_chain_fixture/chain_cycle_consumer:chain_cycle_consumer",
        want_packages = ["chain_cycle_consumer", "pkg_a", "pkg_b", "pkg_leaf"],
        size = "small",
    )
    _chain_no_config_action_test(
        name = name + "_external_repo_full_closure_test",
        target_under_test = "@ext_pub_deps//:dart_style",
        want_packages = ["dart_style", "analyzer", "meta", "crypto"],
        size = "small",
    )
    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_leaf_no_config_action_test",
            ":" + name + "_mid_no_config_action_test",
            ":" + name + "_top_no_config_action_test",
            ":" + name + "_top_no_layering_full_closure_test",
            ":" + name + "_facade_direct_records_test",
            ":" + name + "_cycle_dep_srcs_full_closure_test",
            ":" + name + "_external_repo_full_closure_test",
            ":" + name + "_leaf_test",
            ":" + name + "_mid_test",
            ":" + name + "_top_test",
            ":" + name + "_link_test",
        ],
    )
