"""Resources of a SwiftPM model target (slice 5 of docs/swiftpm-model.md).

A target with `resources` gets a `<Package>_<Target>.bundle`, as stock SwiftPM puts it, and the
accessor its sources use: `Bundle.module` for a Swift target, `SWIFTPM_MODULE_BUNDLE` for a Clang one.
This file has the pure functions that plan the bundle and write the accessors and BUILD text (the
reader, `flutter_pub_apple_swiftpm.bzl`, calls them), the repository-rule helper that lists the files
of a resource directory, and (in `swiftpm_resource_bundle.bzl`, which a generated BUILD file loads) the `swiftpm_resource_bundle` rule.

The resource actions are their own: the bundle is built by `swiftpm_resource_bundle` (symlinks and one
`Info.plist`), reached from the library only through `data`, which no compile action reads. So a
resource file that changes runs no `SwiftCompile` or `ObjcCompile`, and a source file that changes
copies no resource. The accessors are written by the repository rule from names only. The exception is
`embedInCode`: the resource becomes a source file (a `genrule`), so a change to it recompiles by design.
"""

load(":swiftpm_paths.bzl", "swiftpm_join_path", "swiftpm_normalize_relative_path")

visibility(["//flutter/...", "//tests/..."])

# Files `process` compiles or converts for a platform in stock SwiftPM, and what rules_apple does with
# each. A target with one gets its bundle from `apple_resource_bundle`, which sorts a resource by its
# path into a bucket (`apple/internal/resources.bzl`, `_bucketize_data`, the same lines in 4.5.3, the oldest
# this module supports, and 5.2.0, the newest it is tested with) and processes each bucket
# (`apple/internal/partials/support/resources_support.bzl`, `PROVIDER_TO_FIELD_ACTION`):
#
# - `.xcassets`: bucket `asset_catalogs` (`".xcassets/" in path`, resources.bzl:262-265), actool.
# - `.storyboard`, `.xib`: buckets `storyboards` (:255) and `xibs` (:258), ibtool.
# - `.xcdatamodeld`, `.xcdatamodel`, `.xcmappingmodel`: bucket `datamodels` (:267), momc and mapc
#   (`_datamodels`, `_compile_datamodels`).
# - `.xcstrings`: bucket `xcstrings` (:253), `_xcstrings`, which runs xcstringstool (`xcstrings.bzl`).
# - `.metal`: bucket `metals` (:279), `_metals`, into `default.metallib`.
# - `.mlmodel`: bucket `mlmodels` (:285), `_mlmodels`, coremlc, into `<name>.mlmodelc`.
#
# The bundle then holds `Assets.car`, `.storyboardc`, `.nib`, `.momd`, `.mom`, `.cdm`, `<lang>.lproj/*.strings`,
# `default.metallib` and `.mlmodelc`, as stock puts there (`e2e/swiftpm_model_reader/oracle`).
_PROCESSED_SUFFIXES = [".xcassets", ".storyboard", ".xib", ".xcdatamodeld", ".xcdatamodel", ".xcmappingmodel", ".xcstrings", ".metal", ".mlmodel"]

# Kinds `process` compiles in stock SwiftPM for which rules_apple's bundle has no action (the same in
# 4.5.3 and 5.2.0), each with the reason the plan gives. They stay refused: a build must not copy raw or
# drop what stock compiles.
_REFUSED_SUFFIXES = {
    ".intentdefinition": "rules_apple has no bucket for `.intentdefinition` (resources.bzl `_bucketize_data` lists none, and `intent.bzl` only generates sources), so the bundle would hold the file uncompiled",
    ".mlpackage": "rules_apple's `mlmodels` bucket takes a path that ends in `.mlpackage` (resources.bzl:285), and the files inside the package directory do not, so the bundle would hold them uncompiled",
}

# rules_apple sends every `.h` of a bundle to the Metal compiler (resources.bzl:279) instead of the bundle.
_METAL_HEADER_SUFFIX = ".h"

_C99_OK = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_"

_BOUND = 1000000

