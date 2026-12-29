"""Builds targets with `-c dbg`, whatever the command line asked for."""

load("//flutter/private:build_mode.bzl", "DEBUG_BUILD_OPTIONS", "debug_build_settings")

visibility(["//flutter/..."])

def _dbg_transition_impl(settings, _attr):
    return debug_build_settings(settings)

_dbg_transition = transition(
    implementation = _dbg_transition_impl,
    inputs = DEBUG_BUILD_OPTIONS,
    outputs = DEBUG_BUILD_OPTIONS,
)

def _debug_build_impl(ctx):
    return [DefaultInfo(files = depset(transitive = [
        t[DefaultInfo].files
        for t in ctx.attr.targets
    ]))]

debug_build = rule(
    implementation = _debug_build_impl,
    doc = "Forwards the files of `targets`, built with `-c dbg`.",
    attrs = {
        "targets": attr.label_list(
            cfg = _dbg_transition,
            mandatory = True,
            doc = "The targets to build in debug mode.",
        ),
    },
)
