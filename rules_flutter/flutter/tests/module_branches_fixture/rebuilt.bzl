"""A user's rule that builds a library in another mode or for another platform."""

load("@rules_dart//dart:defs.bzl", "dart_library")
load("@rules_dart//dart:providers.bzl", "DartInfo")

_MODE = "//command_line_option:compilation_mode"
_PLATFORMS = "//command_line_option:platforms"
_FASTBUILD_MODE = str(Label("//flutter:fastbuild_mode"))

def _rebuilt_impl(settings, attr):
    return {
        _MODE: attr.mode or settings[_MODE],
        _FASTBUILD_MODE: attr.fastbuild_mode or settings[_FASTBUILD_MODE],
        _PLATFORMS: [attr.platform] if attr.platform else settings[_PLATFORMS],
    }

_rebuilt = transition(
    implementation = _rebuilt_impl,
    inputs = [_MODE, _FASTBUILD_MODE, _PLATFORMS],
    outputs = [_MODE, _FASTBUILD_MODE, _PLATFORMS],
)

def _rebuilt_library_impl(ctx):
    library = ctx.attr.library
    return [library[DartInfo], DefaultInfo(files = library[DefaultInfo].files)]

_rebuilt_library = rule(
    implementation = _rebuilt_library_impl,
    cfg = _rebuilt,
    attrs = {
        "library": attr.label(mandatory = True, providers = [DartInfo], doc = "The library that is handed on."),
        "mode": attr.string(doc = "Its compilation mode; that of the build without it."),
        "fastbuild_mode": attr.string(doc = "Its `//flutter:fastbuild_mode`, likewise."),
        "platform": attr.string(doc = "Its platform, likewise."),
    },
)

def over_rebuilt(name, library, **settings):
    """Declares `rebuilt_<name>`, `library` with other settings, and `over_<name>`, a library over it.

    Args:
        name: What the two names end in.
        library: The library.
        **settings: `mode`, `fastbuild_mode` or `platform`.
    """
    _rebuilt_library(name = "rebuilt_" + name, library = library, tags = ["manual"], **settings)
    dart_library(name = "over_" + name, package_name = "over", srcs = [], tags = ["manual"], deps = [":rebuilt_" + name])

def _split_impl(_settings, _attr):
    return {
        "android": {_MODE: "opt", _PLATFORMS: [str(Label("//flutter/platforms:android_arm64"))]},
        "linux": {_MODE: "opt", _PLATFORMS: [str(Label("//flutter/platforms:linux_x64"))]},
    }

def _split_library_impl(ctx):
    return [ctx.split_attr.deps["android"][0][DartInfo]]

split_library = rule(
    implementation = _split_library_impl,
    attrs = {"deps": attr.label_list(
        mandatory = True,
        cfg = transition(implementation = _split_impl, inputs = [], outputs = [_MODE, _PLATFORMS]),
        providers = [DartInfo],
        doc = "The library, for two platforms at once.",
    )},
)
