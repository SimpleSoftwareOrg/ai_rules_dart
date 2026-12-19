"""Internal rule exposing the active Dart toolchain's `analyze_files` subset."""

visibility(["//dart/..."])

def _dart_sdk_analyze_files_impl(ctx):
    analyze_files = ctx.toolchains["//dart:toolchain_type"].dart_sdk_info.analyze_files
    return [
        DefaultInfo(
            files = analyze_files,
            runfiles = ctx.runfiles(transitive_files = analyze_files),
        ),
    ]

dart_sdk_analyze_files = rule(
    implementation = _dart_sdk_analyze_files_impl,
    doc = "Exposes `DartSdkInfo.analyze_files` from the active Dart toolchain as a data dependency for internal analyzer tests.",
    toolchains = ["//dart:toolchain_type"],
)
