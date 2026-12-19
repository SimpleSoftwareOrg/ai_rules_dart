"""The build hook output of a library in another configuration (macOS checks)."""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "collect_native_assets")

def _variant_impl(_settings, attr):
    return {
        # Read by Android hook runs only: here it changes the output path
        # (and so the sandbox and every absolute path the hook sees), not
        # what the hook builds.
        "@rules_dart//dart:hook_android_api": attr.android_api,
        # What rules_apple sets for everything below an app.
        "//command_line_option:macos_minimum_os": attr.macos_minimum_os or None,
    }

_variant = transition(
    implementation = _variant_impl,
    inputs = [],
    outputs = [
        "@rules_dart//dart:hook_android_api",
        "//command_line_option:macos_minimum_os",
    ],
)

def _hook_output_impl(ctx):
    dirs = [f for f in collect_native_assets(ctx.attr.deps).to_list() if f.is_directory]
    if len(dirs) != 1:
        fail("%s: expected one build hook output, got %s" % (ctx.label, dirs))

    # Under this target's own name: the output of each configuration has the
    # same runfiles path, so the test would read one of them three times.
    out = ctx.actions.declare_directory(ctx.label.name)
    ctx.actions.symlink(output = out, target_file = dirs[0])
    return [DefaultInfo(files = depset([out]))]

hook_output = rule(
    implementation = _hook_output_impl,
    doc = "The build hook output directory of the one library in `deps`, built in another configuration.",
    attrs = {
        "android_api": attr.int(default = 24),
        "deps": attr.label_list(cfg = _variant),
        "macos_minimum_os": attr.string(),
    },
)
