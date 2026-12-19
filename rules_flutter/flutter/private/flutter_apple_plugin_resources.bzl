"""The resource bundles of an Apple plugin library, handed over as a target of their own.

`apple_resource_aspect` of rules_apple collects what a library reaches in `data` (a SwiftPM
target's `<Package>_<Target>.bundle`) into an `AppleResourceInfo`, and it requires an Apple
toolchain. `flutter_plugin` must analyze on Linux too, so it does not run the aspect itself: the
spoke writes this rule beside a device library that comes from a `swiftpm_model.json` package, and
lists it in the plugin's `macos_libs`/`ios_libs` under the Apple platform's condition, where Apple
code builds anyway. It carries the `AppleResourceInfo` and an empty `CcInfo`, nothing else.
"""

load("@rules_apple//apple:providers.bzl", "AppleFrameworkImportInfo", "AppleResourceInfo")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal/aspects:framework_provider_aspect.bzl", "framework_provider_aspect")

# buildifier: disable=bzl-visibility
load("@rules_apple//apple/internal/aspects:resource_aspect.bzl", "apple_resource_aspect")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

visibility("public")

def _flutter_apple_plugin_resources_impl(ctx):
    providers = [CcInfo()]
    if AppleResourceInfo in ctx.attr.lib:
        providers.append(ctx.attr.lib[AppleResourceInfo])
    if AppleFrameworkImportInfo in ctx.attr.lib:
        providers.append(ctx.attr.lib[AppleFrameworkImportInfo])
    return providers

flutter_apple_plugin_resources = rule(
    implementation = _flutter_apple_plugin_resources_impl,
    attrs = {
        "checks": attr.label_list(
            doc = "Analysis-time checks attached to this plugin's resources.",
        ),
        "lib": attr.label(
            doc = "The Apple plugin library whose resource bundles and dynamic framework imports are handed over.",
            mandatory = True,
            aspects = [apple_resource_aspect, framework_provider_aspect],
        ),
    },
    doc = "Hands the `AppleResourceInfo` and `AppleFrameworkImportInfo` of an Apple plugin library to `flutter_plugin`.",
)
