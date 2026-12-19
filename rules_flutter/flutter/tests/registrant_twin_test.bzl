"""The SDK `flutter` module compiles once with the registrant define, propagates `flutter_tracked`, and links."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "kernel_link_action")
load("//flutter:utils.bzl", "FLUTTER_MODULAR_KERNEL_ATTRS", "FLUTTER_MODULAR_KERNEL_TOOLCHAINS")
load(
    "//flutter/private:flutter_kernel_module.bzl",
    "FlutterKernelModuleInfo",
    "flutter_kernel_module_aspect",
)

visibility(["//flutter/tests/..."])

_DEFINE = "flutter.dart_plugin_registrant="
_URI = "org-dartlang-app:///_flutter_debug_agent/plugin_registrant.dart"
_DBG = {
    "//command_line_option:compilation_mode": "dbg",
    str(Label("//flutter:profile")): False,
}
_FIXTURE = "//flutter/tests/registrant_twin_fixture"

_ActionsInfo = provider(
    doc = "The actions registered for the target by the kernel module aspect.",
    fields = ["actions"],
)

def _inspect_impl(target, _ctx):
    """Exposes the target's actions."""
    return [_ActionsInfo(actions = target.actions)]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    requires = [flutter_kernel_module_aspect],
    doc = "Exposes the actions of the target, the kernel module aspect's among them.",
)

def _request_argv(actions, action):
    """A module compile's request: its `argv`, then the lines of its `--closure-file`, which the worker reads in place."""
    argv = action.argv
    if "--closure-file" not in argv:
        return argv
    path = argv[argv.index("--closure-file") + 1]
    for a in actions:
        if a.content != None and [f for f in a.outputs.to_list() if f.path == path]:
            return argv + a.content.split("\n")
    fail("no action writes %s" % path)

def _compiles(env):
    """The module compiles registered for the target under test."""
    actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    return [a for a in actions if a.mnemonic == "DartKernel"]

def _out(action):
    """The `.kmod` directory an action writes."""
    return [f.basename for f in action.outputs.to_list() if f.basename.endswith(".kmod")][0]

def _single_flutter_impl(ctx):
    """The SDK flutter package compiles once, carrying the registrant define and `flutter_tracked`."""
    env = analysistest.begin(ctx)
    by_out = {_out(a): a for a in _compiles(env)}
    asserts.equals(env, ["flutter.flutter.kmod"], sorted(by_out.keys()))
    mod = by_out.get("flutter.flutter.kmod")
    if mod:
        actions = analysistest.target_under_test(env)[_ActionsInfo].actions
        defines = [a for a in _request_argv(actions, mod) if a.endswith(_DEFINE + _URI)]
        asserts.equals(env, 1, len(defines), "the flutter module carries the registrant define once")
        asserts.true(env, "--output-library-digests" in mod.argv, "the flutter module writes its library digests")
    target = analysistest.target_under_test(env)
    asserts.false(env, hasattr(target[OutputGroupInfo], "flutter_registrant_twin"))
    asserts.equals(env, False, getattr(target[FlutterKernelModuleInfo], "flutter_tracked", "missing"))
    return analysistest.end(env)

def _other_impl(ctx):
    """A package other than the SDK flutter carries no registrant define and `flutter_tracked == None`."""
    env = analysistest.begin(ctx)
    by_out = {_out(a): a for a in _compiles(env)}
    asserts.equals(env, ["other.flutter.kmod"], sorted(by_out.keys()))
    mod = by_out.get("other.flutter.kmod")
    if mod:
        actions = analysistest.target_under_test(env)[_ActionsInfo].actions
        asserts.equals(env, [], [a for a in _request_argv(actions, mod) if _DEFINE in a], "non-flutter modules take no registrant define")
    target = analysistest.target_under_test(env)
    asserts.false(env, hasattr(target[OutputGroupInfo], "flutter_registrant_twin"))
    asserts.equals(env, None, getattr(target[FlutterKernelModuleInfo], "flutter_tracked", "missing"))
    return analysistest.end(env)

def _app_tracked_impl(ctx):
    """A library depending on `flutter` propagates `flutter_tracked`."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, False, getattr(target[FlutterKernelModuleInfo], "flutter_tracked", "missing"))
    return analysistest.end(env)

_single_flutter_test = analysistest.make(
    _single_flutter_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_other_test = analysistest.make(
    _other_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_app_tracked_test = analysistest.make(
    _app_tracked_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [flutter_kernel_module_aspect],
)

def _link_impl(ctx):
    """Links the dependency closure directly."""
    info = ctx.attr.deps[0][FlutterKernelModuleInfo]
    kernel = info.kernel_info
    out = ctx.actions.declare_file(ctx.label.name + ".dill")
    kernel_link_action(ctx, kernel.transitive_kmods, None, out, seed_modules = [kernel.kmod])
    return [DefaultInfo(files = depset([out]))]

_link = rule(
    implementation = _link_impl,
    attrs = FLUTTER_MODULAR_KERNEL_ATTRS,
    toolchains = FLUTTER_MODULAR_KERNEL_TOOLCHAINS,
    doc = "Links the first dep's transitive closure directly.",
)

def registrant_twin_test_suite(name):
    """Declares the single-compile SDK flutter tests and link fixtures; the link check is `registrant_twin_link_test`.

    Args:
        name: The test_suite name.
    """
    _single_flutter_test(name = name + "_single_flutter", target_under_test = _FIXTURE + "/flutter")
    _other_test(name = name + "_other", target_under_test = _FIXTURE + "/other")
    _app_tracked_test(name = name + "_app_tracked", target_under_test = _FIXTURE + "/app")
    _link(name = "registrant_twin_plain", deps = [_FIXTURE + "/app"], tags = ["manual"])
    _link(
        name = "registrant_twin_flavor",
        deps = [_FIXTURE + "/app"],
        defines = ["FLUTTER_APP_FLAVOR=prod"],
        tags = ["manual"],
    )
    _link(name = "registrant_twin_no_flutter", deps = [_FIXTURE + "/other"], tags = ["manual"])
    native.test_suite(
        name = name,
        tests = [name + "_single_flutter", name + "_other", name + "_app_tracked"],
    )
