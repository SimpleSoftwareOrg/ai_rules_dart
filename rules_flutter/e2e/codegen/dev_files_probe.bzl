"""Probe rule applying `flutter_dev_files` to a `flutter_application`."""

load("@rules_flutter//flutter:dev_files.bzl", "flutter_dev_files")

def _dev_files_probe_impl(ctx):
    groups = ctx.attr.dep[OutputGroupInfo]
    return [
        DefaultInfo(files = depset(transitive = [
            groups.flutter_stock_dev,
            groups.flutter_stock_dev_generated,
        ])),
    ]

dev_files_probe = rule(
    implementation = _dev_files_probe_impl,
    attrs = {
        "dep": attr.label(
            aspects = [flutter_dev_files],
            mandatory = True,
        ),
    },
    doc = "Materializes `flutter_stock_dev` and `flutter_stock_dev_generated` outputs of `dep`.",
)
