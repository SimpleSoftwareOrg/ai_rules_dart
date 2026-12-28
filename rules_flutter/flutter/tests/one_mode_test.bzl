"""An app and the engine beside it have one build mode (`check_one_mode` of `debug_guard.bzl`), on every platform.

The bundle rules are analysed with an application of another mode than the build, both ways round. For Linux a real
transition around the application makes the difference, as a rule of a user's own would.
"""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_aot_target", "flutter_application")
load("//flutter:ios.bzl", "flutter_ios_framework_gen")
load("//flutter:linux.bzl", "flutter_linux_bundle")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterBundleInfo")
load("//flutter:windows.bzl", "flutter_windows_bundle")
load("//flutter/private:debug_guard.bzl", "mixed_mode_error")
load("//flutter/private:flutter_android_application.bzl", "flutter_android_aar", "flutter_android_bundle", "flutter_android_variant_bundle")
load("//flutter/private:flutter_ios_application.bzl", "flutter_ios_framework")
load("//flutter/private:flutter_macos_application.bzl", "flutter_macos_framework")
load("//flutter/private/android_model:rules.bzl", "rdf_aar_parts")
load("//flutter/private/android_model:targets.bzl", "engine_mode_of")
load(":apple_bundling.bzl", "fake_application")

visibility(["//flutter/tests/..."])

_COMPILATION_MODE = "//command_line_option:compilation_mode"
_EXECUTION_PLATFORMS = "//command_line_option:extra_execution_platforms"
_FASTBUILD_MODE = str(Label("//flutter:fastbuild_mode"))
_PLATFORMS = "//command_line_option:platforms"
_PROFILE = str(Label("//flutter:profile"))

def _message_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, mixed_mode_error("//:app", "debug", "//:dart", "debug"))
    text = mixed_mode_error("//:app", "debug", "//:dart", "release")
    asserts.true(env, text.startswith("//:app is a debug build, but its application //:dart is a release build."), text)
    asserts.true(env, "put it around //:app" in text, text)
    asserts.false(env, "\n" in text, text)
    asserts.true(env, mixed_mode_error("//:app", "release", "//:dart", "profile") != None, "two kinds of AOT code")
    return unittest.end(env)

_message_test = unittest.make(_message_test_impl)

def _engine_mode_of_test_impl(ctx):
    env = unittest.begin(ctx)
    for mode in ("debug", "profile", "release"):
        artifacts = ["androidx/core/core/1.0/a.jar", "io/flutter/flutter_embedding_%s/1.0.0-abc/a.jar" % mode]
        asserts.equals(env, mode, engine_mode_of(artifacts))
    asserts.equals(env, "", engine_mode_of(["androidx/core/core/1.0/a.jar"]))
    return unittest.end(env)

_engine_mode_of_test = unittest.make(_engine_mode_of_test_impl)

# -- A rule of a user's own with a transition, as `release_build` of our examples ------------------------------------

def _opt_transition_impl(_settings, _attr):
    return {_COMPILATION_MODE: "opt"}

_opt_transition = transition(implementation = _opt_transition_impl, inputs = [], outputs = [_COMPILATION_MODE])

def _built_with_opt_impl(ctx):
    target = ctx.attr.target[0]
    return [DefaultInfo(files = target[DefaultInfo].files)] + [target[p] for p in (FlutterApplicationInfo, FlutterBundleInfo) if p in target]

_built_with_opt = rule(
    implementation = _built_with_opt_impl,
    attrs = {"target": attr.label(cfg = _opt_transition, mandatory = True)},
)

# -- Tests -----------------------------------------------------------------------------------------------------------

def _error_test_impl(ctx):
    env = analysistest.begin(ctx)
    for text in ctx.attr.texts:
        asserts.expect_failure(env, text)
    return analysistest.end(env)

def _mode_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    info = target[FlutterBundleInfo] if FlutterBundleInfo in target else target[FlutterApplicationInfo]
    asserts.equals(env, ctx.attr.mode, info.mode)
    return analysistest.end(env)

