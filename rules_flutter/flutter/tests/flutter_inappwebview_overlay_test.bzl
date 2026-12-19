"""Unit and analysis tests for the `flutter_inappwebview_ios` built-in overlay and `OrderedSet` repo."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_apple//apple:ios.bzl", "ios_application")
load("@rules_swift//swift:swift.bzl", "swift_library")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:macos.bzl", "flutter_apple_plugin_library")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:flutter_apple_plugin_resources.bzl", "flutter_apple_plugin_resources")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load(
    "//flutter/private:flutter_orderedset_repo.bzl",
    "ORDEREDSET_SHA256",
    "ORDEREDSET_STRIP_PREFIX",
    "ORDEREDSET_URL",
    "orderedset_build_content",
)
load("//flutter/private:flutter_pub_overlays.bzl", "hub_overlay_roots", "spoke_overlay_roots")
load("//flutter/private:flutter_pub_package.bzl", "resolve_overlay_roots")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility(["//flutter/tests/..."])

def _ios_config_settings():
    return {
        "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
        str(Label("//flutter:profile")): False,
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    }

def _make_mock_overlay_ctx(files, root_anchors):
    existing_paths = {}
    for anchor_path in root_anchors.values():
        existing_paths[anchor_path] = True
        parent = anchor_path.rsplit("/", 1)[0] if "/" in anchor_path else ""
        if parent:
            existing_paths[parent] = True
    for file_path in files.keys():
        existing_paths[file_path] = True
        parts = file_path.split("/")
        for i in range(1, len(parts)):
            prefix = "/".join(parts[:i])
            if prefix:
                existing_paths[prefix] = True

    watched = []

    def _make_path(path_str):
        parent_str = path_str.rsplit("/", 1)[0] if "/" in path_str else ""

        def _get_child(segment):
            return _make_path(path_str + "/" + segment)

        return struct(
            path = path_str,
            exists = path_str in existing_paths,
            dirname = struct(
                path = parent_str,
                exists = parent_str in existing_paths,
                get_child = lambda seg: _make_path(parent_str + "/" + seg),
            ) if parent_str else None,
            get_child = _get_child,
        )

    return struct(
        ctx = struct(
            attr = struct(hub_name = "deps"),
            path = lambda label: _make_path(root_anchors.get(str(label), str(label))),
            watch = lambda p: watched.append(p.path if hasattr(p, "path") else str(p)),
            read = lambda p: files[p.path if hasattr(p, "path") else str(p)],
        ),
        watched = watched,
    )

def _orderedset_standalone_build_test_impl(ctx):
    """Without a SwiftPM model OrderedSet, the pinned archive builds `OrderedSet` as a swift_library."""
    env = unittest.begin(ctx)
    asserts.equals(
        env,
        "https://github.com/Weebly/OrderedSet/archive/refs/tags/v6.0.3.tar.gz",
        ORDEREDSET_URL,
    )
    asserts.equals(env, 64, len(ORDEREDSET_SHA256))
    asserts.equals(env, "OrderedSet-6.0.3", ORDEREDSET_STRIP_PREFIX)

    build = orderedset_build_content("")
    asserts.true(env, "swift_library(" in build, build)
    asserts.true(env, 'name = "OrderedSet"' in build, build)
    asserts.true(env, 'srcs = ["Sources/OrderedSet.swift"]' in build, build)
    asserts.true(env, 'module_name = "OrderedSet"' in build, build)
    asserts.true(env, '"-swift-version", "5"' in build, build)
    asserts.false(env, "alias(" in build, build)
    return unittest.end(env)

orderedset_standalone_build_test = unittest.make(_orderedset_standalone_build_test_impl)

def _orderedset_swiftpm_dedup_build_test_impl(ctx):
    """When swiftpm_model already provides OrderedSet, the repo aliases it to avoid duplicate linking."""
    env = unittest.begin(ctx)
    build = orderedset_build_content("swift_orderedset_deadbeef")
    asserts.true(env, "alias(" in build, build)
    asserts.true(env, 'name = "OrderedSet"' in build, build)
    asserts.true(env, 'actual = "@swift_orderedset_deadbeef//:OrderedSet"' in build, build)
    asserts.false(env, "swift_library(" in build, build)
    return unittest.end(env)

orderedset_swiftpm_dedup_build_test = unittest.make(_orderedset_swiftpm_dedup_build_test_impl)

def _overlay_precedence_user_wins_test_impl(ctx):
    """User `flutter.plugin_overlays` overrides bundled `ext/flutter_inappwebview_ios/1/`."""
    env = unittest.begin(ctx)
    anchors = {
        "//user_overlays:BUILD.bazel": "/workspace/user_overlays/BUILD.bazel",
        "@rules_flutter//ext:BUILD.bazel": "/ext_repo/ext/BUILD.bazel",
    }
    builtin_tpl = (
        'flutter_plugin(name = "{PKG}", language_version = "{LANGUAGE_VERSION}", ' +
        "deps = [\n        {DEPS}\n    ]) # builtin"
    )
    user_tpl = (
        'flutter_plugin(name = "{PKG}", language_version = "{LANGUAGE_VERSION}", ' +
        "deps = [\n        {DEPS}\n    ]) # user_override"
    )

    # Without user template, built-in ext/ wins.
    roots = spoke_overlay_roots(hub_overlay_roots(["//user_overlays:BUILD.bazel"], [], True))
    asserts.equals(env, ["//user_overlays:BUILD.bazel", "@rules_flutter//ext:BUILD.bazel"], roots)
    mock_builtin = _make_mock_overlay_ctx(
        {"/ext_repo/ext/flutter_inappwebview_ios/1/BUILD.bazel.tpl": builtin_tpl},
        anchors,
    )
    rendered_builtin = resolve_overlay_roots(
        mock_builtin.ctx,
        roots,
        "flutter_inappwebview_ios",
        "1.1.2",
        "3.5",
        ["@deps//:flutter"],
    )
    asserts.true(env, "# builtin" in rendered_builtin, rendered_builtin)
    asserts.true(
        env,
        "/workspace/user_overlays/flutter_inappwebview_ios/1/BUILD.bazel.tpl" in mock_builtin.watched,
        mock_builtin.watched,
    )

    # With user template present, user overlay wins over built-in ext/.
    mock_user = _make_mock_overlay_ctx(
        {
            "/ext_repo/ext/flutter_inappwebview_ios/1/BUILD.bazel.tpl": builtin_tpl,
            "/workspace/user_overlays/flutter_inappwebview_ios/1/BUILD.bazel.tpl": user_tpl,
        },
        anchors,
    )
    rendered_user = resolve_overlay_roots(
        mock_user.ctx,
        roots,
        "flutter_inappwebview_ios",
        "1.1.2",
        "3.5",
        ["@deps//:flutter"],
    )
    asserts.true(env, "# user_override" in rendered_user, rendered_user)
    asserts.false(env, "# builtin" in rendered_user, rendered_user)
    return unittest.end(env)

overlay_precedence_user_wins_test = unittest.make(_overlay_precedence_user_wins_test_impl)

def _fake_app_impl(ctx):
    info = ctx.attr.plugin[FlutterInfo]
    return [
        FlutterApplicationInfo(
            aot_strip = False,
            apple_plugin_libraries = info.apple_plugin_libraries,
        ),
    ]

_fake_app = rule(
    implementation = _fake_app_impl,
    attrs = {"plugin": attr.label(mandatory = True, providers = [FlutterInfo])},
)

def _storyboard_compiled_in_app_test_impl(ctx):
    env = analysistest.begin(ctx)
    actions = analysistest.target_actions(env)
    compile_actions = [a for a in actions if a.mnemonic == "StoryboardCompile"]
    link_actions = [a for a in actions if a.mnemonic == "StoryboardLink"]
    asserts.equals(env, 1, len(compile_actions), "expected 1 StoryboardCompile action")
    asserts.equals(env, 1, len(link_actions), "expected 1 StoryboardLink action")
    compile_argv = [str(x) for x in compile_actions[0].argv]
    asserts.true(
        env,
        "--module" in compile_argv and "flutter_inappwebview_ios" in compile_argv,
        "StoryboardCompile must pass --module flutter_inappwebview_ios: %s" % compile_argv,
    )
    link_outs = [f.short_path for f in link_actions[0].outputs.to_list()]
    asserts.true(
        env,
        any(["storyboards/flutter_inappwebview_ios" in p for p in link_outs]),
        "StoryboardLink must place compiled storyboard in app bundle root: %s" % link_outs,
    )
    asserts.false(
        env,
        any([".bundle/" in p for p in link_outs]),
        "StoryboardLink must not nest storyboard inside a .bundle: %s" % link_outs,
    )
    return analysistest.end(env)

_storyboard_compiled_in_app_test = analysistest.make(
    _storyboard_compiled_in_app_test_impl,
    config_settings = _ios_config_settings(),
)

def _storyboard_not_in_compile_inputs_test_impl(ctx):
    env = analysistest.begin(ctx)
    compiles = [a for a in analysistest.target_actions(env) if a.mnemonic in ("SwiftCompile", "ObjcCompile")]
    asserts.true(env, len(compiles) >= 1, "expected %s compile actions" % ctx.attr.expected_mnemonic)
    for action in compiles:
        for file in action.inputs.to_list():
            asserts.false(
                env,
                file.short_path.endswith(".storyboard"),
                "%s unexpectedly takes storyboard input %s" % (action.mnemonic, file.short_path),
            )
    return analysistest.end(env)

_storyboard_not_in_compile_inputs_test = analysistest.make(
    _storyboard_not_in_compile_inputs_test_impl,
    attrs = {"expected_mnemonic": attr.string()},
    config_settings = _ios_config_settings(),
)

def _empty_apple_libs_test_impl(ctx):
    env = analysistest.begin(ctx)
    info = analysistest.target_under_test(env)[FlutterInfo]
    asserts.equals(env, [], info.apple_plugin_libraries.to_list())
    return analysistest.end(env)

_plugins_from_model_suppresses_test = analysistest.make(
    _empty_apple_libs_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:ios_arm64")),
        str(Label("//flutter/private/settings:plugins_from_model")): True,
    },
)

_linux_skips_apple_libs_test = analysistest.make(
    _empty_apple_libs_test_impl,
    config_settings = {
        "//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64")),
        str(Label("//flutter/private/settings:plugins_from_model")): False,
    },
)

def flutter_inappwebview_overlay_test_suite(name):
    """Declares unit and analysis tests for the `flutter_inappwebview_ios` overlay and `OrderedSet`.

    Args:
        name: Test suite name prefix.
    """
    small_unittest_suite(
        name + "_unit",
        orderedset_standalone_build_test,
        orderedset_swiftpm_dedup_build_test,
        overlay_precedence_user_wins_test,
    )

    write_file(
        name = name + "_orderedset_src",
        out = name + "_OrderedSet.swift",
        content = ["public struct OrderedSet<T: Hashable> { public init() {} }"],
        tags = ["manual"],
    )
    swift_library(
        name = name + "_orderedset",
        srcs = [":" + name + "_orderedset_src"],
        module_name = "OrderedSet",
        tags = ["manual"],
    )
    write_file(
        name = name + "_plugin_h",
        out = name + "_InAppWebViewFlutterPlugin.h",
        content = ["#import <Flutter/Flutter.h>", "@interface InAppWebViewFlutterPlugin : NSObject<FlutterPlugin>", "@end"],
        tags = ["manual"],
    )
    write_file(
        name = name + "_plugin_m",
        out = name + "_InAppWebViewFlutterPlugin.m",
        content = [
            '#import "' + name + '_InAppWebViewFlutterPlugin.h"',
            '#import "flutter_inappwebview_ios-Swift.h"',
            "@implementation InAppWebViewFlutterPlugin",
            "+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar>*)registrar { [SwiftFlutterPlugin registerWithRegistrar:registrar]; }",
            "@end",
        ],
        tags = ["manual"],
    )
    write_file(
        name = name + "_plugin_swift",
        out = name + "_SwiftFlutterPlugin.swift",
        content = [
            "import Flutter",
            "import UIKit",
            "import OrderedSet",
            "public class SwiftFlutterPlugin: NSObject, FlutterPlugin {",
            "  public static func register(with registrar: FlutterPluginRegistrar) {}",
            "  func bundle() -> Bundle { Bundle(for: InAppWebViewFlutterPlugin.self) }",
            "}",
        ],
        tags = ["manual"],
    )
    write_file(
        name = name + "_bridging_h",
        out = name + "_flutter_inappwebview_ios-Bridging-Header.h",
        content = ['#import "' + name + '_InAppWebViewFlutterPlugin.h"'],
        tags = ["manual"],
    )
    flutter_apple_plugin_library(
        name = name + "_plugin_apple_ios",
        srcs = [
            ":" + name + "_SwiftFlutterPlugin.swift",
            ":" + name + "_InAppWebViewFlutterPlugin.m",
            ":" + name + "_InAppWebViewFlutterPlugin.h",
            ":" + name + "_flutter_inappwebview_ios-Bridging-Header.h",
        ],
        data = ["//flutter/tests/swiftpm_resources_fixture:Main.storyboard"],
        includes = ["."],
        module_name = "flutter_inappwebview_ios",
        platform = "ios",
        sdk_frameworks = ["AVFoundation", "AuthenticationServices", "CoreGraphics", "SafariServices", "UIKit", "WebKit"],
        tags = ["manual"],
        deps = [":" + name + "_orderedset"],
    )
    flutter_apple_plugin_resources(
        name = name + "_plugin_apple_resources",
        lib = ":" + name + "_plugin_apple_ios",
        tags = ["manual"],
        target_compatible_with = ["@platforms//os:ios"],
    )
    flutter_plugin(
        name = name + "_plugin",
        apple_libs = select({
            "@platforms//os:ios": [":" + name + "_plugin_apple_ios"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        ios_libs = select({
            "@platforms//os:ios": [":" + name + "_plugin_apple_resources"],
            "//flutter/private/settings:plugins_from_model_on": [],
            "//conditions:default": [],
        }),
        package_name = "flutter_inappwebview_ios",
        plugin_platforms_json = "{\"__implements__\":\"flutter_inappwebview\",\"ios\":{\"dartPluginClass\":\"IOSInAppWebViewPlatform\",\"pluginClass\":\"InAppWebViewFlutterPlugin\"}}",
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_app",
        plugin = ":" + name + "_plugin",
        tags = ["manual"],
    )
    flutter_apple_plugins_aggregator(
        name = name + "_aggregator",
        application = ":" + name + "_app",
        platform = "ios",
        tags = ["manual"],
    )
    ios_application(
        name = name + "_ios_app",
        bundle_id = "com.example.inappwebview.test",
        families = ["iphone"],
        infoplists = ["@rules_flutter//flutter/private/runners/ios:Info.plist"],
        minimum_os_version = "15.0",
        tags = ["manual"],
        deps = [":" + name + "_aggregator"],
    )

    _storyboard_compiled_in_app_test(
        name = name + "_storyboard_compiled_test",
        size = "small",
        target_under_test = ":" + name + "_ios_app",
    )
    _storyboard_not_in_compile_inputs_test(
        name = name + "_storyboard_not_in_swift_inputs_test",
        size = "small",
        expected_mnemonic = "SwiftCompile",
        target_under_test = ":_" + name + "_plugin_apple_ios__swift",
    )
    _storyboard_not_in_compile_inputs_test(
        name = name + "_storyboard_not_in_objc_inputs_test",
        size = "small",
        expected_mnemonic = "ObjcCompile",
        target_under_test = ":_" + name + "_plugin_apple_ios__objc",
    )
    _plugins_from_model_suppresses_test(
        name = name + "_plugins_from_model_suppresses_test",
        size = "small",
        target_under_test = ":" + name + "_plugin",
    )
    _linux_skips_apple_libs_test(
        name = name + "_linux_skips_apple_libs_test",
        size = "small",
        target_under_test = ":" + name + "_plugin",
    )

    native.test_suite(
        name = name,
        tests = [
            ":" + name + "_unit",
            ":" + name + "_storyboard_compiled_test",
            ":" + name + "_storyboard_not_in_swift_inputs_test",
            ":" + name + "_storyboard_not_in_objc_inputs_test",
            ":" + name + "_plugins_from_model_suppresses_test",
            ":" + name + "_linux_skips_apple_libs_test",
        ],
    )
