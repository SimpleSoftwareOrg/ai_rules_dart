"""A debug app that nobody asked for: the notice, and the refusals of what ships an app.

A build without `-c` is a debug build under `//flutter:fastbuild_mode=debug`. It looks like the release it used to
be, so three things keep it from a user's customers:

- a notice where an app is made (`print_debug_notice`), while the setting is not named;
- a refusal when a command that ships an app is RUN (`ship_refusal`). Building or testing `//...` stays green;
- a refusal at analysis for a real iPhone (`plain_iphone_error`), where a debug app closes at once from the home screen.
"""

load("//flutter/private:build_mode.bzl", "BuildModeInfo")
load("//flutter/private:desktop_beta.bzl", "shown_label")

visibility(["//flutter/..."])

# The first release in which a build without `-c` is a debug build by default.
_SINCE = "1.15.0"

def shown_app(label, suffix):
    """The app that an inner target `__<app><suffix>` of its macro belongs to, as a user writes it.

    Args:
        label: The inner target's label.
        suffix: What the macro adds to the app's name.

    Returns:
        The app's label as text, or the target's own when a user named it.
    """
    name = label.name
    if name.startswith("__") and name.endswith(suffix):
        label = label.same_package_label(name[2:-len(suffix)])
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

def plain_iphone_error(mode, is_device, build):
    """The analysis error for an iPhone app that is debug without anybody asking, or `None`.

    Args:
        mode: The app's build mode.
        is_device: Whether the app is for a real device, not for the simulator.
        build: `BuildModeInfo` of the app's configuration.

    Returns:
        The text, or `None`.
    """
    if mode != "debug" or not is_device or not build.plain_debug:
        return None
    return ("This is a debug build, because no -c was given. For the store or a tester add `-c opt`. For a debug " +
            "app on a device add `-c dbg` and start it with flutter_dev or Xcode.")
