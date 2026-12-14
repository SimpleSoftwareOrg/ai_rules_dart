"""The build settings a library module reads, behind one target per configuration."""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load(
    "//dart/private:build_settings.bzl",
    "DartModuleSettingsInfo",
    "EXECUTABLE_DEFINES_ATTRS",
    "EXTRA_DART_DEFINES_ATTR",
    "REFUSED_DART_LIBRARIES_ATTR",
    "executable_dart_defines",
)
load("//dart/private:kernel_params.bzl", "CLOSED_OUTLINES_ATTR")

visibility(["//dart/..."])

def _module_settings_impl(ctx):
    own = executable_dart_defines(ctx)
    return [DartModuleSettingsInfo(
        executable_defines = own.defines,
        flagfile = own.flagfile,
        extra_defines = ctx.attr._extra_dart_defines[BuildSettingInfo].value,
        closed_outlines = ctx.attr._closed_outlines[BuildSettingInfo].value,
        refused_libraries = ctx.attr._refused_dart_libraries[BuildSettingInfo].value,
    )]

module_settings = rule(
    implementation = _module_settings_impl,
    attrs = EXTRA_DART_DEFINES_ATTR | EXECUTABLE_DEFINES_ATTRS | CLOSED_OUTLINES_ATTR | REFUSED_DART_LIBRARIES_ATTR,
    doc = "Reads the build settings of library modules once, so a library has one dependency in their place.",
)