def _c99(name):
    return "".join([name[i] if name[i] in _C99_OK else "_" for i in range(len(name))])

def _basename(path):
    return path.rsplit("/", 1)[-1]

def swiftpm_bundle_name(package_name, target_name):
    """The bundle directory name SwiftPM gives a target's resources.

    Args:
        package_name: The manifest's `name:` (the identity when the model has none).
        target_name: The target name.

    Returns:
        `<Package>_<Target>.bundle`.
    """
    return "{package}_{target}.bundle".format(package = package_name, target = target_name)

def _resource_path(root, path, package_dir):
    """Where a resource is. SwiftPM takes one outside its target's directory, as long as it is in the package.

    Args:
        root: The target's directory, relative to the repository root.
        path: The resource's path, relative to `root`, as the model has it.
        package_dir: The package's directory, relative to the repository root.

    Returns:
        `struct(ok, path)`: `path` is relative to `root`, with `..` only at its start. `ok` is False
        for a path outside the package.
    """
    ups = 0
    parts = []
    for part in path.split("/"):
        if part == "..":
            if parts:
                parts.pop()
            else:
                ups += 1
        elif part not in ("", "."):
            parts.append(part)
    relative = "/".join([".."] * ups + parts)
    full = swiftpm_normalize_relative_path(swiftpm_join_path(root, relative))
    inside = full.ok and (package_dir == "" or (full.path + "/").startswith(package_dir + "/"))
    return struct(ok = inside and not path.startswith("/"), path = relative)

def swiftpm_resource_file(root, file):
    """The path of a file that `swiftpm_list_resource_files` listed, relative to the repository root.

    Args:
        root: The target's directory, relative to the repository root.
        file: The file as listed.

    Returns:
        The path.
    """
    return swiftpm_normalize_relative_path(swiftpm_join_path(root, file)).path

def swiftpm_list_resource_files(ctx, root, target, package_dir = ""):
    """Lists the files of a target's resources. For a repository rule.

    Args:
        ctx: The repository context, with the package extracted in its directory.
        root: The target's directory, relative to the repository root.
        target: The target's model entry.
        package_dir: The package's directory, relative to the repository root.

    Returns:
        A dict of each resource's `path` to the list of files under it (relative to `root`, with `..`
        at the start for one outside it; the path itself for a file). A resource that does not exist
        or is outside the package is absent.
    """
    listing = {}
    for resource in target.get("resources", []):
        relative = _resource_path(root, resource["path"], package_dir)
        if not relative.ok:
            continue
        top = relative.path
        path = ctx.path(swiftpm_resource_file(root, top) or ".")
        if not path.exists:
            continue
        if not path.is_dir:
            listing[resource["path"]] = [top]
            continue
        found = []
        stack = [top]
        for _ in range(_BOUND):
            if not stack:
                break
            current = stack.pop()
            for child in ctx.path(swiftpm_resource_file(root, current) or ".").readdir():
                full = swiftpm_join_path(current, child.basename)
                if child.is_dir:
                    stack.append(full)
                else:
                    found.append(full)
        listing[resource["path"]] = sorted(found)
    return listing

def _lproj_suffix(parts):
    """The path from the first `<lang>.lproj` component on, or None."""
    for i, part in enumerate(parts):
        if part.endswith(".lproj"):
            return "/".join(parts[i:])
    return None

