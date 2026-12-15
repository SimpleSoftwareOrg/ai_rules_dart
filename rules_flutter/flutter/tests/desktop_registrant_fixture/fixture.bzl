"""Fake FlutterApplicationInfo fixture for desktop registrant tests."""

load("//flutter:providers.bzl", "FlutterApplicationInfo")

visibility(["//flutter/tests/..."])

def _fake_desktop_app_impl(ctx):
    assets = ctx.actions.declare_directory(ctx.label.name + "_assets")
    ctx.actions.run_shell(outputs = [assets], command = "mkdir -p %s" % assets.path, toolchain = None)
    icu = ctx.actions.declare_file(ctx.label.name + "_icudtl.dat")
    ctx.actions.write(icu, "")
    aot = ctx.actions.declare_file(ctx.label.name + "_libapp.so")
    ctx.actions.write(aot, "")

    plugins = []
    if ctx.attr.include_alpha:
        plugins.append(struct(
            name = "alpha_plugin",
            platforms = {
                "linux": {"pluginClass": "AlphaPlugin"},
                "windows": {"pluginClass": "AlphaPlugin"},
            },
        ))
    if ctx.attr.include_beta:
        plugins.append(struct(
            name = "beta_plugin",
            platforms = {
                "linux": {"pluginClass": "BetaPlugin"},
                "windows": {"pluginClass": "BetaPlugin"},
            },
        ))
    if ctx.attr.include_ffi:
        plugins.append(struct(
            name = "ffi_only_plugin",
            platforms = {
                "linux": {"ffiPlugin": True},
                "windows": {"ffiPlugin": True},
            },
        ))

    return [FlutterApplicationInfo(
        aot_output = aot,
        aot_strip = False,
        kernel_dill = None,
        is_debug = False,
        flutter_assets = assets,
        native_libs = [],
        bundled_code_assets = [],
        apple_privacy_manifests = depset(),
        plugins = plugins,
        apple_plugin_libraries = depset(),
        linux_plugin_libraries = depset(),
        windows_plugin_libraries = depset(),
        icu_data = icu,
    )]

fake_desktop_app = rule(
    implementation = _fake_desktop_app_impl,
    attrs = {
        "include_alpha": attr.bool(default = True),
        "include_beta": attr.bool(default = False),
        "include_ffi": attr.bool(default = False),
    },
    doc = "Fake FlutterApplicationInfo with configurable Linux/Windows native and FFI plugins.",
)
