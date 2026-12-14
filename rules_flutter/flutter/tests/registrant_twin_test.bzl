"""The SDK `flutter` module compiles with the constant registrant URI, no other module does, and the link holds it."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@rules_dart//dart:utils.bzl", "kernel_link_action")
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

def _compiles(env):
    """The module compiles registered for the target under test."""
    actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    return [a for a in actions if a.mnemonic == "DartKernel"]

def _out(action):
    """The `.kmod` directory an action writes."""
    return [f.basename for f in action.outputs.to_list() if f.basename.endswith(".kmod")][0]

def _define_impl(ctx):
    """The SDK flutter package compiles once, with the define."""
    env = analysistest.begin(ctx)
    by_out = {_out(a): a for a in _compiles(env)}
    asserts.equals(env, ["flutter.flutter.kmod"], by_out.keys(), "one module")
    for action in by_out.values():
        asserts.equals(env, 1, len([a for a in action.argv if a.endswith(_DEFINE + _URI)]), "the module carries the define once")
    return analysistest.end(env)

def _no_define_impl(ctx):
    """A package other than the SDK flutter does not carry it."""
    env = analysistest.begin(ctx)
    by_out = {_out(a): a for a in _compiles(env)}
    asserts.equals(env, ["other.flutter.kmod"], by_out.keys(), "one module")
    for action in by_out.values():
        asserts.equals(env, [], [a for a in action.argv if _DEFINE in a], "no registrant define")
    return analysistest.end(env)

_define_test = analysistest.make(
    _define_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_no_define_test = analysistest.make(
    _no_define_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def _link_impl(ctx):
    """Links the dependant over its closure."""
    kernel = ctx.attr.deps[0][FlutterKernelModuleInfo].kernel_info
    out = ctx.actions.declare_file(ctx.label.name + ".dill")
    kernel_link_action(ctx, kernel.transitive_kmods, None, out, seed_modules = [kernel.kmod])
    return [DefaultInfo(files = depset([out]))]

_link = rule(
    implementation = _link_impl,
    attrs = FLUTTER_MODULAR_KERNEL_ATTRS,
    toolchains = FLUTTER_MODULAR_KERNEL_TOOLCHAINS,
    doc = "Links the first dep over its closure.",
)

def registrant_twin_test_suite(name):
    """Declares the registrant define tests and the link fixture; the link check is `registrant_twin_link_test`.

    Args:
        name: The test_suite name.
    """
    _define_test(name = name + "_define", target_under_test = _FIXTURE + "/flutter")
    _no_define_test(name = name + "_no_define", target_under_test = _FIXTURE + "/other")
    _link(name = "registrant_twin_links", deps = [_FIXTURE + "/app"], tags = ["manual"])
    native.test_suite(name = name, tests = [name + "_define", name + "_no_define"])
