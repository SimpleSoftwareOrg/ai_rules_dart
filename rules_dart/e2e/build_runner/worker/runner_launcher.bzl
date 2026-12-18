"""Exposes an executable target's launcher and runfiles to tests."""

def _runner_launcher_impl(ctx):
    """Returns a target's executable launcher and the runfiles it needs."""
    target = ctx.attr.target[DefaultInfo]
    launcher = target.files_to_run.executable
    runfiles = target.default_runfiles.merge(ctx.runfiles(files = [launcher]))
    return [DefaultInfo(
        files = depset([launcher]),
        runfiles = runfiles,
    )]

runner_launcher = rule(
    implementation = _runner_launcher_impl,
    attrs = {
        "target": attr.label(
            doc = "The executable target whose `DefaultInfo.executable` to expose.",
            executable = True,
            mandatory = True,
            cfg = "exec",
        ),
    },
    doc = "Exposes an executable target's `DefaultInfo.executable` and runfiles for `$(rlocationpath)`.",
)
