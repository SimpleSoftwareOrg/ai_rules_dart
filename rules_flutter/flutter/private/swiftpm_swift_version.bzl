"""Compares the Swift version recorded in a `swiftpm_model.json` pin with the host's at build time.

`flutter_swiftpm_host` is a lazy `configure = True` repository rule that detects `xcrun swift --version`
on macOS (and emits an empty version on non-macOS hosts without running `swift`). `flutter_swiftpm_checks`
declares one `swiftpm_swift_version_check` target per `swiftpm_model.json`, attached to the model's
packages, binary targets, and plugin `own` carriers so it is analysed once per model and configuration,
only when an Apple build reaches that model, and adds zero build actions.
"""

load("@bazel_skylib//rules:common_settings.bzl", "BuildSettingInfo")
load("@rules_cc//cc/common:cc_info.bzl", "CcInfo")

# Loaded by the generated BUILD files of `@flutter_swiftpm_host` and `@flutter_swiftpm_checks`,
# which sit in extension repositories rather than under `//flutter/...`.
visibility("public")

SwiftpmHostSwiftInfo = provider(
    doc = "The host's Swift version string (e.g. '6.4.2'), or '' when unavailable (non-macOS).",
    fields = {"version": "String: parsed Swift compiler version, or ''."},
)

def parse_swift_version(output):
    """Extracts `<x.y.z>` from `swift --version` output, or `""` when absent.

    Args:
        output: Combined stdout/stderr of `swift --version`.

    Returns:
        The dotted numeric version string (e.g. `"6.4.2"`), or `""`.
    """
    for line in output.splitlines():
        lower = line.lower()
        idx = lower.find("swift version ")
        if idx < 0:
            continue
        rest = line[idx + len("swift version "):].strip()
        if not rest:
            continue
        token = rest.split(" ")[0].split("-")[0].strip()
        parts = token.split(".")
        if parts and all([p.isdigit() for p in parts]):
            return token
    return ""

def swift_version_check(pinned, host, mode, file = "swiftpm_model.json", target = "//:swiftpm_pin"):
    """Compares a pin's `toolchain.swift` against the host's Swift version.

    Args:
        pinned: `toolchain.swift` from `swiftpm_model.json`.
        host: Host Swift version from `xcrun swift --version`, or `""` when unavailable.
        mode: `"warn"`, `"error"`, or `"off"`.
        file: Model label or file name for messages.
        target: Pin target label for messages.

    Returns:
        `None` when no problem should be reported, or `struct(error, message)`.
    """
    if mode == "off" or not host or not pinned or pinned == host:
        return None
    if mode == "error":
        return struct(
            error = True,
            message = (
                "%s was pinned with Swift %s, host has Swift %s. " +
                "Run: bazel run %s (or pass --@rules_flutter//flutter:swiftpm_swift_version_check=warn to warn instead)"
            ) % (file, pinned, host, target),
        )
    return struct(
        error = False,
        message = (
            "WARNING: %s was pinned with Swift %s, host has Swift %s. " +
            "Manifests with `#if compiler(...)` or `Package@swift-*.swift` may evaluate differently; " +
            "run `bazel run %s` on this Xcode, or silence with --@rules_flutter//flutter:swiftpm_swift_version_check=off."
        ) % (file, pinned, host, target),
    )

def _swiftpm_host_swift_impl(ctx):
    return [SwiftpmHostSwiftInfo(version = ctx.attr.version)]

swiftpm_host_swift = rule(
    implementation = _swiftpm_host_swift_impl,
    attrs = {
        "version": attr.string(default = "", doc = "Detected Swift version on the host, or ''."),
    },
    doc = "Exposes the host's Swift version via `SwiftpmHostSwiftInfo`.",
)

def _swiftpm_swift_version_check_impl(ctx):
    mode = ctx.attr._mode[BuildSettingInfo].value
    if mode != "off" and ctx.attr.host_swift != None:
        host = ctx.attr.host_swift[SwiftpmHostSwiftInfo].version
        result = swift_version_check(
            ctx.attr.pinned_swift,
            host,
            mode,
            ctx.attr.model_file,
            ctx.attr.pin_target,
        )
        if result:
            if result.error:
                fail(result.message)

            # buildifier: disable=print
            print(result.message)
    return [DefaultInfo(files = depset()), CcInfo()]

swiftpm_swift_version_check = rule(
    implementation = _swiftpm_swift_version_check_impl,
    attrs = {
        "model_file": attr.string(mandatory = True, doc = "Model label for messages."),
        "pinned_swift": attr.string(mandatory = True, doc = "Recorded `toolchain.swift`."),
        "pin_target": attr.string(default = "//:swiftpm_pin", doc = "Pin target label for messages."),
        "host_swift": attr.label(
            default = None,
            providers = [SwiftpmHostSwiftInfo],
            doc = "Host Swift version provider; tests may override with a stub or None.",
        ),
        "_mode": attr.label(
            default = Label("//flutter:swiftpm_swift_version_check"),
        ),
    },
    doc = "Checks `toolchain.swift` of one `swiftpm_model.json` against the host's Swift version during analysis.",
)

def _flutter_swiftpm_host_impl(ctx):
    os_name = ctx.os.name.lower()
    version = ""
    if "mac" in os_name or "darwin" in os_name:
        xcode_link = ctx.path("/var/db/xcode_select_link")
        if xcode_link.exists:
            ctx.watch(xcode_link)
        result = ctx.execute(["xcrun", "swift", "--version"])
        if result.return_code == 0:
            version = parse_swift_version(result.stdout + "\n" + result.stderr)
    ctx.file("BUILD.bazel", """\
load("@rules_flutter//flutter/private:swiftpm_swift_version.bzl", "swiftpm_host_swift")

package(default_visibility = ["//visibility:public"])

swiftpm_host_swift(
    name = "host_swift",
    version = {version},
)
""".format(version = repr(version)))

flutter_swiftpm_host = repository_rule(
    implementation = _flutter_swiftpm_host_impl,
    configure = True,
    environ = ["DEVELOPER_DIR", "PATH"],
    doc = "Detects the host's Swift compiler version on macOS (`xcrun swift --version`).",
)

def _flutter_swiftpm_checks_impl(ctx):
    lines = [
        "load(\"@rules_flutter//flutter/private:swiftpm_swift_version.bzl\", \"swiftpm_swift_version_check\")",
        "",
        "package(default_visibility = [\"//visibility:public\"])",
    ]
    for name in sorted(ctx.attr.models.keys()):
        entry = json.decode(ctx.attr.models[name])
        lines.extend([
            "",
            "swiftpm_swift_version_check(",
            "    name = {name},".format(name = repr(name)),
            "    host_swift = select({",
            "        \"@rules_flutter//flutter:swiftpm_swift_version_check_off\": None,",
            "        \"//conditions:default\": \"@flutter_swiftpm_host//:host_swift\",",
            "    }),",
            "    model_file = {file},".format(file = repr(entry["file"])),
            "    pin_target = {pin_target},".format(pin_target = repr(entry["pin_target"])),
            "    pinned_swift = {swift},".format(swift = repr(entry["swift"])),
            ")",
        ])
    ctx.file("BUILD.bazel", "\n".join(lines) + "\n")
    return ctx.repo_metadata(reproducible = True)

flutter_swiftpm_checks = repository_rule(
    implementation = _flutter_swiftpm_checks_impl,
    attrs = {
        "models": attr.string_dict(doc = "Check target name to JSON `{file, swift, pin_target}`."),
    },
    doc = "One `swiftpm_swift_version_check` target per `swiftpm_model.json`.",
)
