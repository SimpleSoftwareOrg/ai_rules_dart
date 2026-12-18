"""Analysis tests for `flutter_ios_store_check_test` and its aspect."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:ios.bzl", "ios_application")
load("@rules_apple//apple:versioning.bzl", "apple_bundle_version")
load(
    "//flutter:ios.bzl",
    "IOS_DEFAULT_LAUNCH_STORYBOARD",
    "IOS_MINIMUM_OS_VERSION",
    "flutter_ios_app",
    "flutter_ios_engine",
    "flutter_ios_framework_gen",
    "flutter_ios_info_plist_gen",
    "flutter_ios_registrant_gen",
    "flutter_ios_runner_lib_gen",
    "flutter_ios_simulator_build",
    "flutter_ios_store_check_test",
)
load(":apple_bundling.bzl", "fake_application")

visibility(["//flutter/tests/..."])

def _store_check_analysis_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    actions = analysistest.target_actions(env)

    write_actions = [a for a in actions if a.mnemonic == "FileWrite"]
    asserts.equals(env, 1, len(write_actions), "expected one FileWrite config action")
    config = json.decode(write_actions[0].content)

    asserts.equals(env, ctx.attr.expected_allow, config["allow"])
    asserts.equals(env, ctx.attr.expected_explicit_version, config["has_explicit_version"])
    asserts.true(env, len(config["bundle_paths"]) >= 1, "expected bundle_paths")

    icon_joined = " ".join(config["app_icon_paths"])
    for expected in ctx.attr.expected_icon_substrings:
        asserts.true(
            env,
            expected in icon_joined,
            "expected %r in app_icon_paths (%s)" % (expected, icon_joined),
        )

    launch_joined = " ".join(config["launch_image_paths"])
    for expected in ctx.attr.expected_launch_substrings:
        asserts.true(
            env,
            expected in launch_joined,
            "expected %r in launch_image_paths (%s)" % (expected, launch_joined),
        )

    if ctx.attr.expect_no_launch_images:
        asserts.equals(env, [], config["launch_image_paths"])

    test_env = target[RunEnvironmentInfo].environment
    asserts.true(
        env,
        "IOS_STORE_CHECK_CONFIG" in test_env,
        "IOS_STORE_CHECK_CONFIG must be set in RunEnvironmentInfo",
    )

    runfile_paths = [f.short_path for f in target[DefaultInfo].default_runfiles.files.to_list()]
    asserts.true(
        env,
        any([p.endswith(".store_check.json") for p in runfile_paths]),
        "config JSON must be staged in runfiles",
    )
    return analysistest.end(env)

_store_check_analysis_test = analysistest.make(
    _store_check_analysis_test_impl,
    attrs = {
        "expect_no_launch_images": attr.bool(),
        "expected_allow": attr.string_list(),
        "expected_explicit_version": attr.bool(),
        "expected_icon_substrings": attr.string_list(),
        "expected_launch_substrings": attr.string_list(),
    },
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": ["sim_arm64"],
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def _unknown_allow_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(
        env,
        'unknown `allow` entry "bogus_check"',
    )
    return analysistest.end(env)

_unknown_allow_fails_test = analysistest.make(
    _unknown_allow_fails_test_impl,
    expect_failure = True,
    config_settings = {
        "//command_line_option:compilation_mode": "dbg",
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:ios_multi_cpus": ["sim_arm64"],
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
    },
)

def ios_store_check_test_suite(name):
    """Analysis test suite for `flutter_ios_store_check_test`.

    Args:
        name: Name of the test suite.
    """
    tests = []

    fake_application(
        name = name + "_app_src",
        debug = True,
        minimum_os_version = "13.0",
        tags = ["manual"],
    )

    write_file(
        name = name + "_icon_contents",
        out = name + "_assets/Assets.xcassets/AppIcon.appiconset/Contents.json",
        content = [
            '{"images": [{"filename": "Icon-App-1024x1024@1x.png", "idiom": "ios-marketing", "scale": "1x", "size": "1024x1024"}]}',
        ],
        tags = ["manual"],
    )
    write_file(
        name = name + "_icon_png",
        out = name + "_assets/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png",
        content = ["fake-png"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_launch_png",
        out = name + "_assets/Assets.xcassets/LaunchImage.imageset/LaunchImage.png",
        content = ["fake-launch"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_launch_contents",
        out = name + "_assets/Assets.xcassets/LaunchImage.imageset/Contents.json",
        content = ['{"images": [{"filename": "LaunchImage.png", "idiom": "universal", "scale": "1x"}]}'],
        tags = ["manual"],
    )

    # 1. Tier 1 flutter_ios_app with default version and LaunchImage.
    flutter_ios_app(
        name = name + "_default_ios_app",
        app_icons = [
            ":" + name + "_icon_contents",
            ":" + name + "_icon_png",
        ],
        app_name = "StoreCheckApp",
        application = ":" + name + "_app_src",
        bundle_id = "com.example.storecheck",
        entitlements = False,
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        resources = [
            ":" + name + "_launch_contents",
            ":" + name + "_launch_png",
        ],
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        tags = ["manual"],
    )
    flutter_ios_store_check_test(
        name = name + "_default_subject",
        app = ":" + name + "_default_ios_app",
        tags = ["manual"],
    )
    _store_check_analysis_test(
        name = name + "_default_app_check",
        target_under_test = ":" + name + "_default_subject",
        expected_allow = [],
        expected_explicit_version = False,
        expected_icon_substrings = ["AppIcon.appiconset/Contents.json", "Icon-App-1024x1024@1x.png"],
        expected_launch_substrings = ["LaunchImage.imageset/LaunchImage.png"],
    )
    tests.append(name + "_default_app_check")

    # 2. Explicit apple_bundle_version and allow = ["launch_image"].
    apple_bundle_version(
        name = name + "_explicit_ver",
        build_version = "42",
        short_version_string = "2.3.4",
        tags = ["manual"],
    )
    flutter_ios_app(
        name = name + "_custom_ios_app",
        app_icons = [
            ":" + name + "_icon_contents",
            ":" + name + "_icon_png",
        ],
        app_name = "StoreCheckCustom",
        application = ":" + name + "_app_src",
        bundle_id = "org.acme.storecheck",
        entitlements = False,
        info_plist = "@rules_flutter//flutter/private/runners/ios:Info.plist",
        srcs = [
            "@rules_flutter//flutter/private/runners/ios:AppDelegate.swift",
            "@rules_flutter//flutter/private/runners/ios:SceneDelegate.swift",
        ],
        tags = ["manual"],
        version = ":" + name + "_explicit_ver",
    )
    flutter_ios_store_check_test(
        name = name + "_custom_subject",
        allow = ["launch_image"],
        app = ":" + name + "_custom_ios_app",
        tags = ["manual"],
    )
    _store_check_analysis_test(
        name = name + "_custom_app_check",
        target_under_test = ":" + name + "_custom_subject",
        expect_no_launch_images = True,
        expected_allow = ["launch_image"],
        expected_explicit_version = True,
        expected_icon_substrings = ["Icon-App-1024x1024@1x.png"],
    )
    tests.append(name + "_custom_app_check")

    # 3. Simulator wrapper target (`flutter_ios_simulator_build`) propagation.
    flutter_ios_simulator_build(
        name = name + "_sim_build",
        targets = [":" + name + "_default_ios_app"],
        tags = ["manual"],
    )
    flutter_ios_store_check_test(
        name = name + "_sim_subject",
        allow = ["bundle_id", "launch_image"],
        app = ":" + name + "_sim_build",
        tags = ["manual"],
    )
    _store_check_analysis_test(
        name = name + "_sim_wrapper_check",
        target_under_test = ":" + name + "_sim_subject",
        expected_allow = ["bundle_id", "launch_image"],
        expected_explicit_version = False,
        expected_icon_substrings = ["Icon-App-1024x1024@1x.png"],
        expected_launch_substrings = ["LaunchImage.imageset/LaunchImage.png"],
    )
    tests.append(name + "_sim_wrapper_check")

    # 4. Tier 2 raw ios_application target.
    flutter_ios_framework_gen(
        name = name + "_tier2_fw",
        application = ":" + name + "_app_src",
        tags = ["manual"],
    )
    flutter_ios_registrant_gen(
        name = name + "_tier2_reg",
        application = ":" + name + "_app_src",
        tags = ["manual"],
    )
    flutter_ios_info_plist_gen(
        name = name + "_tier2_plist",
        app_name = "Tier2App",
        tags = ["manual"],
    )
    flutter_ios_engine(
        name = name + "_tier2_engine",
        tags = ["manual"],
    )
    flutter_ios_runner_lib_gen(
        name = name + "_tier2_runner",
        application = ":" + name + "_app_src",
        engine = ":" + name + "_tier2_engine",
        module_name = "Runner",
        registrant = ":" + name + "_tier2_reg",
        tags = ["manual"],
    )
    ios_application(
        name = name + "_tier2_app",
        app_icons = [
            ":" + name + "_icon_contents",
            ":" + name + "_icon_png",
        ],
        bundle_id = "org.acme.tier2",
        families = ["iphone"],
        infoplists = [":" + name + "_tier2_plist"],
        launch_storyboard = IOS_DEFAULT_LAUNCH_STORYBOARD,
        minimum_os_version = IOS_MINIMUM_OS_VERSION,
        tags = ["manual"],
        version = ":" + name + "_explicit_ver",
        deps = [
            ":" + name + "_tier2_fw",
            ":" + name + "_tier2_runner",
        ],
    )
    flutter_ios_store_check_test(
        name = name + "_tier2_subject",
        app = ":" + name + "_tier2_app",
        tags = ["manual"],
    )
    _store_check_analysis_test(
        name = name + "_tier2_check",
        target_under_test = ":" + name + "_tier2_subject",
        expect_no_launch_images = True,
        expected_allow = [],
        expected_explicit_version = True,
        expected_icon_substrings = ["Icon-App-1024x1024@1x.png"],
    )
    tests.append(name + "_tier2_check")

    # 5. Unknown allow entry fails analysis cleanly.
    flutter_ios_store_check_test(
        name = name + "_bad_allow_subject",
        allow = ["bogus_check"],
        app = ":" + name + "_custom_ios_app",
        tags = ["manual"],
    )
    _unknown_allow_fails_test(
        name = name + "_unknown_allow_fails",
        target_under_test = ":" + name + "_bad_allow_subject",
    )
    tests.append(name + "_unknown_allow_fails")

    native.test_suite(
        name = name,
        tests = [":" + t for t in tests],
    )
