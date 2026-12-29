"""Tests for the failure of a macOS app whose plugin imports a pod nothing provides (#693)."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:defs.bzl", "flutter_plugin")
load("//flutter:providers.bzl", "FlutterApplicationInfo", "FlutterInfo")
load("//flutter/private:flutter_apple_plugins_aggregator.bzl", "flutter_apple_plugins_aggregator")
load("//flutter/private:flutter_macos_missing_pods.bzl", "flutter_macos_missing_pods", "macos_missing_pods_error")
load("//flutter/private:flutter_pub_apple.bzl", "apple_plugin_targets", "plugin_apple_libs_arg")
load("//flutter/private:flutter_pub_apple_local.bzl", "apply_apple_native_deps")
load("//flutter/private:flutter_pub_apple_pods.bzl", "macos_imported_pods")
load("//flutter/tests:test_suite.bzl", "small_unittest_suite")

visibility("private")

_PODSPEC = """\
Pod::Spec.new do |s|
  s.name = 'hotkey_mac'
  s.dependency 'FlutterMacOS'
  s.dependency 'HotKey'
end
"""

def _imported_pods_test_impl(ctx):
    env = unittest.begin(ctx)

    def check(expected, pods, text, others = {}):
        sources = dict(others)
        sources["macos/Classes/Plugin." + ("m" if "#import" in text or "@import" in text else "swift")] = text
        asserts.equals(env, expected, macos_imported_pods("hotkey", pods, sources), text)

    # The forms of an import, of published plugins.
    check(["HotKey"], ["HotKey"], "import Cocoa\nimport HotKey\n")
    check(["HotKey"], ["HotKey"], "@_exported import class HotKey.Key\n")
    check(["HotKey"], ["HotKey"], "@import HotKey;\n")
    check(["FMDB/SQLCipher"], ["FMDB/SQLCipher", "SQLCipher"], "#import <FMDB/FMDB.h>\n#import <sqlite3.h>\n")
    check(["onnxruntime-objc"], ["onnxruntime-objc"], "#import <onnxruntime_objc/ort_value.h>\n")
    check(["Firebase/Auth"], ["Firebase/Auth"], "import FirebaseAuth\n")

    # A pod that only Dart opens, and a comment.
    check([], ["ObjectBox"], "import Cocoa\nimport FlutterMacOS\n")
    check([], ["HotKey"], "// import HotKey\n/*\nimport HotKey\n*/\nlet important = 1\n")

    # Text that is no code: a comment that opens after code, Swift's nested ones, strings.
    check([], ["HotKey"], "let a = 1 /* the old way:\nimport HotKey\n*/\n")
    check([], ["HotKey"], "/* off\n/* why */\nimport HotKey\n*/\n")
    check([], ["HotKey"], "/* a */ /* b\nimport HotKey\n*/ /* c\nimport HotKey\n*/\n")
    check([], ["HotKey"], "let s = \"\"\"\nimport HotKey\n \\\"\"\"\nimport HotKey\n\"\"\"\n")
    check([], ["HotKey"], "let s = #\"\"\"\n\"\"\"\nimport HotKey\n\"\"\"#\n")
    check([], ["HotKey"], "// \\\n#import <HotKey/HotKey.h>\n")
    check([], ["HotKey"], "#import <x.h> /* off\r\n#import <HotKey/HotKey.h>\r\n*/\r\n")

    # Code beside such text.
    check(["HotKey"], ["HotKey"], "/* a /* b */ c */ import HotKey // d\n")
    check(["HotKey"], ["HotKey"], "let s = \"/*\" + \"\\\"/*\"\nlet t = \"\"\"\n/*\n\"\"\"\nimport HotKey\n")
    check(["HotKey"], ["HotKey"], "/* /* */\n#define Q '\"'\n#define R '\\\"' /* \" */\n#import \"HotKey/HotKey.h\"\n")

    # The macOS SDK has the module too, the plugin ships the header, or it is the plugin's own.
    check([], ["sqlite3", "sqlite3/fts5"], "import SQLite3\n")
    check([], ["HotKey"], "#import <hotkey/hotkey-Swift.h>\n")
    check([], ["FMDB"], "#import <FMDB/FMDB.h>\n", {"macos/Classes/FMDB/FMDB.h": ""})

    # The branch macOS compiles.
    check(["FMDB"], ["FMDB"], "#if TARGET_OS_IPHONE\n#import <x/x.h>\n#else\n#import <FMDB/FMDB.h>\n#endif\n")
    check([], ["FMDB"], "#if TARGET_OS_IPHONE\n#import <FMDB/FMDB.h>\n#endif\n")
    check([], ["HotKey"], "#if os(iOS)\nimport HotKey\n#elseif os(macOS)\nimport Cocoa\n#else\nimport HotKey\n#endif\n")

    # A plugin that compiles without the pod, and a condition the scan cannot judge.
    check([], ["HotKey"], "#if canImport(HotKey)\nimport HotKey\n#endif\n")
    check([], ["FMDB"], "#if __has_include(<FMDB/FMDB.h>)\n#import <FMDB/FMDB.h>\n#endif\n")
    check([], ["HotKey"], "#if SOME_FLAG\nimport HotKey\n#else\nimport HotKey\n#endif\n")
    check(["FMDB"], ["FMDB"], "#if __has_include(<FMDB/FMDB.h>)\n#import <FMDB/FMDB.h>\n#else\n#import <fmdb/FMDB.h>\n#endif\n")
    return unittest.end(env)

_imported_pods_test = unittest.make(_imported_pods_test_impl)

def _fake_spoke(files, plugin_native_deps = None):
    """The repository context of a spoke that holds `files`."""
    children = {}
    for path in files:
        parts = path.split("/")
        for i in range(len(parts)):
            children.setdefault("/".join(parts[:i]), {})[parts[i]] = i + 1 < len(parts)

    def _path(rel):
        rel = str(rel)
        return struct(
            basename = rel.rpartition("/")[2],
            exists = rel in files or rel in children,
            is_dir = rel in children,
            readdir = lambda: [
                struct(basename = name, is_dir = is_dir)
                for name, is_dir in children.get(rel, {}).items()
            ],
        )

    return struct(
        attr = struct(
            has_swiftpm_model = False,
            hub_name = "deps",
            ios_native_deps = None,
            package_resolved = None,
            package_sha256 = None,
            plugin_defines = [],
            plugin_native_deps = plugin_native_deps,
            pubspec_lock = None,
            swiftpm_own_macos = "",
        ),
        file = lambda _path, _content: None,
        path = _path,
        read = lambda rel: files[str(rel)],
    )

def _spoke_content(files, srcs = ["macos/Classes"], ios_srcs = [], **kwargs):
    content = (
        'flutter_plugin(\n    name = "hotkey_mac",\n' +
        plugin_apple_libs_arg("hotkey_mac", srcs, ios_srcs) +
        '    visibility = ["//visibility:public"],\n)\n' +
        (apple_plugin_targets("hotkey_mac", srcs, [], "macos") if srcs else "")
    )
    return apply_apple_native_deps(
        _fake_spoke(files, **kwargs),
        "hotkey_mac",
        struct(macos_srcs = srcs, ios_srcs = ios_srcs),
        content,
    )

def _spoke_test_impl(ctx):
    env = unittest.begin(ctx)
    files = {
        "macos/Classes/Plugin.swift": "import HotKey\n",
        "macos/hotkey_mac.podspec": _PODSPEC,
        "pubspec.yaml": "name: hotkey_mac\ndependencies:\n  flutter:\n    sdk: flutter\n",
    }
    missing = _spoke_content(files)
    for part in (
        "\nflutter_macos_missing_pods(",
        'pods = ["HotKey"]',
        '"@platforms//os:macos": [":_hotkey_mac__macos_missing_pods"]',
    ):
        asserts.true(env, part in missing, "%r missing from:\n%s" % (part, missing))
    asserts.false(env, "flutter_apple_plugin_refused" in missing, missing)

    def check_builds(content, why):
        asserts.false(env, "missing_pods" in content, "%s:\n%s" % (why, content))

    check_builds(_spoke_content(files, plugin_native_deps = "@//:hotkey"), "the user supplies the pod")
    check_builds(
        _spoke_content(dict(files, **{"macos/hotkey_mac/Package.swift": """\
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "hotkey_mac",
    products: [.library(name: "hotkey-mac", targets: ["hotkey_mac"])],
    targets: [.target(name: "hotkey_mac")]
)
"""})),
        "SwiftPM is what provides the dependency",
    )
    check_builds(
        _spoke_content(dict(files, **{"pubspec.yaml": files["pubspec.yaml"] + "  HotKey: ^1.0.0\n"})),
        "the pod is another plugin",
    )
    check_builds(
        _spoke_content(dict(files, **{"macos/Classes/Plugin.swift": "import Cocoa\n"})),
        "no source imports the pod",
    )
    check_builds(
        _spoke_content(dict(files, **{
            "macos/Classes/Plugin.swift": "import Cocoa\n",
            "macos/Classes/tool.c": "#include <HotKey/HotKey.h>\n",
        })),
        "the library does not compile the file",
    )
    check_builds(
        _spoke_content({
            "ios/Classes/Plugin.swift": "import HotKey\n",
            "ios/hotkey_mac.podspec": _PODSPEC,
        }, srcs = [], ios_srcs = ["ios/Classes"]),
        "the plugin has no macOS side",
    )
    return unittest.end(env)

_spoke_test = unittest.make(_spoke_test_impl)

def _message_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, None, macos_missing_pods_error([]))
    message = macos_missing_pods_error([
        struct(plugin = "sqflite_sqlcipher", pods = ["FMDB/SQLCipher", "SQLCipher"]),
        struct(plugin = "hotkey_mac", pods = ["HotKey"]),
    ])
    asserts.equals(env, 2, len(message.split("\n")), message)
    for part in (
        'Flutter plugin "hotkey_mac": its macOS sources need the pod HotKey, which nothing provides',
        'Flutter plugin "sqflite_sqlcipher": its macOS sources need the pods FMDB/SQLCipher, SQLCipher,',
        '`flutter.pub(apple_plugin_deps = {"sqflite_sqlcipher": "<label>"})`',
        "`sqflite_sqlcipher/BUILD.bazel.tpl` under a root of `flutter.plugin_overlays`",
    ):
        asserts.true(env, part in message, "%r missing from:\n%s" % (part, message))
    return unittest.end(env)

_message_test = unittest.make(_message_test_impl)

def _fake_app_impl(ctx):
    return [FlutterApplicationInfo(
        aot_strip = False,
        apple_plugin_libraries = ctx.attr.plugin[FlutterInfo].apple_plugin_libraries,
    )]

_fake_app = rule(
    implementation = _fake_app_impl,
    attrs = {"plugin": attr.label(providers = [FlutterInfo])},
)

_MACOS = {
    "//command_line_option:extra_execution_platforms": [str(Label("//flutter/platforms:macos_arm64"))],
    "//command_line_option:platforms": str(Label("//flutter/platforms:macos_arm64")),
    "//command_line_option:xcode_version_config": str(Label("//flutter/tests:ios_test_fake_xcode_config")),
}

def _app_fails_test_impl(ctx):
    env = analysistest.begin(ctx)
    asserts.expect_failure(env, 'Flutter plugin "hotkey_mac": its macOS sources need the pod HotKey')
    asserts.expect_failure(env, 'flutter.pub(apple_plugin_deps = {"hotkey_mac": "<label>"})')
    asserts.expect_failure(env, "flutter.plugin_overlays")
    return analysistest.end(env)

_app_fails_test = analysistest.make(_app_fails_test_impl, config_settings = _MACOS, expect_failure = True)

def _passes_test_impl(ctx):
    env = analysistest.begin(ctx)
    return analysistest.end(env)

_macos_passes_test = analysistest.make(_passes_test_impl, config_settings = _MACOS)

_linux_passes_test = analysistest.make(
    _passes_test_impl,
    config_settings = {"//command_line_option:platforms": str(Label("//flutter/platforms:linux_x64"))},
)

def macos_missing_pods_test_suite(name):
    """Registers the unit and analysis tests.

    Args:
      name: Name prefix for the generated test targets and suite.
    """
    small_unittest_suite(
        name + "_unit",
        _imported_pods_test,
        _message_test,
        _spoke_test,
    )
    flutter_macos_missing_pods(
        name = name + "_missing_pods",
        plugin = "hotkey_mac",
        pods = ["HotKey"],
        tags = ["manual"],
    )
    flutter_plugin(
        name = name + "_plugin",
        macos_libs = select({
            "@platforms//os:macos": [":" + name + "_missing_pods"],
            "//conditions:default": [],
        }),
        package_name = "hotkey_mac",
        platforms = ["linux", "macos"],
        tags = ["manual"],
    )
    _fake_app(
        name = name + "_app",
        plugin = ":" + name + "_plugin",
        tags = ["manual"],
    )
    tests = [":" + name + "_unit"]
    for case, test, left_out in (
        ("app_fails", _app_fails_test, {}),
        ("excluded_passes", _macos_passes_test, {"exclude_plugins": ["hotkey_mac"]}),
        ("runner_provided_passes", _macos_passes_test, {"runner_provided_plugins": ["hotkey_mac"]}),
    ):
        flutter_apple_plugins_aggregator(
            name = name + "_" + case + "_plugins",
            application = ":" + name + "_app",
            platform = "macos",
            tags = ["manual"],
            **left_out
        )
        test(
            name = name + "_" + case + "_test",
            size = "small",
            target_under_test = ":" + name + "_" + case + "_plugins",
        )
        tests.append(":" + name + "_" + case + "_test")
    for case, test in (("plugin_alone", _macos_passes_test), ("linux", _linux_passes_test)):
        test(
            name = name + "_" + case + "_passes_test",
            size = "small",
            target_under_test = ":" + name + "_app",
        )
        tests.append(":" + name + "_" + case + "_passes_test")
    native.test_suite(name = name, tests = tests)
