"""An app in a mode nobody meant: the notice of a debug app, the refusals of what ships one, and of a mixed app.

A build without `-c` is a debug build. Before rules_flutter 1.15.0 it was a release, and the two look alike, so these things keep it from a user's customers:

- a notice where an app is made (`print_debug_notice`), while the setting is not named;
- a refusal when a command that ships an app is RUN (`ship_refusal`). Building or testing `//...` stays green;
- a refusal at analysis for a real iPhone (`plain_iphone_error`), where a debug app closes at once from the home screen;
- the same refusal to ship for a `flutter_ios_device_debug_app` (`device_debug_refusal`), which is debug with every `-c`;
- a notice and the refusal to ship for a web app built with `//flutter:unoptimized_wasm`, whose mode says release.

An application follows its own configuration and the engine beside it follows the bundle's. Every rule that puts the two
together calls `check_one_mode`: with a transition around the application alone the two differ, and such an app builds
but cannot start.
"""

load("//flutter/private:build_mode.bzl", "BuildModeInfo")
load("//flutter/private:desktop_beta.bzl", "shown_label")

visibility(["//flutter/..."])

# The first release in which a build without `-c` is a debug build by default.
_SINCE = "1.15.0"

# How the file of a `flutter_ios_device_debug_app` ends. `flutter_dev` knows it too (`debugIosAppSuffix`).
DEBUG_IOS_APP_SUFFIX = ".debug_ios_app.zip"

IosDeviceDebugAppInfo = provider(
    doc = "Says that a target is a `flutter_ios_device_debug_app`.",
    fields = {
        "app": "Label: The app it builds.",
        "target": "Label: The target itself.",
    },
)

def device_debug_refusal(target, files = [], behind = []):
    """Why a command that ships `target` must not run, when that is a debug app for an iPhone.

    Args:
        target: The target to ship.
        files: Its files, whose names tell when nothing else does.
        behind: `IosDeviceDebugAppInfo` of each such app that `target` hides.

    Returns:
        The text, or `""` when it is no such app.
    """
    found = None
    app = "its app"
    if IosDeviceDebugAppInfo in target:
        behind = [target[IosDeviceDebugAppInfo]]
    if behind:
        found = shown_label(behind[0].target)
        app += ", %s," % shown_label(behind[0].app)
    for f in files:
        if not found and f.basename.endswith(DEBUG_IOS_APP_SUFFIX):
            found = f.basename
    if not found:
        return ""
    return "%s is always a debug build, for flutter_dev. Name %s and run this with `-c opt --ios_multi_cpus=arm64`." % (found, app)

def shown_app(label, *suffixes):
    """The app that an inner target `__<app><suffix>` of its macro belongs to, as a user writes it.

    Args:
        label: The inner target's label.
        *suffixes: What the macros add to the app's name; the first that fits counts.

    Returns:
        The app's label as text, or the target's own when a user named it.
    """
    for suffix in suffixes:
        if label.name.startswith("__") and label.name.endswith(suffix):
            return shown_label(label.same_package_label(label.name[2:-len(suffix)]))
    return shown_label(label)

def debug_notice(target, build):
    """The notice for an app that is debug only because nobody said anything.

    Args:
        target: The app's target, as `shown_label` writes it.
        build: `BuildModeInfo` of the app's configuration.

    Returns:
        The text in one line, or `""` when somebody chose: `-c` or `//flutter:fastbuild_mode` is named.
    """
    if not build.debug_by_default:
        return ""
    return ("%s is a debug build, because no -c was given (since rules_flutter %s). To ship it add `-c opt`. " +
            "To hide this: --@rules_flutter//flutter:fastbuild_mode=debug") % (target, _SINCE)

def print_debug_notice(ctx, mode, target = None):
    """Prints `debug_notice` for an app rule. Bazel shows it when it analyses the target, so not on every build.

    Args:
        ctx: The rule's context, which has `BUILD_MODE_ATTR`.
        mode: The app's own build mode; an attribute (`profile`) can make it another than the build's.
        target: The name to show when it is not the rule's own.
    """
    text = debug_notice(target or shown_label(ctx.label), ctx.attr._build_mode[BuildModeInfo])
    if text and mode == "debug":
        # buildifier: disable=print
        print(text)

def ship_refusal(label, app, mode, build, only_unasked = False):
    """Why a command that ships `app` must not run, for the command to print.

    Args:
        label: The command's label.
        app: The app's label.
        mode: The app's build mode, or `None` when it is not known to be a Flutter app.
        build: `BuildModeInfo` of the command's configuration.
        only_unasked: Whether a debug app is fine once it is asked for with `-c dbg`.

    Returns:
        The text, or `""` when the command may run.
    """
    if mode != "debug" or (only_unasked and not build.plain_debug):
        return ""
    return "%s is a debug build%s. Run this with `-c opt`: bazel run -c opt %s" % (
        shown_label(app),
        ", because no -c was given" if build.plain_debug else "",
        shown_label(label),
    )

