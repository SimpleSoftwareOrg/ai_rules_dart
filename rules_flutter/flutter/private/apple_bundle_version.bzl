"""The app version of an iOS or macOS bundle, from the Flutter application.

`flutter build ios` and `flutter build macos` set `CFBundleShortVersionString`
from the build name and `CFBundleVersion` from the build number: the pubspec's
`version: 1.2.3+4`, overridden by `--build-name` and `--build-number`.
`flutter_apple_bundle_version` does the same from the application's
`FlutterApplicationInfo.version_file`, which already applies the
`//flutter:build_name` and `//flutter:build_number` flags and the
application's `build_name` and `build_number`. It returns rules_apple's
`AppleBundleVersionInfo`, so it can be the `version` of an app and of its
extensions, which must match.

`flutter_apple_info_plist_version` replaces `$(FLUTTER_BUILD_NAME)` and
`$(FLUTTER_BUILD_NUMBER)` in an Info.plist with the values of a version
target, as Xcode does with Flutter's generated build settings.
"""

load("@rules_apple//apple:providers.bzl", "AppleBundleVersionInfo", "apple_provider")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:macos_one_cpu.bzl", "MACOS_ONE_CPU_ATTR")

visibility(["//flutter/..."])

_TOOL = Label("//flutter/private/tools:apple_bundle_version")

_MIN_OS = {
    "ios": "//command_line_option:ios_minimum_os",
    "macos": "//command_line_option:macos_minimum_os",
}
_CPP_MIN_OS = "//command_line_option:minimum_os_version"

def _app_min_os_transition_impl(settings, attr):
    """Analyzes the application at the app's minimum OS, as the app does.

    rules_apple reads `version` in the configuration of the bundle that names
    it. An extension with another `minimum_os_version` (a widget at 17.0 in
    an app at 15.0) would otherwise analyze, and compile, the whole Flutter
    application a second time. rules_apple's own transition differs between
    the two only in these keys, so setting them back to the app's values
    lands on the configuration the app already built.
    """
    if not attr.minimum_os_version or attr.platform_type not in _MIN_OS:
        return {key: settings[key] for key in _MIN_OS.values() + [_CPP_MIN_OS]}
    out = {key: settings[key] for key in _MIN_OS.values()}
    out[_MIN_OS[attr.platform_type]] = attr.minimum_os_version
    out[_CPP_MIN_OS] = attr.minimum_os_version
    return out

_app_min_os_transition = transition(
    implementation = _app_min_os_transition_impl,
    inputs = _MIN_OS.values() + [_CPP_MIN_OS],
    outputs = _MIN_OS.values() + [_CPP_MIN_OS],
)

def _flutter_apple_bundle_version_impl(ctx):
    application = ctx.attr.application
    if type(application) == "list":
        application = application[0]
    info = application[FlutterApplicationInfo]
    out = ctx.actions.declare_file(ctx.label.name + ".apple_version.json")
    version_file = getattr(info, "version_file", None)
    if not version_file:
        # An application provider made without a version (an older maker):
        # the rules' old default.
        ctx.actions.write(out, json.encode({"build_version": "1.0", "short_version_string": "1.0"}))
        return [
            DefaultInfo(files = depset([out])),
            apple_provider.make_apple_bundle_version_info(version_file = out),
        ]
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = ["version", version_file.path, out.path, str(ctx.label)],
        inputs = [version_file],
        outputs = [out],
        mnemonic = "FlutterAppleBundleVersion",
        progress_message = "Making the bundle version of %{label}",
        toolchain = None,
    )
    return [
        DefaultInfo(files = depset([out])),
        apple_provider.make_apple_bundle_version_info(version_file = out),
    ]

