"""Runs a shell script with the runfiles of test targets."""

def _check_part_impl(ctx):
    out = ctx.actions.declare_file(ctx.label.name + ".run")
    ctx.actions.symlink(
        output = out,
        target_file = ctx.file.script,
        is_executable = True,
    )
    rf = ctx.runfiles(files = [ctx.file.script])
    for t in ctx.attr.tests:
        rf = rf.merge(t[DefaultInfo].default_runfiles)
    return [
        DefaultInfo(
            executable = out,
            runfiles = rf,
        ),
    ]

check_part = rule(
    implementation = _check_part_impl,
    attrs = {
        "script": attr.label(allow_single_file = True, mandatory = True),
        "tests": attr.label_list(mandatory = True),
    },
    executable = True,
    test = False,
    doc = "Runs `script` with the merged default runfiles of `tests`.",
)