_UNOPTIMIZED_WASM = "--@rules_flutter//flutter:unoptimized_wasm"

def unoptimized_wasm_notice(target):
    """The notice for a web app whose WASM module `wasm-opt` did not see.

    Args:
        target: The app's target, as `shown_label` writes it.

    Returns:
        The text in one line.
    """
    return "%s is not for shipping: %s leaves wasm-opt out, so its WASM module is much larger and slower." % (target, _UNOPTIMIZED_WASM)

def print_unoptimized_wasm_notice(ctx):
    """Prints `unoptimized_wasm_notice` for a web app. Bazel shows it when it analyses the target, so not on every build.

    Args:
        ctx: The rule's context.
    """

    # buildifier: disable=print
    print(unoptimized_wasm_notice(shown_label(ctx.label)))

def unoptimized_wasm_refusal(label, app):
    """Why a command that ships such an app must not run, for the command to print.

    Args:
        label: The command's label.
        app: The app's label.

    Returns:
        The text.
    """
    return "%s Run this without that setting: bazel run -c opt %s" % (unoptimized_wasm_notice(shown_label(app)), shown_label(label))

def plain_iphone_error(target, mode, is_device, build):
    """The analysis error for an iPhone app that is debug without anybody asking, or `None`.

    Args:
        target: The app's target, as `shown_label` writes it.
        mode: The app's build mode.
        is_device: Whether the app is for a real device, not for the simulator.
        build: `BuildModeInfo` of the app's configuration.

    Returns:
        The text, or `None`.
    """
    if mode != "debug" or not is_device or not build.plain_debug:
        return None
    return ("%s is a debug build, because no -c was given. For the store or a tester add `-c opt`. For a debug " +
            "app on a device add `-c dbg` and start it with flutter_dev or Xcode.") % target

def mixed_mode_error(bundle, mode, application, app_mode, how = ""):
    """The analysis error for an application compiled in another mode than the bundle around it, or `None`.

    Args:
        bundle: The target that puts the application beside an engine, as `shown_label` writes it.
        mode: The mode of that target's configuration, which its engine follows.
        application: The `flutter_application`, as `shown_label` writes it, or `""` when a macro hides its name.
        app_mode: The application's mode.
        how: What sets the bundle's mode, when it is not the build.

    Returns:
        The text, or `None`.
    """
    if app_mode == mode:
        return None
    return ("%s is a %s build%s, but its application%s is a %s build. The app would get the %s engine, which " +
            "cannot run that code. A transition of your own sets `-c` or a setting of rules_flutter for the " +
            "application alone: put it around %s, so that both follow it, or remove it.") % (
        bundle,
        mode,
        how,
        " " + application if application else "",
        app_mode,
        mode,
        bundle,
    )

def check_one_mode(ctx, app_info, target = None, how = ""):
    """Fails when the rule's application is compiled in another mode than the rule's own configuration.

    Args:
        ctx: The rule's context, which has `BUILD_MODE_ATTR` and an `application`.
        app_info: `FlutterApplicationInfo` of that application.
        target: The name to show when it is not the rule's own.
        how: What sets the rule's mode, when it is not the build.
    """
    application = ctx.attr.application.label
    error = mixed_mode_error(
        target or shown_label(ctx.label),
        ctx.attr._build_mode[BuildModeInfo].mode,
        "" if application.name.startswith("__") else shown_label(application),
        app_info.mode,
        how,
    )
    if error:
        fail(error)

# The tool behind `debug_size_file`.
FAIL_TOOL_ATTR = {
    "_fail_tool": attr.label(
        default = Label("//flutter/private/tools:apple_symbols"),
        executable = True,
        cfg = "exec",
        doc = "Host tool that prints why a file does not exist in this mode.",
    ),
}

def debug_size_file(ctx):
    """The size analysis of a debug build: a file whose action fails and says what to do.

    A debug build runs no `gen_snapshot`, so it has no sizes. The file is in the `analyze_size` output group alone, so
    `bazel build //...` passes and only who asks for the sizes gets the error.

    Args:
        ctx: The rule's context, which has `FAIL_TOOL_ATTR`.

    Returns:
        The `File`.
    """
    out = ctx.actions.declare_file(ctx.label.name + "_size.json")
    label = shown_label(ctx.label)
    ctx.actions.run(
        executable = ctx.executable._fail_tool,
        arguments = ["fail", ("%s: a debug build has no size analysis, because it has no AOT code. Build it with " +
                              "`-c opt`: bazel build -c opt %s --output_groups=analyze_size") % (label, label)],
        outputs = [out],
        mnemonic = "FlutterDebugSizeMissing",
        progress_message = "Checking the size analysis of %{label}",
        toolchain = None,
    )
    return out
