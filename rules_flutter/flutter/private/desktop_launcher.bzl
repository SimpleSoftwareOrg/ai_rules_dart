"""Shared launcher generation for runnable Linux and Windows Flutter bundles.

Both `flutter_linux_bundle` / `flutter_linux_app` and `flutter_windows_bundle` /
`flutter_windows_app` use this helper so `bazel run` launches the compiled app
from runfiles without copying `bundle_dir` and refuses cross-OS execution with
one clear message.
"""

load("@rules_dart//dart:utils.bzl", "runfiles_path")

visibility(["//flutter/..."])

_TARGET_OS_INFO = {
    "linux": ("Linux", ""),
    "windows": ("Windows", ".exe"),
}

DESKTOP_LAUNCHER_ATTRS = {
    "_desktop_launcher_bat": attr.label(
        allow_single_file = True,
        default = Label("//flutter/private/tools:desktop_launcher.bat.tpl"),
        doc = "Windows batch launcher template for `bazel run`.",
    ),
    "_desktop_launcher_sh": attr.label(
        allow_single_file = True,
        default = Label("//flutter/private/tools:desktop_launcher.sh.tpl"),
        doc = "POSIX shell launcher template for `bazel run`.",
    ),
}

def _escape_manifest_key(value):
    return value.replace("\\", "\\b").replace(" ", "\\s")

def _exec_is_windows(ctx, dart_exe):
    if dart_exe != None:
        return dart_exe.basename.endswith(".exe")
    bundle_tool = getattr(ctx.executable, "_bundle_tool", None)
    if bundle_tool != None:
        return bundle_tool.basename.endswith(".exe") or bundle_tool.basename.endswith(".bat")
    return False

def create_desktop_launcher(ctx, bundle_dir, app_name, target_os, exec_is_windows = None, dart_exe = None):
    """Generates the `bazel run` launcher executable and runfiles for a desktop bundle.

    Args:
        ctx: Rule context carrying `DESKTOP_LAUNCHER_ATTRS`.
        bundle_dir: The bundle TreeArtifact directory (`<target>/<app_name>`).
        app_name: Application executable stem (without `.exe`).
        target_os: Target OS (`"linux"` or `"windows"`).
        exec_is_windows: Optional bool overriding execution-host detection.
        dart_exe: Optional exec Dart binary from `resolve_exec_dart_vm(ctx)`.

    Returns:
        `struct(executable = <File>, runfiles = <runfiles>)` for `DefaultInfo`.
    """
    if target_os not in _TARGET_OS_INFO:
        fail("create_desktop_launcher: unsupported target_os %r" % target_os)

    if exec_is_windows == None:
        exec_is_windows = _exec_is_windows(ctx, dart_exe)

    target_os_label, exe_suffix = _TARGET_OS_INFO[target_os]
    app_exe = app_name + exe_suffix
    bundle_rlocation = runfiles_path(bundle_dir, ctx.workspace_name)
    exe_rlocation = bundle_rlocation + "/" + app_exe

    template = ctx.file._desktop_launcher_bat if exec_is_windows else ctx.file._desktop_launcher_sh
    suffix = ".bat" if exec_is_windows else ".sh"
    launcher = ctx.actions.declare_file(ctx.label.name + suffix)

    ctx.actions.expand_template(
        template = template,
        output = launcher,
        is_executable = True,
        substitutions = {
            "@APP_EXE@": app_exe,
            "@BUNDLE_RLOCATION@": bundle_rlocation,
            "@BUNDLE_RLOCATION_ESCAPED@": _escape_manifest_key(bundle_rlocation),
            "@BUNDLE_RLOCATION_WIN@": bundle_rlocation.replace("/", "\\"),
            "@EXE_RLOCATION@": exe_rlocation,
            "@EXE_RLOCATION_ESCAPED@": _escape_manifest_key(exe_rlocation),
            "@TARGET_OS@": target_os,
            "@TARGET_OS_LABEL@": target_os_label,
        },
    )

    return struct(
        executable = launcher,
        runfiles = ctx.runfiles(files = [bundle_dir]),
    )
