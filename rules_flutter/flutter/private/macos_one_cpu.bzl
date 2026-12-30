"""Refuses a macOS app build for more than one CPU type.

`--macos_cpus=arm64,x86_64` makes rules_apple build the Runner for both CPU
types and join them, but `App.framework` holds the Dart code for one CPU type
only: it goes into the bundle through `additional_contents`, which rules_apple
does not split. Such an app does not start on the other Mac, so the build
fails at analysis instead.

The check is a transition on `MACOS_ONE_CPU_ATTR`, a private attribute of
every macOS rule that reads the Flutter application: the framework, native
libraries, privacy manifests, debug kernel, registrant, plugin aggregator and
bundle version. One rule without it is enough to lose the reason: Bazel stops at
the first error, and that can be the toolchain the application lacks.
A transition sees the flag, which a macro does not. Bazel applies a rule's
transitions before it analyzes any of the rule's deps, so the build stops
before it analyzes the application for the second CPU type, with this error
and not "No matching toolchains" for that CPU type. (On the `application`
attribute itself the transition would turn `ctx.attr.application` into a
list.)

The framework and native-library rules take the Flutter toolchain as optional
for the same reason: rules_apple configures the bundle for the first CPU type,
so with `--macos_cpus=x86_64,arm64` on an Apple silicon Mac they are
themselves configured for the CPU type that has no toolchain.

A `--macos_cpus` in a `.bazelrc` for other targets stays harmless: only these
rules read it.
"""

visibility(["//flutter/..."])

_MACOS_CPUS = "//command_line_option:macos_cpus"

def macos_two_cpus_error(cpus):
    """Returns the error for a `--macos_cpus` value, or None for one CPU type at most.

    Args:
      cpus: The `--macos_cpus` list.

    Returns:
      The error text, or None when the list names at most one CPU type.
    """
    distinct = []
    for cpu in cpus:
        if cpu not in distinct:
            distinct.append(cpu)
    if len(distinct) < 2:
        return None
    named = ", ".join(distinct[:-1]) + " and " + distinct[-1]
    return ("flutter_macos_app: --macos_cpus has %s, but these rules build the Dart code for one " +
            "CPU type only. Build one app for each CPU type, on a Mac of that type. See the macOS " +
            "section of the rules_flutter README.") % named

def _macos_one_cpu_transition_impl(settings, attr):
    # The plugin aggregator (`platform`) and the bundle version (`platform_type`) serve iOS as
    # well, where `--macos_cpus` means nothing.
    if "ios" in [getattr(attr, "platform", None), getattr(attr, "platform_type", None)]:
        return {}
    error = macos_two_cpus_error(settings[_MACOS_CPUS])
    if error:
        fail(error)
    return {}

# Changes nothing; fails when `--macos_cpus` names more than one CPU type.
_macos_one_cpu_transition = transition(
    implementation = _macos_one_cpu_transition_impl,
    inputs = [_MACOS_CPUS],
    outputs = [],
)

# The check, as a private attribute of a rule that reads a Flutter application.
MACOS_ONE_CPU_ATTR = attr.label(
    default = Label("//flutter/private:macos_one_cpu_check"),
    cfg = _macos_one_cpu_transition,
    doc = "Fails the build when `--macos_cpus` names more than one CPU type (`macos_one_cpu.bzl`).",
)
