"""Analysis tests: every compile of an app reads `FLUTTER_BUILD_NAME` and `FLUTTER_BUILD_NUMBER`.

`flutter build`, `run` and `test` add the app's version to the Dart defines on Flutter 3.47 and later
(`FlutterCommand.getBuildInfo`), and `package:flutter`'s `appBuildName` and `appBuildNumber` read them. The
rules write them to a defines file (`app_version_outputs`): at analysis when the flags or attributes give
both values, else from the pubspec in the asset tool's `version` action. Then:

- a release app's whole-program compile reads the file (`@<file>`, after the app's own defines file);
- a debug app's entry and the fix-ups of its modules read it (`--define-file`), shared across flavours or
  not: the modules compile without it, and the fix-ups compile again what reads it (`package:flutter`);
- an app with no version anywhere has no file, and a debug build fixes nothing up for it;
- a web app's dart2js and dart2wasm compiles read it (`--define-file=`, which `web_template` expands);
- a value no source sets is left out: one attribute alone gives a one-line file;
- a `flutter_test` passes its own version, as `flutter test` does: its `build_name` and `build_number`,
  else its pubspec, not the flags; only its entry module reads the file, and its closure's modules,
  shared with every other test and app, compile without it (so `package:flutter`'s `appBuildName`,
  a constant of that shared module, does not see it; the test's own `String.fromEnvironment` does).
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("//flutter:defs.bzl", "flutter_application", "flutter_test")
load("//flutter/private:common.bzl", "HOST_COMPATIBLE")
load("//flutter/private:flutter_web_application.bzl", "flutter_web_bundle")

visibility(["//flutter/tests/..."])

_PROFILE = str(Label("//flutter:profile"))
_DBG = {"//command_line_option:compilation_mode": "dbg", _PROFILE: False}
_DBG_UNSHARED = _DBG | {str(Label("//flutter:share_flavour_modules")): False}
_OPT = {"//command_line_option:compilation_mode": "opt", _PROFILE: False}
_FLAGS = {str(Label("//flutter:build_name")): "9.9.9", str(Label("//flutter:build_number")): "128"}

_DEPS = ["//flutter/tests/registrant_twin_fixture/app", "//flutter/tests/registrant_twin_fixture/plugin"]
_APP = {
    "track_widget_creation": False,
    "package_name": "inputs_fixture",
    "main": "lib/language_version_main.dart",
    "deps": _DEPS,
    "tags": ["manual"],
    "target_compatible_with": HOST_COMPATIBLE,
}

_ATTRS_LINES = "-DFLUTTER_BUILD_NAME=1.2.3\n-DFLUTTER_BUILD_NUMBER=45\n"
_NAME_ONLY_LINES = "-DFLUTTER_BUILD_NAME=1.2.3\n"
_TEST_LINES = "-DFLUTTER_BUILD_NAME=2.0.0\n-DFLUTTER_BUILD_NUMBER=5\n"
_FLAG_LINES = "-DFLUTTER_BUILD_NAME=9.9.9\n-DFLUTTER_BUILD_NUMBER=128\n"

def _mnemonics(env, mnemonic):
    return [a for a in analysistest.target_actions(env) if a.mnemonic == mnemonic]

def _defines_file(env):
    """The target's one `.version.defines` output, or None (asserted)."""
    found = [
        f
        for a in analysistest.target_actions(env)
        for f in a.outputs.to_list()
        if f.basename.endswith(".version.defines")
    ]
    asserts.equals(env, 1, len(found), "one version defines file: %s" % found)
    return found[0] if found else None

def _assert_written(env, defines, lines):
    """`defines` is written at analysis with `lines`."""
    writes = [a for a in _mnemonics(env, "FileWrite") if a.outputs.to_list() == [defines]]
    asserts.equals(env, 1, len(writes), "the defines file is written at analysis")
    if writes:
        asserts.equals(env, lines, writes[0].content)

def _define_file_args(argv):
    """The values of `--define-file` in a module compile's argv."""
    return [argv[i + 1] for i, a in enumerate(argv) if a == "--define-file" and i + 1 < len(argv)]

