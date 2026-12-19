"""Tiny rule exposing `@flutter_plugins//:plugins.json` inside a `flutter.pub` hub."""

# Loaded by generated `@<hub>/flutter/BUILD.bazel` repositories.
visibility("public")

def _flutter_hub_plugins_impl(ctx):
    out = ctx.actions.declare_file(ctx.attr.name)
    ctx.actions.symlink(output = out, target_file = ctx.file.src)
    return [DefaultInfo(files = depset([out]), runfiles = ctx.runfiles(files = [out]))]

flutter_hub_plugins = rule(
    implementation = _flutter_hub_plugins_impl,
    doc = "Exposes the workspace's `plugins.json` under `@<hub>//flutter:plugins.json` for Gazelle.",
    attrs = {
        "src": attr.label(
            mandatory = True,
            allow_single_file = [".json"],
            doc = "The generated `@flutter_plugins//:plugins.json` file.",
        ),
    },
)
