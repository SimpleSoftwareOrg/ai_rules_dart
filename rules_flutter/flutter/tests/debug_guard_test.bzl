"""`debug_guard.bzl`: a debug app nobody asked for is announced, and no command ships it.

The four shipping rules are analysed here with a debug app in every configuration and never fail: they refuse when they
are run (the tools' own tests), so `bazel test //...` stays green.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_desktop_export", "flutter_dist")
load("//flutter:ios.bzl", "flutter_symbols_upload")
load("//flutter:macos.bzl", "flutter_macos_notarize")
load("//flutter:providers.bzl", "FlutterBundleInfo", "FlutterWebInfo")
load("//flutter/private:build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load("//flutter/private:debug_guard.bzl", "debug_notice", "plain_iphone_error", "ship_refusal", "shown_app", "unoptimized_wasm_refusal")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_framework")
load(":apple_bundling.bzl", "fake_application")

visibility(["//flutter/tests/..."])

_COMPILATION_MODE = "//command_line_option:compilation_mode"
_FASTBUILD_MODE = str(Label("//flutter:fastbuild_mode"))
_PLATFORMS = "//command_line_option:platforms"

_DEFAULT = struct(debug_by_default = True, plain_debug = True)
_PLAIN = struct(debug_by_default = False, plain_debug = True)
_ASKED = struct(debug_by_default = False, plain_debug = False)

def _notice_test_impl(ctx):
    env = unittest.begin(ctx)
    text = debug_notice("//:app", _DEFAULT)
    asserts.true(env, text.startswith("//:app is a debug build, because no -c was given (since rules_flutter 1."), text)
    asserts.true(env, "add `-c opt`" in text, text)
    asserts.true(env, text.endswith("--@rules_flutter//flutter:fastbuild_mode=debug"), text)
    asserts.false(env, "\n" in text, "one line: " + text)
    asserts.equals(env, "", debug_notice("//:app", _PLAIN), "somebody named fastbuild_mode")
    asserts.equals(env, "", debug_notice("//:app", _ASKED), "-c dbg")
    asserts.equals(env, "//a:app", shown_app(Label("@@//a:__app_app_framework"), "_app_framework"))
    asserts.equals(env, "//a:framework", shown_app(Label("@@//a:framework"), "_app_framework"))
    slices = ("_device_app_framework", "_sim_x64_app_framework")
    asserts.equals(env, "//a:sdk", shown_app(Label("@@//a:__sdk_sim_x64_app_framework"), *slices))
    return unittest.end(env)

_notice_test = unittest.make(_notice_test_impl)

def _refusal_test_impl(ctx):
    env = unittest.begin(ctx)
    label = Label("@@//:dist")
    app = Label("@@//:app")
    plain = "//:app is a debug build, because no -c was given. Run this with `-c opt`: bazel run -c opt //:dist"
    asserts.equals(env, plain, ship_refusal(label, app, "debug", _PLAIN))
    asserts.equals(env, plain, ship_refusal(label, app, "debug", _PLAIN, only_unasked = True))
    asserts.equals(
        env,
        "//:app is a debug build. Run this with `-c opt`: bazel run -c opt //:dist",
        ship_refusal(label, app, "debug", _ASKED),
    )
    asserts.equals(env, "", ship_refusal(label, app, "debug", _ASKED, only_unasked = True))
    for mode in ("profile", "release", None):
        asserts.equals(env, "", ship_refusal(label, app, mode, _PLAIN), "%s" % mode)

    asserts.true(env, "add `-c opt`" in plain_iphone_error("//:app", "debug", True, _PLAIN))
    asserts.equals(env, None, plain_iphone_error("//:app", "debug", False, _PLAIN), "the simulator")
    asserts.equals(env, None, plain_iphone_error("//:app", "debug", True, _ASKED), "-c dbg")
    asserts.equals(env, None, plain_iphone_error("//:app", "release", True, _PLAIN), "a release")
    return unittest.end(env)

_refusal_test = unittest.make(_refusal_test_impl)

def _app_impl(ctx):
    bundle = ctx.actions.declare_file(ctx.label.name + ".zip")
    ctx.actions.write(bundle, "")
    web_info = []
    if ctx.attr.platform == "web":
        web_info = [FlutterWebInfo(
            is_debug = ctx.attr._build_mode[BuildModeInfo].mode == "debug",
            package_config = None,
            version_file = None,
            # Left out, not False: the provider is public, and a rule of a user may not know the field.
            **({"unoptimized_wasm": True} if ctx.attr.unoptimized_wasm else {})
        )]
    return web_info + [
        DefaultInfo(files = depset([bundle])),
        FlutterBundleInfo(
            platform = ctx.attr.platform,
            # A variant of an Android app names its mode, whatever `-c` says.
            mode = "debug" if ctx.attr.platform == "android" else ctx.attr._build_mode[BuildModeInfo].mode,
            bundle = bundle,
            executable_path = None,
            app_name = "app",
            application_id = None,
            build_name = "1.0.0",
            build_number = "1",
            symbols = depset(),
            application = None,
        ),
    ]

_app = rule(
    implementation = _app_impl,
    attrs = {"platform": attr.string(), "unoptimized_wasm": attr.bool()} | BUILD_MODE_ATTR,
)

def _command_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    refusals = [target[RunEnvironmentInfo].environment.get("MACOS_NOTARIZE_REFUSAL", "")]
    for action in analysistest.target_actions(env):
        if action.mnemonic == "FileWrite" and action.content and action.content.startswith("{"):
            config = json.decode(action.content)
            refusals.append(config.get("refusal", ""))
            refusals.extend([a["refusal"] for a in config.get("artifacts", [])])
    refusals = [r for r in refusals if r]
    asserts.equals(env, 1 if ctx.attr.refused else 0, len(refusals), "refusals: %s" % refusals)
    for refusal in refusals:
        asserts.true(env, "is a debug build" in refusal, refusal)
        asserts.true(env, refusal.endswith("bazel run -c opt //flutter/tests:" + target.label.name), refusal)
    return analysistest.end(env)

def _unoptimized_dist_test_impl(ctx):
    """A web app without `wasm-opt` says release, and `flutter_dist` refuses it all the same."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    written = [
        json.decode(a.content)
        for a in analysistest.target_actions(env)
        if a.mnemonic == "FileWrite" and a.content and a.content.startswith("{")
    ]
    artifacts = [artifact for config in written for artifact in config.get("artifacts", [])]
    asserts.equals(env, ["release"], [a["mode"] for a in artifacts])
    app = target.label.same_package_label(target.label.name.replace("_dist_unoptimized", "_unoptimized_app"))
    asserts.equals(env, [unoptimized_wasm_refusal(target.label, app)], [a["refusal"] for a in artifacts])
    for a in artifacts:
        asserts.true(env, "is not for shipping: --@rules_flutter//flutter:unoptimized_wasm" in a["refusal"], a["refusal"])
        asserts.true(env, a["refusal"].endswith("bazel run -c opt //flutter/tests:" + target.label.name), a["refusal"])
    return analysistest.end(env)