def swiftpm_resource_plan(package_name, target_name, root, resources, listing, default_localization = "", package_dir = ""):
    """What the bundle of one target holds.

    Stock SwiftPM puts a `process`ed file at the bundle's root, keeping the `<lang>.lproj` directory
    of a localized one, and a `copy`ed file or directory under its own name. `embedInCode` files are
    not in the bundle; they become a source.

    Args:
        package_name: The manifest's `name:` (the identity when the model has none).
        target_name: The target name.
        root: The target's directory, relative to the package root.
        resources: The model target's `resources` (`path`, `rule` and, for `process`, the `localization` the
            pin resolved; paths relative to `root`).
        listing: What `swiftpm_list_resource_files` returned.
        default_localization: The package's `defaultLocalization`, or "".
        package_dir: The package's directory, relative to the repository root.

    Returns:
        `struct(ok, error, bundle, entries, embeds, info, compiled)`. `compiled` lists the files of a bundle that rules_apple builds (the plan has a compiled kind), or is empty. `entries` is a list of
        `struct(src, dest)`, `src` relative to the package root and `dest` relative to the bundle;
        `embeds` a list of `struct(src, name)`; `info` the text of the bundle's `Info.plist`. `bundle`
        is "" when nothing goes in a bundle (a target with only `embedInCode` resources).
    """
    entries = {}
    embeds = []
    dests = {}
    compiles = False
    plain_only = ""
    for resource in resources:
        place = _resource_path(root, resource["path"], package_dir)
        if not place.ok:
            return _refuse("resource {path} is outside the package".format(path = repr(resource["path"])))
        files = listing.get(resource["path"])
        if not files:
            return _refuse("resource {path} does not exist or is empty".format(path = repr(resource["path"])))
        rule = resource["rule"]
        top = place.path
        for file in files:
            src = swiftpm_resource_file(root, file)
            parts = file.split("/")
            unit = ""
            if rule == "embed_in_code":
                embeds.append(struct(src = src, name = _c99(_basename(file))))
                continue
            if rule == "process":
                for index, part in enumerate(parts):
                    for suffix, why in _REFUSED_SUFFIXES.items():
                        if part.endswith(suffix):
                            return _refuse("resource {path} is {part}, which `process` compiles in stock SwiftPM, and {why}".format(path = repr(resource["path"]), part = repr(part), why = why))
                    for suffix in _PROCESSED_SUFFIXES:
                        if part.endswith(suffix):
                            compiles = True
                            if not unit:
                                unit = "/".join(parts[:index + 1])

                # A file outside an `<lang>.lproj` directory that the manifest localizes goes in one.
                localization = resource.get("localization", "")
                dest = _lproj_suffix(parts) or (localization + ".lproj/" + parts[-1] if localization else parts[-1])
                if localization and not _lproj_suffix(parts) and not plain_only:
                    plain_only = "resource {path} is localized to {lang}, which rules_apple's bundle cannot place for a file outside an `<lang>.lproj` directory".format(path = repr(resource["path"]), lang = repr(localization))
            elif rule == "copy":
                if not plain_only:
                    plain_only = "resource {path} is `copy`, which keeps its directory layout, and rules_apple's bundle flattens it".format(path = repr(resource["path"]))

                # `copy`: a directory keeps its name, a file is put at the root.
                below = file[len(top) + 1:] if file != top else ""
                dest = _basename(top) + "/" + below if below else _basename(top)
            else:
                return _refuse("resource {path} has unsupported rule {rule}".format(path = repr(resource["path"]), rule = repr(rule)))
            if dest == "Info.plist":
                return _refuse("resource {path} would replace the bundle's Info.plist".format(path = repr(resource["path"])))

            # The files inside one catalog or model directory are one unit and name its single place.
            key = dest
            owner = src
            if unit:
                key = parts[len(unit.split("/")) - 1]
                owner = swiftpm_resource_file(root, unit)
            if key in dests and dests[key] != owner:
                return _refuse("resources {a} and {b} both go to {dest} in the bundle".format(a = repr(dests[key]), b = repr(owner), dest = repr(key)))
            if src in entries:
                return _refuse("resource file {src} is named by two resources".format(src = repr(src)))
            dests[key] = owner
            entries[src] = dest
    sorted_entries = [struct(src = src, dest = entries[src]) for src in sorted(entries.keys())]
    if not sorted_entries:
        return struct(ok = True, error = "", bundle = "", entries = [], embeds = embeds, info = "", compiled = [])
    if compiles:
        for entry in sorted_entries:
            if entry.src.endswith(_METAL_HEADER_SUFFIX):
                return _refuse("target {target} has resource file {src} next to a resource that `process` compiles, and rules_apple's bundle hands every `.h` to the Metal compiler instead of copying it".format(target = repr(target_name), src = repr(entry.src)))
    if compiles and plain_only:
        return _refuse("target {target} has a resource that `process` compiles in stock SwiftPM, and {why}; make every resource of the target `process` or move the `copy` and localized ones to another target".format(target = repr(target_name), why = plain_only))
    region = ""
    if default_localization:
        region = "\n    <key>CFBundleDevelopmentRegion</key>\n    <string>{region}</string>".format(region = default_localization)
    info = "\n".join([
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
        "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
        "<plist version=\"1.0\">",
        "<dict>",
        "    <key>CFBundleIdentifier</key>",
        "    <string>{identifier}</string>".format(identifier = "swiftpm." + _c99(package_name + "." + target_name).replace("_", "-")),
        "    <key>CFBundleName</key>",
        "    <string>{name}</string>".format(name = package_name + "_" + target_name) + region,
        "    <key>CFBundlePackageType</key>",
        "    <string>BNDL</string>",
        "</dict>",
        "</plist>",
        "",
    ])
    return struct(
        ok = True,
        error = "",
        bundle = swiftpm_bundle_name(package_name, target_name),
        entries = sorted_entries,
        embeds = embeds,
        info = info,
        compiled = [e.src for e in sorted_entries] if compiles else [],
    )

