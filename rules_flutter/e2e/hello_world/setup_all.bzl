"""What it takes to run a `flutter_test` target from another test: its executable, its environment and its runfiles."""

def _flutter_test_launch_impl(ctx):
    target = ctx.attr.test
    launch = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(launch, json.encode({
        "executable": ctx.workspace_name + "/" + target[DefaultInfo].files_to_run.executable.short_path,
        "environment": target[RunEnvironmentInfo].environment,
    }))
    runfiles = ctx.runfiles([launch]).merge(target[DefaultInfo].default_runfiles)
    return [DefaultInfo(files = depset([launch]), runfiles = runfiles)]

flutter_test_launch = rule(
    implementation = _flutter_test_launch_impl,
    attrs = {"test": attr.label(mandatory = True)},
)
