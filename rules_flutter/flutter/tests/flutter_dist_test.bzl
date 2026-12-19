"""Unit and analysis tests for `flutter_dist`."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@platforms//host:constraints.bzl", "HOST_CONSTRAINTS")
load("//flutter:defs.bzl", "flutter_dist")
load("//flutter:providers.bzl", "FlutterBundleInfo")
load(
    "//flutter/private:flutter_dist.bzl",
    "filter_dist_outputs",
    "flutter_dist_error",
    "host_os_from_constraints",
    "platform_for_dist_key",
)
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _fake_bundle_impl(ctx):
    if ctx.attr.is_directory:
        out = ctx.actions.declare_directory(ctx.label.name + "_dir")
        ctx.actions.run_shell(outputs = [out], command = "mkdir -p " + out.path, toolchain = None)
    else:
        out = ctx.actions.declare_file(ctx.label.name + ctx.attr.ext)
        ctx.actions.write(out, "bundle")

    version_file = None
    build_name = ctx.attr.build_name
    build_number = ctx.attr.build_number
    if not build_name and not build_number:
        version_file = ctx.actions.declare_file(ctx.label.name + ".version.json")
        ctx.actions.write(version_file, '{"build_name":"1.2.3","build_number":"45"}')

    return [
        DefaultInfo(files = depset([out])),
        FlutterBundleInfo(
            platform = ctx.attr.platform,
            mode = ctx.attr.mode,
            bundle = out,
            executable_path = ctx.attr.executable_path or None,
            app_name = ctx.attr.app_name,
            application_id = None,
            build_name = build_name or version_file,
            build_number = build_number or version_file,
            symbols = depset(),
            application = None,
        ),
    ]

_fake_bundle = rule(
    implementation = _fake_bundle_impl,
    attrs = {
        "app_name": attr.string(default = "my_app"),
        "build_name": attr.string(),
        "build_number": attr.string(),
        "executable_path": attr.string(),
        "ext": attr.string(default = ".aab"),
        "is_directory": attr.bool(default = False),
        "mode": attr.string(default = "release"),
        "platform": attr.string(mandatory = True),
    },
)

def _host_filter_unit_test_impl(ctx):
    """Tests `host_os_from_constraints`, `platform_for_dist_key`, and `filter_dist_outputs`."""
    env = unittest.begin(ctx)

    asserts.equals(env, "linux", host_os_from_constraints(["@platforms//os:linux", "@platforms//cpu:x86_64"]))
    asserts.equals(env, "macos", host_os_from_constraints(["@platforms//os:macos", "@platforms//cpu:aarch64"]))
    asserts.equals(env, "macos", host_os_from_constraints(["@platforms//os:osx"]))
    asserts.equals(env, "windows", host_os_from_constraints(["@platforms//os:windows"]))
    asserts.equals(env, None, host_os_from_constraints([]))

    asserts.equals(env, "android", platform_for_dist_key("android-prod"))
    asserts.equals(env, "ios", platform_for_dist_key("ios"))
    asserts.equals(env, "macos", platform_for_dist_key("darwin_arm64"))
    asserts.equals(env, "windows", platform_for_dist_key("win64"))

    sample = {
        "android-dev": ":dev_aab",
        "android-prod": ":prod_aab",
        "ios": ":app_ios",
        "linux": ":app_linux",
        "macos": ":app_macos",
        "web": ":app_web",
        "windows": ":app_windows",
    }

    on_linux = filter_dist_outputs(sample, ["@platforms//os:linux"])
    asserts.equals(
        env,
        ["android-dev", "android-prod", "linux", "web"],
        sorted(on_linux.included.keys()),
    )
    asserts.equals(env, 3, len(on_linux.skipped))

    on_macos = filter_dist_outputs(sample, ["@platforms//os:macos"])
    asserts.equals(
        env,
        ["android-dev", "android-prod", "ios", "macos", "web"],
        sorted(on_macos.included.keys()),
    )
    asserts.equals(env, 2, len(on_macos.skipped))

    on_windows = filter_dist_outputs(sample, ["@platforms//os:windows"])
    asserts.equals(
        env,
        ["android-dev", "android-prod", "web", "windows"],
        sorted(on_windows.included.keys()),
    )
    asserts.equals(env, 3, len(on_windows.skipped))

    asserts.equals(env, None, flutter_dist_error("dist", {"tags": ["manual"]}))
    for hidden in ("output_keys", "output_targets", "skipped"):
        err = flutter_dist_error("dist", {hidden: []})
        asserts.true(env, err != None and hidden in err, "expected internal attr error for " + hidden)

    return unittest.end(env)

_host_filter_unit_test = unittest.make(_host_filter_unit_test_impl)

def _dist_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)

    default_info = target[DefaultInfo]
    asserts.true(env, default_info.files_to_run.executable != None, "flutter_dist must produce an executable")
    asserts.true(env, RunEnvironmentInfo in target, "flutter_dist must provide RunEnvironmentInfo")
    dist_env = target[RunEnvironmentInfo].environment
    asserts.true(env, "FLUTTER_DIST_CONFIG" in dist_env, "FLUTTER_DIST_CONFIG env missing")

    actions = analysistest.target_actions(env)
    config_actions = [a for a in actions if a.mnemonic == "FileWrite" and a.outputs.to_list()[0].basename.endswith("_dist_config.json")]
    asserts.equals(env, 1, len(config_actions), "expected config FileWrite action")
    content = config_actions[0].content
    asserts.true(env, '"app_name":"my_app"' in content or '"app_name": "my_app"' in content, content)
    asserts.true(env, '"android-prod"' in content, content)
    asserts.true(env, '"android-dev"' in content, content)
    asserts.true(env, '"symbols":' in content, content)
    asserts.true(env, "symbols.zip" in content, content)

    current_host = host_os_from_constraints(HOST_CONSTRAINTS)
    if current_host == "linux":
        asserts.true(env, '"linux"' in content, content)
        asserts.true(env, "'ios'" in content, content)
        asserts.true(env, "'windows'" in content, content)
    elif current_host == "macos":
        asserts.true(env, "'linux'" in content, content)
        asserts.true(env, "'windows'" in content, content)
    elif current_host == "windows":
        asserts.true(env, "'ios'" in content, content)
        asserts.true(env, "'linux'" in content, content)

    return analysistest.end(env)

_dist_analysis_test = analysistest.make(_dist_analysis_test_impl)

def flutter_dist_test_suite(name):
    """Declares Starlark unit and analysis tests for `flutter_dist`.

    Args:
        name: Name of the generated test suite.
    """
    small_unittest_suite(name + "_unit", _host_filter_unit_test)

    _fake_bundle(
        name = name + "_android_prod",
        platform = "android",
        build_name = "2.0.0",
        build_number = "10",
        ext = ".aab",
        tags = ["manual"],
    )
    _fake_bundle(
        name = name + "_android_dev",
        platform = "android",
        tags = ["manual"],
    )
    _fake_bundle(
        name = name + "_linux",
        platform = "linux",
        is_directory = True,
        executable_path = "my_app",
        tags = ["manual"],
    )
    _fake_bundle(
        name = name + "_web",
        platform = "web",
        is_directory = True,
        tags = ["manual"],
    )
    write_file(
        name = name + "_symbols_zip",
        out = name + "_symbols.zip",
        content = ["stub"],
        tags = ["manual"],
    )

    # Incompatible target on Linux/Windows hosts; macro filters it before rule analysis.
    _fake_bundle(
        name = name + "_ios_incompatible",
        platform = "ios",
        ext = ".ipa",
        target_compatible_with = ["@platforms//os:macos"],
        tags = ["manual"],
    )
    _fake_bundle(
        name = name + "_windows_incompatible",
        platform = "windows",
        is_directory = True,
        target_compatible_with = ["@platforms//os:windows"],
        tags = ["manual"],
    )

    flutter_dist(
        name = name + "_target",
        app_name = "my_app",
        outputs = {
            "android-dev": ":" + name + "_android_dev",
            "android-prod": ":" + name + "_android_prod",
            "ios": ":" + name + "_ios_incompatible",
            "linux": ":" + name + "_linux",
            "web": ":" + name + "_web",
            "windows": ":" + name + "_windows_incompatible",
        },
        symbols = ":" + name + "_symbols_zip",
        tags = ["manual"],
    )

    _dist_analysis_test(
        name = name + "_analysis",
        target_under_test = ":" + name + "_target",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_analysis",
        ],
    )
