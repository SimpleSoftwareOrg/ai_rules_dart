"""Executable rule `flutter_desktop_export` for copying desktop Flutter apps into the stock build folder."""

load("@rules_apple//apple:providers.bzl", "AppleBundleInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterBundleInfo")
load(":common.bzl", "BUILD_MODE_ATTR")
load(":flutter_bundle_info.bzl", "apple_flutter_bundle_aspect", "resolve_flutter_bundle_info")

visibility(["//flutter/..."])

_DESKTOP_PLATFORMS = ("linux", "windows", "macos")

def _escape_manifest_key(value):
    return value.replace("\\", "\\b").replace(" ", "\\s")

def _exec_is_windows(ctx):
    tool = ctx.executable._desktop_export_tool
    return tool.basename.endswith(".exe") or tool.basename.endswith(".bat")

def _flutter_desktop_export_impl(ctx):
    bundle_info = resolve_flutter_bundle_info(ctx, ctx.attr.app)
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
        }),
    )

    exec_windows = _exec_is_windows(ctx)
    template = ctx.file._export_launcher_bat if exec_windows else ctx.file._export_launcher_sh
    suffix = ".bat" if exec_windows else ".sh"
    launcher = ctx.actions.declare_file(ctx.label.name + suffix)

    tool_rlocation = runfiles_path(ctx.executable._desktop_export_tool, ctx.workspace_name)
    config_rlocation = runfiles_path(config_file, ctx.workspace_name)
    ctx.actions.expand_template(
        template = template,
        output = launcher,
        is_executable = True,
        substitutions = {
            "@CONFIG_RLOCATION@": config_rlocation,
            "@TOOL_RLOCATION@": tool_rlocation,
            "@TOOL_RLOCATION_ESCAPED@": _escape_manifest_key(tool_rlocation),
            "@TOOL_RLOCATION_WIN@": tool_rlocation.replace("/", "\\"),
        },
    )

    runfiles = ctx.runfiles(files = [bundle_info.bundle, config_file]).merge(
        ctx.attr._desktop_export_tool[DefaultInfo].default_runfiles,
    ).merge(ctx.runfiles(files = [ctx.executable._desktop_export_tool]))

    return [
        DefaultInfo(
            files = depset([config_file]),
            executable = launcher,
            runfiles = runfiles,
        ),
    ]

# rule_test_coverage: no-actions
flutter_desktop_export = rule(
    implementation = _flutter_desktop_export_impl,
    executable = True,
    doc = """Experimental. Exports a built desktop Flutter bundle (Linux, Windows, or macOS) to the stock `build/` directory in the workspace.

Run with `bazel run -c opt //:export_windows` (or `export_linux` / `export_macos`). Copies read-only Bazel bundle outputs into writable files while keeping executable bits and symlinks (unpacking macOS `.app` archives via `ditto` on macOS), removes only stale files written by the previous export, and preserves user-added files.""",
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
        "_export_launcher_bat": attr.label(
            allow_single_file = True,
            default = Label("//flutter/private/tools:desktop_export_launcher.bat.tpl"),
            doc = "Windows batch launcher template for `bazel run`.",
        ),
        "_export_launcher_sh": attr.label(
            allow_single_file = True,
            default = Label("//flutter/private/tools:desktop_export_launcher.sh.tpl"),
            doc = "POSIX shell launcher template for `bazel run`.",
        ),
    } | BUILD_MODE_ATTR,
)
