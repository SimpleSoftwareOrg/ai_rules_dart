"""Store readiness check test for iOS `.ipa` / `.app` bundles."""

load("@rules_apple//apple:providers.bzl", "AppleBundleInfo", "AppleBundleVersionInfo")
load("@rules_dart//dart:utils.bzl", "runfiles_path")
load("//flutter:providers.bzl", "FlutterApplicationInfo")
load("//flutter/private:debug_guard.bzl", "IosDeviceDebugAppInfo", "device_debug_refusal")

visibility(["//flutter/..."])

_KNOWN_ALLOW = (
    "app_icon",
    "bundle_id",
    "display_name",
    "icon_size",
    "launch_image",
    "minimum_os_version",
    "version",
)

_IosStoreCheckInfo = provider(
    doc = "Bundle, asset catalog, and version metadata collected from an iOS app.",
    fields = {
        "app_icon_files": "depset[File]: Source app icon files (`app_icons` and `.appiconset` / `.icon`).",
        "bundles": "depset[File]: Built `.ipa`, `.zip`, or `.app` outputs.",
        "debug_apps": "depset[IosDeviceDebugAppInfo]: Each `flutter_ios_device_debug_app` among the bundles.",
        "has_explicit_version": "bool: True when an explicit `apple_bundle_version` target is wired.",
        "launch_image_files": "depset[File]: Source `LaunchImage.imageset` files.",
        "version_files": "depset[File]: `FlutterApplicationInfo.version_file` files.",
    },
)

def _is_launch_image_file(f):
    return "/LaunchImage.imageset/" in f.short_path or f.short_path.startswith("LaunchImage.imageset/")

def _is_icon_catalog_file(f):
    return (
        ".appiconset/" in f.short_path or
        ".appiconset/" in f.path or
        ".icon/" in f.short_path or
        ".icon/" in f.path
    )

def _collect_from_edge(targets, direct_files, transitive_infos, field):
    for t in targets:
        if _IosStoreCheckInfo in t:
            transitive_infos.append(getattr(t[_IosStoreCheckInfo], field))
        if DefaultInfo in t:
            # lint-allow: depset-flatten each icon/resource target holds only catalog files
            direct_files.extend(t[DefaultInfo].files.to_list())

def _ios_store_check_aspect_impl(target, ctx):
    bundles = []
    transitive_bundles = []
    app_icon_files = []
    transitive_app_icons = []
    launch_image_files = []
    transitive_launch_images = []
    version_files = []
    transitive_version_files = []
    transitive_debug_apps = []
    has_explicit_version = False

    if AppleBundleInfo in target and target[AppleBundleInfo].archive != None:
        bundles.append(target[AppleBundleInfo].archive)

    if ctx.rule.kind == "flutter_apple_bundle_version":
        app_attr = getattr(ctx.rule.attr, "application", None)
        app_target = app_attr[0] if type(app_attr) == "list" and app_attr else app_attr
        if app_target and FlutterApplicationInfo in app_target:
            vf = getattr(app_target[FlutterApplicationInfo], "version_file", None)
            if vf != None:
                version_files.append(vf)
    elif AppleBundleVersionInfo in target:
        has_explicit_version = True

    app_icons_attr = getattr(ctx.rule.attr, "app_icons", None)
    if type(app_icons_attr) == "list":
        _collect_from_edge(app_icons_attr, app_icon_files, transitive_app_icons, "app_icon_files")

    for attr_name in ("resources", "structured_resources", "srcs"):
        attr_val = getattr(ctx.rule.attr, attr_name, None)
        if type(attr_val) != "list":
            continue
        edge_files = []
        for t in attr_val:
            if _IosStoreCheckInfo in t:
                info = t[_IosStoreCheckInfo]
                transitive_app_icons.append(info.app_icon_files)
                transitive_launch_images.append(info.launch_image_files)
                if attr_name == "srcs":
                    transitive_debug_apps.append(info.debug_apps)
            if DefaultInfo in t:
                # lint-allow: depset-flatten each resource target holds only catalog/bundle resource files
                edge_files.extend(t[DefaultInfo].files.to_list())
        for f in edge_files:
            if _is_launch_image_file(f):
                launch_image_files.append(f)
            elif _is_icon_catalog_file(f) and attr_name != "srcs":
                app_icon_files.append(f)

    targets_attr = getattr(ctx.rule.attr, "targets", None)
    if type(targets_attr) == "list":
        for t in targets_attr:
            if _IosStoreCheckInfo in t:
                info = t[_IosStoreCheckInfo]
                transitive_bundles.append(info.bundles)
                transitive_app_icons.append(info.app_icon_files)
                transitive_launch_images.append(info.launch_image_files)
                transitive_version_files.append(info.version_files)
                transitive_debug_apps.append(info.debug_apps)
                if info.has_explicit_version:
                    has_explicit_version = True

    version_attr = getattr(ctx.rule.attr, "version", None)
    if version_attr != None and _IosStoreCheckInfo in version_attr:
        info = version_attr[_IosStoreCheckInfo]
        transitive_version_files.append(info.version_files)
        if info.has_explicit_version:
            has_explicit_version = True

    return [_IosStoreCheckInfo(
        bundles = depset(bundles, transitive = transitive_bundles),
        app_icon_files = depset(app_icon_files, transitive = transitive_app_icons),
        launch_image_files = depset(launch_image_files, transitive = transitive_launch_images),
        version_files = depset(version_files, transitive = transitive_version_files),
        debug_apps = depset(
            [target[IosDeviceDebugAppInfo]] if IosDeviceDebugAppInfo in target else [],
            transitive = transitive_debug_apps,
        ),
        has_explicit_version = has_explicit_version,
    )]