def _debug_impl(ctx):
    env = analysistest.begin(ctx)
    defines = _defines_file(env)
    if defines:
        _assert_written(env, defines, ctx.attr.lines)
        modules = _mnemonics(env, "DartKernel")
        entry = [a for a in modules if any([f.basename.endswith(".flutter_entry.kmod") for f in a.outputs.to_list()])]
        fixups = [a for a in modules if "--fixup-of" in a.argv]
        asserts.equals(env, 1, len(entry), "one entry module")
        asserts.true(env, len(fixups) > 1, "the app fixes its modules up for its version")
        for action in entry + fixups:
            asserts.true(env, defines.path in _define_file_args(action.argv), "%s reads the version: %s" % (action.outputs.to_list()[0].short_path, action.argv))
            asserts.true(env, defines in action.inputs.to_list(), "the defines file is an input")
    return analysistest.end(env)

_debug_test = analysistest.make(_debug_impl, attrs = {"lines": attr.string()}, config_settings = _DBG)
_debug_unshared_test = analysistest.make(_debug_impl, attrs = {"lines": attr.string()}, config_settings = _DBG_UNSHARED)
_debug_flags_test = analysistest.make(_debug_impl, attrs = {"lines": attr.string()}, config_settings = _DBG | _FLAGS)

def _release_impl(ctx):
    env = analysistest.begin(ctx)
    defines = _defines_file(env)
    compiles = _mnemonics(env, "FlutterKernelCompile")
    asserts.equals(env, 1, len(compiles), "one whole-program compile")
    if defines and compiles:
        asserts.true(env, "@" + defines.path in compiles[0].argv, "the compile reads the version: %s" % compiles[0].argv)
        asserts.true(env, defines in compiles[0].inputs.to_list(), "the defines file is an input")
        if ctx.attr.lines:
            _assert_written(env, defines, ctx.attr.lines)
        else:
            # From the pubspec: the asset tool's version action writes it beside the JSON.
            versions = _mnemonics(env, "FlutterAppVersion")
            asserts.equals(env, 1, len(versions), "one version action")
            if versions:
                argv = versions[0].argv
                asserts.true(env, defines in versions[0].outputs.to_list(), "the version action writes the defines")
                asserts.true(env, "--defines-out" in argv and argv[argv.index("--defines-out") + 1] == defines.path, "--defines-out in %s" % argv)
    return analysistest.end(env)

_release_test = analysistest.make(_release_impl, attrs = {"lines": attr.string()}, config_settings = _OPT)

def _none_impl(ctx):
    """No version anywhere: no defines file, and a debug build fixes nothing up."""
    env = analysistest.begin(ctx)
    outputs = [f.basename for a in analysistest.target_actions(env) for f in a.outputs.to_list()]
    asserts.equals(env, [], [o for o in outputs if o.endswith(".version.defines")], "no version defines file")
    asserts.equals(env, [], [a for a in _mnemonics(env, "DartKernel") if "--fixup-of" in a.argv], "no fix-up")
    for action in _mnemonics(env, "DartKernel"):
        asserts.equals(env, [], _define_file_args(action.argv), "no defines file read")
    return analysistest.end(env)

_none_test = analysistest.make(_none_impl, config_settings = _DBG)

def _web_impl(ctx):
    env = analysistest.begin(ctx)
    defines = _defines_file(env)
    compiles = _mnemonics(env, "FlutterDart2Wasm") + _mnemonics(env, "FlutterDart2JS") + _mnemonics(env, "FlutterDart2JSCFE")
    asserts.true(env, len(compiles) > 0, "web compiles")
    if defines:
        _assert_written(env, defines, ctx.attr.lines)
        for action in compiles:
            asserts.true(env, "--define-file=" + defines.path in action.argv, "%s reads the version: %s" % (action.mnemonic, action.argv))
            asserts.true(env, defines in action.inputs.to_list(), "the defines file is an input of %s" % action.mnemonic)
    return analysistest.end(env)

_web_release_test = analysistest.make(_web_impl, attrs = {"lines": attr.string()}, config_settings = _OPT)
_web_debug_test = analysistest.make(_web_impl, attrs = {"lines": attr.string()}, config_settings = _DBG)

