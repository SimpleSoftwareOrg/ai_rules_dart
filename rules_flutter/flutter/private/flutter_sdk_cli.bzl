"""`@rules_flutter//flutter:flutter` — runnable stock `flutter` CLI of the pinned version."""

load("@rules_dart//dart:utils.bzl", "runfiles_path")

visibility(["//flutter/..."])

def _flutter_sdk_cli_impl(ctx):
    tool = ctx.attr._tool
    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    executable = ctx.actions.declare_file(ctx.label.name + (".exe" if is_windows else ""))
    ctx.actions.symlink(
        output = executable,
        target_file = tool[DefaultInfo].files_to_run.executable,
        is_executable = True,
    )

    runfiles = ctx.runfiles(files = [ctx.file.cli_info]).merge(tool[DefaultInfo].default_runfiles)
    env = {
        "FLUTTER_CLI_INFO": runfiles_path(ctx.file.cli_info, ctx.workspace_name),
    }
    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        RunEnvironmentInfo(environment = env),
    ]

flutter_sdk_cli = rule(
    implementation = _flutter_sdk_cli_impl,
    executable = True,
    attrs = {
        "cli_info": attr.label(
            doc = "JSON metadata naming the pinned Flutter release and official SDK archives.",
            default = Label("@flutter_cli_sdk//:cli_info.json"),
            allow_single_file = True,
        ),
        "_tool": attr.label(
            doc = "Launcher binary symlinked as `@rules_flutter//flutter:flutter`.",
            default = Label("//flutter/private/tools:flutter_cli_runner"),
            executable = True,
            cfg = "exec",
        ),
        "_windows_constraint": attr.label(
            doc = "Windows platform constraint value, selecting the `.exe` launcher output.",
            default = "@platforms//os:windows",
        ),
    },
    doc = "Runs the stock `flutter` CLI matching the pinned Flutter release, " +
          "downloading and verifying the official archive on first `bazel run`.",
)
