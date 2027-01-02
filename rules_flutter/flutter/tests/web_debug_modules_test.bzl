"""Analysis tests: a debug web application compiled as modules (`debug_compiler`, `//flutter:web_debug_compiler`).

- `debug_compiler = "dartdevc"`, or the build setting for a target that says nothing, compiles the entry and the
  closure for the front end's target `dartdevc`, writes a script that loads them, and runs no whole-program compile;
- in one build and one configuration, a target that says so, one that follows the setting and one that tracks no
  widget creation compile the closure they share: no two actions write one file (Bazel refuses the build otherwise);
- `debug_compiler = "same"` and the default run the whole-program compile and no module compile;
- a release and a profile build never compile modules;
- a target that asks for a setting of the whole-program compilers keeps them under the build setting, and fails
  when it asks for modules itself;
- a closure that compiles to no module fails, and the message names the setting that builds the target.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")

visibility(["//flutter/tests/..."])

_PROFILE = str(Label("//flutter:profile"))
_DBG = {"//command_line_option:compilation_mode": "dbg", _PROFILE: False}
_OPT = {"//command_line_option:compilation_mode": "opt", _PROFILE: False}
_MODULES = {str(Label("//flutter:web_debug_compiler")): "dartdevc"}

_WHOLE_PROGRAM = ["FlutterDart2Wasm", "FlutterDart2JS", "FlutterDart2JSCFE"]

def _mnemonics(env, mnemonics):
    return [a for a in analysistest.target_actions(env) if a.mnemonic in mnemonics]

def _after(argv, option):
    return [argv[i + 1] for i, a in enumerate(argv) if a == option and i + 1 < len(argv)]

def _modules_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = _mnemonics(env, ["DartKernel", "DartKernelBig"])
    entries = [a for a in compiles if any([f.basename.endswith(".flutter_entry.web.jsmod") for f in a.outputs.to_list()])]
    fixups = [a for a in compiles if "--fixup-of" in a.argv]
    asserts.equals(env, 1, len(entries), "one entry module")
    asserts.true(env, len(fixups) > 1, "the modules of the closure are fixed up for the app's version")
    asserts.equals(env, len(compiles), len(entries) + len(fixups), "the app compiles nothing else")
    for action in compiles:
        asserts.equals(env, ["dartdevc"], _after(action.argv, "--target"), "the front end's target in %s" % action.argv)
        asserts.true(
            env,
            any([f.path.endswith("/web-sdk/kernel/ddc_outline.dill") for f in action.inputs.to_list()]),
            "%s compiles against the web's outline" % action.outputs.to_list()[0].short_path,
        )
    for action in fixups:
        asserts.true(env, _after(action.argv, "--fixup-of")[0].endswith(".flutter.web.jsmod"), "a web module is fixed up: %s" % action.argv)

    pages = _mnemonics(env, ["FlutterWebModulePage"])
    asserts.equals(env, 1, len(pages), "one script that loads the modules")
    bundles = _mnemonics(env, ["FlutterWebModules"])
    asserts.equals(env, 1, len(bundles), "one action adds the modules to the bundle")
    if entries and bundles:
        inputs = bundles[0].inputs.to_list()
        entry = [f for f in entries[0].outputs.to_list() if f.basename.endswith(".jsmod")][0]
        asserts.true(env, entry in inputs, "the entry's module is in the bundle")
        asserts.equals(
            env,
            ["dart_sdk.js", "dart_stack_trace_mapper.js", "ddc_module_loader.js"],
            sorted([f.basename for f in inputs if f.basename.endswith(".js") and not f.is_directory]),
            "the SDK's files of the page",
        )
    asserts.equals(env, [], [a.mnemonic for a in _mnemonics(env, _WHOLE_PROGRAM)], "no whole-program compile")
    return analysistest.end(env)

_modules_test = analysistest.make(_modules_impl, config_settings = _DBG)
_modules_by_setting_test = analysistest.make(_modules_impl, config_settings = _DBG | _MODULES)

def _whole_program_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, len(_mnemonics(env, _WHOLE_PROGRAM)) > 0, "a whole-program compile")
    asserts.equals(
        env,
        [],
        [a.mnemonic for a in _mnemonics(env, ["DartKernel", "DartKernelBig", "FlutterWebModulePage", "FlutterWebModules"])],
        "no module",
    )
    return analysistest.end(env)

_debug_test = analysistest.make(_whole_program_impl, config_settings = _DBG)
_debug_by_setting_test = analysistest.make(_whole_program_impl, config_settings = _DBG | _MODULES)
_release_by_setting_test = analysistest.make(_whole_program_impl, config_settings = _OPT | _MODULES)
_profile_by_setting_test = analysistest.make(_whole_program_impl, config_settings = _OPT | _MODULES | {_PROFILE: True})

def _refused_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "has no whole-program compile, which `minify_js`, `renderer` set up")
    return analysistest.end(env)

_refused_test = analysistest.make(_refused_impl, expect_failure = True, config_settings = _DBG)

def _no_module_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "_wdm_two_roots compiles Flutter kernel modules, and cannot")
    asserts.expect_failure(env, "`debug_compiler = \"same\"` on this target compiles the whole program with dart2wasm instead.")
    return analysistest.end(env)

_no_module_test = analysistest.make(_no_module_impl, expect_failure = True, config_settings = _DBG | _MODULES)

def web_debug_modules_test_suite(name):
    """Registers the applications and the tests.

    Args:
        name: The test suite's name.
    """
    app = {
        "package_name": "web_fixture",
        "main": "lib/web_fixture_main.dart",
        "build_name": "1.2.3",
        "build_number": "45",
        "deps": ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"],
        "tags": ["manual"],
        "target_compatible_with": HOST_COMPATIBLE,
    }
    flutter_web_bundle(name = "_wdm_modules", debug_compiler = "dartdevc", **app)
    flutter_web_bundle(name = "_wdm_untracked", debug_compiler = "dartdevc", track_widget_creation = False, **app)
    flutter_web_bundle(name = "_wdm_same", debug_compiler = "same", **app)
    flutter_web_bundle(name = "_wdm_auto", **app)
    flutter_web_bundle(name = "_wdm_auto_minified", minify_js = "true", **app)
    flutter_web_bundle(name = "_wdm_refused", debug_compiler = "dartdevc", minify_js = "true", renderer = "skwasm", **app)
    flutter_web_bundle(name = "_wdm_two_roots", **(app | {"deps": ["//flutter/tests/two_roots_fixture:join"]}))

    tests = []
    for suffix, rule, target in [
        ("modules", _modules_test, "_wdm_modules"),
        ("modules_by_setting", _modules_by_setting_test, "_wdm_auto"),
        ("modules_beside_setting", _modules_by_setting_test, "_wdm_modules"),
        ("untracked_beside_setting", _modules_by_setting_test, "_wdm_untracked"),
        ("default", _debug_test, "_wdm_auto"),
        ("same_by_setting", _debug_by_setting_test, "_wdm_same"),
        ("minified_by_setting", _debug_by_setting_test, "_wdm_auto_minified"),
        ("release", _release_by_setting_test, "_wdm_modules"),
        ("profile", _profile_by_setting_test, "_wdm_modules"),
        ("refused", _refused_test, "_wdm_refused"),
        ("no_module", _no_module_test, "_wdm_two_roots"),
    ]:
        rule(name = "%s_%s" % (name, suffix), target_under_test = target)
        tests.append("%s_%s" % (name, suffix))
    native.test_suite(name = name, tests = tests)
