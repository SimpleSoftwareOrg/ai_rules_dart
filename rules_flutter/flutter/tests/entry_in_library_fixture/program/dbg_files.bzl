"""Builds a target's default outputs under `-c dbg`."""

visibility(["//flutter/tests/..."])

def _dbg_transition_impl(_settings, _attr):
    return {"//command_line_option:compilation_mode": "dbg"}

_dbg_transition = transition(
    implementation = _dbg_transition_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _dbg_files_impl(ctx):
    return [DefaultInfo(files = depset(transitive = [t[DefaultInfo].files for t in ctx.attr.target]))]

dbg_files = rule(
    implementation = _dbg_files_impl,
    attrs = {
        "target": attr.label(
            mandatory = True,
            cfg = _dbg_transition,
        ),
        "_allowlist_function_transition": attr.label(
            default = Label("@bazel_tools//tools/allowlists/function_transition_allowlist"),
        ),
    },
    doc = "The default outputs of `target`, built with `-c dbg`.",
)
