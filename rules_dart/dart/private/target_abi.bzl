"""The target platform's OS and CPU, in the Dart VM's names, probed once per configuration."""

visibility(["//dart/..."])

DartTargetAbiInfo = provider(
    doc = "The target platform an executable is built for, in the VM's code-asset names.",
    fields = {
        "os": "str: `macos`, `linux` or `windows`, or empty for another OS.",
        "arch": "str: `arm64`, `x64`, `riscv64` or `arm`, or empty for another CPU.",
    },
)

# Named after the DART arch, not the Bazel constraint value. The set covers every CPU rules_dart registers a
# toolchain for, so a user who brings their own cc toolchain for one of them is not blocked here.
_OS = {name: "@platforms//os:" + name for name in ("macos", "linux", "windows")}
_ARCH = {"arm64": "aarch64", "x64": "x86_64", "riscv64": "riscv64", "arm": "armv7"}

def _target_abi_impl(ctx):
    def first(prefix, names):
        for name in names:
            if ctx.target_platform_has_constraint(getattr(ctx.attr, prefix + name)[platform_common.ConstraintValueInfo]):
                return name
        return ""

    return [DartTargetAbiInfo(os = first("_os_", _OS), arch = first("_cpu_", _ARCH))]

target_abi = rule(
    implementation = _target_abi_impl,
    attrs = {"_os_" + name: attr.label(default = label) for name, label in _OS.items()} |
            {"_cpu_" + name: attr.label(default = "@platforms//cpu:" + cpu) for name, cpu in _ARCH.items()},
    doc = "Names the target platform (`DartTargetAbiInfo`), so an executable depends on one target, not on nine constraints.",
)
