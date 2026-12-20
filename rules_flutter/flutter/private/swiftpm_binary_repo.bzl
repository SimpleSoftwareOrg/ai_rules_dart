"""The repository rule of one SwiftPM binary target (slice 4 of docs/swiftpm-model.md).

Downloads the target's zip by `url` with the manifest `checksum` as its sha256, finds the xcframework in it,
reads whether its binary is a static archive or a dynamic library, and writes a BUILD file with one
`flutter_apple_xcframework_import` named like the target. It runs no `swift` and reads no `Package.swift`.
"""

load(":download.bzl", "pinned_download")
load(":flutter_pub_walk.bzl", "PUB_WALK_BOUND")
load(
    ":swiftpm_binary.bzl",
    "HEADER_BYTES",
    "swiftpm_binary_build",
    "swiftpm_binary_linkage",
    "swiftpm_binary_mismatch_message",
    "swiftpm_binary_owner_phrase",
    "swiftpm_binary_parse_od",
    "swiftpm_binary_pick_xcframework",
)

visibility(["//flutter/..."])

_ARCHIVE = ".swiftpm_binary.zip"

def _xcframeworks(ctx):
    """The paths of the `.xcframework` directories in the extracted zip, found by a bounded walk."""
    found = []
    stack = ["."]
    for _ in range(PUB_WALK_BOUND):
        if not stack:
            break
        current = stack.pop()
        for child in ctx.path(current).readdir():
            if not child.is_dir:
                continue
            full = child.basename if current == "." else current + "/" + child.basename
            if child.basename.endswith(".xcframework"):
                found.append(full)
            elif child.basename != "__MACOSX":
                stack.append(full)
    return sorted(found)

def _slice_binary(ctx, xcframework):
    """The path of one slice's binary, the same linkage as every other slice's."""
    for slice_dir in sorted(ctx.path(xcframework).readdir(), key = lambda p: p.basename):
        if not slice_dir.is_dir:
            continue
        for entry in sorted(slice_dir.readdir(), key = lambda p: p.basename):
            name = entry.basename
            if name.endswith(".framework"):
                stem = name[:-len(".framework")]
                binary = entry.get_child(stem)
                if binary.exists:
                    return binary
                for sub in (("Versions", "Current", stem), ("Versions", "A", stem)):
                    alt = entry.get_child(*sub)
                    if alt.exists:
                        return alt
                return binary
            if name.endswith(".a") or name.endswith(".dylib"):
                return entry
    return None

def _read_at(ctx, binary):
    def read(offset):
        result = ctx.execute(["od", "-An", "-tx1", "-j", str(offset), "-N", str(HEADER_BYTES), str(binary)])
        if result.return_code != 0:
            return []
        return swiftpm_binary_parse_od(result.stdout)

    return read

_NOT_FETCHED = "no URL answered, or the file at that URL does not have the manifest checksum"

def swiftpm_binary_inspect_xcframework(ctx, xcframework):
    """Detect whether an `.xcframework` directory holds static or dynamic binaries.

    Args:
        ctx: Repository context providing `.path(...)` and `.execute(...)`.
        xcframework: Repo-relative path to the `.xcframework` directory.

    Returns:
        `struct(ok, linkage, error)`: `linkage` is `"static"` or `"dynamic"` when `ok` is True.
    """
    binary = _slice_binary(ctx, xcframework)
    if binary == None:
        return struct(
            ok = False,
            linkage = "",
            error = "no slice of {path} holds a framework, `.a` or `.dylib`".format(path = xcframework),
        )
    read = _read_at(ctx, binary)
    kind = swiftpm_binary_linkage(read(0), read)
    if kind.error:
        return struct(
            ok = False,
            linkage = "",
            error = "{path} is {error}".format(path = binary, error = kind.error),
        )
    return struct(ok = True, linkage = kind.linkage, error = "")

def _impl(ctx):
    plugin_owner = getattr(ctx.attr, "plugin", "")
    is_plugin = bool(plugin_owner)
    owner_name = plugin_owner if is_plugin else ctx.attr.identity
    owner = swiftpm_binary_owner_phrase(owner_name, plugin = is_plugin)
    target = ctx.attr.target
    fetched = pinned_download(ctx, url = [ctx.attr.url], output = _ARCHIVE, sha256 = ctx.attr.checksum, allow_fail = True)
    if not fetched.success:
        fail(swiftpm_binary_mismatch_message(owner_name, target, ctx.attr.url, ctx.attr.checksum, _NOT_FETCHED, plugin = is_plugin))
    ctx.extract(_ARCHIVE, type = "zip")
    ctx.delete(_ARCHIVE)

    picked = swiftpm_binary_pick_xcframework(_xcframeworks(ctx), target)
    if picked.error:
        fail("{owner}: binary target {target}: {error}.".format(owner = owner, target = repr(target), error = picked.error))
    inspected = swiftpm_binary_inspect_xcframework(ctx, picked.path)
    if not inspected.ok:
        fail("{owner}: binary target {target}: {error}.".format(owner = owner, target = repr(target), error = inspected.error))
    ctx.file("BUILD.bazel", swiftpm_binary_build(owner_name, target, picked.path, inspected.linkage, version_checks = ctx.attr.version_checks))
    return ctx.repo_metadata(reproducible = True)

swiftpm_binary_target = repository_rule(
    implementation = _impl,
    doc = "One binary target of `swiftpm_model.json`: its zip, fetched by `url` and `checksum`, imported as an xcframework.",
    attrs = {
        "checksum": attr.string(mandatory = True, doc = "The manifest `checksum`: the sha256 of the zip."),
        "identity": attr.string(mandatory = True, doc = "The SwiftPM identity of the package."),
        "plugin": attr.string(default = "", doc = "Comma-separated plugin name(s) owning this binary target, when declared in a plugin's own manifest."),
        "target": attr.string(mandatory = True, doc = "The binary target's name."),
        "url": attr.string(mandatory = True, doc = "The zip's URL."),
        "version_checks": attr.string_list(doc = "Analysis-time Swift version check labels for the models that reach this target."),
    },
)