_unoptimized_dist_test = analysistest.make(
    _unoptimized_dist_test_impl,
    config_settings = {
        _COMPILATION_MODE: "opt",
        _FASTBUILD_MODE: "",
    },
)

def _make(compilation_mode, fastbuild_mode = ""):
    return analysistest.make(
        _command_test_impl,
        attrs = {"refused": attr.bool()},
        config_settings = {
            _COMPILATION_MODE: compilation_mode,
            _FASTBUILD_MODE: fastbuild_mode,
        },
    )

# No setting: what a user has who names nothing.
_plain_test = _make("fastbuild")
_dbg_test = _make("dbg")
_opt_test = _make("opt", "debug")
_plain_release_test = _make("fastbuild", "release")

def _iphone_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, "_framework is a debug build, because no -c was given. For the store or a tester add `-c opt`.")
    return analysistest.end(env)

_iphone_test = analysistest.make(
    _iphone_test_impl,
    expect_failure = True,
    config_settings = {
        _COMPILATION_MODE: "fastbuild",
        _FASTBUILD_MODE: "",
        _PLATFORMS: str(Label("//flutter/platforms:ios_arm64")),
    },
)

def _analyses_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.true(env, len(analysistest.target_actions(env)) > 0)
    return analysistest.end(env)

_iphone_dbg_test = analysistest.make(
    _analyses_test_impl,
    config_settings = {
        _COMPILATION_MODE: "dbg",
        _PLATFORMS: str(Label("//flutter/platforms:ios_arm64")),
    },
)