def _settings(compilation_mode, platform, fastbuild_mode = "", profile = False):
    execution = "macos_arm64" if platform.startswith("ios") or platform.startswith("macos") else platform
    settings = {
        _COMPILATION_MODE: compilation_mode,
        _FASTBUILD_MODE: fastbuild_mode,
        _PLATFORMS: str(Label("//flutter/platforms:" + platform)),
        _PROFILE: profile,
        str(Label("//flutter:desktop_beta_notice")): False,
    }
    if not platform.startswith("android"):
        settings[_EXECUTION_PLATFORMS] = [str(Label("//flutter/platforms:" + execution))]
    return settings

def _error(settings):
    return analysistest.make(
        _error_test_impl,
        attrs = {"texts": attr.string_list(mandatory = True)},
        config_settings = settings,
        expect_failure = True,
    )

def _mode(settings):
    return analysistest.make(_mode_test_impl, attrs = {"mode": attr.string(mandatory = True)}, config_settings = settings)

_linux_plain_debug_error_test = _error(_settings("fastbuild", "linux_x64", "debug"))
_linux_dbg_error_test = _error(_settings("dbg", "linux_x64"))
_linux_opt_error_test = _error(_settings("opt", "linux_x64"))
_linux_profile_error_test = _error(_settings("opt", "linux_x64", profile = True))
_windows_dbg_error_test = _error(_settings("dbg", "windows_x64"))
_windows_opt_error_test = _error(_settings("opt", "windows_x64"))
_macos_dbg_error_test = _error(_settings("dbg", "macos_arm64"))
_macos_opt_error_test = _error(_settings("opt", "macos_arm64"))
_ios_dbg_error_test = _error(_settings("dbg", "ios_arm64"))
_ios_opt_error_test = _error(_settings("opt", "ios_arm64"))
_android_dbg_error_test = _error(_settings("dbg", "android_arm64"))
_android_opt_error_test = _error(_settings("opt", "android_arm64"))

_linux_plain_debug_test = _mode(_settings("fastbuild", "linux_x64", "debug"))
_linux_plain_release_test = _mode(_settings("fastbuild", "linux_x64", "release"))
_android_plain_debug_test = _mode(_settings("fastbuild", "android_arm64", "debug"))
_android_dbg_test = _mode(_settings("dbg", "android_arm64"))
_android_opt_test = _mode(_settings("opt", "android_arm64"))
_android_profile_test = _mode(_settings("opt", "android_arm64", profile = True))

# -- The size analysis ----------------------------------------------------------------------------------------------

def _size_test_impl(ctx):
    """A debug build has the size file in its output group alone, and the action of that file fails with the advice."""
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    sizes = [f.basename for f in target[OutputGroupInfo].analyze_size.to_list()]
    asserts.true(env, len(sizes) == 1 and sizes[0].endswith("_size.json"), "%s" % sizes)
    asserts.false(env, sizes[0] in [f.basename for f in target[DefaultInfo].files.to_list()], "`//...` must not build it")
    if ctx.attr.forwards:
        return analysistest.end(env)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterDebugSizeMissing"]
    asserts.equals(env, 1, len(actions))
    advice = "bazel build -c opt //%s:%s --output_groups=analyze_size" % (target.label.package, target.label.name)
    asserts.true(env, actions[0].argv[-1].endswith(advice), actions[0].argv[-1])
    return analysistest.end(env)

_SIZE_ATTRS = {"forwards": attr.bool(doc = "Whether the file is that of the target's application.")}
_size_plain_debug_test = analysistest.make(_size_test_impl, attrs = _SIZE_ATTRS, config_settings = _settings("fastbuild", "linux_x64", "debug"))
_size_dbg_test = analysistest.make(_size_test_impl, attrs = _SIZE_ATTRS, config_settings = _settings("dbg", "linux_x64"))
_size_android_dbg_test = analysistest.make(_size_test_impl, attrs = _SIZE_ATTRS, config_settings = _settings("dbg", "android_arm64"))

def _opt_size_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.equals(env, [], [a for a in analysistest.target_actions(env) if a.mnemonic == "FlutterDebugSizeMissing"])
    asserts.equals(env, 1, len(target[OutputGroupInfo].analyze_size.to_list()))
    return analysistest.end(env)

_size_opt_test = analysistest.make(_opt_size_test_impl, config_settings = _settings("opt", "linux_x64"))

# -- Add-to-app -----------------------------------------------------------------------------------------------------

