"""A test that runs a `flutter_test` with `--debug`, as `bazel run` does, and drives its VM service."""

load("@rules_dart//dart:utils.bzl", "runfiles_path")

visibility(["//flutter/tests/..."])

def _debug_run_test_impl(ctx):
    is_windows = ctx.target_platform_has_constraint(
        ctx.attr._windows_constraint[platform_common.ConstraintValueInfo],
    )
    out = ctx.actions.declare_file(ctx.label.name + (".exe" if is_windows else ""))
    driver = ctx.attr.driver[DefaultInfo]
    test = ctx.attr.test[DefaultInfo]
    ctx.actions.symlink(
        output = out,
        target_file = driver.files_to_run.executable,
        is_executable = True,
    )

    # The driver hands its environment on, so the test finds its own variables there.
    env = ctx.attr.test[RunEnvironmentInfo].environment | {
        "DEBUG_RUN_TEST": runfiles_path(test.files_to_run.executable, ctx.workspace_name),
    }
    return [
        DefaultInfo(
            executable = out,
            runfiles = driver.default_runfiles.merge(test.default_runfiles),
        ),
        RunEnvironmentInfo(environment = env),
    ]

debug_run_test = rule(
    implementation = _debug_run_test_impl,
    attrs = {
        "driver": attr.label(
            doc = "The binary that starts `test` and talks to its VM service.",
            mandatory = True,
            executable = True,
            cfg = "target",
        ),
        "test": attr.label(
            doc = "The `flutter_test` to run with `--debug`.",
            mandatory = True,
            providers = [RunEnvironmentInfo],
        ),
        "_windows_constraint": attr.label(
            default = Label("@platforms//os:windows"),
        ),
    },
    test = True,
    doc = "Starts `test` with `--debug` through `driver`, whose exit code is the result.",
)
