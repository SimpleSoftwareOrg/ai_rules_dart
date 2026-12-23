"""`package:test` of one hub with the runner, and so the suite host, of another."""

load("@rules_dart//dart:providers.bzl", "DartInfo", "DartKernelInfo", "DartTestRunnerInfo")

def _test_with_other_runner_impl(ctx):
    return [
        ctx.attr.library[DefaultInfo],
        ctx.attr.library[DartInfo],
        ctx.attr.library[DartKernelInfo],
        ctx.attr.runner_of[DartTestRunnerInfo],
    ]

test_with_other_runner = rule(
    implementation = _test_with_other_runner_impl,
    attrs = {
        "library": attr.label(
            doc = "The `package:test` a test is compiled against.",
            mandatory = True,
            providers = [DartInfo, DartKernelInfo],
        ),
        "runner_of": attr.label(
            doc = "The `package:test` whose runner runs the test.",
            mandatory = True,
            providers = [DartTestRunnerInfo],
        ),
    },
)
