"""Compile a Flutter plugin's Linux C++ sources into a runner-link-input.

Wraps the plugin's Linux source layout (`linux/*.cc`, `linux/include/`) in
a custom provider so the Linux runner's `cc_common.compile()` can fold
them in with the right Flutter Linux engine + GTK3 sysroot include paths.

Public Tier-2 API: re-exported from `flutter/linux.bzl` so users can
wire a monorepo plugin's BUILD.bazel without going through the `ext/`
overlay system. For pub.dev plugins, `flutter_pub_package` emits this
automatically when `linux/**/*.{cc,cpp,c,h,hh,hpp}` sources are
detected.

Why a custom provider instead of cc_library: the Flutter Linux runner
already wires the engine + GTK3 sysroot include dirs via cc_common.
Compiling each plugin separately into its own cc_library would require
threading the same include dirs into every plugin's compile, which is
brittle. Shipping the plugin as srcs+hdrs+includes lets the runner do
one compilation pass that already has the right system includes.

Kept distinct from flutter_windows_plugin_library: the two platforms
diverge in include layout, link libs, and runner integration; unifying
would push that divergence into per-rule conditionals.
"""

load("@rules_cc//cc/common:cc_common.bzl", "cc_common")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")
load("//flutter/private:flutter_desktop_plugin_info.bzl", "FlutterLinuxPluginInfo")

visibility(["//flutter/..."])

def _flutter_linux_plugin_library_impl(ctx):
    cc_info = cc_common.merge_cc_infos(
        cc_infos = [dep[CcInfo] for dep in ctx.attr.deps],
    ) if ctx.attr.deps else None
    return [
        FlutterLinuxPluginInfo(
            srcs = depset(ctx.files.srcs),
            hdrs = depset(ctx.files.hdrs),
            include_dirs = depset(ctx.attr.includes),
            cc_info = cc_info,
            unsupported = tuple(ctx.attr.unsupported),
        ),
        DefaultInfo(files = depset(ctx.files.srcs + ctx.files.hdrs)),
    ]

# rule_test_coverage: no-actions
flutter_linux_plugin_library = rule(
    implementation = _flutter_linux_plugin_library_impl,
    attrs = {
        "srcs": attr.label_list(
            doc = "C/C++ source files (`.cc`, `.cpp`, `.c`).",
            allow_files = [".cc", ".cpp", ".c"],
        ),
        "hdrs": attr.label_list(
            doc = "Header files (`.h`, `.hh`, `.hpp`).",
            allow_files = [".h", ".hh", ".hpp"],
        ),
        "includes": attr.string_list(
            doc = "Relative include directories under the plugin package " +
                  "root (e.g. `[\"linux/include\"]`). The runner adds them as " +
                  "`-I` flags when compiling plugin srcs.",
        ),
        "deps": attr.label_list(
            doc = "C/C++ library dependencies (`CcInfo`) required by this plugin " +
                  "(e.g. `cc_library` or `cc_import` targets for system or " +
                  "pkg-config libraries). The Linux runner folds their headers " +
                  "and libraries into its compile and link.",
            providers = [CcInfo],
        ),
        "unsupported": attr.string_list(
            doc = "Diagnostic messages for unsupported CMake constructs. Stored " +
                  "here without failing so non-Linux builds and `flutter_test` " +
                  "succeed; the Linux runner fails if it reaches a non-empty entry.",
        ),
    },
    doc = "Bundle a Flutter Linux plugin's C++ sources for the runner to compile + link.",
)
