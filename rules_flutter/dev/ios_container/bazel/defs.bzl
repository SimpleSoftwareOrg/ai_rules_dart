"""The toolchains of a container that stands in for a Mac."""

_MAC = [
    "@platforms//os:macos",
    "@platforms//cpu:aarch64",
]

_LINUX = {
    "linux-arm64": ["@platforms//os:linux", "@platforms//cpu:aarch64"],
    "linux-x64": ["@platforms//os:linux", "@platforms//cpu:x86_64"],
}

_PYTHON = {
    "linux-arm64": "aarch64-unknown-linux-gnu",
    "linux-x64": "x86_64-unknown-linux-gnu",
}

def container_toolchains(name, host):
    """Gives the steps that run "on the Mac" the Linux programs of the container.

    The Apple rules only plan their steps for a Mac, so the container's execution platform says macOS. The
    Dart, Flutter and Python programs of those steps must still be the ones that run in the container.

    Args:
        name: The start of the toolchains' names.
        host: What the container is: linux-arm64 or linux-x64.
    """
    flutter = "@@ai_rules_flutter++flutter+flutter_"
    python = "@@rules_python++python+python_3_11_%s//:" % _PYTHON[host]
    for tool, kind, exec, target, toolchain in [
        ("dart", "@rules_dart//dart:toolchain_type", _MAC, _MAC, flutter + host + "//:dart_toolchain"),
        # A program for "the Mac" that a step on Linux builds: also for Linux.
        ("dart_on_linux", "@rules_dart//dart:toolchain_type", _LINUX[host], _MAC, flutter + host + "//:dart_toolchain"),
        ("dart_exec_tools", "@rules_dart//dart:exec_tools_toolchain_type", _MAC, [], flutter + host + "//:dart_toolchain"),
        ("flutter", "@rules_flutter//flutter:toolchain_type", _MAC, _MAC, flutter + "desktop_cross_%s_darwin-arm64//:flutter_toolchain" % host),
        ("flutter_ios", "@rules_flutter//flutter:toolchain_type", _MAC, ["@platforms//os:ios", "@platforms//cpu:aarch64"], flutter + "cross_%s_ios-arm64//:flutter_toolchain" % host),
        ("font_subset", "@rules_flutter//flutter/private:font_subset_toolchain_type", _MAC, [], flutter + host + "//:font_subset_toolchain"),
        ("product_tools", "@rules_flutter//flutter/private:product_tools_toolchain_type", _MAC, [], flutter + host + "//:product_tools_toolchain"),
        ("python", "@@rules_python+//python:toolchain_type", _LINUX[host], _MAC, python + "python_runtimes"),
        ("python_cc", "@@rules_python+//python/cc:toolchain_type", _LINUX[host], _MAC, python + "py_cc_toolchain"),
        ("python_exec_tools", "@@rules_python+//python:exec_tools_toolchain_type", _LINUX[host], _MAC, python + "py_exec_tools_toolchain"),
    ]:
        native.toolchain(
            name = "%s_%s" % (name, tool),
            exec_compatible_with = exec,
            target_compatible_with = target,
            toolchain = toolchain,
            toolchain_type = kind,
            visibility = ["//visibility:public"],
        )
