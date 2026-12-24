"""Analysis tests for the link shape of an app with a pinned model: which pod frameworks it embeds, by mode."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter/private:ios_app.bzl", "flutter_ios_app_for_model", "flutter_ios_app_hidden_attr_error")
load("//flutter/private/apple_model:hub.bzl", "app_frameworks")
load("//flutter/private/apple_model:targets.bzl", "framework_infoplists")

visibility(["//flutter/private/apple_model/..."])

_PACKAGE = "//flutter/private/apple_model/tests:"

def _mode(compilation_mode, profile):
    return {
        "//command_line_option:compilation_mode": compilation_mode,
        str(Label("//flutter:profile")): profile,
    }

_FrameworksInfo = provider(doc = "The frameworks a fixture was given.", fields = ["names"])

def _frameworks_impl(ctx):
    return [_FrameworksInfo(names = [f.label.name for f in ctx.attr.frameworks])]

_frameworks = rule(
    doc = "Stands for `ios_application`: takes the frameworks `app_frameworks` selects, or the plists of one.",
    implementation = _frameworks_impl,
    attrs = {"frameworks": attr.label_list(allow_files = True, doc = "The pods' frameworks.")},
)

def _embedded_test(expected):
    def _impl(ctx):
        env = analysistest.begin(ctx)
        asserts.equals(env, expected, analysistest.target_under_test(env)[_FrameworksInfo].names)
        return analysistest.end(env)

    return _impl

# CocoaPods' own linkage in debug: its dynamic pods are frameworks of the bundle.
_debug_test = analysistest.make(_embedded_test(["A.framework", "B.framework"]), config_settings = _mode("dbg", False))
_fastbuild_test = analysistest.make(_embedded_test(["A.framework", "B.framework"]), config_settings = _mode("fastbuild", False))

# Release and profile: every pod in the app binary, no pod framework embedded.
_release_test = analysistest.make(_embedded_test([]), config_settings = _mode("opt", False))
_profile_test = analysistest.make(_embedded_test([]), config_settings = _mode("opt", True))

# The pod of an FFI plugin is a framework there too: its Dart code opens it by name.
_ffi_release_test = analysistest.make(_embedded_test(["B.framework"]), config_settings = _mode("opt", False))
_ffi_profile_test = analysistest.make(_embedded_test(["B.framework"]), config_settings = _mode("opt", True))

# A Podfile without dynamic pods: nothing to embed in debug either.
_nothing_dynamic_test = analysistest.make(_embedded_test([]), config_settings = _mode("dbg", False))

def _on(platform, compilation_mode, profile = False):
    return _mode(compilation_mode, profile) | {"//command_line_option:platforms": [str(Label(platform))]}

_DEVICE = "@apple_support//platforms:ios_arm64"
_SIMULATOR = "@apple_support//platforms:ios_sim_arm64"
_OWN_PLIST = ["gen/A-Info.plist"]
_DEVICE_PLISTS = _OWN_PLIST + ["DeviceCapabilities.plist"]

# Stock's framework for a device has `UIRequiredDeviceCapabilities`, for the simulator it does not. In
# debug, apps without an FFI plugin have pod frameworks too: they stay as they were.
_plists_release_device_test = analysistest.make(_embedded_test(_DEVICE_PLISTS), config_settings = _on(_DEVICE, "opt"))
_plists_profile_device_test = analysistest.make(_embedded_test(_DEVICE_PLISTS), config_settings = _on(_DEVICE, "opt", True))
_plists_release_simulator_test = analysistest.make(_embedded_test(_OWN_PLIST), config_settings = _on(_SIMULATOR, "opt"))
_plists_debug_device_test = analysistest.make(_embedded_test(_OWN_PLIST), config_settings = _on(_DEVICE, "dbg"))

def _refused_test(message):
    def _impl(ctx):
        env = analysistest.begin(ctx)
        asserts.expect_failure(env, message)
        return analysistest.end(env)

    return _impl

def _rejects_hidden_attrs_test_impl(ctx):
    env = unittest.begin(ctx)
    err_model = flutter_ios_app_hidden_attr_error("my_app", {"apple_model": "@apple_model//:model.json"})
    asserts.true(env, err_model != None and "apple_model" in err_model, err_model)
    err_pod = flutter_ios_app_hidden_attr_error("my_app", {"pod_linkage": "static"})
    asserts.true(env, err_pod != None and "pod_linkage" in err_pod, err_pod)
    asserts.equals(env, None, flutter_ios_app_hidden_attr_error("my_app", {"app_name": "MyApp"}))
    return unittest.end(env)

_rejects_hidden_attrs_test = unittest.make(_rejects_hidden_attrs_test_impl)

# `pod_linkage` is for an app with pods: without a pinned model, or with a value it does not know,
# the app is an analysis error that says so.
_without_model_test = analysistest.make(_refused_test("'pod_linkage' needs 'apple_model'"), expect_failure = True)
_unknown_linkage_test = analysistest.make(_refused_test("pod_linkage must be None or \"static\", got \"dynamic\""), expect_failure = True)

def link_shape_test_suite(name):
    """Declares the fixtures and the tests of `app_frameworks`.

    Args:
        name: The suite's name, and the prefix of its targets.
    """
    for pod in ("A", "B"):
        native.filegroup(name = pod + ".framework", tags = ["manual"])
    native.filegroup(name = "gen/A-Info.plist", tags = ["manual"])
    _frameworks(name = name + "_plists", frameworks = framework_infoplists("A"), tags = ["manual"])
    _frameworks(
        name = name + "_app",
        frameworks = app_frameworks(_PACKAGE, {"Debug": ["A", "B"], "Profile": ["A", "B"], "Release": ["A", "B"]}),
        tags = ["manual"],
    )
    _frameworks(
        name = name + "_ffi_app",
        frameworks = app_frameworks(_PACKAGE, {"Debug": ["A", "B"], "Profile": ["A", "B"], "Release": ["A", "B"]}, {"Debug": ["B"], "Profile": ["B"], "Release": ["B"]}),
        tags = ["manual"],
    )
    _frameworks(
        name = name + "_static_podfile",
        frameworks = app_frameworks(_PACKAGE, {"Debug": [], "Profile": [], "Release": []}),
        tags = ["manual"],
    )
    flutter_ios_app_for_model(name = name + "_without_model_app", application = ":unused", bundle_id = "dev.rdf.unused", pod_linkage = "static")
    flutter_ios_app_for_model(name = name + "_unknown_linkage_app", application = ":unused", bundle_id = "dev.rdf.unused", pod_linkage = "dynamic")
    _rejects_hidden_attrs_test(name = name + "_rejects_hidden_attrs", size = "small")
    tests = {
        "without_model": (_without_model_test, name + "_without_model_app"),
        "unknown_linkage": (_unknown_linkage_test, name + "_unknown_linkage_app"),
        "debug": (_debug_test, name + "_app"),
        "fastbuild": (_fastbuild_test, name + "_app"),
        "release": (_release_test, name + "_app"),
        "profile": (_profile_test, name + "_app"),
        "ffi_release": (_ffi_release_test, name + "_ffi_app"),
        "ffi_profile": (_ffi_profile_test, name + "_ffi_app"),
        "plists_release_device": (_plists_release_device_test, name + "_plists"),
        "plists_profile_device": (_plists_profile_device_test, name + "_plists"),
        "plists_release_simulator": (_plists_release_simulator_test, name + "_plists"),
        "plists_debug_device": (_plists_debug_device_test, name + "_plists"),
        "nothing_dynamic": (_nothing_dynamic_test, name + "_static_podfile"),
    }
    for test_name, (test, target) in tests.items():
        test(name = "%s_%s" % (name, test_name), size = "small", target_under_test = ":" + target)
    native.test_suite(
        name = name,
        tests = [":" + name + "_rejects_hidden_attrs"] + [":%s_%s" % (name, t) for t in tests],
    )