def _refuse(message):
    return struct(ok = False, error = message, bundle = "", entries = [], embeds = [], info = "", compiled = [])

def _swift_accessor(bundle):
    return "\n".join([
        "import Foundation",
        "",
        "private final class SwiftPMBundleFinder {}",
        "",
        "extension Foundation.Bundle {",
        "    /// The resource bundle of this target.",
        "    static let module: Bundle = {",
        "        let name = {bundle}".replace("{bundle}", "\"" + bundle + "\""),
        "        let candidates = [",
        "            // App bundle resources (Contents/Resources on macOS, bundle root on iOS).",
        "            Bundle.main.resourceURL,",
        "            // Framework or test bundle containing this static library when Bundle.main is the test runner.",
        "            Bundle(for: SwiftPMBundleFinder.self).resourceURL,",
        "            // Next to the executable or test bundle (CLI tools and macOS test binaries).",
        "            Bundle.main.executableURL?.deletingLastPathComponent(),",
        "            Bundle(for: SwiftPMBundleFinder.self).bundleURL.deletingLastPathComponent(),",
        "            Bundle(for: SwiftPMBundleFinder.self).bundleURL,",
        "            Bundle.main.bundleURL,",
        "        ]",
        "        for candidate in candidates {",
        "            if let path = candidate?.appendingPathComponent(name).path, let found = Bundle(path: path) {",
        "                return found",
        "            }",
        "        }",
        "        fatalError(\"unable to find bundle named \\(name)\")",
        "    }()",
        "}",
        "",
    ])

def _clang_accessor_header(function):
    return "\n".join([
        "#if __OBJC__",
        "#import <Foundation/Foundation.h>",
        "",
        "#if __cplusplus",
        "extern \"C\" {",
        "#endif",
        "",
        "NSBundle* {function}(void);".replace("{function}", function),
        "#define SWIFTPM_MODULE_BUNDLE {function}()".replace("{function}", function),
        "",
        "#if __cplusplus",
        "}",
        "#endif",
        "#endif",
        "",
    ])

