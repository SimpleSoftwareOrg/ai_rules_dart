"""The code assets of a Flutter app: the native-assets manifest and bundled libraries.

Every package's build hook runs in rules_dart (`declare_hooks` /
`register_hook_actions`), and its output directory rides the package record.
An application, test or integration test turns the closure's outputs into the
mapping the frontend_server embeds (`--native-assets`) and one directory of
the libraries to bundle, through rules_dart's `native_assets_manifest`: one
action, which reads each hook's output with `package:hooks_runner`'s own
types. This replaces the asset bundle step flutter_tools runs
(`installCodeAssets`); T32's program on `package:flutter_tools` is not on
`next`, so the step is rules_dart's.

How the manifest names a bundled library is flutter_tools': the bare file
name on Android, Linux, Windows and macOS (the loader finds it beside the app's
other libraries; on macOS in `Contents/Frameworks`, which the runner's
`@executable_path/../Frameworks` rpath names, where flutter_tools wraps each
in a framework instead), `<name>.framework/<name>` on iOS, and the path in
runfiles relative to the project directory for a `flutter_test`, which runs
there out of Bazel's runfiles.
"""

# buildifier: disable=bzl-visibility
load("@rules_dart//dart/internal:utils.bzl", "HOOK_TARGET_ATTRS", "NATIVE_ASSETS_APP_ATTRS", "collect_native_assets", "flutter_native_assets_manifest", "hook_target", "native_assets_manifest")
load("//flutter/private:flutter_info.bzl", "flutter_infos_of")

visibility(["//flutter/..."])

# What a rule that writes the manifest adds to its `attrs`.
FLUTTER_CODE_ASSETS_ATTRS = NATIVE_ASSETS_APP_ATTRS | HOOK_TARGET_ATTRS

# The OSes whose app embeds each `dart_code_asset` library of the closure as
# a File (an iOS framework of its own, through rules_apple's framework
# import) beside the bundle directory of the libraries build hooks built. A
# hook's libraries are named only when it runs, so `flutter_ios_native_frameworks`
# wraps each file of that directory in a framework in its action. A macOS app
# takes the bundle directory alone, as Linux does, and
# `flutter_macos_native_libs` copies its files into `Contents/Frameworks`.
_LIBRARIES_AS_FILES_OSES = ("ios",)

# As the Flutter tool writes a manifest with no assets.
_EMPTY_MANIFEST = json.encode({"format-version": [1, 0, 0], "native-assets": {}})

def _style(target_os):
    return "framework" if target_os == "ios" else "basename"

def runfiles_relative(from_dir, to_dir):
    """The path of `to_dir` relative to `from_dir`, both under one root.

    Args:
      from_dir: A directory, as a `/`-separated path under the root (`..`
        steps out of the component before it).
      to_dir: Another, likewise.

    Returns:
      The relative path, ending in `/` unless empty.
    """

    def parts(path):
        out = []
        for part in path.split("/"):
            if part == "..":
                if out:
                    out.pop()
            elif part and part != ".":
                out.append(part)
        return out

    start = parts(from_dir)
    end = parts(to_dir)
    common = 0
    for i in range(min(len(start), len(end))):
        if start[i] != end[i]:
            break
        common = i + 1
    rest = end[common:]
    return "../" * (len(start) - common) + "".join([p + "/" for p in rest])

