"""The toolchains of the container (linux-arm64), which stands in for a Mac.

The Apple rules only plan their steps for a Mac, so the container has an execution platform that says macOS. The Dart and
Flutter programs of a build must still be the ones that run in the container.

The labels are canonical, as this file is in a repository of the image and not in a module. They are the same in every
project: `test/image_test.py` fails when a release of the rules changes one.
"""

_MAC = ["@@platforms//os:macos", "@@platforms//cpu:aarch64"]
_LINUX = ["@@platforms//os:linux", "@@platforms//cpu:aarch64"]
_IOS = ["@@platforms//os:ios", "@@platforms//cpu:aarch64"]

_DART = "@@ai_rules_dart+//dart:"
_FLUTTER = "@@ai_rules_flutter+//flutter"
_SDK = "@@ai_rules_flutter++flutter+flutter_"

def ios_toolchains(name):
    """For iOS apps: gives the steps that run "on the Mac" the Linux programs of the container.

    Args:
        name: The start of the toolchains' names.
    """
    _toolchains(name, [
        ("dart", _DART + "toolchain_type", _MAC, _MAC, _SDK + "linux-arm64//:dart_toolchain"),
        # A program for "the Mac" that a step on Linux builds: also for Linux.
        ("dart_on_linux", _DART + "toolchain_type", _LINUX, _MAC, _SDK + "linux-arm64//:dart_toolchain"),
        ("dart_exec_tools", _DART + "exec_tools_toolchain_type", _MAC, [], _SDK + "linux-arm64//:dart_toolchain"),
        ("flutter", _FLUTTER + ":toolchain_type", _MAC, _MAC, _SDK + "desktop_cross_linux-arm64_darwin-arm64//:flutter_toolchain"),
        ("flutter_ios", _FLUTTER + ":toolchain_type", _MAC, _IOS, _SDK + "cross_linux-arm64_ios-arm64//:flutter_toolchain"),
        ("font_subset", _FLUTTER + "/private:font_subset_toolchain_type", _MAC, [], _SDK + "linux-arm64//:font_subset_toolchain"),
        ("product_tools", _FLUTTER + "/private:product_tools_toolchain_type", _MAC, [], _SDK + "linux-arm64//:product_tools_toolchain"),
    ])

def macos_toolchains(name):
    """For macOS apps: every step of Dart and Flutter runs on the Linux platform.

    The Dart SDK for a macOS target must not be asked for from two execution platforms, as above: those are two actions
    with one output, which Bazel refuses. For iOS the two are in different configurations.

    Args:
        name: The start of the toolchains' names.
    """
    _toolchains(name, [
        ("dart", _DART + "toolchain_type", _LINUX, _MAC, _SDK + "linux-arm64//:dart_toolchain"),
        ("flutter", _FLUTTER + ":toolchain_type", _LINUX, _MAC, _SDK + "desktop_cross_linux-arm64_darwin-arm64//:flutter_toolchain"),
        # The compiler for release apps is a program for the Mac. A debug app asks for it and does not run it.
        ("aot", _FLUTTER + "/private:aot_toolchain_type", _LINUX, _MAC, _SDK + "darwin-arm64//:aot_toolchain"),
    ])

def _toolchains(name, toolchains):
    for tool, kind, exec, target, toolchain in toolchains:
        native.toolchain(
            name = "%s_%s" % (name, tool),
            exec_compatible_with = exec,
            target_compatible_with = target,
            toolchain = toolchain,
            toolchain_type = kind,
            visibility = ["//visibility:public"],
        )