_simulator_plain_test = analysistest.make(
    _analyses_test_impl,
    config_settings = {
        _COMPILATION_MODE: "fastbuild",
        _FASTBUILD_MODE: "",
        _PLATFORMS: str(Label("//flutter/platforms:ios_x64")),
    },
)

def debug_guard_test_suite(name):
    """The tests of `debug_guard.bzl` and of the rules that use it.

    Args:
        name: The name of the test suite.
    """
    unittest.suite(name + "_functions", _notice_test, _refusal_test)

    for platform in ("android", "ios", "macos", "web"):
        _app(name = "%s_%s_app" % (name, platform), platform = platform, tags = ["manual"])

    flutter_macos_notarize(name = name + "_notarize", app = ":" + name + "_macos_app", tags = ["manual"])
    flutter_symbols_upload(
        name = name + "_symbols",
        app = ":" + name + "_ios_app",
        service = "custom",
        tags = ["manual"],
        tool = "//flutter/private/tools:symbols_upload",
    )
    flutter_desktop_export(name = name + "_export", app = ":" + name + "_macos_app", tags = ["manual"])
    flutter_dist(name = name + "_dist", outputs = {"web": ":" + name + "_web_app"}, tags = ["manual"])
    flutter_dist(name = name + "_dist_variant", outputs = {"android": ":" + name + "_android_app"}, tags = ["manual"])

    _app(name = name + "_unoptimized_app", platform = "web", tags = ["manual"], unoptimized_wasm = True)
    flutter_dist(name = name + "_dist_unoptimized", outputs = {"web": ":" + name + "_unoptimized_app"}, tags = ["manual"])
    _unoptimized_dist_test(name = name + "_dist_unoptimized_test", target_under_test = ":" + name + "_dist_unoptimized")

    tests = [":" + name + "_functions", ":" + name + "_dist_unoptimized_test"]

    # Whether the command refuses the debug app of a plain build, and of `-c dbg`.
    for command, (plain, dbg) in {
        "dist": (True, False),
        "dist_variant": (False, False),
        "export": (True, False),
        "notarize": (True, True),
        "symbols": (True, False),
    }.items():
        for config, (test, refused) in {
            "dbg": (_dbg_test, dbg),
            "opt": (_opt_test, False),
            "plain": (_plain_test, plain),
            "plain_release": (_plain_release_test, False),
        }.items():
            test_name = "%s_%s_%s_test" % (name, command, config)
            test(name = test_name, refused = refused, target_under_test = ":%s_%s" % (name, command))
            tests.append(":" + test_name)

    fake_application(name = name + "_debug_app", debug = True, tags = ["manual"])
    flutter_ios_framework(name = name + "_framework", application = ":" + name + "_debug_app", tags = ["manual"])
    for suffix, test in {"iphone": _iphone_test, "iphone_dbg": _iphone_dbg_test, "simulator_plain": _simulator_plain_test}.items():
        test(name = "%s_%s_test" % (name, suffix), target_under_test = ":" + name + "_framework")
        tests.append(":%s_%s_test" % (name, suffix))

    native.test_suite(name = name, tests = tests)
