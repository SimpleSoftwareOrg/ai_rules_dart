"""Probe rule applying `flutter_dev_files` to a `flutter_application` or `flutter_web_bundle`."""

# buildifier: disable=bzl-visibility - e2e probe inspects the internal dev-loop aspect directly.
load("@rules_flutter//flutter/internal:dev_files.bzl", "flutter_dev_files")

def _dev_files_probe_impl(ctx):
    groups = ctx.attr.dep[OutputGroupInfo]
    depsets = [
        groups.flutter_stock_dev,
        groups.flutter_stock_dev_generated,
    ]
    if ctx.attr.include_seed:
        seed = getattr(groups, "flutter_stock_dev_seed", None)
        if seed != None:
            depsets.append(seed)
    return [
        DefaultInfo(files = depset(transitive = depsets)),
    ]

dev_files_probe = rule(
    implementation = _dev_files_probe_impl,
    attrs = {
        "dep": attr.label(
            aspects = [flutter_dev_files],
            mandatory = True,
        ),
        "include_seed": attr.bool(default = False),
    },
    doc = "Materializes `flutter_stock_dev` and `flutter_stock_dev_generated` outputs of `dep`.",
)