def _test_impl(ctx):
    """A flutter_test: the entry module reads the file; no other module does, and nothing is fixed up."""
    env = analysistest.begin(ctx)
    defines = _defines_file(env)
    if defines:
        _assert_written(env, defines, ctx.attr.lines)
        modules = _mnemonics(env, "DartKernel")
        entry = [a for a in modules if any([f.basename.endswith(".flutter_entry.kmod") for f in a.outputs.to_list()])]
        asserts.equals(env, 1, len(entry), "one entry module")
        for action in entry:
            asserts.equals(env, [defines.path], _define_file_args(action.argv), "the entry reads the version")
            asserts.true(env, defines in action.inputs.to_list(), "the defines file is an input of the entry")
        asserts.equals(env, [], [a for a in modules if "--fixup-of" in a.argv], "no fix-up")
        for action in modules:
            if action not in entry:
                asserts.equals(env, [], _define_file_args(action.argv), "a closure module reads no version")
    return analysistest.end(env)

_test_test = analysistest.make(_test_impl, attrs = {"lines": attr.string()}, config_settings = _DBG)
_test_flags_test = analysistest.make(_test_impl, attrs = {"lines": attr.string()}, config_settings = _DBG | _FLAGS)

def build_version_defines_test_suite(name):
    """Declares the fixture applications and the analysis tests.

    Args:
        name: The test_suite name.
    """
    flutter_application(name = "_bv_attrs_app", **(_APP | {"build_name": "1.2.3", "build_number": "45"}))
    flutter_application(name = "_bv_pubspec_app", **(_APP | {"pubspec": "app_version_fixture/pubspec.yaml"}))
    flutter_application(name = "_bv_none_app", **_APP)
    flutter_application(name = "_bv_name_only_app", **(_APP | {"build_name": "1.2.3"}))
    flutter_test(
        name = "_bv_test",
        package_name = "inputs_fixture",
        main = "lib/language_version_main.dart",
        build_name = "2.0.0",
        build_number = "5",
        tags = ["manual"],
        target_compatible_with = HOST_COMPATIBLE,
        deps = ["//flutter/tests/flutter_test_analyze_fixture/fake_test_api"],
    )
    flutter_web_bundle(
        name = "_bv_web_app",
        package_name = "web_fixture",
        main = "lib/web_fixture_main.dart",
        build_name = "1.2.3",
        build_number = "45",
        tags = ["manual"],
    )
    cases = [
        ("debug", _debug_test, "_bv_attrs_app", _ATTRS_LINES),
        ("debug_unshared", _debug_unshared_test, "_bv_attrs_app", _ATTRS_LINES),
        ("debug_flags", _debug_flags_test, "_bv_attrs_app", _FLAG_LINES),
        ("release", _release_test, "_bv_attrs_app", _ATTRS_LINES),
        ("release_pubspec", _release_test, "_bv_pubspec_app", ""),
        # One value set, none for the other (no pubspec): only its line, written at analysis.
        ("one_value", _release_test, "_bv_name_only_app", _NAME_ONLY_LINES),
        ("one_value_debug", _debug_test, "_bv_name_only_app", _NAME_ONLY_LINES),
        ("test", _test_test, "_bv_test", _TEST_LINES),
        # `flutter test` takes no --build-name: the flags do not reach a test.
        ("test_flags", _test_flags_test, "_bv_test", _TEST_LINES),
        ("web_release", _web_release_test, "_bv_web_app", _ATTRS_LINES),
        ("web_debug", _web_debug_test, "_bv_web_app", _ATTRS_LINES),
    ]
    tests = []
    for suffix, rule, target, lines in cases:
        rule(name = "%s_%s" % (name, suffix), target_under_test = ":" + target, lines = lines, target_compatible_with = HOST_COMPATIBLE)
        tests.append(":%s_%s" % (name, suffix))
    _none_test(name = name + "_none", target_under_test = ":_bv_none_app", target_compatible_with = HOST_COMPATIBLE)
    tests.append(":%s_none" % name)
    native.test_suite(name = name, tests = tests)
