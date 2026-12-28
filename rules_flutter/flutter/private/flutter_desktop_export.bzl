"""Executable rule `flutter_desktop_export` for copying desktop Flutter apps into the stock build folder."""

load("@rules_apple//apple:providers.bzl", "AppleBundleInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterBundleInfo")
load(":build_mode.bzl", "BUILD_MODE_ATTR", "BuildModeInfo")
load(":debug_guard.bzl", "ship_refusal")
load(":flutter_bundle_info.bzl", "apple_flutter_bundle_aspect", "extract_flutter_bundle_info")

visibility(["//flutter/..."])

_DESKTOP_PLATFORMS = ("linux", "windows", "macos")

def _flutter_desktop_export_impl(ctx):
    bundle_info = extract_flutter_bundle_info(ctx, ctx.attr.app)
    if bundle_info.platform not in _DESKTOP_PLATFORMS:
        fail(
            "flutter_desktop_export: %s: expected a linux, windows, or macos app target, got %r" %
            (ctx.label, bundle_info.platform),
        )

    app_info = bundle_info.application
    cpu = (app_info.target_cpu if app_info else "") or ("arm64" if bundle_info.platform == "macos" else "x64")
    flavor = getattr(app_info, "flavor", "") if app_info else ""

    config_file = ctx.actions.declare_file(ctx.label.name + ".export_config.json")
    ctx.actions.write(
        output = config_file,
        content = json.encode({
            "app_name": bundle_info.app_name or ctx.label.name,
            "bundle_rlocation": runfiles_path(bundle_info.bundle, ctx.workspace_name),
            "cpu": cpu,
            "dest": ctx.attr.dest,
            "flavor": flavor,
            "mode": bundle_info.mode,
            "package_dir": ctx.label.package,
            "platform": bundle_info.platform,
            "refusal": ship_refusal(
                ctx.label,
                ctx.attr.app.label,
                bundle_info.mode,
                ctx.attr._build_mode[BuildModeInfo],
                only_unasked = True,
            ),
        }),
    )

    tool = ctx.executable._desktop_export_tool
    executable = ctx.actions.declare_file(ctx.label.name + (".exe" if tool.basename.endswith(".exe") else ""))
    ctx.actions.symlink(output = executable, target_file = tool, is_executable = True)

    return [
        DefaultInfo(
            files = depset([config_file]),
            executable = executable,
            runfiles = ctx.runfiles(files = [bundle_info.bundle, config_file]).merge(
                ctx.attr._desktop_export_tool[DefaultInfo].default_runfiles,
            ),
        ),
        RunEnvironmentInfo(environment = {
            "FLUTTER_DESKTOP_EXPORT_CONFIG": runfiles_path(config_file, ctx.workspace_name),
        }),
    ]

flutter_desktop_export = rule(
    implementation = _flutter_desktop_export_impl,
    executable = True,
    doc = """Experimental. Exports a built desktop Flutter bundle (Linux, Windows, or macOS) to the stock `build/` directory in the workspace.

Run with `bazel run -c opt //:export_windows` (or `export_linux` / `export_macos`). Copies read-only Bazel bundle outputs into writable files while keeping executable bits and symlinks (it unpacks macOS `.app` archives), removes only stale files written by the previous export, and preserves user-added files.

A debug app that nobody asked for (no `-c`, see `//flutter:fastbuild_mode`) is refused when the command runs: it would go to `build/.../debug`, and an installer that reads the release folder would pack an older app. `-c dbg` exports it.""",
    attrs = {
        "app": attr.label(
            doc = "Desktop bundle or application target (`flutter_linux_app`, `flutter_linux_bundle`, `flutter_windows_app`, `flutter_windows_bundle`, `flutter_macos_app`, `macos_application`, or `flutter_bundle_info`).",
            mandatory = True,
            providers = [[AppleBundleInfo], [FlutterBundleInfo]],
            aspects = [apple_flutter_bundle_aspect],
        ),
        "dest": attr.string(
            doc = "Optional destination directory relative to the package containing this target (must remain inside the workspace; pass `-- --dest <dir>` on the command line to export outside). Defaults to Flutter's stock path for the target platform, CPU, and build mode.",
        ),
        "_desktop_export_tool": attr.label(
            default = Label("//flutter/private/tools:desktop_export"),
            executable = True,
            cfg = "exec",
            doc = "Compiled desktop export executable.",
        ),
    } | BUILD_MODE_ATTR,
)
