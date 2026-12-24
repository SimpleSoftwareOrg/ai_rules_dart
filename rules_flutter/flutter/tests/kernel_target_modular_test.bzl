"""A debug `flutter_kernel_target` compiles modularly, with `flutter` compiled once carrying the registrant define.

The entry module carries the staged registrant, and the link uses the SDK `flutter` module directly.
A define stays modular: it is the configuration of the target's `deps`, so every dependency module compiles
with it, and so does the entry. A closure without `flutter` (so with no plugin) links its modules too,
and stages nothing at the constant layout. A `dart_library`'s own module and its Flutter module compile
with one `env`, so they share one `DartKernel` worker key.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:flutter_kernel_module.bzl", "flutter_kernel_module_aspect")
load("//flutter/private:flutter_kernel_target.bzl", "flutter_kernel_target")

visibility(["//flutter/tests/..."])

_DBG = {"//command_line_option:compilation_mode": "dbg", str(Label("//flutter:profile")): False}

# A Dart plugin is what makes a registrant.
_TWIN_DEPS = ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"]
_ENTRY_FILES = [
    "/_flutter_debug_agent/plugin_registrant.dart",
    "/_flutter_debug_agent/registrant_lookup.dart",
]

def _by_mnemonic(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _paths(action):
    return [f.path for f in action.inputs.to_list()]

def _has_output(action, suffix):
    return any([f.basename.endswith(suffix) for f in action.outputs.to_list()])

def assert_kernel_target_dbg_modular(env):
    """Asserts a debug non-AOT `flutter_kernel_target` with `flutter` registers modules and one link.

    Args:
        env: The analysis test environment.
    """
    asserts.true(env, len(_by_mnemonic(env, "DartKernel")) > 0, "registers DartKernel modules")
    links = _by_mnemonic(env, "DartKernelLink")
    asserts.equals(env, 1, len(links), "one DartKernelLink")
    entry = [a for a in _by_mnemonic(env, "DartKernel") if _has_output(a, ".flutter_entry.kmod")]
    asserts.equals(env, 1, len(entry), "one entry module")
    if entry:
        paths = _paths(entry[0])
        for suffix in _ENTRY_FILES:
            asserts.true(env, any([p.endswith(suffix) for p in paths]), "entry compiles %s: %s" % (suffix, paths))
    if links:
        paths = _paths(links[0])
        asserts.true(env, any(["/flutter.flutter.kmod" in p or "/flutter.app_debug" in p for p in paths]), "the link uses the SDK flutter module: %s" % paths)
        asserts.false(env, any([".flutter_registrant." in p for p in paths]), "no registrant twin is linked: %s" % paths)

def _no_flutter_impl(ctx):
    """A closure without `flutter` (so no twin, and no plugin) links its modules, with nothing at the constant layout."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _by_mnemonic(env, "FlutterKernelCompile"), "no whole-program compile")
    asserts.equals(env, 1, len(_by_mnemonic(env, "DartKernelLink")), "one DartKernelLink")
    for action in _by_mnemonic(env, "DartKernel"):
        for f in action.inputs.to_list():
            asserts.false(env, "_flutter_debug_agent" in f.path, "nothing is staged: %s" % f.path)
    return analysistest.end(env)

