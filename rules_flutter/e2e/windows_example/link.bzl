"""A rule whose output is a link to its input."""

def _link_impl(ctx):
    ctx.actions.symlink(output = ctx.outputs.out, target_file = ctx.file.src)
    return [DefaultInfo(files = depset([ctx.outputs.out]))]

link = rule(
    implementation = _link_impl,
    doc = "Links `out` to `src` with a Bazel symlink action.",
    attrs = {
        "out": attr.output(
            doc = "The link.",
            mandatory = True,
        ),
        "src": attr.label(
            doc = "The file the link names.",
            allow_single_file = True,
            mandatory = True,
        ),
    },
)
