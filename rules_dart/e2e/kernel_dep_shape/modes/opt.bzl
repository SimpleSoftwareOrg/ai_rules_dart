"""A library that a rule of the user builds in another mode."""

load("@rules_dart//dart:providers.bzl", "DartInfo", "DartKernelInfo")

def _opt_impl(_settings, _attr):
    return {"//command_line_option:compilation_mode": "opt"}

_opt = transition(
    implementation = _opt_impl,
    inputs = [],
    outputs = ["//command_line_option:compilation_mode"],
)

def _opt_library_impl(ctx):
    library = ctx.attr.library
    return [library[DartInfo], library[DartKernelInfo], library[DefaultInfo]]

opt_library = rule(
    implementation = _opt_library_impl,
    attrs = {"library": attr.label(mandatory = True, providers = [DartInfo, DartKernelInfo])},
    cfg = _opt,
)
