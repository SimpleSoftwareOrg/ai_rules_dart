"""A build setting and a transition that sets it for a library."""

load("@rules_dart//dart:providers.bzl", "DartInfo", "DartKernelInfo")

FlavorInfo = provider("Flavor value for the e2e build setting.", fields = ["value"])

def _flavor_flag_impl(ctx):
    return FlavorInfo(value = ctx.build_setting_value)

flavor_flag = rule(
    implementation = _flavor_flag_impl,
    build_setting = config.string(flag = True),
)

def _flavor_impl(_settings, attr):
    return {"//modes:flavor": attr.flavor}

_flavor = transition(
    implementation = _flavor_impl,
    inputs = [],
    outputs = ["//modes:flavor"],
)

def _flavor_library_impl(ctx):
    library = ctx.attr.library
    return [library[DartInfo], library[DartKernelInfo], library[DefaultInfo]]

flavor_library = rule(
    implementation = _flavor_library_impl,
    attrs = {
        "flavor": attr.string(mandatory = True),
        "library": attr.label(mandatory = True, providers = [DartInfo, DartKernelInfo]),
    },
    cfg = _flavor,
)