_ios_store_check_aspect = aspect(
    implementation = _ios_store_check_aspect_impl,
    attr_aspects = [
        "app_icons",
        "resources",
        "structured_resources",
        "srcs",
        "targets",
        "version",
    ],
)

def _flutter_ios_store_check_test_impl(ctx):
    for entry in ctx.attr.allow:
        if entry not in _KNOWN_ALLOW:
            fail(
                "%s: unknown `allow` entry %r; valid entries: %s." % (
                    ctx.label,
                    entry,
                    ", ".join(_KNOWN_ALLOW),
                ),
            )

    app_target = ctx.attr.app
    info = app_target[_IosStoreCheckInfo] if _IosStoreCheckInfo in app_target else None

    # lint-allow: depset-flatten test rule serializes collected paths once
    bundles = info.bundles.to_list() if info != None else []
    if not bundles:
        bundles = ctx.files.app

    # lint-allow: depset-flatten test rule serializes collected icon paths once
    app_icon_files = info.app_icon_files.to_list() if info != None else []

    # lint-allow: depset-flatten test rule serializes collected launch image paths once
    launch_image_files = info.launch_image_files.to_list() if info != None else []

    # lint-allow: depset-flatten test rule serializes collected version files once
    version_files = info.version_files.to_list() if info != None else []

    # lint-allow: depset-flatten test rule names one debug app of the few behind its target
    debug_apps = info.debug_apps.to_list() if info != None else []
    has_explicit_version = info.has_explicit_version if info != None else False

    ws = ctx.workspace_name
    config_file = ctx.actions.declare_file(ctx.label.name + ".store_check.json")
    ctx.actions.write(
        output = config_file,
        content = json.encode({
            "allow": ctx.attr.allow,
            "app_icon_paths": [runfiles_path(f, ws) for f in app_icon_files],
            "app_label": str(app_target.label),
            "bundle_paths": [runfiles_path(f, ws) for f in bundles],
            "has_explicit_version": has_explicit_version,
            "launch_image_paths": [runfiles_path(f, ws) for f in launch_image_files],
            "refusal": device_debug_refusal(app_target, bundles, debug_apps),
            "version_file_paths": [runfiles_path(f, ws) for f in version_files],
        }),
    )

    exe_name = ctx.label.name + (".exe" if ctx.executable._tool.basename.endswith(".exe") else "")
    executable = ctx.actions.declare_file(exe_name)
    ctx.actions.symlink(
        output = executable,
        target_file = ctx.executable._tool,
        is_executable = True,
    )

    runfiles = ctx.runfiles(
        files = [config_file] + bundles + app_icon_files + launch_image_files + version_files,
    ).merge(ctx.attr._tool[DefaultInfo].default_runfiles)

    return [
        DefaultInfo(executable = executable, runfiles = runfiles),
        testing.TestEnvironment({"IOS_STORE_CHECK_CONFIG": runfiles_path(config_file, ws)}),
    ]

flutter_ios_store_check_test = rule(
    implementation = _flutter_ios_store_check_test_impl,
    test = True,
    doc = """Checks an iOS app bundle and its source assets for App Store release mistakes.

Inspects the built `.ipa`, `.zip`, or `.app` `Info.plist` and the app's source
icon and launch-image files, reporting one line per problem:

- `bundle_id`: `CFBundleIdentifier` is missing or starts with `com.example`.
- `display_name`: `CFBundleDisplayName` and `CFBundleName` are both missing.
- `version`: `CFBundleShortVersionString` or `CFBundleVersion` is missing (also prints a warning when the version is `1.0` with no own version set).
- `minimum_os_version`: `MinimumOSVersion` is missing.
- `app_icon`: no `app_icons` are set, or any PNG matches the Flutter SDK template icons.
- `icon_size`: an icon PNG's pixel dimensions disagree with its `Contents.json` `size` and `scale`.
- `launch_image`: any PNG in `LaunchImage.imageset` matches the Flutter SDK template launch image.

The `app` target is built in the caller's configuration and never forced onto a
device build, so it runs on simulator builds without a signing identity. Pass
`allow` entries such as `["launch_image"]` to waive individual checks.""",
    attrs = {
        "allow": attr.string_list(
            default = [],
            doc = "Checks to skip. Supported entries: `app_icon`, `bundle_id`, `display_name`, `icon_size`, `launch_image`, `minimum_os_version`, `version`.",
        ),
        "app": attr.label(
            mandatory = True,
            allow_files = [".ipa", ".zip"],
            aspects = [_ios_store_check_aspect],
            doc = "The iOS app target under test (a `flutter_ios_app`, `ios_application`, `flutter_ios_simulator_build`, or bundle archive).",
        ),
        "_tool": attr.label(
            default = Label("//flutter/private/tools:ios_store_check"),
            executable = True,
            cfg = "exec",
            doc = "Host executable that validates the iOS bundle and source assets.",
        ),
    },
)
