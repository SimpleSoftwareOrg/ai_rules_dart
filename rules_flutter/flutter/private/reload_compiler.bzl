"""The reload compiler of a Flutter release's Dart SDK, for `flutter_dev`."""

visibility("//flutter/...")

_RELOAD_COMPILER = "@rules_dart//dart:reload_compiler"

# A Dart toolchain has its reload compiler only with this flag, so that no other build fetches the
# sources. Set here and not on the command line, which would drop Bazel's analysis of the app.
_with_reload_compiler = transition(
    implementation = lambda settings, attr: {_RELOAD_COMPILER: True},
    inputs = [],
    outputs = [_RELOAD_COMPILER],
)

def _reload_compiler_impl(ctx):
    toolchain = ctx.toolchains["//flutter:toolchain_type"]
    compiler = toolchain.dart_reload_compiler
    info = ctx.actions.declare_file(ctx.label.name + ".json")
    ctx.actions.write(info, json.encode({
        "compiler": compiler.path if compiler else None,
        "dartVersion": toolchain.flutter_sdk_info.dart_sdk_version,
    }))
    return [DefaultInfo(files = depset([info] + ([compiler] if compiler else [])))]

reload_compiler = rule(
    implementation = _reload_compiler_impl,
    cfg = _with_reload_compiler,
    toolchains = ["//flutter:toolchain_type"],
    doc = "Builds the reload compiler, and a JSON file with its path (null when this Dart version has none) and the version of the Dart SDK that runs it.",
)