flutter_apple_bundle_version = rule(
    implementation = _flutter_apple_bundle_version_impl,
    doc = """The version of an iOS or macOS bundle and its extensions, from a Flutter application.

`CFBundleShortVersionString` is the build name and `CFBundleVersion` the
build number, as `flutter build ios` and `flutter build macos` set them: only
digits and dots are kept, the name gets three parts (`1.2` is `1.2.0`), a
missing number is the name, and an app that says no version is `1.0`.""",
    attrs = {
        "application": attr.label(
            doc = "The app's `flutter_application`; its `version_file` gives the values.",
            mandatory = True,
            providers = [FlutterApplicationInfo],
            cfg = _app_min_os_transition,
        ),
        "minimum_os_version": attr.string(
            doc = "The app's minimum OS. The application is analyzed at it, so an extension " +
                  "with another minimum does not build the application again. Empty: no change.",
        ),
        "platform_type": attr.string(
            doc = "`ios` or `macos`, the platform of `minimum_os_version`.",
        ),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
        "_macos_one_cpu": MACOS_ONE_CPU_ATTR,
        "_tool": attr.label(
            default = _TOOL,
            executable = True,
            cfg = "exec",
        ),
    },
)

def _flutter_apple_info_plist_version_impl(ctx):
    out = ctx.actions.declare_file("%s/Info.plist" % ctx.label.name)
    version_file = ctx.attr.version[AppleBundleVersionInfo].version_file
    ctx.actions.run(
        executable = ctx.executable._tool,
        arguments = ["plist", version_file.path, ctx.file.src.path, out.path],
        inputs = [version_file, ctx.file.src],
        outputs = [out],
        mnemonic = "FlutterAppleInfoPlistVersion",
        progress_message = "Setting the Flutter build variables of %{label}",
        toolchain = None,
    )
    return [DefaultInfo(files = depset([out]))]

flutter_apple_info_plist_version = rule(
    implementation = _flutter_apple_info_plist_version_impl,
    doc = "An Info.plist with `$(FLUTTER_BUILD_NAME)` and `$(FLUTTER_BUILD_NUMBER)` set from a version target.",
    attrs = {
        "src": attr.label(
            doc = "The Info.plist.",
            mandatory = True,
            allow_single_file = True,
        ),
        "version": attr.label(
            doc = "The bundle's version target (`AppleBundleVersionInfo`).",
            mandatory = True,
            providers = [AppleBundleVersionInfo],
        ),
        "_tool": attr.label(
            default = _TOOL,
            executable = True,
            cfg = "exec",
        ),
    },
)

def apple_app_version(name, application, version, tags, platform_type = "", minimum_os_version = "", visibility = None):
    """The `version` of a `flutter_ios_app` or `flutter_macos_app` on rules_apple.

    Args:
        name: The app's name.
        application: The app's `flutter_application`.
        version: The caller's `version`, or None.
        tags: Tags for the version target.
        platform_type: `ios` or `macos`.
        minimum_os_version: The app's minimum OS (see
            `flutter_apple_bundle_version`).
        visibility: Visibility of the public `<name>_version` target; defaults
            to `["//visibility:public"]`. A collision fallback `__<name>_version`
            is always private.

    Returns:
        The caller's `version`, or the label of `<name>_version`, a public
        `flutter_apple_bundle_version` of `application` that extensions in
        any package can name. If the package already has a target of that name, the version
        target is `__<name>_version` (private) and the build says so.
    """
    if version:
        return version
    target = name + "_version"
    target_visibility = visibility if visibility != None else ["//visibility:public"]
    if native.existing_rule(target):
        fallback = "__" + target

        # buildifier: disable=print
        print(("WARNING: //%s:%s already exists, so %s's version (from its pubspec) is //%s:%s. " +
               "Pass `version = \":%s\"` to %s to use yours instead, or rename yours.") % (
            native.package_name(),
            target,
            name,
            native.package_name(),
            fallback,
            target,
            name,
        ))
        target = fallback
        target_visibility = ["//visibility:private"]
    flutter_apple_bundle_version(
        name = target,
        application = application,
        minimum_os_version = minimum_os_version,
        platform_type = platform_type,
        visibility = target_visibility,
        tags = tags,
    )
    return ":" + target

def apple_info_plist_version(name, info_plist, version, tags):
    """Sets `$(FLUTTER_BUILD_NAME)` and `$(FLUTTER_BUILD_NUMBER)` of an Info.plist.

    Args:
        name: The app's name.
        info_plist: The Info.plist label.
        version: The bundle's version target.
        tags: Tags for the generated target.

    Returns:
        The label of the Info.plist with the values set.
    """
    target = "__%s_info_plist_version" % name
    flutter_apple_info_plist_version(
        name = target,
        src = info_plist,
        version = version,
        tags = tags,
        visibility = ["//visibility:private"],
    )
    return ":" + target
