"""Marks an iOS plugin spoke that ships a `Package.swift` without `swiftpm_model`."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

visibility("public")

FlutterIosSwiftpmNoticeInfo = provider(
    doc = "Identifies a `flutter.pub` hub and plugin whose iOS `Package.swift` is read without `swiftpm_model`.",
    fields = {
        "hub_name": "str: The `flutter.pub` hub name.",
        "plugin": "str: The pub plugin package name.",
    },
)

def _flutter_ios_swiftpm_notice_impl(ctx):
    return [
        CcInfo(),
        FlutterIosSwiftpmNoticeInfo(
            hub_name = ctx.attr.hub_name,
            plugin = ctx.attr.plugin,
        ),
    ]

# rule_test_coverage: no-actions
flutter_ios_swiftpm_notice = rule(
    implementation = _flutter_ios_swiftpm_notice_impl,
    attrs = {
        "hub_name": attr.string(
            doc = "The `flutter.pub` hub name.",
            mandatory = True,
        ),
        "plugin": attr.string(
            doc = "The pub plugin package name.",
            mandatory = True,
        ),
    },
    provides = [CcInfo, FlutterIosSwiftpmNoticeInfo],
    doc = "Carries an iOS plugin's missing-`swiftpm_model` notice to `flutter_apple_plugins_aggregator`.",
)