def _module_impl(ctx):
    aar = ctx.actions.declare_file(ctx.label.name + ".aar")
    ctx.actions.write(aar, "")
    return [
        DefaultInfo(files = depset([aar])),
        FlutterBundleInfo(
            platform = "android",
            mode = "release",
            bundle = aar,
            executable_path = None,
            app_name = "module",
            application_id = None,
            build_name = "1.0.0",
            build_number = "1",
            symbols = depset(),
            application = None,
        ),
    ]

_module = rule(implementation = _module_impl)

def _parts_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.equals(env, ["RdfAarParts"], [a.mnemonic for a in analysistest.target_actions(env)])
    return analysistest.end(env)

_parts_test = analysistest.make(_parts_test_impl)
_parts_error_test = _error({})

def one_mode_test_suite(name):
    """The tests of `check_one_mode` and of the rules that use it.

    Args:
        name: The name of the test suite.
    """
    unittest.suite(name + "_message", _message_test, _engine_mode_of_test)
    tests = [":" + name + "_message"]

    def_app = dict(package_name = "one_mode", main = "lib/language_version_main.dart", tags = ["manual"])
    debug, release = name + "_debug_app", name + "_release_app"
    fake_application(name = debug, debug = True, tags = ["manual"])
    fake_application(name = release, tags = ["manual"])
    native.filegroup(name = name + "_runner", srcs = ["lib/language_version_main.dart"], tags = ["manual"])

    def_error = {
        "android": (_android_dbg_error_test, _android_opt_error_test),
        "ios": (_ios_dbg_error_test, _ios_opt_error_test),
        "linux": (_linux_dbg_error_test, _linux_opt_error_test),
        "macos": (_macos_dbg_error_test, _macos_opt_error_test),
        "windows": (_windows_dbg_error_test, _windows_opt_error_test),
    }
    for kind, app in {"debug": debug, "release": release}.items():
        flutter_linux_bundle(name = "%s_linux_%s" % (name, kind), application = app, runner = name + "_runner", tags = ["manual"])
        flutter_windows_bundle(name = "%s_windows_%s" % (name, kind), application = app, runner = name + "_runner", tags = ["manual"])
        flutter_macos_framework(name = "%s_macos_%s" % (name, kind), application = app, tags = ["manual"])
        flutter_ios_framework(name = "%s_ios_%s" % (name, kind), application = app, tags = ["manual"])
        flutter_android_bundle(name = "%s_android_%s" % (name, kind), application = app, tags = ["manual"])
    for platform, (dbg, opt) in def_error.items():
        for test, kind, build in [(dbg, "release", "debug"), (opt, "debug", "release")]:
            target = "%s_%s_%s" % (name, platform, kind)
            test(
                name = target + "_test",
                target_under_test = target,
                texts = ["//flutter/tests:%s is a %s build, but its application //flutter/tests:%s_%s_app is a %s build" % (target, build, name, kind, kind)],
            )
            tests.append(target + "_test")

    # The variant of an Android app says the mode, whatever `-c` says.
    flutter_android_variant_bundle(name = name + "_variant", application = release, flutter_mode = "debug", variant = "devDebug", tags = ["manual"])
    _android_opt_error_test(
        name = name + "_variant_test",
        target_under_test = name + "_variant",
        texts = ["is a debug build, as its variant `devDebug` says, but its application"],
    )
    flutter_android_aar(name = name + "_aar", application = debug, android_package = "com.example.module", tags = ["manual"])
    _android_dbg_error_test(
        name = name + "_aar_test",
        target_under_test = name + "_aar",
        texts = ["is a release build (an AAR is never a debug build), but its application"],
    )

    # The macros of iOS put rules of their own between the two: the message names what the user wrote.
    flutter_ios_framework_gen(name = name + "_gen_app", application = release)
    _ios_dbg_error_test(
        name = name + "_gen_app_test",
        target_under_test = "__%s_gen_app_framework" % name,
        texts = ["//flutter/tests:%s_gen_app is a debug build, but its application is a release build" % name],
    )

    # A real transition: around the application alone, and around the whole app.
    flutter_application(name = name + "_dart", **def_app)
    _built_with_opt(name = name + "_dart_opt", tags = ["manual"], target = name + "_dart")
    flutter_linux_bundle(name = name + "_own", application = name + "_dart_opt", runner = name + "_runner", tags = ["manual"])
    flutter_linux_bundle(name = name + "_whole", application = name + "_dart", runner = name + "_runner", tags = ["manual"])
    _built_with_opt(name = name + "_whole_opt", tags = ["manual"], target = name + "_whole")
    _linux_plain_debug_error_test(
        name = name + "_own_plain_debug_test",
        target_under_test = name + "_own",
        texts = ["is a debug build, but its application //flutter/tests:%s_dart_opt is a release build" % name],
    )
    _linux_profile_error_test(
        name = name + "_debug_profile_test",
        target_under_test = name + "_linux_release",
        texts = ["is a profile build, but its application"],
    )

    # Right today, and with `fastbuild_mode=release` it stays right.
    _linux_plain_release_test(name = name + "_own_plain_release_test", mode = "release", target_under_test = name + "_own")
    _linux_plain_debug_test(name = name + "_whole_plain_debug_test", mode = "debug", target_under_test = name + "_whole")
    _linux_plain_debug_test(name = name + "_whole_opt_plain_debug_test", mode = "release", target_under_test = name + "_whole_opt")
    tests += [name + suffix for suffix in (
        "_variant_test",
        "_aar_test",
        "_gen_app_test",
        "_own_plain_debug_test",
        "_debug_profile_test",
        "_own_plain_release_test",
        "_whole_plain_debug_test",
        "_whole_opt_plain_debug_test",
    )]

    # The size analysis exists for AOT code only: a bundle asks for it by itself, an application says so when asked.
    flutter_application(name = name + "_size", analyze_size = True, **def_app)
    flutter_aot_target(name = name + "_size_aot", analyze_size = True, main = "lib/language_version_main.dart", package_name = "one_mode", tags = ["manual"])
    for target in ("_size", "_size_aot"):
        for suffix, test in {"_dbg_test": _size_dbg_test, "_opt_test": _size_opt_test, "_plain_debug_test": _size_plain_debug_test}.items():
            test(name = name + target + suffix, target_under_test = name + target)
            tests.append(name + target + suffix)
    flutter_android_bundle(name = name + "_size_app_bundle", application = name + "_size", tags = ["manual"])
    _size_android_dbg_test(name = name + "_size_app_bundle_dbg_test", forwards = True, target_under_test = name + "_size_app_bundle")
    tests.append(name + "_size_app_bundle_dbg_test")
    flutter_android_bundle(name = name + "_size_bundle", analyze_size = True, application = name + "_dart", tags = ["manual"])
    for suffix, (test, mode) in {
        "_dbg_test": (_android_dbg_test, "release"),
        "_opt_test": (_android_opt_test, "release"),
        "_plain_debug_test": (_android_plain_debug_test, "release"),
        "_profile_test": (_android_profile_test, "profile"),
    }.items():
        test(name = name + "_size_bundle" + suffix, mode = mode, target_under_test = name + "_size_bundle")
        tests.append(name + "_size_bundle" + suffix)

    # A native app names the engine of a Flutter module in its Gradle file. The debug variant of `e2e/aar_host` takes the
    # release engine, which is right.
    _module(name = name + "_module", tags = ["manual"])
    for engine in ("debug", "profile", "release"):
        rdf_aar_parts(
            name = "%s_host_%s_aar0" % (name, engine),
            aar = name + "_module",
            engine_mode = engine,
            flutter_mode = engine,
            tags = ["manual"],
            tool = "//flutter/private/tools:android_bundle",
        )
    _parts_test(name = name + "_host_release_test", target_under_test = name + "_host_release_aar0")
    for engine in ("debug", "profile"):
        _parts_error_test(
            name = "%s_host_%s_test" % (name, engine),
            target_under_test = "%s_host_%s_aar0" % (name, engine),
            texts = [
                "//flutter/tests:%s_host_%s: the Flutter module //flutter/tests:%s_module is a release build" % (name, engine, name),
                "io.flutter:flutter_embedding_" + engine,
            ],
        )
    tests += ["%s_host_%s_test" % (name, engine) for engine in ("debug", "profile", "release")]

    native.test_suite(name = name, tests = tests)