def flutter_code_assets(
        ctx,
        runfiles = False,
        runfiles_cwd = "",
        extra_assets = (),
        name_suffix = "",
        bundle = True,
        include_for_linking = False,
        check_pre_link_manifest = None):
    """Writes the native-assets manifest of `ctx.attr.deps` and bundles their libraries.

    Args:
      ctx: A rule context with `deps`, `FLUTTER_CODE_ASSETS_ATTRS` and the
        exec tools toolchain.
      runfiles: Whether the program runs out of runfiles (a `flutter_test`)
        rather than from a platform bundle.
      runfiles_cwd: With `runfiles`, the directory the program runs in, as a
        `short_path` (`""`, the default, is the workspace's runfiles root):
        the manifest names each library relative to it.
      extra_assets: Optional sequence of additional asset directories or files
        (such as link-hook output directories) included alongside `deps`.
      name_suffix: Optional suffix appended to `ctx.label.name` for the
        declared manifest (and bundle directory, when `bundle` is True).
      bundle: Whether to copy libraries into a bundle directory. False writes
        only the manifest (used for the pre-link kernel manifest).
      include_for_linking: Include unambiguous `encodedAssetsForLinking` code
        assets when writing a pre-link manifest before link hooks run.
      check_pre_link_manifest: Optional pre-link manifest File; fails the
        manifest action if any final asset entry is missing from or differs
        from it (used on pre-3.50 Flutter lines).

    Returns:
      `struct(manifest, bundled, bundled_code_assets, any, data_assets)`: the
      manifest File; a list holding the bundle directory (empty when nothing
      is bundled), or on iOS the `dart_code_asset` libraries themselves and
      the bundle directory of the libraries build hooks built; the same as
      `FlutterApplicationInfo.bundled_code_assets`,
      `struct(directory, libraries)`; whether the closure has any code assets
      (a debug entry module embeds the manifest only then); and the
      closure's `flutter_data_asset`s.
    """
    deps_assets = collect_native_assets(ctx.attr.deps)
    assets = depset(extra_assets, transitive = [deps_assets]) if extra_assets else deps_assets
    data_assets = depset(transitive = [info.data_assets for info in flutter_infos_of(ctx.attr.deps)])
    output_name = ctx.label.name + name_suffix
    if not assets:
        manifest = ctx.actions.declare_file(output_name + ".native_assets.json")
        ctx.actions.write(manifest, _EMPTY_MANIFEST)
        return struct(
            manifest = manifest,
            bundled = [],
            bundled_code_assets = struct(directory = None, libraries = []),
            any = False,
            data_assets = data_assets,
        )
    target = hook_target(ctx)
    if not target.os or not target.arch:
        fail("%s: the closure has code assets, and the target platform has no OS or CPU the hook protocol knows." % ctx.label)
    if runfiles:
        # Both under the runfiles root: the libraries' directory beside the
        # target, and the directory the program runs in.
        main = ctx.workspace_name
        bundle_dir = "/".join([ctx.label.workspace_name or main] + ([ctx.label.package] if ctx.label.package else []) + [output_name + ".native_assets"])
        prefix = runfiles_relative(main + "/" + runfiles_cwd, bundle_dir)
        result = native_assets_manifest(
            ctx,
            assets,
            "%s_%s" % (target.os, target.arch),
            output_name,
            style = "runfiles",
            runfiles_prefix = prefix,
            format = "flutter",
        )
    elif not bundle:
        result = flutter_native_assets_manifest(
            ctx,
            assets,
            "%s_%s" % (target.os, target.arch),
            output_name,
            style = _style(target.os),
            bundle = False,
            include_for_linking = include_for_linking,
            check_pre_link_manifest = check_pre_link_manifest,
        )
        return struct(
            manifest = result.manifest,
            bundled = [],
            bundled_code_assets = struct(directory = None, libraries = []),
            any = True,
            data_assets = data_assets,
        )
    elif target.os in _LIBRARIES_AS_FILES_OSES:
        # A `dart_code_asset`'s library is a File known now: the iOS rules
        # embed each as they embed `native_libs`. The libraries build hooks
        # built go to the bundle directory, which the iOS rules wrap file by
        # file (for both the simulator and a device). The manifest action checks
        # the framework names of both kinds together.
        result = flutter_native_assets_manifest(
            ctx,
            assets,
            "%s_%s" % (target.os, target.arch),
            output_name,
            style = _style(target.os),
            bundle_hook_libraries_only = True,
            include_for_linking = include_for_linking,
            check_pre_link_manifest = check_pre_link_manifest,
        )

        # lint-allow: depset-flatten terminal: an Apple app embeds each code-asset library by name
        libraries = [f for f in assets.to_list() if not f.is_directory and not f.basename.endswith(".json")]
        return struct(
            manifest = result.manifest,
            bundled = libraries + [result.bundle],
            bundled_code_assets = struct(directory = result.bundle, libraries = libraries),
            any = True,
            data_assets = data_assets,
        )
    else:
        result = flutter_native_assets_manifest(
            ctx,
            assets,
            "%s_%s" % (target.os, target.arch),
            output_name,
            style = _style(target.os),
            include_for_linking = include_for_linking,
            check_pre_link_manifest = check_pre_link_manifest,
        )
    return struct(
        manifest = result.manifest,
        bundled = [result.bundle],
        bundled_code_assets = struct(directory = result.bundle, libraries = []),
        any = True,
        data_assets = data_assets,
    )

def native_asset_framework_name(filename):
    """Derive the framework name for a bundled native-asset dylib on Apple.

    Mirrors flutter_tools' `frameworkUri` (native_assets_host.dart): strip a
    trailing `.dylib`, drop a leading `lib`, and sanitize to `[A-Za-z0-9_-]`.
    iOS embeds each `dynamic_loading_bundle` dylib as `<name>.framework/<name>`.
    The hook runner's manifest (`frameworkName`) names a code asset the same
    way; this one names the `native_deps` libraries an iOS app wraps.

    Args:
      filename: The dylib's basename (e.g. `objective_c.dylib`).

    Returns:
      The sanitized framework name (e.g. `objective_c`).
    """
    name = filename
    if name.endswith(".dylib"):
        name = name[:-len(".dylib")]
        if name.startswith("lib"):
            name = name[len("lib"):]
    sanitized = ""
    for c in name.elems():
        if c.isalnum() or c == "_" or c == "-":
            sanitized += c
    return sanitized