def _clang_accessor_source(function, header, bundle):
    finder = function + "_SwiftPMBundleFinder"
    return "\n".join([
        "#import \"{header}\"".replace("{header}", header),
        "",
        "@interface {finder} : NSObject".replace("{finder}", finder),
        "@end",
        "@implementation {finder}".replace("{finder}", finder),
        "@end",
        "",
        "NSBundle* {function}(void) {".replace("{function}", function),
        "    static NSBundle *found = nil;",
        "    static dispatch_once_t once;",
        "    dispatch_once(&once, ^{",
        "        NSBundle *selfBundle = [NSBundle bundleForClass:[{finder} class]];".replace("{finder}", finder),
        "        NSURL *candidates[] = {",
        "            [NSBundle mainBundle].resourceURL,",
        "            selfBundle.resourceURL,",
        "            [NSBundle mainBundle].executableURL.URLByDeletingLastPathComponent,",
        "            selfBundle.bundleURL.URLByDeletingLastPathComponent,",
        "            selfBundle.bundleURL,",
        "            [NSBundle mainBundle].bundleURL,",
        "        };",
        "        for (NSUInteger i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {",
        "            if (candidates[i] == nil) continue;",
        "            NSURL *bundleURL = [candidates[i] URLByAppendingPathComponent:@\"{bundle}\"];".replace("{bundle}", bundle),
        "            NSBundle *bundle = bundleURL ? [NSBundle bundleWithURL:bundleURL] : nil;",
        "            if (bundle) { found = bundle; break; }",
        "        }",
        "    });",
        "    if (!found) {",
        "        [NSException raise:NSInternalInconsistencyException format:@\"unable to find bundle named {bundle}\"];".replace("{bundle}", bundle),
        "    }",
        "    return found;",
        "}",
        "",
    ])

def swiftpm_clang_accessor(target_name, bundle, directory):
    """The `SWIFTPM_MODULE_BUNDLE` accessor of a Clang target with resources, as stock SwiftPM writes it.

    Stock SwiftPM (and Xcode) compiles every source of such a target with `-include` of the accessor's
    header. The header imports Foundation, so a source of the target compiles even where its own headers
    use `NSObject` without importing it (`sqflite_darwin`'s `SqfliteCursor.h`, #892).

    Args:
        target_name: The target name.
        bundle: The bundle's name (`swiftpm_bundle_name`).
        directory: The directory the header and source go in, relative to the repository root. It holds
            nothing else, so it is the only include directory the accessor adds.

    Returns:
        `struct(header, files, hdr, src)`: the header's file name (for `-include` through the include
        directory), the generated files (path to content), and the header's and source's paths.
    """
    function = _c99(target_name) + "_SWIFTPM_MODULE_BUNDLE"
    header = target_name + "_resource_bundle_accessor.h"
    hdr = swiftpm_join_path(directory, header)
    src = swiftpm_join_path(directory, target_name + "_resource_bundle_accessor.m")
    files = {
        hdr: _clang_accessor_header(function),
        src: _clang_accessor_source(function, header, bundle),
    }
    return struct(header = header, files = files, hdr = hdr, src = src)

def _embed_cmd(kind, embeds):
    """The shell text of the `genrule` that writes the embedded-resources source."""
    lines = []
    if kind == "swift":
        lines.append("echo 'enum PackageResources {'")
    for embed in embeds:
        if kind == "swift":
            lines.append("echo -n '    static let {name}: [UInt8] = ['".format(name = embed.name))
        else:
            lines.append("echo -n 'const unsigned char PackageResources_{name}[] = {{'".format(name = embed.name))
        lines.append("od -An -v -tu1 \"$(location {src})\" | tr -s ' \\n' ',' | sed 's/^,//;s/,$$//' | tr -d '\\n'".format(src = embed.src))
        lines.append("echo ']'" if kind == "swift" else "echo '};'")
        if kind != "swift":
            lines.append("echo 'const unsigned long PackageResources_{name}_length = sizeof(PackageResources_{name});'".format(name = embed.name))
    if kind == "swift":
        lines.append("echo '}'")
    return "( " + "; ".join(lines) + " ) > $@"

