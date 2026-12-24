"""Marks a macOS plugin spoke whose sources import a CocoaPods pod that nothing provides."""

load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

visibility("public")

FlutterMacosMissingPodsInfo = provider(
    doc = "Names a plugin whose macOS sources import a pod that nothing in the build provides.",
    fields = {
        "plugin": "str: The pub plugin package name.",
        "pods": "list[str]: The pods the plugin's macOS podspec depends on.",
    },
)

def macos_missing_pods_error(missing):
    """The failure of a macOS app that links plugins whose pods nothing provides.

    Args:
        missing: `FlutterMacosMissingPodsInfo` values of the plugins the app links.

    Returns:
        The message, one paragraph per plugin, or None when `missing` is empty.
    """
    messages = {}
    for info in missing:
        messages[info.plugin] = (
            "Flutter plugin {plugin}: its macOS sources need {what} {pods}, which nothing " +
            "provides: rules_flutter builds no CocoaPods pods for macOS. Build {them} in Bazel, then " +
            "name the target in `flutter.pub(apple_plugin_deps = {{{plugin}: \"<label>\"}})`, or " +
            "replace the plugin's BUILD file with an overlay, `{name}/BUILD.bazel.tpl` under a root of " +
            "`flutter.plugin_overlays`, that lists the target in `deps`. An app that does without " +
            "the plugin on macOS names it in `exclude_plugins`, and one whose runner links the " +
            "plugin itself in `runner_provided_plugins`. See docs/plugin-support.md, \"macOS\"."
        ).format(
            name = info.plugin,
            plugin = json.encode(info.plugin),
            pods = ", ".join(info.pods),
            them = "it" if len(info.pods) == 1 else "them",
            what = "the pod" if len(info.pods) == 1 else "the pods",
        )
    return "\n".join([messages[plugin] for plugin in sorted(messages)]) or None

def _flutter_macos_missing_pods_impl(ctx):
    return [
        CcInfo(),
        FlutterMacosMissingPodsInfo(
            plugin = ctx.attr.plugin,
            pods = ctx.attr.pods,
        ),
    ]

# rule_test_coverage: no-actions
flutter_macos_missing_pods = rule(
    implementation = _flutter_macos_missing_pods_impl,
    attrs = {
        "plugin": attr.string(
            doc = "The pub plugin package name.",
            mandatory = True,
        ),
        "pods": attr.string_list(
            doc = "The pods the plugin's macOS podspec depends on.",
            mandatory = True,
        ),
    },
    provides = [CcInfo, FlutterMacosMissingPodsInfo],
    doc = "Carries a macOS plugin's missing pods to `flutter_apple_plugins_aggregator`, which fails " +
          "unless the app leaves the plugin's library out.",
)
