"""Aspect collecting package roots and generated Dart files across Flutter and Dart targets."""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:ide_files.bzl", "collect_ide_outputs", "forward_ide_outputs")
load("//flutter:providers.bzl", "FlutterApplicationInfo")

visibility(["//flutter/..."])

def _flutter_ide_files_aspect_impl(target, ctx):
    is_app = FlutterApplicationInfo in target
    collected = collect_ide_outputs(
        target,
        ctx,
        extra_deps = [ctx.attr._sky_engine] if is_app else [],
        include_deps_packages = is_app,
    )
    return forward_ide_outputs(
        ctx,
        list(collected.packages),
        list(collected.generated),
        attr_names = ("deps", "members", "application"),
    )

flutter_ide_files = aspect(
    implementation = _flutter_ide_files_aspect_impl,
    attr_aspects = ["deps", "members", "application"],
    attrs = {
        "_sky_engine": attr.label(
            doc = "Supplies `package:sky_engine` so `flutter_application` targets also resolve `dart:ui`.",
            default = Label("@flutter_sky_engine//:sky_engine"),
        ),
    },
    doc = """Extends `@rules_dart//dart:ide.bzl%dart_ide_files` to cover Flutter targets and apps.

Collects `flutter_library`, `flutter_test`, `flutter_plugin`,
`flutter_web_app`, `flutter_application` (and platform bundle wrappers via
`application`), and pure-Dart targets without compiling kernels or apps.
Generated localizations (`flutter_gen_l10n`) and `build_runner` outputs are
both emitted in `dart_ide_generated`.
""",
)