_ActionsInfo = provider(
    doc = "The actions registered for a target and its `deps` closure.",
    fields = ["actions"],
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

def _inspect_impl(target, ctx):
    """Exposes the target's actions and its deps' (the kernel module aspect's among them)."""
    actions = list(target.actions)
    for dep in getattr(ctx.rule.attr, "deps", []):
        if _ActionsInfo in dep:
            actions += dep[_ActionsInfo].actions
    return [_ActionsInfo(actions = actions)]

_inspect_aspect = aspect(
    implementation = _inspect_impl,
    attr_aspects = ["deps"],
    requires = [flutter_kernel_module_aspect],
    doc = "Collects the actions of the target and of its dependency closure.",
)

def _source_reach_impl(ctx):
    """A body edit in one package reaches only that package's module, the entry and the link."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    modules = [a for a in actions if a.mnemonic == "DartKernel" and not _has_output(a, "_product.kmod")]
    reading = [a for a in modules if any([p.endswith("registrant_twin_fixture/app/lib/app.dart") for p in _paths(a) if ".klib/" not in p])]
    names = sorted([[f.basename for f in a.outputs.to_list() if f.basename.endswith(".kmod")][0] for a in reading])
    asserts.equals(env, ["app.flutter.kmod"], names, "only the edited package's module reads its sources")
    reading_flutter = {
        f.path: f.basename
        for a in modules
        if any(["registrant_twin_fixture/flutter/lib/flutter.dart" in arg for arg in a.argv])
        for f in a.outputs.to_list()
        if f.basename.endswith(".kmod")
    }
    asserts.equals(env, ["flutter.flutter.kmod"], sorted(reading_flutter.values()), "the SDK flutter package compiles once, with no twin")
    link = _by_mnemonic(env, "DartKernelLink")[0]
    asserts.false(env, any(["app.dart" in p for p in _paths(link)]), "the link reads modules, not sources")
    linked_flutter = [p for p in _paths(link) if p.endswith("/flutter.flutter.kmod")]
    asserts.equals(env, 1, len(linked_flutter), "the single SDK flutter module is linked: %s" % linked_flutter)
    asserts.false(env, any([".flutter_registrant." in p for p in _paths(link)]), "no registrant twin is linked")
    return analysistest.end(env)

def _define_modular_impl(ctx):
    """A define stays modular, and every module of the closure and the entry compile with it."""
    env = analysistest.begin(ctx)
    asserts.equals(env, [], _by_mnemonic(env, "FlutterKernelCompile"), "no whole-program compile")
    asserts.equals(env, 1, len(_by_mnemonic(env, "DartKernelLink")), "one DartKernelLink")
    actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    modules = [a for a in actions if a.mnemonic == "DartKernel"]
    asserts.true(env, len(modules) > 2, "dependency modules and the entry: %s" % len(modules))
    for action in modules:
        name = [f.basename for f in action.outputs.to_list() if f.basename.endswith(".kmod")]
        asserts.true(env, "-DA=1" in _request_argv(actions, action), "%s compiles with the define: %s" % (name, action.argv))
    return analysistest.end(env)

def _one_worker_key_impl(ctx):
    """A Dart dependency's own module and its Flutter module compile with one `env`, so one worker key."""
    env = analysistest.begin(ctx)
    actions = analysistest.target_under_test(env)[_ActionsInfo].actions
    modules = [a for a in actions if a.mnemonic == "DartKernel"]
    flutter = [a for a in modules if _has_output(a, ".flutter.kmod") or _has_output(a, ".flutter_entry.kmod")]
    dart = [a for a in modules if a not in flutter]
    asserts.true(env, len(flutter) > 0, "registers Flutter modules")
    asserts.true(env, len(dart) > 0, "registers the dart_library's own module")
    envs = {str(sorted(a.env.items())): True for a in modules}
    asserts.equals(env, 1, len(envs), "Dart and Flutter modules share one env: %s" % envs.keys())
    return analysistest.end(env)

_no_flutter_test = analysistest.make(_no_flutter_impl, config_settings = _DBG)
_one_worker_key_test = analysistest.make(
    _one_worker_key_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_define_modular_test = analysistest.make(
    _define_modular_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)
_source_reach_test = analysistest.make(
    _source_reach_impl,
    config_settings = _DBG,
    extra_target_under_test_aspects = [_inspect_aspect],
)

def kernel_target_modular_test_suite(name):
    """Declares the fixtures, the analysis tests and the dill test.

    Args:
        name: The test_suite name.
    """
    flutter_kernel_target(
        name = "kernel_target_modular_twin",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        tags = ["manual"],
        deps = _TWIN_DEPS,
    )
    flutter_kernel_target(
        name = "_kernel_target_twin_define",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        defines = ["A=1"],
        tags = ["manual"],
        deps = _TWIN_DEPS,
    )
    flutter_kernel_target(
        name = "_kernel_target_no_twin",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        tags = ["manual"],
        deps = ["//flutter/tests/registrant_twin_fixture/other"],
    )
    flutter_kernel_target(
        name = "_kernel_target_dart_dep",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        tags = ["manual"],
        deps = ["//flutter/tests/layering_fixture/leaf"],
    )
    _define_modular_test(name = name + "_define", target_under_test = ":_kernel_target_twin_define")
    _one_worker_key_test(name = name + "_one_worker_key", target_under_test = ":_kernel_target_dart_dep")
    _no_flutter_test(name = name + "_no_twin", target_under_test = ":_kernel_target_no_twin")
    _source_reach_test(name = name + "_source_reach", target_under_test = ":kernel_target_modular_twin")
    native.test_suite(
        name = name,
        tests = [name + "_define", name + "_no_twin", name + "_one_worker_key", name + "_source_reach"],
    )
