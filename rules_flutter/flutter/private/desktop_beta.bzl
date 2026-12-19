"""Windows and Linux apps are beta: the notice their bundles print, and the registrant check.

`desktop_beta_notice` is the text `flutter_windows_bundle` and
`flutter_linux_bundle` print while `--@rules_flutter//flutter:desktop_beta_notice`
is true. Bazel prints it when it analyses the bundle, so once per app target
and build, and not again while the analysis is cached.

`registrant_check` is the validation action of the desktop runners: a
`generated_plugin_registrant.cc` that `flutter pub get` wrote and the app
checked in must register every native plugin of the app. The feature
`flutter_registrant_check` turns it off.
"""

load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:common.bzl", "resolve_exec_dart_vm")
load("//flutter/private:plugin_registrant.bzl", "desktop_registrar_functions")

visibility(["//flutter/..."])

# The README section the notice links to.
DESKTOP_LIMITS_URL = "https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/README.md#windows-and-linux-known-limits"

# The feature that turns the registrant check off: `--features=-flutter_registrant_check`.
REGISTRANT_CHECK_FEATURE = "flutter_registrant_check"

# FFI plugins that put no library of their own in a desktop bundle. `jni` comes
# with `path_provider_android` and loads nothing on desktop.
_FFI_WITHOUT_DESKTOP_LIBRARY = ["jni"]

_SYSTEM_NAMES = {"linux": "Linux", "windows": "Windows"}

def shown_label(label):
    """`label` as a user writes it: `//pkg:name` in the main repository."""
    if label.workspace_name:
        return str(label)
    return "//%s:%s" % (label.package, label.name)

def _ffi_plugins(plugins, platform):
    """The names of the FFI plugins on `platform`, in order, without duplicates."""
    names = []
    for p in plugins:
        info = p.platforms.get(platform) if type(p.platforms) == "dict" else None
        if type(info) != "dict":
            continue
        if info.get("ffiPlugin") not in (True, "true"):
            continue
        if p.name in _FFI_WITHOUT_DESKTOP_LIBRARY or p.name in names:
            continue
        names.append(p.name)
    return names

def desktop_beta_notice(target, platform, app_name, plugins):
    """The beta notice of a Windows or Linux app.

    One general line with the link to the known limits, then one line for each
    limit that touches this app.

    Args:
        target: The bundle target, as `shown_label` writes it.
        platform: "windows" or "linux".
        app_name: The name of the executable, without `.exe`.
        plugins: `FlutterApplicationInfo.plugins` of the app.

    Returns:
        The text, several lines.
    """
    if platform not in _SYSTEM_NAMES:
        fail("desktop_beta_notice: %r is not windows or linux" % platform)
    lines = ["%s: %s apps are beta in rules_flutter. Known limits: %s" % (target, _SYSTEM_NAMES[platform], DESKTOP_LIMITS_URL)]
    names = [p.name for p in plugins]
    if platform == "windows" and "path_provider_windows" in names:
        lines.append(
            "  - data folder: %%APPDATA%%\\%s. Stock Flutter uses CompanyName and ProductName of Runner.rc." % app_name,
        )
    ffi = _ffi_plugins(plugins, platform)
    if ffi:
        lines.append("  - FFI plugins: %s. Check that their libraries are in the bundle." % ", ".join(ffi))
    lines.append("  Turn this off: --@rules_flutter//flutter:desktop_beta_notice=false")
    return "\n".join(lines)

def registrant_check(ctx, registrant_srcs, platform, exclude_plugins = []):
    """Declares the check of a committed plugin registrant.

    Nothing is checked when the registrant is generated (not a source file),
    when the runner has no `application`, when the app has no native plugin on
    `platform`, or when the feature `flutter_registrant_check` is off.

    Args:
        ctx: The runner rule's context. Reads `application`, `_registrant_check`
            and the exec Dart toolchain.
        registrant_srcs: The registrant's `.cc` files. They are checked
            together: a plugin counts as registered when any of them calls
            its function.
        platform: "linux" or "windows".
        exclude_plugins: Implementing package names excluded from the runner,
            which the committed registrant need not register.

    Returns:
        A list of the stamp files the check writes, for the `_validation`
        output group; empty when nothing is checked.
    """
    if REGISTRANT_CHECK_FEATURE in ctx.disabled_features or not ctx.attr.application:
        return []
    sources = [f for f in registrant_srcs if f.is_source]
    if not sources:
        return []
    expected = desktop_registrar_functions(ctx.attr.application[FlutterApplicationInfo].plugins, platform)
    if exclude_plugins:
        excluded = {name: True for name in exclude_plugins}
        expected = [p for p in expected if p.name not in excluded]
    if not expected:
        return []

    # One check over all the registrant's `.cc` files together: a registrant
    # split over several files calls each function in one of them.
    dart_exe, dart_vm_files = resolve_exec_dart_vm(ctx)
    stamp = ctx.actions.declare_file(ctx.label.name + "_registrant_check.ok")
    args = ctx.actions.args()
    args.add(ctx.executable._registrant_check)
    for src in registrant_srcs:
        args.add("--registrant", src)
        args.add("--shown", src.short_path)
    args.add("--app-folder", sources[0].owner.package or ".")
    args.add("--stamp", stamp)
    for p in expected:
        args.add("--plugin", "%s=%s" % (p.name, p.function))
    ctx.actions.run(
        executable = dart_exe,
        arguments = [args],
        inputs = depset(registrant_srcs + [ctx.executable._registrant_check], transitive = [dart_vm_files]),
        outputs = [stamp],
        mnemonic = "FlutterRegistrantCheck",
        progress_message = "Checking the plugin registrant %s of %%{label}" % ", ".join([f.short_path for f in registrant_srcs]),
        toolchain = "@rules_dart//dart:exec_tools_toolchain_type",
    )
    return [stamp]

# The attribute `registrant_check` runs; a runner rule that calls it also
# declares `@rules_dart//dart:exec_tools_toolchain_type`.
REGISTRANT_CHECK_ATTRS = {
    "_registrant_check": attr.label(
        default = Label("//flutter/private/tools:registrant_check"),
        executable = True,
        cfg = "exec",
        doc = "Checks that a committed plugin registrant registers every native plugin of the app.",
    ),
}

def _desktop_analysis_error_impl(ctx):
    fail(ctx.attr.message)

desktop_analysis_error = rule(
    implementation = _desktop_analysis_error_impl,
    attrs = {
        "message": attr.string(
            mandatory = True,
            doc = "The analysis-time failure text, including the app target's name.",
        ),
    },
    doc = "Stands in for a desktop bundle target that cannot be built, failing analysis with a named error.",
)