def swiftpm_resource_contribution(target_name, kind, root, plan, target_suffix = "", platform = "auto"):
    """The files, labels and BUILD text one target's resources add to its library.

    Args:
        target_name: The target name.
        kind: `swift` or `clang`.
        root: The target's directory, relative to the package root.
        plan: What `swiftpm_resource_plan` returned (ok).
        target_suffix: Optional suffix appended to generated Bazel target names
            (e.g., `"_macos"` when a spoke emits separate iOS and macOS own bundles).
        platform: Layout platform (`"auto"`, `"ios"`, or `"macos"`) for `swiftpm_resource_bundle`.

    Returns:
        `struct(srcs, private_hdrs, includes, copts, data, files, blocks, loads)`: sources to add to the
        library's, private headers, include directories, compiler options, `data` labels, the
        generated files (path to content), BUILD blocks, and the `load` lines the blocks need.
    """
    srcs = []
    hdrs = []
    includes = []
    copts = []
    data = []
    files = {}
    blocks = []
    loads = []
    stem = target_name + target_suffix
    if plan.bundle:
        bundle = plan.bundle
        if kind == "swift":
            path = swiftpm_join_path(root, stem + "_resource_bundle_accessor.swift")
            files[path] = _swift_accessor(bundle)
            srcs.append(path)
        else:
            # The accessor lives in a directory of its own, the only include directory this adds, so a
            # dependent does not see the target's private headers.
            private = swiftpm_join_path(root, "_swiftpm_resources" + target_suffix)
            accessor = swiftpm_clang_accessor(stem, bundle, private)
            files.update(accessor.files)
            srcs.append(accessor.src)
            hdrs.append(accessor.hdr)
            includes.append(private)
            copts += ["-include", accessor.header]
        if plan.compiled:
            plist = swiftpm_join_path(root, stem + "_resource_bundle_Info.plist")
            files[plist] = plan.info
            blocks.append("apple_resource_bundle(\n    name = {name},\n    bundle_id = {identifier},\n    bundle_name = {bundle},\n    infoplists = [{plist}],\n    resources = [{files}],\n    tags = [\"manual\"],\n)".format(
                name = repr(stem + "_bundle"),
                identifier = repr("swiftpm." + _c99(bundle[:-len(".bundle")]).replace("_", "-")),
                bundle = repr(bundle[:-len(".bundle")]),
                plist = repr(plist),
                files = ", ".join([repr(e.src) for e in plan.entries]),
            ))
            data.append(":" + stem + "_bundle")
            loads.append("load(\"@rules_apple//apple:resources.bzl\", \"apple_resource_bundle\")")
        else:
            platform_line = "\n    platform = {platform},".format(platform = repr(platform)) if platform != "auto" else ""
            blocks.append("swiftpm_resource_bundle(\n    name = {name},\n    bundle = {bundle},\n    files = [{files}],\n    dests = [{dests}],\n    info = {info},{platform_line}\n    tags = [\"manual\"],\n)".format(
                name = repr(stem + "_resources"),
                bundle = repr(bundle),
                files = ", ".join([repr(e.src) for e in plan.entries]),
                dests = ", ".join([repr(e.dest) for e in plan.entries]),
                info = repr(plan.info),
                platform_line = platform_line,
            ))
            blocks.append("apple_bundle_import(\n    name = {name},\n    bundle_imports = [{resources}],\n    tags = [\"manual\"],\n)".format(
                name = repr(stem + "_bundle"),
                resources = repr(":" + stem + "_resources"),
            ))
            data.append(":" + stem + "_bundle")
            loads += [
                "load(\"@rules_apple//apple:resources.bzl\", \"apple_bundle_import\")",
                "load(\"@rules_flutter//flutter/private:swiftpm_resource_bundle.bzl\", \"swiftpm_resource_bundle\")",
            ]
    if plan.embeds:
        out = stem + "_embedded_resources." + ("swift" if kind == "swift" else "c")
        blocks.append("genrule(\n    name = {name},\n    srcs = [{srcs}],\n    outs = [{out}],\n    cmd = {cmd},\n    tags = [\"manual\"],\n)".format(
            name = repr(stem + "_embedded_resources"),
            srcs = ", ".join([repr(e.src) for e in plan.embeds]),
            out = repr(out),
            cmd = repr(_embed_cmd(kind, plan.embeds)),
        ))
        srcs.append(":" + out)
    return struct(srcs = srcs, private_hdrs = hdrs, includes = includes, copts = copts, data = data, files = files, blocks = blocks, loads = loads)
