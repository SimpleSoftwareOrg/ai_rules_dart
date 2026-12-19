# Bazel-native overlay for `package:flutter_inappwebview_ios` 1.x.
#
# `flutter_inappwebview_ios` ships a podspec with a storyboard
# (`Storyboards/**/*.storyboard`), a privacy manifest
# (`Resources/PrivacyInfo.xcprivacy`), mixed Objective-C + Swift sources, and
# an external dependency on `OrderedSet ~> 6.0.3`, with no `Package.swift`.
# Because the podspec declares storyboard resources, the generated spoke
# refuses iOS builds unless replaced by an overlay.
#
# In `InAppBrowserManager.swift`, the plugin loads `WebView.storyboard` from
# `Bundle(for: InAppWebViewFlutterPlugin.self)`. Because Bazel links the
# plugin statically into the app binary, that bundle is the main app bundle,
# so `WebView.storyboard` is passed via `data` on the `swift_library` (which
# compiles it with `ibtool` via `rules_apple` and places `WebView.storyboardc`
# at the app bundle root) and propagated through `flutter_apple_plugin_resources`.
#
# Placeholders (HUB_NAME, PKG, VERSION, LANGUAGE_VERSION, DEPS — written in
# braces below, and deliberately not in this comment, because substitution
# rewrites comment text too) are injected by `flutter_pub_package`'s
# `_resolve_overlay`. The overlay sits under `1/`, so any 1.x release
# routes here.

load("@bazel_skylib//rules:write_file.bzl", "write_file")
load("@rules_flutter//flutter:defs.bzl", "flutter_plugin")
load("@rules_flutter//flutter:macos.bzl", "flutter_apple_plugin_library")
load("@rules_flutter//flutter/private:flutter_apple_plugin_resources.bzl", "flutter_apple_plugin_resources")

flutter_plugin(
    name = "{PKG}",
    srcs = glob(
        ["lib/**/*.dart"],
        allow_empty = True,
    ),
    apple_libs = select({
        "@platforms//os:ios": [":{PKG}_apple_ios"],
        "@rules_flutter//flutter/private/settings:plugins_from_model_on": [],
        "//conditions:default": [],
    }),
    apple_privacy_files = select({
        "@platforms//os:ios": glob(
            ["ios/Resources/PrivacyInfo.xcprivacy"],
            allow_empty = True,
        ),
        "@rules_flutter//flutter/private/settings:plugins_from_model_on": [],
        "//conditions:default": [],
    }),
    # The files the asset tool reads: the pubspec, and the licence NOTICES collects.
    data = glob(
        ["pubspec.yaml", "LICENSE*", "NOTICES"],
        allow_empty = True,
    ),
    ios_libs = select({
        "@platforms//os:ios": [":_{PKG}_apple_resources"],
        "@rules_flutter//flutter/private/settings:plugins_from_model_on": [],
        "//conditions:default": [],
    }),
    language_version = "{LANGUAGE_VERSION}",
    package_name = "{PKG}",
    plugin_platforms_json = "{\"__implements__\":\"flutter_inappwebview\",\"ios\":{\"dartPluginClass\":\"IOSInAppWebViewPlatform\",\"pluginClass\":\"InAppWebViewFlutterPlugin\"}}",
    resources = glob(
        ["lib/**"],
        exclude = ["lib/**/*.dart"],
        allow_empty = True,
    ),
    visibility = ["//visibility:public"],
    deps = [
        {DEPS}
    ],
)

# Exposes Objective-C `InAppWebViewFlutterPlugin` to `InAppBrowserManager.swift`
# without requiring a Swift `import` statement (CocoaPods uses an implicit
# umbrella header for the mixed pod target).
write_file(
    name = "_{PKG}_bridging_header",
    out = "{PKG}-Bridging-Header.h",
    content = [
        "#import \"InAppWebViewFlutterPlugin.h\"",
    ],
    tags = ["manual"],
    visibility = ["//visibility:private"],
)

flutter_apple_plugin_library(
    name = "{PKG}_apple_ios",
    srcs = glob(
        [
            "ios/Classes/**/*.swift",
            "ios/Classes/**/*.m",
            "ios/Classes/**/*.mm",
            "ios/Classes/**/*.h",
        ],
        allow_empty = True,
        exclude = [
            "ios/Classes/**/test/**",
            "ios/Classes/**/example/**",
        ],
    ) + [":{PKG}-Bridging-Header.h"],
    data = glob(
        ["ios/Storyboards/**/*.storyboard"],
        allow_empty = True,
    ),
    includes = ["ios/Classes"],
    module_name = "{PKG}",
    platform = "ios",
    sdk_frameworks = [
        "AVFoundation",
        "AuthenticationServices",
        "CoreGraphics",
        "SafariServices",
        "UIKit",
        "WebKit",
    ],
    visibility = ["//visibility:public"],
    deps = ["@flutter_orderedset//:OrderedSet"],
)

flutter_apple_plugin_resources(
    name = "_{PKG}_apple_resources",
    lib = ":{PKG}_apple_ios",
    tags = ["manual"],
    target_compatible_with = ["@platforms//os:ios"],
    visibility = ["//visibility:private"],
)
